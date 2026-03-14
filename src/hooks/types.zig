//! Hook Types — core hook event definitions and data structures.
//!
//! Provides the HookName enum (all lifecycle events), Hook struct (handler
//! metadata), and Context (event data carrier). Hooks enable plugin-style
//! extensibility without tight coupling.

const std = @import("std");

// ═══════════════════════════════════════════════════════════════════════════
// HookName — all hook events in the system lifecycle
// ═══════════════════════════════════════════════════════════════════════════

pub const HookName = enum(u8) {
    // Gateway lifecycle
    gateway_start,
    gateway_stop,

    // Session lifecycle
    session_start,
    session_end,

    // Message flow
    message_received,
    message_sending,
    message_sent,

    // Agent lifecycle
    agent_start,
    agent_end,

    // Tool execution
    tool_before,
    tool_after,
    tool_result_persist,

    // History compaction
    compaction_before,
    compaction_after,

    // LLM interaction
    llm_input,
    llm_output,

    pub fn toString(self: HookName) []const u8 {
        return switch (self) {
            .gateway_start => "gateway:start",
            .gateway_stop => "gateway:stop",
            .session_start => "session:start",
            .session_end => "session:end",
            .message_received => "message:received",
            .message_sending => "message:sending",
            .message_sent => "message:sent",
            .agent_start => "agent:start",
            .agent_end => "agent:end",
            .tool_before => "tool:before",
            .tool_after => "tool:after",
            .tool_result_persist => "tool:result:persist",
            .compaction_before => "compaction:before",
            .compaction_after => "compaction:after",
            .llm_input => "llm:input",
            .llm_output => "llm:output",
        };
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Hook — handler metadata
// ═══════════════════════════════════════════════════════════════════════════

/// Handler function signature. Receives event name and context data.
/// Returns error or void. Errors are logged but don't stop execution.
pub const HandlerFn = *const fn (allocator: std.mem.Allocator, event: HookName, context: *const Context) anyerror!void;

pub const Hook = struct {
    name: HookName,
    priority: i32 = 0,
    handler: HandlerFn,
    async: bool = false,
    id: u64 = 0,

    /// Create a new hook with auto-generated ID.
    pub fn init(name: HookName, handler: HandlerFn) Hook {
        return .{
            .name = name,
            .handler = handler,
            .id = generateId(),
        };
    }

    /// Create a hook with custom priority.
    pub fn withPriority(name: HookName, handler: HandlerFn, priority: i32) Hook {
        return .{
            .name = name,
            .handler = handler,
            .priority = priority,
            .id = generateId(),
        };
    }

    /// Create an async hook (executed in background).
    pub fn asyncInit(name: HookName, handler: HandlerFn) Hook {
        return .{
            .name = name,
            .handler = handler,
            .async = true,
            .id = generateId(),
        };
    }

    var id_counter: u64 = 0;
    fn generateId() u64 {
        const timestamp = @as(u64, @intCast(std.time.timestamp()));
        id_counter += 1;
        return (timestamp << 32) | (id_counter & 0xFFFFFFFF);
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Context — event data carrier
// ═══════════════════════════════════════════════════════════════════════════

pub const Context = struct {
    allocator: std.mem.Allocator,
    event_data: std.json.Value,
    metadata: std.StringHashMap([]const u8),

    /// Context owns a deep-cloned copy of event_data and all metadata values.
    pub fn init(allocator: std.mem.Allocator) Context {
        return .{
            .allocator = allocator,
            .event_data = std.json.Value.null,
            .metadata = std.StringHashMap([]const u8).init(allocator),
        };
    }

    pub fn deinit(self: *Context) void {
        deinitJsonValue(&self.event_data, self.allocator);

        var iter = self.metadata.iterator();
        while (iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.metadata.deinit();
    }

    /// Set event data from a deep-cloned JSON value owned by this context.
    pub fn setEventData(self: *Context, value: std.json.Value) !void {
        const cloned = try cloneJsonValue(self.allocator, value);
        deinitJsonValue(&self.event_data, self.allocator);
        self.event_data = cloned;
    }

    /// Get event data as an object, returns null if not an object.
    pub fn getObject(self: *const Context) ?std.json.ObjectMap {
        return switch (self.event_data) {
            .object => |o| o,
            else => null,
        };
    }

    /// Set a metadata key-value pair.
    pub fn setMeta(self: *Context, key: []const u8, value: []const u8) !void {
        const gop = try self.metadata.getOrPut(key);
        if (gop.found_existing) {
            // Update existing value
            self.allocator.free(gop.value_ptr.*);
            gop.value_ptr.* = try self.allocator.dupe(u8, value);
        } else {
            // New entry - dup both key and value
            gop.key_ptr.* = try self.allocator.dupe(u8, key);
            gop.value_ptr.* = try self.allocator.dupe(u8, value);
        }
    }

    /// Get a metadata value by key.
    pub fn getMeta(self: *const Context, key: []const u8) ?[]const u8 {
        return self.metadata.get(key);
    }

    /// Deep clone the full context for async hook execution.
    pub fn clone(self: *const Context, allocator: std.mem.Allocator) !Context {
        var cloned = Context.init(allocator);
        errdefer cloned.deinit();

        cloned.event_data = try cloneJsonValue(allocator, self.event_data);

        var meta_iter = self.metadata.iterator();
        while (meta_iter.next()) |entry| {
            try cloned.setMeta(entry.key_ptr.*, entry.value_ptr.*);
        }

        return cloned;
    }
};

fn cloneJsonValue(allocator: std.mem.Allocator, value: std.json.Value) !std.json.Value {
    return switch (value) {
        .null => .null,
        .bool => |inner| std.json.Value{ .bool = inner },
        .integer => |inner| std.json.Value{ .integer = inner },
        .float => |inner| std.json.Value{ .float = inner },
        .number_string => |inner| std.json.Value{ .number_string = try allocator.dupe(u8, inner) },
        .string => |inner| std.json.Value{ .string = try allocator.dupe(u8, inner) },
        .array => |inner| blk: {
            var cloned_array = std.json.Array.init(allocator);
            errdefer deinitJsonArray(&cloned_array, allocator);

            for (inner.items) |item| {
                var item_copy = try cloneJsonValue(allocator, item);
                errdefer deinitJsonValue(&item_copy, allocator);
                try cloned_array.append(item_copy);
            }

            break :blk std.json.Value{ .array = cloned_array };
        },
        .object => |inner| blk: {
            var cloned_object = std.json.ObjectMap.init(allocator);
            errdefer deinitJsonObject(&cloned_object, allocator);

            var iter = inner.iterator();
            while (iter.next()) |entry| {
                const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(key_copy);

                var value_copy = try cloneJsonValue(allocator, entry.value_ptr.*);
                errdefer deinitJsonValue(&value_copy, allocator);

                try cloned_object.put(key_copy, value_copy);
            }

            break :blk std.json.Value{ .object = cloned_object };
        },
    };
}

fn deinitJsonValue(value: *std.json.Value, allocator: std.mem.Allocator) void {
    switch (value.*) {
        .null, .bool, .integer, .float => {},
        .number_string => |inner| allocator.free(inner),
        .string => |inner| allocator.free(inner),
        .array => |*inner| deinitJsonArray(inner, allocator),
        .object => |*inner| deinitJsonObject(inner, allocator),
    }
    value.* = .null;
}

fn deinitJsonArray(array: *std.json.Array, allocator: std.mem.Allocator) void {
    for (array.items) |*item| {
        deinitJsonValue(item, allocator);
    }
    array.deinit();
}

fn deinitJsonObject(object: *std.json.ObjectMap, allocator: std.mem.Allocator) void {
    var iter = object.iterator();
    while (iter.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        deinitJsonValue(entry.value_ptr, allocator);
    }
    object.deinit();
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "HookName toString gateway events" {
    try std.testing.expectEqualStrings("gateway:start", HookName.gateway_start.toString());
    try std.testing.expectEqualStrings("gateway:stop", HookName.gateway_stop.toString());
}

test "HookName toString session events" {
    try std.testing.expectEqualStrings("session:start", HookName.session_start.toString());
    try std.testing.expectEqualStrings("session:end", HookName.session_end.toString());
}

test "HookName toString message events" {
    try std.testing.expectEqualStrings("message:received", HookName.message_received.toString());
    try std.testing.expectEqualStrings("message:sending", HookName.message_sending.toString());
    try std.testing.expectEqualStrings("message:sent", HookName.message_sent.toString());
}

test "HookName toString agent events" {
    try std.testing.expectEqualStrings("agent:start", HookName.agent_start.toString());
    try std.testing.expectEqualStrings("agent:end", HookName.agent_end.toString());
}

test "HookName toString tool events" {
    try std.testing.expectEqualStrings("tool:before", HookName.tool_before.toString());
    try std.testing.expectEqualStrings("tool:after", HookName.tool_after.toString());
    try std.testing.expectEqualStrings("tool:result:persist", HookName.tool_result_persist.toString());
}

test "HookName toString compaction events" {
    try std.testing.expectEqualStrings("compaction:before", HookName.compaction_before.toString());
    try std.testing.expectEqualStrings("compaction:after", HookName.compaction_after.toString());
}

test "HookName toString llm events" {
    try std.testing.expectEqualStrings("llm:input", HookName.llm_input.toString());
    try std.testing.expectEqualStrings("llm:output", HookName.llm_output.toString());
}

test "Hook init creates unique IDs" {
    const hook1 = Hook.init(.gateway_start, noopHandler);
    const hook2 = Hook.init(.gateway_start, noopHandler);
    try std.testing.expect(hook1.id != hook2.id);
}

test "Hook withPriority sets priority" {
    const hook = Hook.withPriority(.session_start, noopHandler, 100);
    try std.testing.expectEqual(@as(i32, 100), hook.priority);
}

test "Hook asyncInit sets async flag" {
    const hook = Hook.asyncInit(.agent_start, noopHandler);
    try std.testing.expect(hook.async);
}

test "Context init and deinit" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    try std.testing.expect(ctx.event_data == .null);
    try std.testing.expectEqual(@as(usize, 0), ctx.metadata.count());
}

test "Context setEventData" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    const value = std.json.Value{ .string = "test data" };
    try ctx.setEventData(value);

    try std.testing.expect(ctx.event_data == .string);
    try std.testing.expectEqualStrings("test data", ctx.event_data.string);
}

test "Context getObject returns object" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    var obj = std.json.ObjectMap.init(allocator);
    try obj.put("key", std.json.Value{ .string = "value" });
    try ctx.setEventData(std.json.Value{ .object = obj });

    const result = ctx.getObject();
    try std.testing.expect(result != null);

    // Clean up the object map (values are string literals, don't free)
    obj.deinit();
}

test "Context clone keeps nested event data alive after source deinit" {
    const allocator = std.testing.allocator;

    var parsed = try std.json.parseFromSlice(
        std.json.Value,
        allocator,
        "{\"name\":\"hook\",\"details\":{\"label\":\"child\",\"items\":[\"first\"]}}",
        .{},
    );
    defer parsed.deinit();

    var ctx = Context.init(allocator);
    errdefer ctx.deinit();
    try ctx.setEventData(parsed.value);
    try ctx.setMeta("source", "test");

    var cloned = try ctx.clone(allocator);
    defer cloned.deinit();

    ctx.deinit();

    const root = cloned.getObject().?;
    const details_value = root.get("details").?;
    const details = switch (details_value) {
        .object => |object| object,
        else => return error.TestUnexpectedResult,
    };

    const name = switch (root.get("name").?) {
        .string => |value| value,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqualStrings("hook", name);

    const label = switch (details.get("label").?) {
        .string => |value| value,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqualStrings("child", label);

    const items_value = details.get("items").?;
    const items = switch (items_value) {
        .array => |array| array,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(usize, 1), items.items.len);
    const first = switch (items.items[0]) {
        .string => |value| value,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqualStrings("first", first);
    try std.testing.expectEqualStrings("test", cloned.getMeta("source").?);
}

test "Context getObject returns null for non-object" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    try ctx.setEventData(std.json.Value{ .string = "not an object" });

    const result = ctx.getObject();
    try std.testing.expect(result == null);
}

test "Context setMeta and getMeta" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    try ctx.setMeta("user_id", "12345");
    try ctx.setMeta("session", "abc");

    const user_id = ctx.getMeta("user_id");
    try std.testing.expect(user_id != null);
    try std.testing.expectEqualStrings("12345", user_id.?);

    const session = ctx.getMeta("session");
    try std.testing.expect(session != null);
    try std.testing.expectEqualStrings("abc", session.?);
}

test "Context setMeta updates existing key" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    try ctx.setMeta("key", "original");
    try ctx.setMeta("key", "updated");

    const value = ctx.getMeta("key");
    try std.testing.expect(value != null);
    try std.testing.expectEqualStrings("updated", value.?);
}

test "Context getMeta returns null for missing key" {
    const allocator = std.testing.allocator;
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    const value = ctx.getMeta("nonexistent");
    try std.testing.expect(value == null);
}

fn noopHandler(allocator: std.mem.Allocator, event: HookName, context: *const Context) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
}
