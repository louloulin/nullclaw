const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const mem_root = @import("../memory/root.zig");
const Memory = mem_root.Memory;

/// Memory forget tool — lets the agent delete a memory entry.
pub const MemoryForgetTool = struct {
    memory: ?Memory = null,

    pub const tool_name = "memory_forget";
    pub const tool_description = "Remove a memory by key. Use to delete outdated facts or sensitive data.";
    pub const tool_params =
        \\{"type":"object","properties":{"key":{"type":"string","description":"The key of the memory to forget"}},"required":["key"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *MemoryForgetTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *MemoryForgetTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const key = root.getString(args, "key") orelse
            return ToolResult.fail("Missing 'key' parameter");
        const session_key = root.getString(args, root.hidden_session_key_arg);

        const m = self.memory orelse {
            const msg = try std.fmt.allocPrint(allocator, "Memory backend not configured. Cannot forget: {s}", .{key});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        };

        if (session_key) |sid| {
            const entries = m.list(allocator, null, sid) catch |err| {
                const msg = try std.fmt.allocPrint(allocator, "Failed to inspect session memory '{s}': {s}", .{ sid, @errorName(err) });
                return ToolResult{ .success = false, .output = msg };
            };
            defer mem_root.freeEntries(allocator, entries);

            var visible_in_session = false;
            for (entries) |entry| {
                if (std.mem.eql(u8, entry.key, key)) {
                    visible_in_session = true;
                    break;
                }
            }

            if (!visible_in_session) {
                const msg = try std.fmt.allocPrint(allocator, "No memory found with key: {s}", .{key});
                return ToolResult{ .success = true, .output = msg, .owned = true };
            }
        }

        const forgotten = m.forget(key) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to forget memory '{s}': {s}", .{ key, @errorName(err) });
            return ToolResult{ .success = false, .output = msg };
        };

        if (forgotten) {
            const msg = try std.fmt.allocPrint(allocator, "Forgot memory: {s}", .{key});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        } else {
            const msg = try std.fmt.allocPrint(allocator, "No memory found with key: {s}", .{key});
            return ToolResult{ .success = true, .output = msg, .owned = true };
        }
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "memory_forget tool name" {
    var mt = MemoryForgetTool{};
    const t = mt.tool();
    try std.testing.expectEqualStrings("memory_forget", t.name());
}

test "memory_forget schema has key" {
    var mt = MemoryForgetTool{};
    const t = mt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "key") != null);
}

test "memory_forget executes without backend" {
    var mt = MemoryForgetTool{};
    const t = mt.tool();
    const parsed = try root.parseTestArgs("{\"key\": \"temp\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "not configured") != null);
}

test "memory_forget missing key" {
    var mt = MemoryForgetTool{};
    const t = mt.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "memory_forget with real backend key not found" {
    const NoneMemory = mem_root.NoneMemory;
    var backend = NoneMemory.init();
    defer backend.deinit();

    var mt = MemoryForgetTool{ .memory = backend.memory() };
    const t = mt.tool();
    const parsed = try root.parseTestArgs("{\"key\": \"nonexistent\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "No memory found") != null);
}

test "memory_forget with real backend returns appropriate message" {
    const NoneMemory = mem_root.NoneMemory;
    var backend = NoneMemory.init();
    defer backend.deinit();

    var mt = MemoryForgetTool{ .memory = backend.memory() };
    const t = mt.tool();
    // NoneMemory.forget always returns false (nothing to forget)
    const parsed = try root.parseTestArgs("{\"key\": \"test_key\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "No memory found with key: test_key") != null);
}

test "memory_forget respects hidden session key visibility" {
    var backend = try mem_root.SqliteMemory.init(std.testing.allocator, ":memory:");
    defer backend.deinit();
    const m = backend.memory();

    try m.store("sess_a_only", "visible in a", .core, "sess-a");
    try m.store("sess_b_only", "visible in b", .core, "sess-b");

    var mt = MemoryForgetTool{ .memory = m };
    const t = mt.tool();

    const foreign = try root.parseTestArgs("{\"key\": \"sess_b_only\", \"__session_key\": \"sess-a\"}");
    defer foreign.deinit();
    const foreign_result = try t.execute(std.testing.allocator, foreign.value.object);
    defer if (foreign_result.owned and foreign_result.output.len > 0) std.testing.allocator.free(foreign_result.output);
    try std.testing.expect(foreign_result.success);
    try std.testing.expect(std.mem.indexOf(u8, foreign_result.output, "No memory found") != null);

    const preserved = (try m.get(std.testing.allocator, "sess_b_only")).?;
    defer preserved.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("visible in b", preserved.content);

    const local = try root.parseTestArgs("{\"key\": \"sess_a_only\", \"__session_key\": \"sess-a\"}");
    defer local.deinit();
    const local_result = try t.execute(std.testing.allocator, local.value.object);
    defer if (local_result.owned and local_result.output.len > 0) std.testing.allocator.free(local_result.output);
    try std.testing.expect(local_result.success);
    try std.testing.expect(std.mem.indexOf(u8, local_result.output, "Forgot memory: sess_a_only") != null);
    try std.testing.expect((try m.get(std.testing.allocator, "sess_a_only")) == null);
}
