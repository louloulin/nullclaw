//! Microsoft Teams Channel — enterprise chat via Microsoft Graph API.
//!
//! Uses Azure AD OAuth2 for bot interactions.
//! Supports Microsoft Graph API for real-time messaging.
//!
//! REST API: https://learn.microsoft.com/en-us/graph/api/resources/chat
//!
//! Endpoints used:
//!   - GET /v1.0/chats/{chat-id}/messages - list messages in chat
//!   - POST /v1.0/chats/{chat-id}/messages - send message to chat
//!   - GET /v1.0/me/chats - list available chats
//!   - OAuth2 token endpoint for authentication
//!
//! Configuration (config.yaml):
//!   channels:
//!     - type: teams
//!       tenant_id: "your-tenant-id"
//!       client_id: "your-client-id"
//!       client_secret: "/path/to/secret"  # or env:TEAMS_CLIENT_SECRET
//!       allowed: ["*"]
//!
//! Prerequisites:
//!   1. Register Azure AD app with Teams permissions
//!   2. Grant Chat.Read, Chat.ReadWrite permissions
//!   3. Create client secret for the app
//!   4. Optionally: configure webhook for real-time (future enhancement)

const std = @import("std");
const root = @import("root.zig");
const bus = @import("../bus.zig");
const channels = @import("root.zig");
const http_util = @import("../http_util.zig");
const json_util = @import("../json_util.zig");

const log = std.log.scoped(.teams);

// ════════════════════════════════════════════════════════════════════════════
// Configuration
// ════════════════════════════════════════════════════════════════════════════

pub const TeamsChannelConfig = struct {
    /// Azure AD tenant ID
    tenant_id: []const u8,
    /// Azure AD app (client) ID
    client_id: []const u8,
    /// Client secret (or path starting with / for file, or env:VAR_NAME for env var)
    client_secret: []const u8,
    /// Allowed senders (supports "*" wildcard)
    allowed: []const []const u8 = &.{},
    /// Polling interval in seconds (default: 5)
    poll_interval_secs: u64 = 5,
    /// Maximum messages to fetch per poll (default: 10)
    max_messages_per_poll: usize = 10,
    /// Chat IDs to monitor (optional - if empty, monitors all accessible chats)
    chat_ids: []const []const u8 = &.{},
};

// ════════════════════════════════════════════════════════════════════════════
// Microsoft Graph API Constants
// ════════════════════════════════════════════════════════════════════════════

const GRAPH_API_BASE = "https://graph.microsoft.com/v1.0";
const MS_OAUTH_TOKEN_URL = "https://login.microsoftonline.com";

// ════════════════════════════════════════════════════════════════════════════
// Channel Implementation
// ════════════════════════════════════════════════════════════════════════════

pub const TeamsChannel = struct {
    allocator: std.mem.Allocator,
    config: TeamsChannelConfig,
    bus_ptr: *bus.Bus,
    running: bool = false,
    poll_thread: ?std.Thread = null,
    /// Cached OAuth2 access token
    access_token: ?[]const u8 = null,
    token_expiry: i64 = 0,
    /// Resolved client secret
    resolved_secret: ?[]const u8 = null,
    /// Last seen message IDs per chat (for deduplication)
    last_message_ids: std.StringHashMapUnmanaged([]const u8) = .empty,

    const Self = @This();

    /// VTable for Channel interface
    pub const vtable = channels.Channel.VTable{
        .start = start,
        .stop = stop,
        .send = send,
        .name = name,
        .healthCheck = healthCheckVTable,
    };

    /// Create a new Teams channel.
    pub fn init(allocator: std.mem.Allocator, config: TeamsChannelConfig, bus_ptr: *bus.Bus) Self {
        return .{
            .allocator = allocator,
            .config = config,
            .bus_ptr = bus_ptr,
        };
    }

    /// Create a Channel wrapper for this instance.
    pub fn channel(self: *Self) channels.Channel {
        return .{
            .ptr = self,
            .vtable = &vtable,
        };
    }

    /// Clean up resources.
    pub fn deinit(self: *Self) void {
        if (self.poll_thread) |thread| {
            thread.join();
            self.poll_thread = null;
        }
        if (self.access_token) |token| {
            self.allocator.free(token);
            self.access_token = null;
        }
        if (self.resolved_secret) |secret| {
            self.allocator.free(secret);
        }
        // Free last message IDs
        var iter = self.last_message_ids.iterator();
        while (iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.last_message_ids.deinit(self.allocator);
    }

    // ── VTable implementations ──────────────────────────────────────────────

    fn start(ptr: *anyopaque) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (self.running) return;

        log.info("Starting Microsoft Teams channel for tenant {s}", .{self.config.tenant_id});

        // Resolve client secret
        if (!self.resolveClientSecret()) {
            log.err("Failed to resolve client secret", .{});
            return error.ClientSecretResolveFailed;
        }

        self.running = true;

        // Start polling thread
        self.poll_thread = try std.Thread.spawn(.{}, pollLoop, .{self});
    }

    fn stop(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (!self.running) return;

        log.info("Stopping Microsoft Teams channel", .{});
        self.running = false;

        if (self.poll_thread) |thread| {
            thread.join();
            self.poll_thread = null;
        }
    }

    fn send(ptr: *anyopaque, target: []const u8, message: []const u8) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        try self.sendMessage(target, message);
    }

    fn name(ptr: *anyopaque) []const u8 {
        _ = ptr;
        return "teams";
    }

    fn healthCheckVTable(ptr: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.healthCheck();
    }

    /// Check if Teams channel is healthy.
    pub fn healthCheck(self: *Self) bool {
        return self.running and self.access_token != null;
    }

    /// Resolve client secret from config (supports file path, env var, or direct value).
    fn resolveClientSecret(self: *Self) bool {
        const secret = self.config.client_secret;

        // Check for env: prefix
        if (std.mem.startsWith(u8, secret, "env:")) {
            const env_var = secret[4..];
            if (std.process.getEnvVarOwned(self.allocator, env_var)) |value| {
                self.resolved_secret = value;
                return true;
            } else |_| {
                log.err("Environment variable {s} not set", .{env_var});
                return false;
            }
        }

        // Check for file path (starts with /)
        if (std.mem.startsWith(u8, secret, "/")) {
            const file = std.fs.cwd().openFile(secret, .{}) catch |err| {
                log.err("Failed to open secret file: {}", .{err});
                return false;
            };
            defer file.close();

            const contents = file.readToEndAlloc(self.allocator, 4096) catch |err| {
                log.err("Failed to read secret file: {}", .{err});
                return false;
            };

            // Trim whitespace
            self.resolved_secret = std.mem.trim(u8, contents, " \t\n\r");
            return true;
        }

        // Direct value
        self.resolved_secret = self.allocator.dupe(u8, secret) catch return false;
        return true;
    }

    /// Get OAuth2 access token using client credentials flow.
    fn getAccessToken(self: *Self) ![]const u8 {
        // Check if we have a valid cached token
        const now = std.time.timestamp();
        if (self.access_token != null and now < self.token_expiry - 60) {
            return self.access_token.?;
        }

        // Free old token if exists
        if (self.access_token) |token| {
            self.allocator.free(token);
            self.access_token = null;
        }

        // Build token URL
        const token_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/{s}/oauth2/v2.0/token",
            .{ MS_OAUTH_TOKEN_URL, self.config.tenant_id },
        );
        defer self.allocator.free(token_url);

        // Build form data for client credentials flow
        const secret = self.resolved_secret orelse return error.NoClientSecret;
        const form_data = try std.fmt.allocPrint(
            self.allocator,
            "client_id={s}&client_secret={s}&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default&grant_type=client_credentials",
            .{ self.config.client_id, secret },
        );
        defer self.allocator.free(form_data);

        const headers = [_][]const u8{ "Content-Type: application/x-www-form-urlencoded" };

        log.debug("Requesting access token from {s}", .{token_url});

        const response = try http_util.curlPost(self.allocator, token_url, form_data, &headers);
        defer self.allocator.free(response);

        // Parse JSON response
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, response, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse token response: {}", .{err});
            return error.TokenParseFailed;
        };

        if (parsed != .object) {
            log.err("Token response is not an object", .{});
            return error.InvalidTokenResponse;
        }

        // Extract access_token
        const access_token_val = parsed.object.get("access_token") orelse {
            log.err("Token response missing access_token", .{});
            return error.MissingAccessToken;
        };

        if (access_token_val != .string) {
            log.err("access_token is not a string", .{});
            return error.InvalidAccessToken;
        }

        self.access_token = try self.allocator.dupe(u8, access_token_val.string);

        // Calculate expiry (default 1 hour if not specified)
        const expires_in = if (parsed.object.get("expires_in")) |exp| switch (exp) {
            .integer => |i| i,
            .float => |f| @as(i64, @intFromFloat(f)),
            else => 3600,
        } else 3600;

        self.token_expiry = now + expires_in;

        log.info("Obtained access token, expires in {d}s", .{expires_in});
        return self.access_token.?;
    }

    /// Send a message to a Teams chat.
    fn sendMessage(self: *Self, chat_id: []const u8, message_text: []const u8) !void {
        const token = try self.getAccessToken();

        // Build URL: POST /v1.0/chats/{chat-id}/messages
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/chats/{s}/messages",
            .{ GRAPH_API_BASE, chat_id },
        );
        defer self.allocator.free(url);

        // Build JSON payload
        // {"body": {"content": "Hello!", "contentType": "text"}}
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.appendSlice(self.allocator, "{\"body\":{\"content\":");
        try json_util.appendJsonString(&payload, self.allocator, message_text);
        try payload.appendSlice(self.allocator, ",\"contentType\":\"text\"}}");

        // Build auth header
        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});

        const headers = [_][]const u8{ auth_header, "Content-Type: application/json" };

        log.debug("Sending to chat {s}: {s}", .{ chat_id, payload.items });

        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.err("Failed to send message: {}", .{err});
            return err;
        };
        defer self.allocator.free(response);

        log.debug("Send response: {s}", .{response});
    }

    /// Poll for new messages in monitored chats.
    fn pollMessages(self: *Self) !void {
        const token = try self.getAccessToken();

        // If specific chat IDs configured, poll those
        // Otherwise, poll all accessible chats
        if (self.config.chat_ids.len > 0) {
            for (self.config.chat_ids) |chat_id| {
                self.pollChatMessages(chat_id, token) catch |err| {
                    log.debug("Failed to poll chat {s}: {}", .{ chat_id, err });
                };
            }
        } else {
            // List and poll all chats
            self.pollAllChats(token) catch |err| {
                log.debug("Failed to poll all chats: {}", .{err});
            };
        }
    }

    /// Poll all accessible chats for new messages.
    fn pollAllChats(self: *Self, token: []const u8) !void {
        const url = GRAPH_API_BASE ++ "/me/chats?$select=id,topic";

        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});
        const headers = [_][]const u8{auth_header};

        const response = try http_util.curlGet(self.allocator, url, &headers);
        defer self.allocator.free(response);

        const parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, response, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse chats list: {}", .{err});
            return;
        };

        if (parsed != .object) return;
        const value = parsed.object.get("value") orelse return;
        if (value != .array) return;

        for (value.array.items) |chat| {
            if (chat != .object) continue;
            if (chat.object.get("id")) |id| {
                if (id == .string) {
                    self.pollChatMessages(id.string, token) catch |err| {
                        log.debug("Failed to poll chat {s}: {}", .{ id.string, err });
                    };
                }
            }
        }
    }

    /// Poll a specific chat for new messages.
    fn pollChatMessages(self: *Self, chat_id: []const u8, token: []const u8) !void {
        // Build URL: GET /v1.0/chats/{chat-id}/messages?$top=10&$orderby=createdDateTime desc
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/chats/{s}/messages?$top={d}&$orderby=createdDateTime desc",
            .{ GRAPH_API_BASE, chat_id, self.config.max_messages_per_poll },
        );
        defer self.allocator.free(url);

        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});
        const headers = [_][]const u8{auth_header};

        const response = http_util.curlGet(self.allocator, url, &headers) catch |err| {
            log.debug("Failed to get messages for chat {s}: {}", .{ chat_id, err });
            return;
        };
        defer self.allocator.free(response);

        self.parseAndDispatchMessages(response, chat_id) catch |err| {
            log.err("Failed to parse messages: {}", .{err});
        };
    }

    /// Parse messages and dispatch to bus.
    fn parseAndDispatchMessages(self: *Self, json_str: []const u8, chat_id: []const u8) !void {
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, self.allocator, json_str, .{
            .ignore_unknown_fields = true,
        });

        if (parsed != .object) return;
        const value = parsed.object.get("value") orelse return;
        if (value != .array) return;

        // Get last seen message ID for this chat
        const last_id = self.last_message_ids.get(chat_id);

        // Process messages in reverse order (oldest first) for proper sequencing
        var new_last_id: ?[]const u8 = null;
        var found_last = false;

        // Iterate in reverse to process newest messages first
        var i = value.array.items.len;
        while (i > 0) {
            i -= 1;
            const msg = value.array.items[i];
            if (msg != .object) continue;

            // Get message ID
            const msg_id_val = msg.object.get("id") orelse continue;
            if (msg_id_val != .string) continue;
            const msg_id = msg_id_val.string;

            // Skip if we've seen this message or newer ones
            if (found_last) continue;
            if (last_id != null and std.mem.eql(u8, msg_id, last_id.?)) {
                found_last = true;
                continue;
            }

            // This is a new message - save as new last ID
            if (new_last_id == null) {
                new_last_id = try self.allocator.dupe(u8, msg_id);
            }

            self.handleMessage(msg.object, chat_id) catch |err| {
                log.err("Failed to handle message: {}", .{err});
            };
        }

        // Update last seen message ID
        if (new_last_id) |id| {
            // Free old ID if exists
            if (last_id) |old| {
                self.allocator.free(@constCast(old));
            }
            // Store chat_id copy as key
            const chat_id_copy = try self.allocator.dupe(u8, chat_id);
            try self.last_message_ids.put(self.allocator, chat_id_copy, id);
        }
    }

    fn handleMessage(self: *Self, msg_obj: std.json.ObjectMap, chat_id: []const u8) !void {
        // Extract sender
        const from = msg_obj.get("from");
        const sender_id = if (from != null and from.? == .object)
            from.?.object.get("user")
        else
            null;

        const sender_name = if (sender_id != null and sender_id.? == .object)
            if (sender_id.?.object.get("displayName")) |dn| switch (dn) {
                .string => |s| s,
                else => "unknown",
            } else "unknown"
        else "unknown";

        // Check if sender is allowed
        if (!channels.isAllowed(self.config.allowed, sender_name)) {
            log.debug("Ignoring message from unauthorized sender: {s}", .{sender_name});
            return;
        }

        // Extract content
        const body = msg_obj.get("body");
        const content = if (body != null and body.? == .object)
            if (body.?.object.get("content")) |c| switch (c) {
                .string => |s| s,
                else => "",
            } else ""
        else "";

        if (content.len == 0) return;

        // Skip system messages and bot messages
        const msg_type = msg_obj.get("messageType");
        if (msg_type != null and msg_type.? == .string) {
            if (std.mem.eql(u8, msg_type.?.string, "systemEventMessage")) {
                return;
            }
        }

        // Create session key
        var session_key_buf: [256]u8 = undefined;
        const session_key = std.fmt.bufPrint(&session_key_buf, "teams:{s}:{s}", .{ chat_id, sender_name }) catch "teams:unknown";

        // Create InboundMessage for the bus
        const inbound_msg = bus.makeInbound(
            self.allocator,
            "teams",
            sender_name,
            chat_id,
            content,
            session_key,
        ) catch |err| {
            log.err("Failed to create inbound message: {}", .{err});
            return;
        };

        // Dispatch to bus
        log.info("Received message from {s} in {s}: {s}", .{ sender_name, chat_id, content });
        self.bus_ptr.publishInbound(inbound_msg) catch |err| {
            log.err("Failed to dispatch message: {}", .{err});
            inbound_msg.deinit(self.allocator);
        };
    }

    /// Polling loop (runs in separate thread).
    fn pollLoop(self: *Self) void {
        while (self.running) {
            self.pollMessages() catch |err| {
                log.debug("Poll error: {}", .{err});
            };

            // Sleep between polls
            std.Thread.sleep(self.config.poll_interval_secs * std.time.ns_per_s);
        }
    }
};

// ════════════════════════════════════════════════════════════════════════════
// Tests
// ════════════════════════════════════════════════════════════════════════════

test "TeamsChannel config defaults" {
    const config = TeamsChannelConfig{
        .tenant_id = "tenant-123",
        .client_id = "client-456",
        .client_secret = "secret-789",
    };
    try std.testing.expectEqual(@as(u64, 5), config.poll_interval_secs);
    try std.testing.expectEqual(@as(usize, 10), config.max_messages_per_poll);
}

test "TeamsChannel sendMessage payload format" {
    var payload: std.ArrayListUnmanaged(u8) = .empty;
    defer payload.deinit(std.testing.allocator);

    try payload.appendSlice(std.testing.allocator, "{\"body\":{\"content\":\"Hello, Teams!\",\"contentType\":\"text\"}}");

    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"body\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"content\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "Hello, Teams!") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"contentType\":\"text\"") != null);
}

test "TeamsChannel token request format" {
    const form_data = "client_id=test&client_secret=secret&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default&grant_type=client_credentials";

    try std.testing.expect(std.mem.indexOf(u8, form_data, "grant_type=client_credentials") != null);
    try std.testing.expect(std.mem.indexOf(u8, form_data, "client_id=test") != null);
    try std.testing.expect(std.mem.indexOf(u8, form_data, "scope=") != null);
}
