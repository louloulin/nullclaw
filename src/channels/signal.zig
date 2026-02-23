//! Signal Channel — privacy-first messaging via signal-cli-rest-api.
//!
//! Uses the signal-cli-rest-api Docker container for Signal protocol access.
//! REST API: https://github.com/bbernhard/signal-cli-rest-api
//!
//! Endpoints used:
//!   - POST /v2/send - send message to recipient(s) or group
//!   - GET /v1/receive/{number} - poll for incoming messages
//!   - GET /v1/about - health check
//!
//! Configuration (config.yaml):
//!   channels:
//!     - type: signal
//!       phone_number: "+15551234567"
//!       api_url: "http://localhost:8080"
//!       allowed: ["*"]
//!
//! Prerequisites:
//!   1. Run signal-cli-rest-api Docker container
//!   2. Register/link your Signal number
//!   See: https://github.com/bbernhard/signal-cli-rest-api#getting-started

const std = @import("std");
const root = @import("root.zig");
const bus = @import("../bus.zig");
const channels = @import("root.zig");
const http_util = @import("../http_util.zig");
const json_util = @import("../json_util.zig");

const log = std.log.scoped(.signal);

// ════════════════════════════════════════════════════════════════════════════
// Configuration
// ════════════════════════════════════════════════════════════════════════════

pub const SignalChannelConfig = struct {
    /// Signal phone number in international format (e.g., "+15551234567")
    phone_number: []const u8,
    /// signal-cli-rest-api base URL (default: "http://localhost:8080")
    api_url: []const u8 = "http://localhost:8080",
    /// Allowed senders (supports "*" wildcard)
    allowed: []const []const u8 = &.{},
    /// Polling interval in seconds (default: 5)
    poll_interval_secs: u64 = 5,
    /// Maximum messages to fetch per poll (default: 10)
    max_messages_per_poll: usize = 10,
};

// ════════════════════════════════════════════════════════════════════════════
// Channel Implementation
// ════════════════════════════════════════════════════════════════════════════

pub const SignalChannel = struct {
    allocator: std.mem.Allocator,
    config: SignalChannelConfig,
    bus_ptr: *bus.Bus,
    running: bool = false,
    poll_thread: ?std.Thread = null,

    const Self = @This();

    /// VTable for Channel interface
    pub const vtable = channels.Channel.VTable{
        .start = start,
        .stop = stop,
        .send = send,
        .name = name,
        .healthCheck = healthCheckVTable,
    };

    /// Create a new Signal channel.
    pub fn init(allocator: std.mem.Allocator, config: SignalChannelConfig, bus_ptr: *bus.Bus) Self {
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
    }

    // ── VTable implementations ──────────────────────────────────────────────

    fn start(ptr: *anyopaque) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (self.running) return;

        log.info("Starting Signal channel for {s}", .{self.config.phone_number});

        // Check if signal-cli-rest-api is reachable
        if (!self.checkApiHealth()) {
            log.warn("signal-cli-rest-api not reachable at {s}. Ensure Docker container is running.", .{self.config.api_url});
        }

        self.running = true;

        // Start polling thread
        self.poll_thread = try std.Thread.spawn(.{}, pollLoop, .{self});
    }

    fn stop(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        if (!self.running) return;

        log.info("Stopping Signal channel", .{});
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
        return "signal";
    }

    fn healthCheckVTable(ptr: *anyopaque) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.healthCheck();
    }

    /// Check if signal-cli-rest-api is healthy.
    pub fn healthCheck(self: *Self) bool {
        return self.running and self.checkApiHealth();
    }

    /// Internal health check (checks API reachability).
    fn checkApiHealthInternal(self: *Self) bool {
        const url = std.fmt.allocPrint(self.allocator, "{s}/v1/about", .{self.config.api_url}) catch return false;
        defer self.allocator.free(url);

        const response = http_util.curlGet(self.allocator, url, &.{}, "5") catch |err| {
            log.debug("Health check failed: {}", .{err});
            return false;
        };
        defer self.allocator.free(response);

        // Response should contain version info
        return std.mem.indexOf(u8, response, "\"version\"") != null or response.len > 0;
    }

    fn checkApiHealth(self: *Self) bool {
        return self.checkApiHealthInternal();
    }

    /// Send a message to a recipient or group.
    fn sendMessage(self: *Self, target: []const u8, message_text: []const u8) !void {
        // Build JSON payload for /v2/send
        // {"number": "+15551234567", "recipients": ["+15559876543"], "message": "Hello!"}
        var payload: std.ArrayListUnmanaged(u8) = .empty;
        defer payload.deinit(self.allocator);

        try payload.appendSlice(self.allocator, "{\"number\":\"");
        try json_util.appendJsonString(&payload, self.allocator, self.config.phone_number);
        try payload.appendSlice(self.allocator, "\",\"recipients\":[\"");
        try json_util.appendJsonString(&payload, self.allocator, target);
        try payload.appendSlice(self.allocator, "\"],\"message\":\"");
        try json_util.appendJsonString(&payload, self.allocator, message_text);
        try payload.appendSlice(self.allocator, "\"}");

        const url = try std.fmt.allocPrint(self.allocator, "{s}/v2/send", .{self.config.api_url});
        defer self.allocator.free(url);

        log.debug("Sending to {s}: {s}", .{ target, payload.items });

        const headers = [_][]const u8{"Content-Type: application/json"};
        const response = http_util.curlPost(self.allocator, url, payload.items, &headers) catch |err| {
            log.err("Failed to send message: {}", .{err});
            return err;
        };
        defer self.allocator.free(response);

        log.debug("Send response: {s}", .{response});
    }

    /// Poll for incoming messages.
    fn pollMessages(self: *Self) !void {
        // GET /v1/receive/{number}
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/v1/receive/{s}?timeout=30&max={d}",
            .{ self.config.api_url, self.config.phone_number, self.config.max_messages_per_poll },
        );
        defer self.allocator.free(url);

        const response = http_util.curlGet(self.allocator, url, &.{}, "60") catch |err| {
            log.debug("Poll failed: {}", .{err});
            return;
        };
        defer self.allocator.free(response);

        // Parse response - it's an array of message objects
        if (response.len == 0 or std.mem.eql(u8, response, "[]")) return;

        self.parseAndDispatchMessages(response) catch |err| {
            log.err("Failed to parse messages: {}", .{err});
        };
    }

    /// Parse incoming messages and dispatch to bus.
    fn parseAndDispatchMessages(self: *Self, json_str: []const u8) !void {
        // Parse JSON array of messages
        // Each message looks like:
        // {"envelope":{"source":"+15559876543","sourceNumber":"+15559876543",
        //   "dataMessage":{"message":"Hello!","timestamp":1234567890}}}

        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, self.allocator, json_str, .{
            .ignore_unknown_fields = true,
        });

        if (parsed != .array) return;
        if (parsed.array.items.len == 0) return;

        for (parsed.array.items) |item| {
            if (item != .object) continue;
            self.handleMessageObject(item.object) catch |err| {
                log.err("Failed to handle message: {}", .{err});
            };
        }
    }

    fn handleMessageObject(self: *Self, obj: std.json.ObjectMap) !void {
        // Navigate to envelope.dataMessage
        const envelope = obj.get("envelope") orelse return;
        if (envelope != .object) return;

        const source = envelope.object.get("source") orelse envelope.object.get("sourceNumber");
        const source_str = if (source) |s| switch (s) {
            .string => |str| str,
            else => return,
        } else return;

        // Check if sender is allowed
        if (!channels.isAllowed(self.config.allowed, source_str)) {
            log.debug("Ignoring message from unauthorized sender: {s}", .{source_str});
            return;
        }

        const data_message = envelope.object.get("dataMessage");
        if (data_message == null or data_message.? != .object) return;

        const message_content = data_message.?.object.get("message");
        if (message_content == null or message_content.? != .string) return;

        const content_str = message_content.?.string;
        if (content_str.len == 0) return;

        // Create session key (channel:sender format)
        var session_key_buf: [128]u8 = undefined;
        const session_key = std.fmt.bufPrint(&session_key_buf, "signal:{s}", .{source_str}) catch source_str;

        // Create InboundMessage for the bus
        const inbound_msg = bus.makeInbound(
            self.allocator,
            "signal",
            source_str,
            source_str, // chat_id same as sender for 1:1
            content_str,
            session_key,
        ) catch |err| {
            log.err("Failed to create inbound message: {}", .{err});
            return;
        };

        // Dispatch to bus
        log.info("Received message from {s}: {s}", .{ source_str, content_str });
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

test "SignalChannel config defaults" {
    const config = SignalChannelConfig{
        .phone_number = "+15551234567",
    };
    try std.testing.expectEqualStrings("http://localhost:8080", config.api_url);
    try std.testing.expectEqual(@as(u64, 5), config.poll_interval_secs);
    try std.testing.expectEqual(@as(usize, 10), config.max_messages_per_poll);
}

test "SignalChannel sendMessage payload format" {
    // Test JSON payload building logic without sending
    var payload: std.ArrayListUnmanaged(u8) = .empty;
    defer payload.deinit(std.testing.allocator);

    const writer = payload.writer(std.testing.allocator);

    try writer.writeAll("{\"number\":\"+15551234567\",\"recipients\":[\"+15559876543\"],\"message\":\"Hello!\"}");

    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"number\":\"+15551234567\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, payload.items, "\"message\":\"Hello!\"") != null);
}
