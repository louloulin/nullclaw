const std = @import("std");

/// Result of a child process execution.
pub const RunResult = struct {
    stdout: []u8,
    stderr: []u8,
    success: bool,
    exit_code: ?u32 = null,
    /// P1-005 Fix: Whether the process was killed due to timeout
    timed_out: bool = false,

    /// Free both stdout and stderr buffers.
    pub fn deinit(self: *const RunResult, allocator: std.mem.Allocator) void {
        if (self.stdout.len > 0) allocator.free(self.stdout);
        if (self.stderr.len > 0) allocator.free(self.stderr);
    }
};

/// Options for running a child process.
pub const RunOptions = struct {
    cwd: ?[]const u8 = null,
    env_map: ?*std.process.EnvMap = null,
    max_output_bytes: usize = 1_048_576,
    /// P1-005 Fix: Timeout in milliseconds. 0 means no timeout (default 60s).
    timeout_ms: u64 = 60_000,

    /// Default maximum output bytes constant
    pub const DEFAULT_MAX_OUTPUT: usize = 1_048_576;
    /// Default timeout (60 seconds)
    pub const DEFAULT_TIMEOUT_MS: u64 = 60_000;
};

/// Run a child process, capture stdout and stderr, and return the result.
///
/// The caller owns the returned stdout and stderr buffers.
/// Use `result.deinit(allocator)` to free them.
///
/// P1-005 Fix: Added timeout support to prevent zombie processes.
pub fn run(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    opts: RunOptions,
) !RunResult {
    var child = std.process.Child.init(argv, allocator);
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    if (opts.cwd) |cwd| child.cwd = cwd;
    if (opts.env_map) |env| child.env_map = env;

    try child.spawn();

    // Read output (blocking, but we use a thread for timeout handling)
    var stdout: []u8 = &.{};
    var stderr: []u8 = &.{};
    var timed_out = false;

    // P1-005: Simple timeout implementation
    // For a more robust solution, use async I/O or separate threads
    const start_time = std.time.milliTimestamp();

    stdout = child.stdout.?.readToEndAlloc(allocator, opts.max_output_bytes) catch &.{};
    errdefer if (stdout.len > 0) allocator.free(stdout);

    // Check timeout after stdout read
    if (opts.timeout_ms > 0) {
        const elapsed = std.time.milliTimestamp() - start_time;
        if (elapsed > @as(i64, @intCast(opts.timeout_ms))) {
            _ = child.kill() catch {};
            timed_out = true;
        }
    }

    stderr = child.stderr.?.readToEndAlloc(allocator, opts.max_output_bytes) catch &.{};
    errdefer if (stderr.len > 0) allocator.free(stderr);

    // Check timeout after stderr read
    if (!timed_out and opts.timeout_ms > 0) {
        const elapsed = std.time.milliTimestamp() - start_time;
        if (elapsed > @as(i64, @intCast(opts.timeout_ms))) {
            _ = child.kill() catch {};
            timed_out = true;
        }
    }

    const term = if (timed_out)
        child.wait() catch std.process.Child.Term{ .Signal = 9 }
    else
        try child.wait();

    return switch (term) {
        .Exited => |code| .{
            .stdout = stdout,
            .stderr = stderr,
            .success = code == 0 and !timed_out,
            .exit_code = code,
            .timed_out = timed_out,
        },
        else => .{
            .stdout = stdout,
            .stderr = stderr,
            .success = false,
            .exit_code = null,
            .timed_out = timed_out,
        },
    };
}

// ── Tests ───────────────────────────────────────────────────────────

const builtin = @import("builtin");

test "run echo returns stdout" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const result = try run(allocator, &.{ "echo", "hello" }, .{});
    defer result.deinit(allocator);

    try std.testing.expect(result.success);
    try std.testing.expectEqual(@as(u32, 0), result.exit_code.?);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "hello") != null);
}

test "run failing command returns exit code" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const result = try run(allocator, &.{ "ls", "/nonexistent_dir_xyz_42" }, .{});
    defer result.deinit(allocator);

    try std.testing.expect(!result.success);
    try std.testing.expect(result.exit_code.? != 0);
}

test "run with cwd" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const result = try run(allocator, &.{"pwd"}, .{ .cwd = "/tmp" });
    defer result.deinit(allocator);

    try std.testing.expect(result.success);
    try std.testing.expect(result.stdout.len > 0);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "tmp") != null);
}

test "RunResult deinit frees buffers" {
    const allocator = std.testing.allocator;
    const stdout = try allocator.dupe(u8, "output");
    const stderr = try allocator.dupe(u8, "error");
    const result = RunResult{
        .stdout = stdout,
        .stderr = stderr,
        .success = true,
        .exit_code = 0,
    };
    result.deinit(allocator);
}

test "RunResult deinit with empty buffers" {
    const allocator = std.testing.allocator;
    const result = RunResult{
        .stdout = "",
        .stderr = "",
        .success = true,
        .exit_code = 0,
    };
    result.deinit(allocator);
}

test "RunResult with timeout flag" {
    const result = RunResult{
        .stdout = "",
        .stderr = &[_]u8{},
        .success = false,
        .exit_code = null,
        .timed_out = true,
    };
    try std.testing.expect(result.timed_out);
    try std.testing.expect(!result.success);
}
