//! Agent Communication System — inter-agent messaging with direct and broadcast modes.
//!
//! This module provides a communication layer for agents to send messages to each other,
//! supporting both direct messaging (one-to-one) and broadcast (one-to-many) patterns.
//!
//! ## Communication Patterns
//!
//! - Direct Message: One agent sends a message to another specific agent
//! - Broadcast: One agent sends a message to all agents or a group
//! - Request/Response: Agents can reply to messages with reply_to field
//!
//! ## Usage
//!
//! ```zig
//! var messenger = try AgentMessenger.init(allocator);
//! defer messenger.deinit();
//!
//! // Register an agent
//! try messenger.register("agent-1");
//!
//! // Send direct message
//! try messenger.send(.{
//!     .from = "agent-1",
//!     .to = "agent-2",
//!     .content = .{ .text = "Hello from agent-1" },
//! });
//!
//! // Receive message
//! if (messenger.receive("agent-2")) |msg| {
//!     std.debug.print("Got: {s}\n", .{msg.content.text});
//!     allocator.free(msg.content.text);
//! }
//! ```

const std = @import("std");
const log = std.log.scoped(.agent_messaging);

// ============================================================================
// Types
// ============================================================================

/// Message content types
pub const Content = union(enum) {
    /// Plain text message
    text: []const u8,
    /// Structured data (JSON-like)
    data: std.StringHashMap(Value),
    /// Tool call request
    tool_call: ToolCall,
    /// Tool result/response
    tool_result: ToolResult,
};

/// Tool call message content
pub const ToolCall = struct {
    /// Tool name to call
    tool_name: []const u8,
    /// Tool parameters
    parameters: std.StringHashMap(Value),
    /// Call ID for correlation
    call_id: []const u8,
};

/// Tool result message content
pub const ToolResult = struct {
    /// Tool call ID this is a result for
    call_id: []const u8,
    /// Result data
    result: std.StringHashMap(Value),
    /// Whether the call succeeded
    success: bool,
    /// Error message if failed
    error_msg: ?[]const u8 = null,
};

/// Generic value type for structured data
pub const Value = union(enum) {
    string: []const u8,
    number: f64,
    boolean: bool,
    null: void,
    array: std.ArrayList(Value),
    object: std.StringHashMap(Value),

    /// Deep copy a value
    pub fn clone(value: *const Value, allocator: std.mem.Allocator) !Value {
        return switch (value.*) {
            .string => |s| Value{ .string = try allocator.dupe(u8, s) },
            .number => |n| Value{ .number = n },
            .boolean => |b| Value{ .boolean = b },
            .null => Value.null,
            .array => |arr| blk: {
                var new_arr = try std.ArrayList(Value).initCapacity(allocator, 0);
                for (arr.items) |item| {
                    try new_arr.append(allocator, try clone(&item, allocator));
                }
                break :blk Value{ .array = new_arr };
            },
            .object => |obj| blk: {
                var new_obj = std.StringHashMap(Value).init(allocator);
                var iter = obj.iterator();
                while (iter.next()) |entry| {
                    const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                    const val_copy = try clone(entry.value_ptr, allocator);
                    try new_obj.put(key_copy, val_copy);
                }
                break :blk Value{ .object = new_obj };
            },
        };
    }

    /// Free a value's resources
    pub fn deinit(value: *Value, allocator: std.mem.Allocator) void {
        switch (value.*) {
            .string => |s| allocator.free(s),
            .number, .boolean, .null => {},
            .array => |*arr| {
                for (arr.items) |*item| {
                    item.deinit(allocator);
                }
                arr.deinit(allocator);
            },
            .object => |*obj| {
                var iter = obj.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                obj.deinit();
            },
        }
    }
};

/// Agent message structure
pub const AgentMessage = struct {
    /// Unique message ID
    id: []const u8,

    /// Sender agent ID
    from: []const u8,

    /// Recipient agent ID (empty for broadcasts)
    to: []const u8,

    /// Message content
    content: Content,

    /// Unix timestamp when message was sent
    timestamp: i64,

    /// Optional message ID this is a reply to
    reply_to: ?[]const u8 = null,

    /// Message metadata
    metadata: std.StringHashMap([]const u8),

    /// Free message resources
    pub fn deinit(msg: *AgentMessage, allocator: std.mem.Allocator) void {
        allocator.free(msg.id);
        allocator.free(msg.from);
        allocator.free(msg.to);

        // Free content
        switch (msg.content) {
            .text => |t| allocator.free(t),
            .data => |*map| {
                var iter = map.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                map.deinit();
            },
            .tool_call => |*tc| {
                allocator.free(tc.tool_name);
                allocator.free(tc.call_id);
                var iter = tc.parameters.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                tc.parameters.deinit();
            },
            .tool_result => |*tr| {
                allocator.free(tr.call_id);
                var iter = tr.result.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                tr.result.deinit();
                if (tr.error_msg) |e| allocator.free(e);
            },
        }

        // Free reply_to
        if (msg.reply_to) |rt| allocator.free(rt);

        // Free metadata
        var meta_iter = msg.metadata.iterator();
        while (meta_iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        msg.metadata.deinit();
    }
};

/// Broadcast mode
pub const BroadcastMode = enum(u8) {
    /// Send to all registered agents
    all = 0,
    /// Send to all agents except sender
    all_except_sender = 1,
    /// Send to specific group of agents
    group = 2,
};

// ============================================================================
// AgentMessenger
// ============================================================================

/// Agent messaging system for inter-agent communication
pub const AgentMessenger = struct {
    allocator: std.mem.Allocator,

    /// Agent inboxes (agent_id -> message queue)
    inboxes: std.StringHashMap(MessageQueue),

    /// Message outbox for sending
    outbox: std.ArrayList(AgentMessage),

    /// Registered agents
    registered_agents: std.StringHashMap(void),

    /// Message ID counter
    next_message_id: u64 = 0,

    /// Message history (optional, for debugging/audit)
    history: ?std.ArrayList(AgentMessage) = null,

    /// Statistics
    stats: MessagingStats,

    /// Message queue per agent
    const MessageQueue = struct {
        messages: std.ArrayList(AgentMessage),
        allocator: std.mem.Allocator,
        max_size: usize = 100,

        pub fn init(allocator: std.mem.Allocator, max_size: usize) error{OutOfMemory}!MessageQueue {
            return .{
                .messages = try std.ArrayList(AgentMessage).initCapacity(allocator, 0),
                .allocator = allocator,
                .max_size = max_size,
            };
        }

        pub fn deinit(queue: *MessageQueue) void {
            for (queue.messages.items) |*msg| {
                msg.deinit(queue.allocator);
            }
            queue.messages.deinit(queue.allocator);
        }

        pub fn enqueue(queue: *MessageQueue, msg: AgentMessage) !void {
            if (queue.messages.items.len >= queue.max_size) {
                // Remove oldest message
                var oldest = queue.messages.orderedRemove(0);
                oldest.deinit(queue.allocator);
            }
            try queue.messages.append(queue.allocator, msg);
        }

        pub fn dequeue(queue: *MessageQueue) ?AgentMessage {
            if (queue.messages.items.len == 0) return null;
            return queue.messages.orderedRemove(0);
        }

        pub fn peek(queue: *const MessageQueue) ?*const AgentMessage {
            if (queue.messages.items.len == 0) return null;
            return &queue.messages.items[0];
        }
    };

    /// Create a new messenger
    pub fn init(allocator: std.mem.Allocator) !AgentMessenger {
        return AgentMessenger{
            .allocator = allocator,
            .inboxes = std.StringHashMap(MessageQueue).init(allocator),
            .outbox = try std.ArrayList(AgentMessage).initCapacity(allocator, 0),
            .registered_agents = std.StringHashMap(void).init(allocator),
            .stats = .{},
        };
    }

    /// Clean up resources
    pub fn deinit(messenger: *AgentMessenger) void {
        // Clean up inboxes
        var inbox_iter = messenger.inboxes.iterator();
        while (inbox_iter.next()) |entry| {
            messenger.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit();
        }
        messenger.inboxes.deinit();

        // Clean up outbox
        for (messenger.outbox.items) |*msg| {
            msg.deinit(messenger.allocator);
        }
        messenger.outbox.deinit(messenger.allocator);

        // Clean up registered agents
        var agent_iter = messenger.registered_agents.iterator();
        while (agent_iter.next()) |entry| {
            messenger.allocator.free(entry.key_ptr.*);
        }
        messenger.registered_agents.deinit();

        // Clean up history if enabled
        if (messenger.history) |*hist| {
            for (hist.items) |*msg| {
                msg.deinit(messenger.allocator);
            }
            hist.deinit(messenger.allocator);
        }
    }

    /// Register an agent (create its inbox)
    pub fn register(messenger: *AgentMessenger, agent_id: []const u8) !void {
        if (messenger.registered_agents.get(agent_id) != null) {
            return error.AgentAlreadyRegistered;
        }

        // Create separate key copies for each HashMap
        const registry_key = try messenger.allocator.dupe(u8, agent_id);
        errdefer messenger.allocator.free(registry_key);

        const inbox_key = try messenger.allocator.dupe(u8, agent_id);
        errdefer messenger.allocator.free(inbox_key);

        // Create inbox for this agent
        var queue = try MessageQueue.init(messenger.allocator, 100);
        errdefer queue.deinit();

        try messenger.registered_agents.put(registry_key, {});
        try messenger.inboxes.put(inbox_key, queue);

        messenger.stats.registered_agents += 1;
        log.info("Registered agent: {s}", .{agent_id});
    }

    /// Register an agent if needed, ignoring duplicate registration attempts.
    pub fn ensureRegistered(messenger: *AgentMessenger, agent_id: []const u8) !void {
        messenger.register(agent_id) catch |err| switch (err) {
            error.AgentAlreadyRegistered => return,
            else => return err,
        };
    }

    /// Unregister an agent
    pub fn unregister(messenger: *AgentMessenger, agent_id: []const u8) !void {
        // Check if agent exists
        if (messenger.registered_agents.get(agent_id) == null) {
            return error.AgentNotFound;
        }

        // Get the actual key pointer from the HashMap entry (for registered_agents)
        // We need to find the key that matches and free it
        var registry_key_to_free: ?[]const u8 = null;
        var it = messenger.registered_agents.iterator();
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, agent_id)) {
                registry_key_to_free = entry.key_ptr.*;
                break;
            }
        }

        // Remove from registry
        _ = messenger.registered_agents.remove(agent_id);
        if (registry_key_to_free) |key| {
            messenger.allocator.free(key);
        }

        // Get inbox entry to get the key for cleanup
        var inbox_key_to_free: ?[]const u8 = null;
        var inbox_it = messenger.inboxes.iterator();
        while (inbox_it.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, agent_id)) {
                inbox_key_to_free = entry.key_ptr.*;
                break;
            }
        }

        // Cleanup inbox contents
        if (messenger.inboxes.getPtr(agent_id)) |inbox| {
            for (inbox.messages.items) |*msg| {
                msg.deinit(messenger.allocator);
            }
            inbox.messages.deinit(messenger.allocator);
        }

        // Remove from inboxes HashMap
        _ = messenger.inboxes.remove(agent_id);
        if (inbox_key_to_free) |key| {
            messenger.allocator.free(key);
        }

        messenger.stats.registered_agents -= 1;
        log.info("Unregistered agent: {s}", .{agent_id});
    }

    /// Send a direct message to another agent
    pub fn send(messenger: *AgentMessenger, msg: AgentMessage) !void {
        // Validate sender
        if (messenger.registered_agents.get(msg.from) == null) {
            return error.SenderNotRegistered;
        }

        // Validate recipient
        if (messenger.registered_agents.get(msg.to) == null) {
            return error.RecipientNotRegistered;
        }

        // Clone the message to ensure we own all the memory
        var owned_msg = try cloneMessage(messenger.allocator, &msg);
        errdefer owned_msg.deinit(messenger.allocator);

        // Generate message ID if not provided
        if (owned_msg.id.len == 0) {
            // Free the empty id that was cloned
            messenger.allocator.free(owned_msg.id);
            owned_msg.id = try std.fmt.allocPrint(messenger.allocator, "msg-{d}", .{messenger.next_message_id});
            messenger.next_message_id += 1;
        }

        // Set timestamp if not set
        if (owned_msg.timestamp == 0) {
            owned_msg.timestamp = std.time.timestamp();
        }

        // Get recipient's inbox and enqueue
        const inbox = messenger.inboxes.getPtr(owned_msg.to) orelse return error.RecipientNotFound;
        try inbox.enqueue(owned_msg);

        messenger.stats.messages_sent += 1;

        // Add to history if enabled
        if (messenger.history) |*hist| {
            // Clone message for history
            const msg_copy = try cloneMessage(messenger.allocator, &owned_msg);
            try hist.append(messenger.allocator, msg_copy);
        }

        log.debug("Sent message {s}: {s} -> {s}", .{ owned_msg.id, owned_msg.from, owned_msg.to });
    }

    /// Receive a message (blocking)
    pub fn receive(messenger: *AgentMessenger, agent_id: []const u8) ?AgentMessage {
        const inbox = messenger.inboxes.getPtr(agent_id) orelse return null;
        const msg = inbox.dequeue() orelse return null;

        messenger.stats.messages_received += 1;
        log.debug("Received message {s} by {s}", .{ msg.id, agent_id });

        return msg;
    }

    /// Peek at next message without removing it
    pub fn peek(messenger: *AgentMessenger, agent_id: []const u8) ?*const AgentMessage {
        const inbox = messenger.inboxes.getPtr(agent_id) orelse return null;
        return inbox.peek();
    }

    /// Broadcast message to multiple agents
    pub fn broadcast(
        messenger: *AgentMessenger,
        msg: AgentMessage,
        mode: BroadcastMode,
        group_agents: ?[][]const u8,
    ) !usize {

        // Get list of recipients based on mode
        var recipients = try std.ArrayList([]const u8).initCapacity(messenger.allocator, 0);
        defer {
            for (recipients.items) |r| {
                messenger.allocator.free(r);
            }
            recipients.deinit(messenger.allocator);
        }

        switch (mode) {
            .all => {
                var iter = messenger.registered_agents.iterator();
                while (iter.next()) |entry| {
                    try recipients.append(messenger.allocator, try messenger.allocator.dupe(u8, entry.key_ptr.*));
                }
            },
            .all_except_sender => {
                var iter = messenger.registered_agents.iterator();
                while (iter.next()) |entry| {
                    if (!std.mem.eql(u8, entry.key_ptr.*, msg.from)) {
                        try recipients.append(messenger.allocator, try messenger.allocator.dupe(u8, entry.key_ptr.*));
                    }
                }
            },
            .group => {
                if (group_agents) |agents| {
                    for (agents) |agent| {
                        if (messenger.registered_agents.get(agent) != null) {
                            try recipients.append(messenger.allocator, try messenger.allocator.dupe(u8, agent));
                        }
                    }
                }
            },
        }

        // Send to all recipients
        var sent_count: usize = 0;
        for (recipients.items) |recipient| {
            var msg_copy = try cloneMessage(messenger.allocator, &msg);
            errdefer msg_copy.deinit(messenger.allocator);

            // Must dupe the recipient string - otherwise msg_copy.to will point to
            // memory owned by recipients array, causing double-free when both are deallocated
            messenger.allocator.free(msg_copy.to);
            msg_copy.to = try messenger.allocator.dupe(u8, recipient);

            if (messenger.send(msg_copy)) {
                // send() clones the message internally, so we must deinit our copy
                msg_copy.deinit(messenger.allocator);
                sent_count += 1;
            } else |err| {
                log.warn("Failed to send to {s}: {}", .{ recipient, err });
                // msg_copy already deallocated by errdefer
            }
        }

        messenger.stats.broadcasts_sent += 1;
        return sent_count;
    }

    /// Get message count for an agent's inbox
    pub fn getInboxCount(messenger: *const AgentMessenger, agent_id: []const u8) usize {
        const inbox = messenger.inboxes.get(agent_id);
        if (inbox) |q| {
            return q.messages.items.len;
        }
        return 0;
    }

    /// Enable message history tracking
    pub fn enableHistory(messenger: *AgentMessenger, max_size: usize) !void {
        if (messenger.history == null) {
            messenger.history = std.ArrayList(AgentMessage).init(messenger.allocator);
        }
        messenger.stats.max_history_size = max_size;
    }

    /// Get statistics
    pub fn getStats(messenger: *const AgentMessenger) MessagingStats {
        return messenger.stats;
    }

    /// Clone a message (for broadcasting/history)
    fn cloneMessage(allocator: std.mem.Allocator, msg: *const AgentMessage) !AgentMessage {
        const id_copy = try allocator.dupe(u8, msg.id);
        errdefer allocator.free(id_copy);

        const from_copy = try allocator.dupe(u8, msg.from);
        errdefer allocator.free(from_copy);

        const to_copy = try allocator.dupe(u8, msg.to);
        errdefer allocator.free(to_copy);

        var reply_to_copy: ?[]const u8 = null;
        if (msg.reply_to) |rt| {
            reply_to_copy = try allocator.dupe(u8, rt);
        }

        // Clone content
        const content_copy = try cloneContent(allocator, &msg.content);

        // Clone metadata
        var metadata_copy = std.StringHashMap([]const u8).init(allocator);
        var meta_iter = msg.metadata.iterator();
        while (meta_iter.next()) |entry| {
            const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
            const val_copy = try allocator.dupe(u8, entry.value_ptr.*);
            try metadata_copy.put(key_copy, val_copy);
        }

        return AgentMessage{
            .id = id_copy,
            .from = from_copy,
            .to = to_copy,
            .content = content_copy,
            .timestamp = msg.timestamp,
            .reply_to = reply_to_copy,
            .metadata = metadata_copy,
        };
    }

    /// Clone content
    fn cloneContent(allocator: std.mem.Allocator, content: *const Content) !Content {
        return switch (content.*) {
            .text => |t| Content{ .text = try allocator.dupe(u8, t) },
            .data => |*obj| blk: {
                var new_obj = std.StringHashMap(Value).init(allocator);
                var iter = obj.iterator();
                while (iter.next()) |entry| {
                    const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                    const val_copy = try Value.clone(entry.value_ptr, allocator);
                    try new_obj.put(key_copy, val_copy);
                }
                break :blk Content{ .data = new_obj };
            },
            .tool_call => |*tc| blk: {
                var params = std.StringHashMap(Value).init(allocator);
                var iter = tc.parameters.iterator();
                while (iter.next()) |entry| {
                    const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                    const val_copy = try Value.clone(entry.value_ptr, allocator);
                    try params.put(key_copy, val_copy);
                }

                break :blk Content{
                    .tool_call = ToolCall{
                        .tool_name = try allocator.dupe(u8, tc.tool_name),
                        .parameters = params,
                        .call_id = try allocator.dupe(u8, tc.call_id),
                    },
                };
            },
            .tool_result => |*tr| blk: {
                var result = std.StringHashMap(Value).init(allocator);
                var iter = tr.result.iterator();
                while (iter.next()) |entry| {
                    const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                    const val_copy = try Value.clone(entry.value_ptr, allocator);
                    try result.put(key_copy, val_copy);
                }

                var err_copy: ?[]const u8 = null;
                if (tr.error_msg) |e| {
                    err_copy = try allocator.dupe(u8, e);
                }

                break :blk Content{
                    .tool_result = ToolResult{
                        .call_id = try allocator.dupe(u8, tr.call_id),
                        .result = result,
                        .success = tr.success,
                        .error_msg = err_copy,
                    },
                };
            },
        };
    }

    /// Free content
    fn freeContent(allocator: std.mem.Allocator, content: Content) void {
        switch (content) {
            .text => |t| allocator.free(t),
            .data => |obj| {
                var iter = obj.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                // HashMap.deinit requires non-const, but content is passed by value
                // so this should be fine - we can't call deinit on const reference
            },
            .tool_call => |tc| {
                allocator.free(tc.tool_name);
                allocator.free(tc.call_id);
                var iter = tc.parameters.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                // Same issue - can't deinit const HashMap
            },
            .tool_result => |tr| {
                allocator.free(tr.call_id);
                var iter = tr.result.iterator();
                while (iter.next()) |entry| {
                    allocator.free(entry.key_ptr.*);
                    entry.value_ptr.deinit(allocator);
                }
                // Same issue - can't deinit const HashMap
                if (tr.error_msg) |e| allocator.free(e);
            },
        }
    }
};

// ============================================================================
// Statistics
// ============================================================================

/// Messaging statistics
pub const MessagingStats = struct {
    /// Number of registered agents
    registered_agents: u32 = 0,

    /// Total messages sent
    messages_sent: u32 = 0,

    /// Total messages received
    messages_received: u32 = 0,

    /// Total broadcasts sent
    broadcasts_sent: u32 = 0,

    /// Maximum history size
    max_history_size: usize = 0,
};

// ============================================================================
// Tests
// ============================================================================

test "AgentMessenger: init and deinit" {
    const allocator = std.testing.allocator;
    var messenger = try AgentMessenger.init(allocator);
    defer messenger.deinit();

    try std.testing.expectEqual(@as(u32, 0), messenger.stats.registered_agents);
}

test "AgentMessenger: register and unregister agents" {
    const allocator = std.testing.allocator;
    var messenger = try AgentMessenger.init(allocator);
    defer messenger.deinit();

    try messenger.register("agent-1");
    try messenger.register("agent-2");

    try std.testing.expectEqual(@as(u32, 2), messenger.stats.registered_agents);

    try messenger.unregister("agent-1");
    try std.testing.expectEqual(@as(u32, 1), messenger.stats.registered_agents);
}

test "AgentMessenger: send and receive direct message" {
    const allocator = std.testing.allocator;
    var messenger = try AgentMessenger.init(allocator);
    defer messenger.deinit();

    try messenger.register("agent-1");
    try messenger.register("agent-2");

    // Send message
    const msg = AgentMessage{
        .id = "",
        .from = "agent-1",
        .to = "agent-2",
        .content = Content{ .text = "Hello from agent-1" },
        .timestamp = 0,
        .reply_to = null,
        .metadata = std.StringHashMap([]const u8).init(allocator),
    };

    try messenger.send(msg);

    // Receive message
    var received = messenger.receive("agent-2").?;
    defer received.deinit(allocator);

    try std.testing.expectEqualStrings("Hello from agent-1", received.content.text);
    try std.testing.expectEqualStrings("agent-1", received.from);

    // Inbox should be empty now
    try std.testing.expectEqual(@as(usize, 0), messenger.getInboxCount("agent-2"));
}

test "AgentMessenger: broadcast to all agents" {
    const allocator = std.testing.allocator;
    var messenger = try AgentMessenger.init(allocator);
    defer messenger.deinit();

    try messenger.register("agent-1");
    try messenger.register("agent-2");
    try messenger.register("agent-3");

    const msg = AgentMessage{
        .id = "",
        .from = "agent-1",
        .to = "", // Not used for broadcast
        .content = Content{ .text = "Broadcast message" },
        .timestamp = 0,
        .reply_to = null,
        .metadata = std.StringHashMap([]const u8).init(allocator),
    };

    // Broadcast to all except sender
    const sent_count = try messenger.broadcast(msg, .all_except_sender, null);
    try std.testing.expectEqual(@as(usize, 2), sent_count);

    // agent-2 and agent-3 should have received the message
    try std.testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-2"));
    try std.testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-3"));
    try std.testing.expectEqual(@as(usize, 0), messenger.getInboxCount("agent-1"));
}

test "AgentMessenger: peek without consuming" {
    const allocator = std.testing.allocator;
    var messenger = try AgentMessenger.init(allocator);
    defer messenger.deinit();

    try messenger.register("agent-1");
    try messenger.register("agent-2");

    const msg = AgentMessage{
        .id = "",
        .from = "agent-1",
        .to = "agent-2",
        .content = Content{ .text = "Test message" },
        .timestamp = 0,
        .reply_to = null,
        .metadata = std.StringHashMap([]const u8).init(allocator),
    };

    try messenger.send(msg);

    // Peek should show message
    const peeked = messenger.peek("agent-2").?;
    try std.testing.expectEqualStrings("Test message", peeked.content.text);

    // Message should still be there
    try std.testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-2"));
}

test "AgentMessage: tool call content" {
    const allocator = std.testing.allocator;

    var params = std.StringHashMap(Value).init(allocator);
    defer params.deinit();
    try params.put("url", Value{ .string = "https://example.com" });
    try params.put("timeout", Value{ .number = 5000 });

    const content = Content{
        .tool_call = ToolCall{
            .tool_name = "http_request",
            .parameters = params,
            .call_id = "call-123",
        },
    };

    try std.testing.expectEqualStrings("http_request", content.tool_call.tool_name);
    try std.testing.expectEqual(@as(usize, 2), content.tool_call.parameters.count());
}
