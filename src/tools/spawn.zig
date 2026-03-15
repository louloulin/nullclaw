const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const SubagentManager = @import("../subagent.zig").SubagentManager;
const BatchTask = @import("../subagent.zig").BatchTask;
const BatchResult = @import("../subagent.zig").BatchResult;
const Allocator = std.mem.Allocator;

/// Spawn tool — launches a background subagent to work on a task asynchronously.
/// Returns a task ID immediately. Results are delivered as system messages.
pub const SpawnTool = struct {
    manager: ?*SubagentManager = null,
    default_channel: ?[]const u8 = null,
    default_chat_id: ?[]const u8 = null,

    pub const tool_name = "spawn";
    pub const tool_description = "Spawn a background subagent to work on a task asynchronously. Returns a task ID immediately. Results are delivered as system messages when complete.";
    pub const tool_params =
        \\{"type":"object","properties":{"task":{"type":"string","minLength":1,"description":"The task/prompt for the subagent"},"label":{"type":"string","description":"Optional human-readable label for tracking"}},"required":["task"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *SpawnTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *SpawnTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const task = root.getString(args, "task") orelse
            return ToolResult.fail("Missing 'task' parameter");

        const trimmed_task = std.mem.trim(u8, task, " \t\n");
        if (trimmed_task.len == 0) {
            return ToolResult.fail("'task' must not be empty");
        }

        const label = root.getString(args, "label") orelse "subagent";

        const manager = self.manager orelse
            return ToolResult.fail("Spawn tool not connected to SubagentManager");

        const channel = self.default_channel orelse "system";
        const chat_id = self.default_chat_id orelse "agent";

        const task_id = manager.spawn(trimmed_task, label, channel, chat_id) catch |err| {
            return switch (err) {
                error.TooManyConcurrentSubagents => ToolResult.fail("Too many concurrent subagents. Wait for some to complete."),
                else => ToolResult.fail("Failed to spawn subagent"),
            };
        };

        const msg = std.fmt.allocPrint(
            allocator,
            "Subagent '{s}' spawned with task_id={d}. Results will be delivered as system messages.",
            .{ label, task_id },
        ) catch return ToolResult.ok("Subagent spawned");

        return ToolResult.ok(msg);
    }
};

/// SpawnBatchTool — spawns multiple subagents in parallel and optionally waits for results.
/// This enables parallel task execution where a single request is split into multiple
/// independent sub-tasks that run concurrently.
pub const SpawnBatchTool = struct {
    manager: ?*SubagentManager = null,
    default_channel: ?[]const u8 = null,
    default_chat_id: ?[]const u8 = null,

    pub const tool_name = "spawn_batch";
    pub const tool_description = "Spawn multiple subagents in parallel to work on multiple tasks concurrently. Returns a batch ID. Use 'wait_for_batch' to get aggregated results, or results are delivered as system messages when each completes.";
    pub const tool_params =
        \\{"type":"object","properties":{"tasks":{"type":"array","items":{"type":"object","properties":{"task":{"type":"string","description":"The task/prompt for this subagent"},"label":{"type":"string","description":"Human-readable label for this subagent"}},"required":["task"]},"description":"Array of tasks to execute in parallel"},"wait":{"type":"boolean","description":"Whether to wait for all results and return aggregated results (default: false)"},"timeout":{"type":"number","description":"Timeout in milliseconds for wait mode (default: 300000)"}},"required":["tasks"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *SpawnBatchTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *SpawnBatchTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const manager = self.manager orelse
            return ToolResult.fail("SpawnBatch tool not connected to SubagentManager");

        // Parse tasks array
        const tasks_val = root.getValue(args, "tasks") orelse
            return ToolResult.fail("Missing 'tasks' parameter");

        const tasks_array = switch (tasks_val) {
            .array => |arr| arr,
            else => return ToolResult.fail("'tasks' must be an array"),
        };

        if (tasks_array.items.len == 0) {
            return ToolResult.fail("'tasks' array must not be empty");
        }

        // Parse each task
        var batch_tasks: std.ArrayListUnmanaged(BatchTask) = .empty;
        errdefer batch_tasks.deinit(allocator);

        for (tasks_array.items) |task_val| {
            const task_obj = switch (task_val) {
                .object => |obj| obj,
                else => return ToolResult.fail("Each task must be an object"),
            };

            const task_str = root.getString(task_obj, "task") orelse
                return ToolResult.fail("Each task must have a 'task' string");

            const trimmed_task = std.mem.trim(u8, task_str, " \t\n");
            if (trimmed_task.len == 0) {
                return ToolResult.fail("Task must not be empty");
            }

            const label = root.getString(task_obj, "label") orelse "subagent";

            try batch_tasks.append(allocator, .{
                .task = trimmed_task,
                .label = label,
            });
        }

        const channel = self.default_channel orelse "system";
        const chat_id = self.default_chat_id orelse "agent";

        // Spawn the batch
        const batch_id = manager.spawnBatch(batch_tasks.items, channel, chat_id) catch |err| {
            return switch (err) {
                error.TooManyConcurrentSubagents => ToolResult.fail("Too many concurrent subagents. Wait for some to complete."),
                else => ToolResult.fail("Failed to spawn batch"),
            };
        };

        // Check if we should wait for results
        const should_wait = root.getBool(args, "wait") orelse false;

        if (should_wait) {
            const timeout_ms: ?u64 = if (root.getInt(args, "timeout")) |t| @as(u64, @intCast(t)) else null;

            if (manager.waitForBatch(batch_id, timeout_ms)) |result| {
                // Format aggregated results
                var output: std.ArrayListUnmanaged(u8) = .empty;
                errdefer output.deinit(allocator);

                try output.writer(allocator).print("Batch {} completed: {}/{} tasks succeeded in {}ms\n", .{
                    batch_id,
                    result.completed_count,
                    result.tasks.len,
                    result.total_duration_ms,
                });

                for (result.tasks) |task_result| {
                    const status_str: []const u8 = switch (task_result.status) {
                        .completed => "completed",
                        .failed => "failed",
                        .running => "running",
                    };
                    try output.writer(allocator).print("  [{s}] {s}: ", .{ status_str, task_result.label });
                    if (task_result.result) |res| {
                        // Truncate long results
                        if (res.len > 200) {
                            try output.writer(allocator).print("{s}...\n", .{res[0..200]});
                        } else {
                            try output.writer(allocator).print("{s}\n", .{res});
                        }
                    } else if (task_result.error_msg) |err| {
                        try output.writer(allocator).print("ERROR: {s}\n", .{err});
                    } else {
                        try output.writer(allocator).print("(no result)\n", .{});
                    }
                }

                return ToolResult.ok(try output.toOwnedSlice(allocator));
            } else {
                return ToolResult.fail("Batch wait timed out or batch not found");
            }
        }

        const msg = std.fmt.allocPrint(
            allocator,
            "Batch {} spawned with {} tasks. Use 'wait_for_batch' to get results or wait for system messages.",
            .{ batch_id, batch_tasks.items.len },
        ) catch return ToolResult.ok("Batch spawned");

        return ToolResult.ok(msg);
    }
};

/// WaitForBatchTool — waits for a batch to complete and returns aggregated results.
pub const WaitForBatchTool = struct {
    manager: ?*SubagentManager = null,

    pub const tool_name = "wait_for_batch";
    pub const tool_description = "Wait for a previously spawned batch to complete and return aggregated results.";
    pub const tool_params =
        \\{"type":"object","properties":{"batch_id":{"type":"number","description":"The batch ID to wait for"},"timeout":{"type":"number","description":"Timeout in milliseconds (default: 300000)"}},"required":["batch_id"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *WaitForBatchTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *WaitForBatchTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const manager = self.manager orelse
            return ToolResult.fail("WaitForBatch tool not connected to SubagentManager");

        const batch_id_int = root.getInt(args, "batch_id") orelse
            return ToolResult.fail("Missing 'batch_id' parameter");

        const batch_id = @as(u64, @intCast(batch_id_int));

        const timeout_ms: ?u64 = if (root.getInt(args, "timeout")) |t| @as(u64, @intCast(t)) else null;

        const result = manager.waitForBatch(batch_id, timeout_ms) orelse {
            return ToolResult.fail("Batch not found or wait timed out");
        };

        // Format aggregated results
        var output: std.ArrayListUnmanaged(u8) = .empty;
        errdefer output.deinit(allocator);

        try output.writer(allocator).print("Batch {} completed: {}/{} tasks succeeded in {}ms\n", .{
            batch_id,
            result.completed_count,
            result.tasks.len,
            result.total_duration_ms,
        });

        for (result.tasks) |task_result| {
            const status_str: []const u8 = switch (task_result.status) {
                .completed => "completed",
                .failed => "failed",
                .running => "running",
            };
            try output.writer(allocator).print("  [{s}] {s}: ", .{ status_str, task_result.label });
            if (task_result.result) |res| {
                // Truncate long results
                if (res.len > 200) {
                    try output.writer(allocator).print("{s}...\n", .{res[0..200]});
                } else {
                    try output.writer(allocator).print("{s}\n", .{res});
                }
            } else if (task_result.error_msg) |err| {
                try output.writer(allocator).print("ERROR: {s}\n", .{err});
            } else {
                try output.writer(allocator).print("(no result)\n", .{});
            }
        }

        return ToolResult.ok(try output.toOwnedSlice(allocator));
    }
};

/// GetBatchStatusTool — check the status of a batch without waiting.
pub const GetBatchStatusTool = struct {
    manager: ?*SubagentManager = null,

    pub const tool_name = "batch_status";
    pub const tool_description = "Get the status of a batch (completed/total tasks) without waiting.";
    pub const tool_params =
        \\{"type":"object","properties":{"batch_id":{"type":"number","description":"The batch ID to check"}},"required":["batch_id"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *GetBatchStatusTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *GetBatchStatusTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const manager = self.manager orelse
            return ToolResult.fail("BatchStatus tool not connected to SubagentManager");

        const batch_id_int = root.getInt(args, "batch_id") orelse
            return ToolResult.fail("Missing 'batch_id' parameter");

        const batch_id = @as(u64, @intCast(batch_id_int));

        const completed = manager.getBatchStatus(batch_id) orelse {
            return ToolResult.fail("Batch not found");
        };

        const total = manager.getBatchSize(batch_id) orelse {
            return ToolResult.fail("Batch not found");
        };

        const is_complete = manager.isBatchComplete(batch_id);
        const status_str: []const u8 = if (is_complete) "completed" else "running";

        const msg = std.fmt.allocPrint(
            allocator,
            "Batch {}: {}/{} tasks ({s})",
            .{ batch_id, completed, total, status_str },
        ) catch return ToolResult.ok("Status retrieved");

        return ToolResult.ok(msg);
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "spawn tool name" {
    var st = SpawnTool{};
    const t = st.tool();
    try std.testing.expectEqualStrings("spawn", t.name());
}

test "spawn tool description" {
    var st = SpawnTool{};
    const t = st.tool();
    try std.testing.expect(t.description().len > 0);
}

test "spawn tool schema has task" {
    var st = SpawnTool{};
    const t = st.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "task") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "label") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "required") != null);
}

test "spawn missing task parameter" {
    var st = SpawnTool{};
    const t = st.tool();
    const parsed = try root.parseTestArgs("{\"label\": \"test\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "task") != null);
}

test "spawn empty task rejected" {
    var st = SpawnTool{};
    const t = st.tool();
    const parsed = try root.parseTestArgs("{\"task\": \"  \"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "empty") != null);
}

test "spawn without manager fails" {
    var st = SpawnTool{};
    const t = st.tool();
    const parsed = try root.parseTestArgs("{\"task\": \"do something\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "SubagentManager") != null);
}

test "spawn empty JSON rejected" {
    var st = SpawnTool{};
    const t = st.tool();
    const parsed = try root.parseTestArgs("{}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "spawn_batch tool schema has tasks and wait options" {
    var sbt = SpawnBatchTool{};
    const t = sbt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "tasks") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "wait") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "timeout") != null);
}

test "spawn_batch without manager fails" {
    var sbt = SpawnBatchTool{};
    const t = sbt.tool();
    const parsed = try root.parseTestArgs("{\"tasks\":[{\"task\":\"first\"}]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "SubagentManager") != null);
}

test "spawn_batch rejects empty task list" {
    const cfg = @import("../config.zig").Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var manager = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer manager.deinit();

    var sbt = SpawnBatchTool{ .manager = &manager };
    const t = sbt.tool();
    const parsed = try root.parseTestArgs("{\"tasks\":[]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "must not be empty") != null);
}

test "wait_for_batch without manager fails" {
    var wft = WaitForBatchTool{};
    const t = wft.tool();
    const parsed = try root.parseTestArgs("{\"batch_id\":1}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "SubagentManager") != null);
}

test "batch_status without manager fails" {
    var bst = GetBatchStatusTool{};
    const t = bst.tool();
    const parsed = try root.parseTestArgs("{\"batch_id\":1}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.error_msg.?, "SubagentManager") != null);
}
