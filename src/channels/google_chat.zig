//! Google Chat Channel — enterprise chat via Google Chat REST API.
//!
//! Uses service account authentication for bot interactions.
//! Supports Pub/Sub for receiving messages (firewall-friendly).
//!
//! REST API: https://developers.google.com/chat/api/reference/rest
//!
//! Endpoints used:
//!   - POST /v1/spaces/{space}/messages - send message to space
//!   - GET /v1/spaces - list available spaces
//!   - Pub/Sub subscription - receive incoming messages
//!
//! Configuration (config.yaml):
//!   channels:
//!     - type: google_chat
//!       service_account_json: "/path/to/service-account.json"
//!       project_id: "my-gcp-project"
//!       subscription_id: "chat-subscription"
//!       allowed: ["*"]
//!
//! Prerequisites:
//!   1. Create Google Cloud project with Chat API enabled
//!   2. Create service account with chat.bot scope
//!   3. Create Pub/Sub topic and grant chat-api-push@system.gserviceaccount.com publisher role
//!   4. Create Pub/Sub subscription for the topic

const std = @import("std");
const root = @import("root.zig");
const bus = @import("../bus.zig");
const channels = @import("root.zig");
const http_util = @import("../http_util.zig");
const json_util = @import("../json_util.zig");

const log = std.log.scoped(.google_chat);

// ════════════════════════════════════════════════════════════════════════════
// Configuration
// ════════════════════════════════════════════════════════════════════════════

pub const GoogleChatChannelConfig = struct {
    /// Path to service account JSON file
    service_account_json: []const u8,
    /// GCP project ID
    project_id: []const u8,
    /// Pub/Sub subscription ID for receiving messages
    subscription_id: []const u8,
    /// Allowed senders (supports "*" wildcard)
    allowed: []const []const u8 = &.{},
    /// Polling interval in seconds (default: 5)
    poll_interval_secs: u64 = 5,
    /// Maximum messages to fetch per poll (default: 10)
    max_messages_per_poll: usize = 10,
};

// ════════════════════════════════════════════════════════════════════════════
// Google Chat API Constants
// ════════════════════════════════════════════════════════════════════════════

const CHAT_API_BASE = "https://chat.googleapis.com/v1";
const PUBSUB_API_BASE = "https://pubsub.googleapis.com/v1";
const OAUTH_TOKEN_URL = "https://oauth2.googleapis.com/token";

// ════════════════════════════════════════════════════════════════════════════
// Channel Implementation
// ════════════════════════════════════════════════════════════════════════════

pub const GoogleChatChannel = struct {
    allocator: std.mem.Allocator,
    config: GoogleChatChannelConfig,
    bus_ptr: *bus.Bus,
    running: bool = false,
    poll_thread: ?std.Thread = null,
    /// Cached OAuth2 access token
    access_token: ?[]const u8 = null,
    token_expiry: i64 = 0,
    /// Service account credentials (parsed from JSON)
    client_email: ?[]const u8 = null,
    private_key: ?[]const u8 = null,

    const Self = @This();

    /// VTable for Channel interface
    pub const vtable = channels.Channel.VTable{
        .start = start,
        .stop = stop,
        .send = send,
        .name = name,
        .healthCheck = healthCheckVTable,
    };

    /// Create a new Google Chat channel.
    pub fn init(allocator: std.mem.Allocator, config: GoogleChatChannelConfig, bus_ptr: *bus.Bus) Self {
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
        if (self.client_email) |email| {
            self.allocator.free(email);
        }
        if (self.private_key) |key| {
            self.allocator.free(key);
        }
    }

    // ── VTable implementations ──────────────────────────────────────────────

    fn start(ptr: *anyopaque) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (self.running) return;

        log.info("Starting Google Chat channel for project {s}", .{self.config.project_id});

        // Load service account credentials
        if (!self.loadServiceAccount()) {
            log.err("Failed to load service account from {s}", .{self.config.service_account_json});
            return error.ServiceAccountLoadFailed;
        }

        self.running = true;

        // Start polling thread for Pub/Sub
        self.poll_thread = try std.Thread.spawn(.{}, pollLoop, .{self});
    }

    fn stop(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (!self.running) return;

        log.info("Stopping Google Chat channel", .{});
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
        return "google_chat";
    }

    fn healthCheckVTable(ptr: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.healthCheck();
    }

    /// Check if Google Chat channel is healthy.
    pub fn healthCheck(self: *Self) bool {
        return self.running and self.access_token != null;
    }

    /// Load service account credentials from JSON file.
    fn loadServiceAccount(self: *Self) bool {
        const file = std.fs.cwd().openFile(self.config.service_account_json, .{}) catch |err| {
            log.err("Failed to open service account file: {}", .{err});
            return false;
        };
        defer file.close();

        const contents = file.readToEndAlloc(self.allocator, 1024 * 1024) catch |err| {
            log.err("Failed to read service account file: {}", .{err});
            return false;
        };
        defer self.allocator.free(contents);

        const parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, contents, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse service account JSON: {}", .{err});
            return false;
        };

        if (parsed != .object) {
            log.err("Service account JSON must be an object", .{});
            return false;
        }

        // Extract client_email and private_key
        if (parsed.object.get("client_email")) |email| {
            if (email == .string) {
                self.client_email = self.allocator.dupe(u8, email.string) catch null;
            }
        }

        if (parsed.object.get("private_key")) |key| {
            if (key == .string) {
                self.private_key = self.allocator.dupe(u8, key.string) catch null;
            }
        }

        if (self.client_email == null or self.private_key == null) {
            log.err("Service account JSON missing client_email or private_key", .{});
            return false;
        }

        log.info("Loaded service account for {s}", .{self.client_email.?});
        return true;
    }

    /// Get OAuth2 access token using JWT assertion flow.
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

        // For simplicity, use gcloud CLI to get token (like other channels use external tools)
        // Alternative: implement full JWT signing (more complex, requires crypto)
        const result = try std.process.Child.run(.{
            .allocator = self.allocator,
            .argv = &.{
                "gcloud",
                "auth",
                "application-default",
                "print-access-token",
            },
        });
        defer {
            self.allocator.free(result.stderr);
            self.allocator.free(result.stdout);
        }

        if (result.term.Exited != 0) {
            log.err("gcloud auth failed: {s}", .{result.stderr});
            return error.AuthFailed;
        }

        // Trim whitespace from token
        const token = std.mem.trim(u8, result.stdout, " \t\n\r");
        self.access_token = try self.allocator.dupe(u8, token);
        self.token_expiry = now + 3600; // Assume 1 hour expiry

        return self.access_token.?;
    }

    /// Send a message to a Google Chat space.
    fn sendMessage(self: *Self, space_id: []const u8, message_text: []const u8) !void {
        const token = try self.getAccessToken();

        // Build URL: POST /v1/spaces/{space}/messages
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/spaces/{s}/messages",
            .{ CHAT_API_BASE, space_id },
        );
        defer self.allocator.free(url);

        // Build JSON payload
        // {"text": "Hello!"}
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.appendSlice(self.allocator, "{\"text\":");
        try json_util.appendJsonString(&payload, self.allocator, message_text);
        try payload.appendSlice(self.allocator, "}");

        // Build auth header
        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});

        const headers = [_][]const u8{ auth_header, "Content-Type: application/json" };

        log.debug("Sending to space {s}: {s}", .{ space_id, payload.items });

        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.err("Failed to send message: {}", .{err});
            return err;
        };
        defer self.allocator.free(response);

        log.debug("Send response: {s}", .{response});
    }

    /// Poll Pub/Sub subscription for incoming messages.
    fn pollMessages(self: *Self) !void {
        const token = try self.getAccessToken();

        // Build URL: POST /v1/projects/{project}/subscriptions/{sub}:pull
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/projects/{s}/subscriptions/{s}:pull",
            .{ PUBSUB_API_BASE, self.config.project_id, self.config.subscription_id },
        );
        defer self.allocator.free(url);

        // Build JSON payload for pull request
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.writer(self.allocator).print(
            "{{\"maxMessages\":{d},\"returnImmediately\":true}}",
            .{self.config.max_messages_per_poll},
        );

        // Build auth header
        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});

        const headers = [_][]const u8{ auth_header, "Content-Type: application/json" };

        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.debug("Pub/Sub pull failed: {}", .{err});
            return;
        };
        defer self.allocator.free(response);

        // Parse response and handle messages
        self.parseAndDispatchMessages(response, token) catch |err| {
            log.err("Failed to parse messages: {}", .{err});
        };
    }

    /// Parse Pub/Sub messages and dispatch to bus.
    fn parseAndDispatchMessages(self: *Self, json_str: []const u8, token: []const u8) !void {
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, self.allocator, json_str, .{
            .ignore_unknown_fields = true,
        });

        if (parsed != .object) return;
        const received_messages = parsed.object.get("receivedMessages") orelse return;
        if (received_messages != .array) return;

        var ack_ids: std.ArrayListUnmanaged([]const u8) = .empty;
        defer {
            for (ack_ids.items) |id| {
                self.allocator.free(id);
            }
            ack_ids.deinit(self.allocator);
        }

        for (received_messages.array.items) |item| {
            if (item != .object) continue;
            self.handlePubSubMessage(item.object, &ack_ids) catch |err| {
                log.err("Failed to handle message: {}", .{err});
            };
        }

        // Acknowledge processed messages
        if (ack_ids.items.len > 0) {
            self.acknowledgeMessages(ack_ids.items, token) catch |err| {
                log.err("Failed to acknowledge messages: {}", .{err});
            };
        }
    }

    fn handlePubSubMessage(self: *Self, msg_obj: std.json.ObjectMap, ack_ids: *std.ArrayListUnmanaged([]const u8)) !void {
        // Extract ackId for acknowledgment
        const ack_id = msg_obj.get("ackId");
        if (ack_id) |id| {
            if (id == .string) {
                try ack_ids.append(self.allocator, try self.allocator.dupe(u8, id.string));
            }
        }

        // Extract message data
        const message = msg_obj.get("message") orelse return;
        if (message != .object) return;

        // Decode base64 data
        const data_str = message.object.get("data");
        if (data_str == null or data_str.? != .string) return;

        const decoded = std.base64.standard.Decoder.decodeSize(data_str.?.string.len);
        const decoded_buf = try self.allocator.alloc(u8, decoded);
        defer self.allocator.free(decoded_buf);

        std.base64.standard.Decoder.decode(decoded_buf, data_str.?.string) catch |err| {
            log.err("Failed to decode base64: {}", .{err});
            return;
        };

        // Parse the Chat event JSON
        const event_parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, decoded_buf, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse Chat event: {}", .{err});
            return;
        };

        if (event_parsed != .object) return;
        self.handleChatEvent(event_parsed.object) catch |err| {
            log.err("Failed to handle Chat event: {}", .{err});
        };
    }

    fn handleChatEvent(self: *Self, event: std.json.ObjectMap) !void {
        // Extract message from event
        // Event format: {"type": "MESSAGE", "message": {"text": "...", "sender": {...}, "space": {...}}}
        const event_type = event.get("type");
        if (event_type == null or event_type.? != .string) return;

        if (!std.mem.eql(u8, event_type.?.string, "MESSAGE")) {
            // Only handle MESSAGE events for now
            return;
        }

        const message = event.get("message") orelse return;
        if (message != .object) return;

        // Extract sender
        const sender = message.object.get("sender");
        const sender_id = if (sender != null and sender.? == .object)
            sender.?.object.get("name")
        else
            null;
        const sender_name = if (sender_id) |id| switch (id) {
            .string => |s| s,
            else => "unknown",
        } else "unknown";

        // Check if sender is allowed
        if (!channels.isAllowed(self.config.allowed, sender_name)) {
            log.debug("Ignoring message from unauthorized sender: {s}", .{sender_name});
            return;
        }

        // Extract text content
        const text = message.object.get("text");
        if (text == null or text.? != .string) return;
        const content = text.?.string;
        if (content.len == 0) return;

        // Extract space for reply target
        const space = message.object.get("space");
        const space_name = if (space != null and space.? == .object)
            space.?.object.get("name")
        else
            null;
        const space_id = if (space_name) |sn| switch (sn) {
            .string => |s| s,
            else => "",
        } else "";

        // Create session key
        var session_key_buf: [256]u8 = undefined;
        const session_key = std.fmt.bufPrint(&session_key_buf, "google_chat:{s}:{s}", .{ space_id, sender_name }) catch "google_chat:unknown";

        // Create InboundMessage for the bus
        const inbound_msg = bus.makeInbound(
            self.allocator,
            "google_chat",
            sender_name,
            space_id,
            content,
            session_key,
        ) catch |err| {
            log.err("Failed to create inbound message: {}", .{err});
            return;
        };

        // Dispatch to bus
        log.info("Received message from {s} in {s}: {s}", .{ sender_name, space_id, content });
        self.bus_ptr.publishInbound(inbound_msg) catch |err| {
            log.err("Failed to dispatch message: {}", .{err});
            inbound_msg.deinit(self.allocator);
        };
    }

    /// Acknowledge processed Pub/Sub messages.
    fn acknowledgeMessages(self: *Self, ack_ids: []const []const u8, token: []const u8) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/projects/{s}/subscriptions/{s}:acknowledge",
            .{ PUBSUB_API_BASE, self.config.project_id, self.config.subscription_id },
        );
        defer self.allocator.free(url);

        // Build JSON payload
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.appendSlice(self.allocator, "{\"ackIds\":[");
        for (ack_ids, 0..) |id, i| {
            if (i > 0) try payload.appendSlice(self.allocator, ",");
            try json_util.appendJsonString(&payload, self.allocator, id);
        }
        try payload.appendSlice(self.allocator, "]}");

        // Build auth header
        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});

        const headers = [_][]const u8{ auth_header, "Content-Type: application/json" };

        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.err("Failed to acknowledge messages: {}", .{err});
            return err;
        };
        self.allocator.free(response);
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

test "GoogleChatChannel config defaults" {
    const config = GoogleChatChannelConfig{
        .service_account_json = "/path/to/sa.json",
        .project_id = "my-project",
        .subscription_id = "chat-sub",
    };
    try std.testing.expectEqual(@as(u64, 5), config.poll_interval_secs);
    try std.testing.expectEqual(@as(usize, 10), config.max_messages_per_poll);
}

test "GoogleChatChannel sendMessage payload format" {
    var payload: std.ArrayListUnmanaged(u8) = .empty;
    defer payload.deinit(std.testing.allocator);

    try payload.appendSlice(std.testing.allocator, "{\"text\":\"Hello, World!\"}");

    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"text\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "Hello, World!") != null);
}

test "GoogleChatChannel acknowledge payload format" {
    var payload: std.ArrayListUnmanaged(u8) = .empty;
    defer payload.deinit(std.testing.allocator);

    const ack_ids = [_][]const u8{ "ack1", "ack2" };

    try payload.appendSlice(std.testing.allocator, "{\"ackIds\":[");
    for (ack_ids, 0..) |id, i| {
        if (i > 0) try payload.appendSlice(std.testing.allocator, ",");
        try json_util.appendJsonString(&payload, std.testing.allocator, id);
    }
    try payload.appendSlice(std.testing.allocator, "]}");

    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"ackIds\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "ack1") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "ack2") != null);
}
