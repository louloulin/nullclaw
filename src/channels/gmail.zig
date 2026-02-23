//! Gmail Pub-Sub Channel — email triggers via Gmail API and Cloud Pub/Sub.
//!
//! Uses Google Cloud Pub/Sub for real-time email notifications.
//! Monitors Gmail inbox and dispatches new emails to the agent.
//!
//! REST API: https://developers.google.com/gmail/api/reference/rest
//!
//! Endpoints used:
//!   - GET /gmail/v1/users/me/messages/{id} - get message details
//!   - GET /gmail/v1/users/me/labels - list labels
//!   - POST /gmail/v1/users/me/messages/send - send email
//!   - Pub/Sub subscription - receive push notifications
//!
//! Configuration (config.yaml):
//!   channels:
//!     - type: gmail
//!       service_account_json: "/path/to/service-account.json"
//!       project_id: "my-gcp-project"
//!       subscription_id: "gmail-subscription"
//!       user_email: "user@example.com"  # Gmail account to monitor (for domain-wide delegation)
//!       allowed: ["*"]
//!
//! Prerequisites:
//!   1. Create Google Cloud project with Gmail API enabled
//!   2. Create service account with domain-wide delegation
//!   3. Grant Gmail API scopes: https://www.googleapis.com/auth/gmail.readonly, https://www.googleapis.com/auth/gmail.send
//!   4. Create Pub/Sub topic and grant gmail-api-push@system.gserviceaccount.com publisher role
//!   5. Create Pub/Sub subscription for the topic
//!   6. For G Suite: enable domain-wide delegation and authorize scopes

const std = @import("std");
const root = @import("root.zig");
const bus = @import("../bus.zig");
const channels = @import("root.zig");
const http_util = @import("../http_util.zig");
const json_util = @import("../json_util.zig");

const log = std.log.scoped(.gmail);

// ════════════════════════════════════════════════════════════════════════════
// Configuration
// ════════════════════════════════════════════════════════════════════════════

pub const GmailChannelConfig = struct {
    /// Path to service account JSON file
    service_account_json: []const u8,
    /// GCP project ID
    project_id: []const u8,
    /// Pub/Sub subscription ID for receiving notifications
    subscription_id: []const u8,
    /// User email for domain-wide delegation (optional, uses "me" if not set)
    user_email: ?[]const u8 = null,
    /// Allowed senders (supports "*" wildcard)
    allowed: []const []const u8 = &.{},
    /// Polling interval in seconds (default: 10)
    poll_interval_secs: u64 = 10,
    /// Maximum messages to fetch per poll (default: 10)
    max_messages_per_poll: usize = 10,
    /// Only monitor these labels (empty = INBOX only)
    labels: []const []const u8 = &.{},
};

// ════════════════════════════════════════════════════════════════════════════
// Gmail API Constants
// ════════════════════════════════════════════════════════════════════════════

const GMAIL_API_BASE = "https://gmail.googleapis.com/gmail/v1";
const PUBSUB_API_BASE = "https://pubsub.googleapis.com/v1";
const OAUTH_TOKEN_URL = "https://oauth2.googleapis.com/token";

// ════════════════════════════════════════════════════════════════════════════
// Channel Implementation
// ════════════════════════════════════════════════════════════════════════════

pub const GmailChannel = struct {
    allocator: std.mem.Allocator,
    config: GmailChannelConfig,
    bus_ptr: *bus.Bus,
    running: bool = false,
    poll_thread: ?std.Thread = null,
    /// Cached OAuth2 access token
    access_token: ?[]const u8 = null,
    token_expiry: i64 = 0,
    /// Service account credentials (parsed from JSON)
    client_email: ?[]const u8 = null,
    private_key: ?[]const u8 = null,
    /// User ID for API calls ("me" or delegated user email)
    user_id: []const u8 = "me",
    /// Processed message IDs (for deduplication)
    processed_ids: std.StringHashMapUnmanaged(void) = .empty,
    /// Maximum deduplication cache size
    max_processed_cache: usize = 1000,

    const Self = @This();

    /// VTable for Channel interface
    pub const vtable = channels.Channel.VTable{
        .start = start,
        .stop = stop,
        .send = send,
        .name = name,
        .healthCheck = healthCheckVTable,
    };

    /// Create a new Gmail channel.
    pub fn init(allocator: std.mem.Allocator, config: GmailChannelConfig, bus_ptr: *bus.Bus) Self {
        var self = Self{
            .allocator = allocator,
            .config = config,
            .bus_ptr = bus_ptr,
        };
        // Set user_id based on config
        if (config.user_email) |email| {
            self.user_id = email;
        }
        return self;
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
        // Clear processed IDs cache
        var iter = self.processed_ids.keyIterator();
        while (iter.next()) |key| {
            self.allocator.free(key.*);
        }
        self.processed_ids.deinit(self.allocator);
    }

    // ── VTable implementations ──────────────────────────────────────────────

    fn start(ptr: *anyopaque) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (self.running) return;

        log.info("Starting Gmail channel for project {s}", .{self.config.project_id});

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

        log.info("Stopping Gmail channel", .{});
        self.running = false;

        if (self.poll_thread) |thread| {
            thread.join();
            self.poll_thread = null;
        }
    }

    fn send(ptr: *anyopaque, target: []const u8, message: []const u8) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        try self.sendEmail(target, message);
    }

    fn name(ptr: *anyopaque) []const u8 {
        _ = ptr;
        return "gmail";
    }

    fn healthCheckVTable(ptr: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.healthCheck();
    }

    /// Check if Gmail channel is healthy.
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

    /// Get OAuth2 access token using gcloud CLI (simpler than JWT signing).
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

        // Use gcloud CLI to get token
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

    /// Send an email via Gmail API.
    fn sendEmail(self: *Self, to: []const u8, body: []const u8) !void {
        const token = try self.getAccessToken();

        // Build URL: POST /gmail/v1/users/{userId}/messages/send
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/users/{s}/messages/send",
            .{ GMAIL_API_BASE, self.user_id },
        );
        defer self.allocator.free(url);

        // Build RFC 5322 email message
        var email_buf: std.ArrayListUnmanaged(u8) = .empty;
        defer email_buf.deinit(self.allocator);

        const writer = email_buf.writer(self.allocator);

        // Email headers
        try writer.print("To: {s}\r\n", .{to});
        try writer.print("Subject: Re: Message\r\n", .{});
        try writer.print("Content-Type: text/plain; charset=utf-8\r\n", .{});
        try writer.print("\r\n", .{});
        try writer.print("{s}", .{body});

        // Base64 encode the email (URL-safe, no padding)
        const encoder = std.base64.url_safe_no_pad.Encoder;
        const encoded_len = encoder.calcSize(email_buf.items.len);
        const encoded = try self.allocator.alloc(u8, encoded_len);
        defer self.allocator.free(encoded);
        _ = encoder.encode(encoded, email_buf.items);

        // Build JSON payload
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.appendSlice(self.allocator, "{\"raw\":\"");
        try payload.appendSlice(self.allocator, encoded);
        try payload.appendSlice(self.allocator, "\"}");

        // Build auth header
        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});

        const headers = [_][]const u8{ auth_header, "Content-Type: application/json" };

        log.debug("Sending email to {s}", .{to});

        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.err("Failed to send email: {}", .{err});
            return err;
        };
        defer self.allocator.free(response);

        log.debug("Send response: {s}", .{response});
    }

    /// Poll Pub/Sub subscription for email notifications.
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
            self.handlePubSubMessage(item.object, &ack_ids, token) catch |err| {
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

    fn handlePubSubMessage(self: *Self, msg_obj: std.json.ObjectMap, ack_ids: *std.ArrayListUnmanaged([]const u8), token: []const u8) !void {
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

        const decoded_size = std.base64.standard.Decoder.calcSizeForSlice(data_str.?.string) catch return;
        const decoded_buf = try self.allocator.alloc(u8, decoded_size);
        defer self.allocator.free(decoded_buf);

        std.base64.standard.Decoder.decode(decoded_buf, data_str.?.string) catch |err| {
            log.err("Failed to decode base64: {}", .{err});
            return;
        };

        // Parse the Gmail notification JSON
        const notification_parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, decoded_buf, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse Gmail notification: {}", .{err});
            return;
        };

        if (notification_parsed != .object) return;
        self.handleGmailNotification(notification_parsed.object, token) catch |err| {
            log.err("Failed to handle Gmail notification: {}", .{err});
        };
    }

    fn handleGmailNotification(self: *Self, notification: std.json.ObjectMap, token: []const u8) !void {
        // Gmail Pub/Sub notification format:
        // {"emailAddress": "user@example.com", "historyId": 1234567}
        // We need to fetch the actual message using history.list or get the new emails

        const history_id = notification.get("historyId");
        if (history_id == null) return;

        const history_id_val = switch (history_id.?) {
            .integer => |i| i,
            .string => |s| std.fmt.parseInt(i64, s, 10) catch 0,
            else => 0,
        };

        if (history_id_val == 0) return;

        // Fetch new messages since this history ID
        self.fetchNewMessages(history_id_val, token) catch |err| {
            log.err("Failed to fetch new messages: {}", .{err});
        };
    }

    /// Fetch new messages since a history ID.
    fn fetchNewMessages(self: *Self, history_id: i64, token: []const u8) !void {
        // Build URL: GET /gmail/v1/users/{userId}/history?startHistoryId={id}
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/users/{s}/history?startHistoryId={d}&historyTypes=messageAdded",
            .{ GMAIL_API_BASE, self.user_id, history_id },
        );
        defer self.allocator.free(url);

        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});
        const headers = [_][]const u8{auth_header};

        const response = try http_util.curlGet(self.allocator, url, &headers, "60");
        defer self.allocator.free(response);

        const parsed = std.json.parseFromSliceLeaky(std.json.Value, self.allocator, response, .{
            .ignore_unknown_fields = true,
        }) catch |err| {
            log.err("Failed to parse history response: {}", .{err});
            return;
        };

        if (parsed != .object) return;
        const history = parsed.object.get("history") orelse return;
        if (history != .array) return;

        for (history.array.items) |entry| {
            if (entry != .object) continue;
            const messages_added = entry.object.get("messagesAdded");
            if (messages_added == null or messages_added.? != .array) continue;

            for (messages_added.?.array.items) |msg| {
                if (msg != .object) continue;
                if (msg.object.get("message")) |msg_obj| {
                    if (msg_obj == .object) {
                        if (msg_obj.object.get("id")) |id| {
                            if (id == .string) {
                                self.fetchAndDispatchMessage(id.string, token) catch |err| {
                                    log.err("Failed to fetch message {s}: {}", .{ id.string, err });
                                };
                            }
                        }
                    }
                }
            }
        }
    }

    /// Fetch a specific message and dispatch to bus.
    fn fetchAndDispatchMessage(self: *Self, message_id: []const u8, token: []const u8) !void {
        // Check if we've already processed this message
        if (self.processed_ids.contains(message_id)) {
            log.debug("Skipping already processed message: {s}", .{message_id});
            return;
        }

        // Build URL: GET /gmail/v1/users/{userId}/messages/{id}?format=metadata
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/users/{s}/messages/{s}?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=To",
            .{ GMAIL_API_BASE, self.user_id, message_id },
        );
        defer self.allocator.free(url);

        var auth_buf: [512]u8 = undefined;
        const auth_header = try std.fmt.bufPrint(&auth_buf, "Authorization: Bearer {s}", .{token});
        const headers = [_][]const u8{auth_header};

        const response = try http_util.curlGet(self.allocator, url, &headers, "60");
        defer self.allocator.free(response);

        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, self.allocator, response, .{
            .ignore_unknown_fields = true,
        });

        if (parsed != .object) return;

        // Extract headers
        var sender: ?[]const u8 = null;
        var subject: ?[]const u8 = null;

        if (parsed.object.get("payload")) |payload| {
            if (payload == .object) {
                if (payload.object.get("headers")) |headers_arr| {
                    if (headers_arr == .array) {
                        for (headers_arr.array.items) |header| {
                            if (header == .object) {
                                const header_name = header.object.get("name");
                                const value = header.object.get("value");
                                if (header_name != null and value != null and header_name.? == .string and value.? == .string) {
                                    if (std.ascii.eqlIgnoreCase(header_name.?.string, "From")) {
                                        sender = value.?.string;
                                    } else if (std.ascii.eqlIgnoreCase(header_name.?.string, "Subject")) {
                                        subject = value.?.string;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Extract snippet (preview text)
        const snippet = if (parsed.object.get("snippet")) |s| switch (s) {
            .string => |str| str,
            else => "",
        } else "";

        const sender_email = sender orelse "unknown@example.com";
        const email_subject = subject orelse "(No Subject)";

        // Check if sender is allowed
        if (!channels.isAllowed(self.config.allowed, sender_email)) {
            log.debug("Ignoring message from unauthorized sender: {s}", .{sender_email});
            return;
        }

        // Mark as processed
        const id_copy = try self.allocator.dupe(u8, message_id);
        errdefer self.allocator.free(id_copy);

        try self.processed_ids.put(self.allocator, id_copy, {});

        // Cleanup old entries if cache is too large
        if (self.processed_ids.size > self.max_processed_cache) {
            self.cleanupProcessedCache();
        }

        // Build content with subject and snippet
        var content_buf: std.ArrayListUnmanaged(u8) = .empty;
        defer content_buf.deinit(self.allocator);

        try content_buf.writer(self.allocator).print("Subject: {s}\n\n{s}", .{ email_subject, snippet });

        // Create session key
        var session_key_buf: [256]u8 = undefined;
        const session_key = std.fmt.bufPrint(&session_key_buf, "gmail:{s}", .{sender_email}) catch "gmail:unknown";

        // Create InboundMessage for the bus
        const inbound_msg = bus.makeInbound(
            self.allocator,
            "gmail",
            sender_email,
            self.user_id,
            content_buf.items,
            session_key,
        ) catch |err| {
            log.err("Failed to create inbound message: {}", .{err});
            return;
        };

        // Dispatch to bus
        log.info("Received email from {s}: {s}", .{ sender_email, email_subject });
        self.bus_ptr.publishInbound(inbound_msg) catch |err| {
            log.err("Failed to dispatch message: {}", .{err});
            inbound_msg.deinit(self.allocator);
        };
    }

    /// Clean up old processed message IDs.
    fn cleanupProcessedCache(self: *Self) void {
        // Remove half the entries (simple approach)
        var iter = self.processed_ids.iterator();
        var count: usize = 0;
        const target = self.max_processed_cache / 2;
        var keys_to_remove: std.ArrayListUnmanaged([]const u8) = .empty;
        defer keys_to_remove.deinit(self.allocator);

        while (iter.next()) |entry| {
            if (count >= target) break;
            keys_to_remove.append(self.allocator, entry.key_ptr.*) catch return;
            count += 1;
        }

        for (keys_to_remove.items) |key| {
            _ = self.processed_ids.remove(key);
            self.allocator.free(key);
        }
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

test "GmailChannel config defaults" {
    const config = GmailChannelConfig{
        .service_account_json = "/path/to/sa.json",
        .project_id = "my-project",
        .subscription_id = "gmail-sub",
    };
    try std.testing.expectEqual(@as(u64, 10), config.poll_interval_secs);
    try std.testing.expectEqual(@as(usize, 10), config.max_messages_per_poll);
    try std.testing.expect(config.user_email == null);
}

test "GmailChannel email payload format" {
    var email_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer email_buf.deinit(std.testing.allocator);

    const writer = email_buf.writer(std.testing.allocator);
    try writer.print("To: test@example.com\r\n", .{});
    try writer.print("Subject: Test Subject\r\n", .{});
    try writer.print("\r\n", .{});
    try writer.print("Hello, World!", .{});

    try std.testing.expect(std.mem.indexOf(u8, email_buf.items, "To: test@example.com") != null);
    try std.testing.expect(std.mem.indexOf(u8, email_buf.items, "Subject: Test Subject") != null);
    try std.testing.expect(std.mem.indexOf(u8, email_buf.items, "Hello, World!") != null);
}

test "GmailChannel base64 encoding" {
    const email_content = "To: test@example.com\r\nSubject: Test\r\n\r\nBody";
    const encoder = std.base64.url_safe_no_pad.Encoder;
    const encoded_len = encoder.calcSize(email_content.len);
    const encoded = try std.testing.allocator.alloc(u8, encoded_len);
    defer std.testing.allocator.free(encoded);
    _ = encoder.encode(encoded, email_content);

    // Should be valid base64
    try std.testing.expect(encoded.len > 0);
    // URL-safe base64 should not contain + or /
    try std.testing.expect(std.mem.indexOf(u8, encoded, "+") == null);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "/") == null);
}

test "GmailChannel acknowledge payload format" {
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
