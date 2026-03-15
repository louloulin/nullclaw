//! Agent Message Tool — inter-agent messaging.
//!
//! Allows agents to send messages to other agents using the AgentMessenger system.
//! Supports direct messages, broadcasts, and request/response patterns.

const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const messaging = @import("../agent/messaging.zig");

/// AgentMessageTool — sends messages to other agents.
pub const AgentMessageTool = struct {
    /// The messenger for inter-agent communication
    messenger: ?*messaging.AgentMessenger = null,
    /// The ID of this agent (for the 'from' field)
    self_agent_id: ?[]const u8 = null,

    pub const tool_name = "agent_message";
    pub const tool_description = "Send a message to another agent. Use for inter-agent communication. Supports direct messages (to a specific agent) and broadcasts (to all agents).";
    pub const tool_params =
        \\{"type":"object","properties":{"to":{"type":"string","description":"Target agent ID (or 'broadcast' for all agents)"},"content":{"type":"string","description":"Message content to send"},"mode":{"type":"string","description":"Message mode: 'direct' (default) or 'broadcast'"}},"required":["to","content"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *AgentMessageTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *AgentMessageTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const messenger = self.messenger orelse
            return ToolResult.fail("AgentMessageTool not connected to AgentMessenger");

        const self_id = self.self_agent_id orelse
            return ToolResult.fail("Agent ID not set for AgentMessageTool");

        const to = root.getString(args, "to") orelse
            return ToolResult.fail("Missing required 'to' parameter (target agent ID)");

        const content = root.getString(args, "content") orelse
            return ToolResult.fail("Missing required 'content' parameter");

        const mode_str = root.getString(args, "mode") orelse "direct";

        // Parse mode
        const is_broadcast = std.mem.eql(u8, mode_str, "broadcast") or std.mem.eql(u8, to, "broadcast");

        if (is_broadcast) {
            // Broadcast to all agents
            var msg = messaging.AgentMessage{
                .id = "",
                .from = self_id,
                .to = "",
                .content = messaging.Content{ .text = content },
                .timestamp = 0,
                .reply_to = null,
                .metadata = std.StringHashMap([]const u8).init(allocator),
            };
            defer msg.metadata.deinit();

            const sent = messenger.broadcast(msg, .all_except_sender, null) catch |err| {
                return ToolResult.failOwned(std.fmt.allocPrint(allocator, "Broadcast failed: {}", .{err}) catch try allocator.dupe(u8, "Broadcast failed"));
            };

            const result = std.fmt.allocPrint(
                allocator,
                "Broadcast sent to {d} agents",
                .{sent},
            ) catch return ToolResult.ok("Broadcast sent");

            return ToolResult.okOwned(result);
        } else {
            // Direct message
            var msg = messaging.AgentMessage{
                .id = "",
                .from = self_id,
                .to = to,
                .content = messaging.Content{ .text = content },
                .timestamp = 0,
                .reply_to = null,
                .metadata = std.StringHashMap([]const u8).init(allocator),
            };
            defer msg.metadata.deinit();

            messenger.send(msg) catch |err| {
                return ToolResult.failOwned(std.fmt.allocPrint(allocator, "Failed to send message: {}", .{err}) catch try allocator.dupe(u8, "Failed to send message"));
            };

            const result = std.fmt.allocPrint(
                allocator,
                "Message sent to agent '{s}'",
                .{to},
            ) catch return ToolResult.ok("Message sent");

            return ToolResult.okOwned(result);
        }
    }
};

/// AgentReceiveTool — receives messages from other agents.
pub const AgentReceiveTool = struct {
    /// The messenger for inter-agent communication
    messenger: ?*messaging.AgentMessenger = null,
    /// The ID of this agent
    self_agent_id: ?[]const u8 = null,

    pub const tool_name = "agent_receive";
    pub const tool_description = "Receive a message from another agent. Returns the message or null if no messages are waiting.";
    pub const tool_params =
        \\{"type":"object","properties":{}}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *AgentReceiveTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *AgentReceiveTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        _ = args;

        const messenger = self.messenger orelse
            return ToolResult.fail("AgentReceiveTool not connected to AgentMessenger");

        const self_id = self.self_agent_id orelse
            return ToolResult.fail("Agent ID not set for AgentReceiveTool");

        if (messenger.receive(self_id)) |msg| {
            var owned_msg = msg;
            defer owned_msg.deinit(allocator);

            const formatted = try formatReceivedMessage(allocator, &owned_msg);
            return ToolResult.okOwned(formatted);
        }

        return ToolResult.ok("No messages waiting");
    }
};

fn formatReceivedMessage(allocator: std.mem.Allocator, msg: *const messaging.AgentMessage) ![]const u8 {
    return switch (msg.content) {
        .text => |text| std.fmt.allocPrint(
            allocator,
            "id: {s}\nfrom: {s}\ncontent_type: text\ncontent: {s}",
            .{ msg.id, msg.from, text },
        ),
        .data => |payload| std.fmt.allocPrint(
            allocator,
            "id: {s}\nfrom: {s}\ncontent_type: data\nfields: {d}",
            .{ msg.id, msg.from, payload.count() },
        ),
        .tool_call => |tool_call| std.fmt.allocPrint(
            allocator,
            "id: {s}\nfrom: {s}\ncontent_type: tool_call\ntool_name: {s}\ncall_id: {s}",
            .{ msg.id, msg.from, tool_call.tool_name, tool_call.call_id },
        ),
        .tool_result => |tool_result| std.fmt.allocPrint(
            allocator,
            "id: {s}\nfrom: {s}\ncontent_type: tool_result\ncall_id: {s}\nsuccess: {s}",
            .{ msg.id, msg.from, tool_result.call_id, if (tool_result.success) "true" else "false" },
        ),
    };
}

// ══════════════════════════════════════════════════════════════════════════
// Tests
// ══════════════════════════════════════════════════════════════════════════

const testing = std.testing;

test "AgentMessageTool name and description" {
    var mt = AgentMessageTool{};
    const t = mt.tool();
    try testing.expectEqualStrings("agent_message", t.name());
    try testing.expect(t.description().len > 0);
}

test "AgentReceiveTool name and description" {
    var rt = AgentReceiveTool{};
    const t = rt.tool();
    try testing.expectEqualStrings("agent_receive", t.name());
    try testing.expect(t.description().len > 0);
}

test "AgentMessageTool execute without messenger fails" {
    var mt = AgentMessageTool{};
    const parsed = try root.parseTestArgs("{\"to\":\"agent-2\",\"content\":\"hello\"}");
    defer parsed.deinit();
    const result = try mt.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "AgentMessenger") != null);
}

test "AgentReceiveTool execute without messenger fails" {
    var rt = AgentReceiveTool{};
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try rt.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "AgentMessenger") != null);
}

test "AgentMessageTool execute without to parameter fails" {
    var mt = AgentMessageTool{};
    const parsed = try root.parseTestArgs("{\"content\":\"hello\"}");
    defer parsed.deinit();
    const result = try mt.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "to") != null);
}

test "AgentMessageTool direct send and AgentReceiveTool consumes message" {
    var messenger = try messaging.AgentMessenger.init(testing.allocator);
    defer messenger.deinit();
    try messenger.register("agent-1");
    try messenger.register("agent-2");

    var sender = AgentMessageTool{
        .messenger = &messenger,
        .self_agent_id = "agent-1",
    };
    var receiver = AgentReceiveTool{
        .messenger = &messenger,
        .self_agent_id = "agent-2",
    };

    const send_args = try root.parseTestArgs("{\"to\":\"agent-2\",\"content\":\"hello\"}");
    defer send_args.deinit();
    const send_result = try sender.execute(testing.allocator, send_args.value.object);
    defer send_result.deinit(testing.allocator);
    try testing.expect(send_result.success);
    try testing.expect(std.mem.indexOf(u8, send_result.output, "agent-2") != null);
    try testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-2"));

    const receive_args = try root.parseTestArgs("{}");
    defer receive_args.deinit();
    const receive_result = try receiver.execute(testing.allocator, receive_args.value.object);
    defer receive_result.deinit(testing.allocator);
    try testing.expect(receive_result.success);
    try testing.expect(std.mem.indexOf(u8, receive_result.output, "from: agent-1") != null);
    try testing.expect(std.mem.indexOf(u8, receive_result.output, "content: hello") != null);
    try testing.expectEqual(@as(usize, 0), messenger.getInboxCount("agent-2"));
}

test "AgentMessageTool broadcast reaches every other agent" {
    var messenger = try messaging.AgentMessenger.init(testing.allocator);
    defer messenger.deinit();
    try messenger.register("agent-1");
    try messenger.register("agent-2");
    try messenger.register("agent-3");

    var sender = AgentMessageTool{
        .messenger = &messenger,
        .self_agent_id = "agent-1",
    };

    const parsed = try root.parseTestArgs("{\"to\":\"broadcast\",\"content\":\"ping all\",\"mode\":\"broadcast\"}");
    defer parsed.deinit();
    const result = try sender.execute(testing.allocator, parsed.value.object);
    defer result.deinit(testing.allocator);
    try testing.expect(result.success);
    try testing.expect(std.mem.indexOf(u8, result.output, "2 agents") != null);
    try testing.expectEqual(@as(usize, 0), messenger.getInboxCount("agent-1"));
    try testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-2"));
    try testing.expectEqual(@as(usize, 1), messenger.getInboxCount("agent-3"));
}
