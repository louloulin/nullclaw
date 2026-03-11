const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const isPathSafe = @import("path_security.zig").isPathSafe;

/// Plan writer tool - creates and updates plan files following pi-mono philosophy.
/// Plans are written to files instead of being stored in internal state.
pub const PlanWriterTool = struct {
    workspace_dir: []const u8,

    pub const tool_name = "plan_write";
    pub const tool_description = "Write a structured plan to a markdown file (e.g., PLAN.md). Plans are version-controlled artifacts, not internal state.";
    pub const tool_params =
        \\{"type":"object","properties":{"path":{"type":"string","description":"Relative path to the plan file (e.g., 'PLAN.md', 'plans/feature-x.md')"},"title":{"type":"string","description":"Plan title"},"steps":{"type":"array","items":{"type":"string"},"description":"List of plan steps"},"status":{"type":"string","enum":["draft","in-progress","complete"],"description":"Plan status"},"context":{"type":"string","description":"Optional context or background information"}},"required":["path","title","steps"]}
    ;

    const vtable = root.ToolVTable(@This());

    pub fn tool(self: *PlanWriterTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *PlanWriterTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const path = root.getString(args, "path") orelse
            return ToolResult.fail("Missing 'path' parameter");

        const title = root.getString(args, "title") orelse
            return ToolResult.fail("Missing 'title' parameter");

        const steps_val = root.getValue(args, "steps") orelse
            return ToolResult.fail("Missing 'steps' parameter");

        // Validate steps is an array
        if (steps_val != .array)
            return ToolResult.fail("'steps' must be an array");

        const steps_arr = steps_val.array;

        // Get optional parameters
        const status = root.getString(args, "status") orelse "draft";
        const context = root.getString(args, "context");

        // Validate path safety
        if (!isPathSafe(path))
            return ToolResult.fail("Path not allowed: contains traversal or absolute path");

        const full_path = try std.fs.path.join(allocator, &.{ self.workspace_dir, path });
        defer allocator.free(full_path);

        // Build plan content
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        defer buf.deinit(allocator);
        const w = buf.writer(allocator);

        // Title
        try w.print("# {s}\n\n", .{title});

        // Metadata
        try w.print("**Status**: {s}\n\n", .{status});

        // Context section
        if (context) |ctx| {
            try w.print("## Context\n\n{s}\n\n", .{ctx});
        }

        // Steps section
        try w.writeAll("## Plan Steps\n\n");
        for (steps_arr.items, 0..) |step, i| {
            if (step != .string) {
                return ToolResult.fail("All items in 'steps' must be strings");
            }
            try w.print("{}\\. {s}\n", .{i + 1, step.string});
        }
        try w.writeAll("\n");

        // Footer
        const timestamp = std.time.timestamp();
        try w.print("---\n*Created: {d}*\n", .{timestamp});

        // Ensure parent directory exists
        if (std.fs.path.dirname(full_path)) |parent| {
            std.fs.cwd().makePath(parent) catch |e| {
                const msg = try std.fmt.allocPrint(allocator, "Failed to create directory: {}", .{e});
                return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
            };
        }

        // Write plan file
        const file = std.fs.createFileAbsolute(full_path, .{}) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to create plan file: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };
        defer file.close();

        file.writeAll(buf.items) catch |err| {
            const msg = try std.fmt.allocPrint(allocator, "Failed to write plan: {}", .{err});
            return ToolResult{ .success = false, .output = "", .error_msg = msg, .owned = true };
        };

        const msg = try std.fmt.allocPrint(allocator, "Plan written to {s} ({d} steps, status: {s})", .{ path, steps_arr.items.len, status });
        return ToolResult{ .success = true, .output = msg, .owned = true };
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "plan_write tool name" {
    var pt = PlanWriterTool{ .workspace_dir = "/tmp" };
    const t = pt.tool();
    try std.testing.expectEqualStrings("plan_write", t.name());
}

test "plan_write tool schema" {
    var pt = PlanWriterTool{ .workspace_dir = "/tmp" };
    const t = pt.tool();
    const schema = t.parametersJson();
    try std.testing.expect(std.mem.indexOf(u8, schema, "path") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "title") != null);
    try std.testing.expect(std.mem.indexOf(u8, schema, "steps") != null);
}

test "plan_write creates plan file" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();
    const ws_path = try tmp_dir.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(ws_path);

    var pt = PlanWriterTool{ .workspace_dir = ws_path };
    const t = pt.tool();
    const parsed = try root.parseTestArgs("{\"path\": \"PLAN.md\", \"title\": \"Test Plan\", \"steps\": [\"Step 1\", \"Step 2\"]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    defer if (result.error_msg) |e| std.testing.allocator.free(e);

    try std.testing.expect(result.success);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "2 steps") != null);

    // Verify file contents
    const content = try tmp_dir.dir.readFileAlloc(std.testing.allocator, "PLAN.md", 4096);
    defer std.testing.allocator.free(content);
    try std.testing.expect(std.mem.indexOf(u8, content, "# Test Plan") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "1\\. Step 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "2\\. Step 2") != null);
}

test "plan_write includes context when provided" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();
    const ws_path = try tmp_dir.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(ws_path);

    var pt = PlanWriterTool{ .workspace_dir = ws_path };
    const t = pt.tool();
    const parsed = try root.parseTestArgs("{\"path\": \"PLAN.md\", \"title\": \"Test\", \"steps\": [\"Step 1\"], \"context\": \"Background info\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    defer if (result.error_msg) |e| std.testing.allocator.free(e);

    try std.testing.expect(result.success);

    const content = try tmp_dir.dir.readFileAlloc(std.testing.allocator, "PLAN.md", 4096);
    defer std.testing.allocator.free(content);
    try std.testing.expect(std.mem.indexOf(u8, content, "## Context") != null);
    try std.testing.expect(std.mem.indexOf(u8, content, "Background info") != null);
}

test "plan_write creates parent directories" {
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();
    const ws_path = try tmp_dir.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(ws_path);

    var pt = PlanWriterTool{ .workspace_dir = ws_path };
    const t = pt.tool();
    const parsed = try root.parseTestArgs("{\"path\": \"plans/feature/PLAN.md\", \"title\": \"Test\", \"steps\": [\"Step 1\"]}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    defer if (result.output.len > 0) std.testing.allocator.free(result.output);
    defer if (result.error_msg) |e| std.testing.allocator.free(e);

    try std.testing.expect(result.success);
}

test "plan_write blocks path traversal" {
    var pt = PlanWriterTool{ .workspace_dir = "/tmp/workspace" };
    const t = pt.tool();
    const parsed = try root.parseTestArgs("{\"path\": \"../../etc/PLAN.md\", \"title\": \"Bad\", \"steps\": []}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}

test "plan_write validates steps is array" {
    var pt = PlanWriterTool{ .workspace_dir = "/tmp" };
    const t = pt.tool();
    const parsed = try root.parseTestArgs("{\"path\": \"PLAN.md\", \"title\": \"Bad\", \"steps\": \"not-an-array\"}");
    defer parsed.deinit();
    const result = try t.execute(std.testing.allocator, parsed.value.object);
    try std.testing.expect(!result.success);
}
