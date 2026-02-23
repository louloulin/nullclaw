//! Canvas Tool — A2UI protocol for agent-to-UI rendering.
//!
//! Allows the agent to push visual elements to a canvas UI.
//! Implements the A2UI protocol (declarative JSON-based UI).
//!
//! See .ralph/agent/a2ui-protocol.md for the full specification.

const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const bus = @import("../bus.zig");

const log = std.log.scoped(.canvas_tool);

/// Canvas tool — pushes elements to the canvas UI via the event bus.
pub const CanvasTool = struct {
    event_bus: ?*bus.Bus = null,
    /// Default channel (set per-turn by agent loop).
    default_channel: ?[]const u8 = null,
    /// Default chat_id / session_id (set per-turn by agent loop).
    default_chat_id: ?[]const u8 = null,
    allocator: std.mem.Allocator = undefined,

    pub const tool_name = "canvas_push";
    pub const tool_description = "Push visual elements to the canvas. Creates text, shapes, code blocks, and images on a 2D canvas. Use this to visualize data, create diagrams, or display formatted content.";
    pub const tool_params =
        \\{"type":"object","properties":{"elements":{"type":"array","description":"Array of canvas elements to push","items":{"type":"object","properties":{"id":{"type":"string","description":"Unique element identifier (auto-generated if omitted)"},"type":{"type":"string","enum":["text","rectangle","line","code","image","group"],"description":"Element type"},"x":{"type":"number","description":"X position (pixels from left)"},"y":{"type":"number","description":"Y position (pixels from top)"},"width":{"type":"number","description":"Width in pixels"},"height":{"type":"number","description":"Height in pixels"},"content":{"type":"string","description":"Text or code content"},"src":{"type":"string","description":"Image URL (for image type)"},"language":{"type":"string","description":"Code language (for code type)"},"style":{"type":"object","properties":{"fill":{"type":"string"},"stroke":{"type":"string"},"strokeWidth":{"type":"number"},"color":{"type":"string"},"fontSize":{"type":"number"},"fontFamily":{"type":"string"},"fontWeight":{"type":"string"},"opacity":{"type":"number"},"borderRadius":{"type":"number"}}}},"required":["type","x","y"]}},"required":["elements"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *CanvasTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    /// Set the context for the current turn (called before agent.turn).
    pub fn setContext(self: *CanvasTool, channel: ?[]const u8, chat_id: ?[]const u8) void {
        self.default_channel = channel;
        self.default_chat_id = chat_id;
    }

    pub fn execute(self: *CanvasTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const elements_val = root.getValue(args, "elements") orelse
            return ToolResult.fail("Missing required 'elements' parameter");

        // Validate elements is an array
        if (elements_val != .array) {
            return ToolResult.fail("'elements' must be an array");
        }

        const elements = elements_val.array;

        if (elements.items.len == 0) {
            return ToolResult.fail("'elements' array cannot be empty");
        }

        const channel = root.getString(args, "channel") orelse
            (self.default_channel orelse
                return ToolResult.fail("No channel specified and no default channel set"));

        const chat_id = root.getString(args, "chat_id") orelse
            (self.default_chat_id orelse
                return ToolResult.fail("No chat_id specified and no default chat_id set"));

        const event_bus = self.event_bus orelse
            return ToolResult.fail("Canvas tool not connected to event bus");

        // Build the canvas_push message JSON
        // Format: {"type":"canvas_push","elements":[...]}
        var json_buf: std.ArrayList(u8) = .{};
        defer json_buf.deinit(allocator);

        try json_buf.appendSlice(allocator, "{\"type\":\"canvas_push\",\"elements\":");

        // Stringify the elements array using Zig 0.15 valueAlloc API
        const elements_json = try std.json.Stringify.valueAlloc(allocator, elements_val, .{});
        defer allocator.free(elements_json);
        try json_buf.appendSlice(allocator, elements_json);

        try json_buf.appendSlice(allocator, "}");

        const canvas_json = try allocator.dupe(u8, json_buf.items);

        // Create outbound message with canvas JSON as content
        const msg = bus.makeOutbound(allocator, channel, chat_id, canvas_json) catch {
            allocator.free(canvas_json);
            return ToolResult.fail("Failed to create outbound message");
        };
        allocator.free(canvas_json); // makeOutbound makes a copy, so we can free the original

        event_bus.publishOutbound(msg) catch {
            return ToolResult.fail("Bus is closed, cannot send canvas message");
        };

        const result = std.fmt.allocPrint(
            allocator,
            "Canvas pushed {} element(s) to {s}:{s}",
            .{ elements.items.len, channel, chat_id },
        ) catch return ToolResult.ok("Canvas elements pushed");

        return ToolResult.ok(result);
    }
};

/// Canvas Clear tool — clears all or specific elements from the canvas.
pub const CanvasClearTool = struct {
    event_bus: ?*bus.Bus = null,
    default_channel: ?[]const u8 = null,
    default_chat_id: ?[]const u8 = null,
    allocator: std.mem.Allocator = undefined,

    pub const tool_name = "canvas_clear";
    pub const tool_description = "Clear all or specific elements from the canvas. Use this to reset the canvas or remove elements by ID.";
    pub const tool_params =
        \\{"type":"object","properties":{"element_ids":{"type":"array","description":"IDs of elements to remove. If omitted, clears all elements.","items":{"type":"string"}},"channel":{"type":"string","description":"Target channel (defaults to current)"},"chat_id":{"type":"string","description":"Target chat/session ID (defaults to current)"}}}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *CanvasClearTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn setContext(self: *CanvasClearTool, channel: ?[]const u8, chat_id: ?[]const u8) void {
        self.default_channel = channel;
        self.default_chat_id = chat_id;
    }

    pub fn execute(self: *CanvasClearTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const channel = root.getString(args, "channel") orelse
            (self.default_channel orelse
                return ToolResult.fail("No channel specified and no default channel set"));

        const chat_id = root.getString(args, "chat_id") orelse
            (self.default_chat_id orelse
                return ToolResult.fail("No chat_id specified and no default chat_id set"));

        const event_bus = self.event_bus orelse
            return ToolResult.fail("Canvas clear tool not connected to event bus");

        // Build the canvas_clear message JSON
        var json_buf: std.ArrayList(u8) = .{};
        defer json_buf.deinit(allocator);

        try json_buf.appendSlice(allocator, "{\"type\":\"canvas_clear\"");

        // Add element_ids if provided
        if (root.getValue(args, "element_ids")) |ids_val| {
            if (ids_val == .array) {
                try json_buf.appendSlice(allocator, ",\"element_ids\":");
                const ids_json = try std.json.Stringify.valueAlloc(allocator, ids_val, .{});
                defer allocator.free(ids_json);
                try json_buf.appendSlice(allocator, ids_json);
            }
        }

        try json_buf.appendSlice(allocator, "}");

        const canvas_json = try allocator.dupe(u8, json_buf.items);

        const msg = bus.makeOutbound(allocator, channel, chat_id, canvas_json) catch {
            allocator.free(canvas_json);
            return ToolResult.fail("Failed to create outbound message");
        };
        allocator.free(canvas_json); // makeOutbound makes a copy, so we can free the original

        event_bus.publishOutbound(msg) catch {
            return ToolResult.fail("Bus is closed, cannot send canvas message");
        };

        const result = std.fmt.allocPrint(
            allocator,
            "Canvas cleared on {s}:{s}",
            .{ channel, chat_id },
        ) catch return ToolResult.ok("Canvas cleared");

        return ToolResult.ok(result);
    }
};

// ══════════════════════════════════════════════════════════════════
// Tests
// ══════════════════════════════════════════════════════════════════

const testing = std.testing;

test "CanvasTool name and description" {
    var ct = CanvasTool{};
    const t = ct.tool();
    try testing.expectEqualStrings("canvas_push", t.name());
    try testing.expect(t.description().len > 0);
    try testing.expect(t.parametersJson()[0] == '{');
}

test "CanvasClearTool name and description" {
    var ct = CanvasClearTool{};
    const t = ct.tool();
    try testing.expectEqualStrings("canvas_clear", t.name());
    try testing.expect(t.description().len > 0);
    try testing.expect(t.parametersJson()[0] == '{');
}

test "CanvasTool execute without bus fails" {
    var ct = CanvasTool{
        .default_channel = "webchat",
        .default_chat_id = "sess_test",
    };
    const parsed = try root.parseTestArgs("{\"elements\":[{\"type\":\"text\",\"x\":10,\"y\":10,\"content\":\"hi\"}]}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "event bus") != null);
}

test "CanvasTool execute without elements fails" {
    var event_bus = bus.Bus.init();
    defer event_bus.close();
    var ct = CanvasTool{ .event_bus = &event_bus };
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "elements") != null);
}

test "CanvasTool execute with empty elements fails" {
    var event_bus = bus.Bus.init();
    defer event_bus.close();
    var ct = CanvasTool{ .event_bus = &event_bus };
    const parsed = try root.parseTestArgs("{\"elements\":[]}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expect(std.mem.indexOf(u8, result.error_msg.?, "cannot be empty") != null);
}

test "CanvasTool execute with default context succeeds" {
    var event_bus = bus.Bus.init();
    defer event_bus.close();
    var ct = CanvasTool{
        .event_bus = &event_bus,
        .default_channel = "webchat",
        .default_chat_id = "sess_123",
    };
    const parsed = try root.parseTestArgs("{\"elements\":[{\"type\":\"text\",\"x\":100,\"y\":50,\"content\":\"Hello\"}]}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(result.success);
    try testing.expect(std.mem.indexOf(u8, result.output, "pushed 1 element") != null);
    testing.allocator.free(result.output);

    // Verify bus message
    var msg = event_bus.consumeOutbound().?;
    defer msg.deinit(testing.allocator);
    try testing.expectEqualStrings("webchat", msg.channel);
    try testing.expect(std.mem.indexOf(u8, msg.content, "canvas_push") != null);
}

test "CanvasClearTool execute clears all elements" {
    var event_bus = bus.Bus.init();
    defer event_bus.close();
    var ct = CanvasClearTool{
        .event_bus = &event_bus,
        .default_channel = "webchat",
        .default_chat_id = "sess_123",
    };
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(result.success);
    testing.allocator.free(result.output);

    var msg = event_bus.consumeOutbound().?;
    defer msg.deinit(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, msg.content, "canvas_clear") != null);
}

test "CanvasClearTool execute clears specific elements" {
    var event_bus = bus.Bus.init();
    defer event_bus.close();
    var ct = CanvasClearTool{
        .event_bus = &event_bus,
        .default_channel = "webchat",
        .default_chat_id = "sess_123",
    };
    const parsed = try root.parseTestArgs("{\"element_ids\":[\"text-1\",\"rect-2\"]}");
    defer parsed.deinit();
    const result = try ct.execute(testing.allocator, parsed.value.object);
    try testing.expect(result.success);
    testing.allocator.free(result.output);

    var msg = event_bus.consumeOutbound().?;
    defer msg.deinit(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, msg.content, "element_ids") != null);
    try testing.expect(std.mem.indexOf(u8, msg.content, "text-1") != null);
}
