//! SubagentManager — background task execution via isolated agent instances.
//!
//! Spawns subagents in separate OS threads with restricted tool sets
//! (no message, spawn, delegate — to prevent infinite loops).
//! Task results are routed via the event bus as system InboundMessages.
//!
//! ## Parallel Execution & Result Aggregation
//!
//! The manager supports spawning multiple subagents in parallel and aggregating
//! their results when all complete. This is useful for parallel task execution
//! where a single request is split into multiple independent sub-tasks.
//!
//! ```zig
//! // Spawn parallel batch
//! const batch_id = try mgr.spawnBatch(&.{
//!     .{ task = "Analyze file A", label = "analyzer-a" },
//!     .{ task = "Analyze file B", label = "analyzer-b" },
//!     .{ task = "Analyze file C", label = "analyzer-c" },
//! }, "channel", "chat123");
//!
//! // Wait for all to complete and get aggregated results
//! if (mgr.waitForBatch(batch_id)) |results| {
//!     // Process aggregated results
//! }
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const bus_mod = @import("bus.zig");
const config_mod = @import("config.zig");
const providers = @import("providers/root.zig");

const log = std.log.scoped(.subagent);

// ── Task types ──────────────────────────────────────────────────

pub const TaskStatus = enum {
    running,
    completed,
    failed,
};

pub const TaskState = struct {
    status: TaskStatus,
    label: []const u8,
    result: ?[]const u8 = null,
    error_msg: ?[]const u8 = null,
    started_at: i64,
    completed_at: ?i64 = null,
    thread: ?std.Thread = null,
    batch_id: ?u64 = null, // Track which batch this task belongs to
};

pub const SubagentConfig = struct {
    max_iterations: u32 = 15,
    max_concurrent: u32 = 4,
};

/// A single task in a batch
pub const BatchTask = struct {
    task: []const u8,
    label: []const u8,
};

/// Result from a single task in a batch
pub const BatchTaskResult = struct {
    task_id: u64,
    label: []const u8,
    owns_label: bool = false,
    status: TaskStatus,
    result: ?[]const u8,
    error_msg: ?[]const u8,
};

/// Aggregated results from a batch
pub const BatchResult = struct {
    batch_id: u64,
    tasks: []BatchTaskResult,
    completed_count: u32,
    failed_count: u32,
    total_duration_ms: u64,
};

/// Batch state for tracking parallel execution
const BatchState = struct {
    id: u64,
    task_ids: []u64,
    completed_count: u32,
    started_at: i64,
    completed_at: ?i64 = null,
    results: []BatchTaskResult,
    allocator: Allocator,
};

/// Aggregation callback type
pub const AggregationCallback = fn (*BatchResult, ?[]const u8) void;

// ── ThreadContext — passed to each spawned thread ────────────────

const ThreadContext = struct {
    manager: *SubagentManager,
    task_id: u64,
    task: []const u8,
    label: []const u8,
    origin_channel: []const u8,
    origin_chat_id: []const u8,
};

// ── SubagentManager ─────────────────────────────────────────────

pub const SubagentManager = struct {
    allocator: Allocator,
    tasks: std.AutoHashMapUnmanaged(u64, *TaskState),
    next_id: u64,
    mutex: std.Thread.Mutex,
    config: SubagentConfig,
    bus: ?*bus_mod.Bus,

    // Batch tracking for parallel execution
    batches: std.AutoHashMapUnmanaged(u64, *BatchState),
    next_batch_id: u64,
    batch_mutex: std.Thread.Mutex,

    // Context needed for creating providers in subagent threads
    api_key: ?[]const u8,
    default_provider: []const u8,
    default_model: ?[]const u8,
    workspace_dir: []const u8,
    agents: []const config_mod.NamedAgentConfig,
    http_enabled: bool,

    pub fn init(
        allocator: Allocator,
        cfg: *const config_mod.Config,
        bus: ?*bus_mod.Bus,
        subagent_config: SubagentConfig,
    ) SubagentManager {
        return .{
            .allocator = allocator,
            .tasks = .{},
            .next_id = 1,
            .mutex = .{},
            .config = subagent_config,
            .bus = bus,
            .batches = .{},
            .next_batch_id = 1,
            .batch_mutex = .{},
            .api_key = cfg.defaultProviderKey(),
            .default_provider = cfg.default_provider,
            .default_model = cfg.default_model,
            .workspace_dir = cfg.workspace_dir,
            .agents = cfg.agents,
            .http_enabled = cfg.http_request.enabled,
        };
    }

    pub fn deinit(self: *SubagentManager) void {
        // Join all running threads and free task states
        var it = self.tasks.iterator();
        while (it.next()) |entry| {
            const state = entry.value_ptr.*;
            if (state.thread) |thread| {
                thread.join();
            }
            if (state.result) |r| self.allocator.free(r);
            if (state.error_msg) |e| self.allocator.free(e);
            self.allocator.free(state.label);
            self.allocator.destroy(state);
        }
        self.tasks.deinit(self.allocator);

        // Clean up batches
        var batch_it = self.batches.iterator();
        while (batch_it.next()) |entry| {
            self.destroyBatchState(entry.value_ptr.*);
        }
        self.batches.deinit(self.allocator);
    }

    /// Spawn a background subagent. Returns task_id immediately.
    pub fn spawn(
        self: *SubagentManager,
        task: []const u8,
        label: []const u8,
        origin_channel: []const u8,
        origin_chat_id: []const u8,
    ) !u64 {
        return try self.spawnInternal(task, label, origin_channel, origin_chat_id, null);
    }

    /// Spawn multiple subagents in parallel as a batch. Returns batch_id.
    /// All tasks in the batch run concurrently (up to max_concurrent limit).
    /// Use waitForBatch() to get aggregated results when all complete.
    pub fn spawnBatch(
        self: *SubagentManager,
        tasks: []const BatchTask,
        origin_channel: []const u8,
        origin_chat_id: []const u8,
    ) !u64 {
        if (tasks.len == 0) return error.EmptyBatch;

        // Reject the whole batch up front so we do not partially spawn on the
        // common concurrency-limit failure path.
        self.mutex.lock();
        const running_count = self.getRunningCountLocked();
        self.mutex.unlock();
        if (@as(usize, running_count) + tasks.len > @as(usize, self.config.max_concurrent)) {
            return error.TooManyConcurrentSubagents;
        }

        self.batch_mutex.lock();
        const new_batch_id = self.next_batch_id;
        self.next_batch_id += 1;
        self.batch_mutex.unlock();

        const task_ids = try self.allocator.alloc(u64, tasks.len);
        errdefer self.allocator.free(task_ids);
        @memset(task_ids, 0);

        const results = try self.allocator.alloc(BatchTaskResult, tasks.len);
        errdefer self.allocator.free(results);
        for (results) |*res| {
            res.* = .{
                .task_id = 0,
                .label = "",
                .owns_label = false,
                .status = .running,
                .result = null,
                .error_msg = null,
            };
        }

        const batch = try self.allocator.create(BatchState);
        errdefer self.allocator.destroy(batch);
        batch.* = .{
            .id = new_batch_id,
            .task_ids = task_ids,
            .completed_count = 0,
            .started_at = std.time.milliTimestamp(),
            .results = results,
            .allocator = self.allocator,
        };

        try self.batches.put(self.allocator, new_batch_id, batch);
        errdefer {
            _ = self.batches.remove(new_batch_id);
            self.destroyBatchState(batch);
        }

        // Spawn all tasks in parallel
        for (tasks, 0..) |batch_task, i| {
            const task_id = try self.spawnInternal(
                batch_task.task,
                batch_task.label,
                origin_channel,
                origin_chat_id,
                new_batch_id,
            );
            batch.task_ids[i] = task_id;
        }

        return new_batch_id;
    }

    /// Internal spawn that optionally assigns a batch_id
    fn spawnInternal(
        self: *SubagentManager,
        task: []const u8,
        label: []const u8,
        origin_channel: []const u8,
        origin_chat_id: []const u8,
        batch_id: ?u64,
    ) !u64 {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.getRunningCountLocked() >= self.config.max_concurrent)
            return error.TooManyConcurrentSubagents;

        const task_id = self.next_id;
        self.next_id += 1;

        const state = try self.allocator.create(TaskState);
        state.* = .{
            .status = .running,
            .label = try self.allocator.dupe(u8, label),
            .started_at = std.time.milliTimestamp(),
            .batch_id = batch_id,
        };

        try self.tasks.put(self.allocator, task_id, state);

        // Build thread context
        const ctx = try self.allocator.create(ThreadContext);
        ctx.* = .{
            .manager = self,
            .task_id = task_id,
            .task = try self.allocator.dupe(u8, task),
            .label = try self.allocator.dupe(u8, label),
            .origin_channel = try self.allocator.dupe(u8, origin_channel),
            .origin_chat_id = try self.allocator.dupe(u8, origin_chat_id),
        };

        state.thread = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, subagentThreadFn, .{ctx});

        return task_id;
    }

    /// Wait for all tasks in a batch to complete. Returns aggregated results.
    /// Blocks until all tasks in the batch are done.
    pub fn waitForBatch(self: *SubagentManager, batch_id: u64, timeout_ms: ?u64) ?BatchResult {
        const start_time = std.time.milliTimestamp();
        const timeout = timeout_ms orelse 300000; // 5 minute default timeout

        while (true) {
            // Check if batch exists
            self.batch_mutex.lock();
            const batch = self.batches.get(batch_id) orelse {
                self.batch_mutex.unlock();
                return null;
            };

            // Check if all tasks completed
            if (batch.completed_count == batch.task_ids.len) {
                // Count completed vs failed
                var completed: u32 = 0;
                var failed: u32 = 0;
                for (batch.results) |res| {
                    if (res.status == .completed) completed += 1;
                    if (res.status == .failed) failed += 1;
                }

                // Build the result
                const result = BatchResult{
                    .batch_id = batch_id,
                    .tasks = batch.results,
                    .completed_count = completed,
                    .failed_count = failed,
                    .total_duration_ms = @intCast(std.time.milliTimestamp() - batch.started_at),
                };
                self.batch_mutex.unlock();
                return result;
            }
            self.batch_mutex.unlock();

            // Check timeout
            if (std.time.milliTimestamp() - start_time > @as(i64, @intCast(timeout))) {
                return null;
            }

            // Sleep briefly before checking again
            std.Thread.sleep(50 * std.time.ns_per_ms);
        }
    }

    /// Get batch status without blocking. Returns number of completed tasks.
    pub fn getBatchStatus(self: *SubagentManager, batch_id: u64) ?u32 {
        self.batch_mutex.lock();
        defer self.batch_mutex.unlock();
        const batch = self.batches.get(batch_id) orelse return null;
        return batch.completed_count;
    }

    /// Get the total number of tasks in a batch.
    pub fn getBatchSize(self: *SubagentManager, batch_id: u64) ?u32 {
        self.batch_mutex.lock();
        defer self.batch_mutex.unlock();
        const batch = self.batches.get(batch_id) orelse return null;
        return @intCast(batch.task_ids.len);
    }

    /// Check if a batch is complete
    pub fn isBatchComplete(self: *SubagentManager, batch_id: u64) bool {
        self.batch_mutex.lock();
        defer self.batch_mutex.unlock();
        const batch = self.batches.get(batch_id) orelse return false;
        return batch.completed_count == batch.task_ids.len;
    }

    /// Get running count for a specific batch
    pub fn getBatchRunningCount(self: *SubagentManager, batch_id: u64) u32 {
        self.batch_mutex.lock();
        defer self.batch_mutex.unlock();
        const batch = self.batches.get(batch_id) orelse return 0;
        return @intCast(batch.task_ids.len - batch.completed_count);
    }

    pub fn getTaskStatus(self: *SubagentManager, task_id: u64) ?TaskStatus {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.tasks.get(task_id)) |state| {
            return state.status;
        }
        return null;
    }

    pub fn getTaskResult(self: *SubagentManager, task_id: u64) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.tasks.get(task_id)) |state| {
            return state.result;
        }
        return null;
    }

    pub fn getRunningCount(self: *SubagentManager) u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.getRunningCountLocked();
    }

    fn getRunningCountLocked(self: *SubagentManager) u32 {
        var count: u32 = 0;
        var it = self.tasks.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.*.status == .running) count += 1;
        }
        return count;
    }

    fn destroyBatchState(self: *SubagentManager, batch: *BatchState) void {
        self.allocator.free(batch.task_ids);
        for (batch.results) |*res| {
            if (res.result) |r| self.allocator.free(r);
            if (res.error_msg) |e| self.allocator.free(e);
            if (res.owns_label) self.allocator.free(res.label);
        }
        self.allocator.free(batch.results);
        self.allocator.destroy(batch);
    }

    /// Mark a task as completed or failed. Thread-safe.
    /// If the task is part of a batch, also update batch results.
    fn completeTask(self: *SubagentManager, task_id: u64, result: ?[]const u8, err_msg: ?[]const u8) void {
        // Dupe result/error into manager's allocator (source may be arena-backed)
        const did_fail = err_msg != null;
        const owned_result = if (result) |r| self.allocator.dupe(u8, r) catch null else null;
        const owned_err = if (err_msg) |e| self.allocator.dupe(u8, e) catch null else null;

        var label: []const u8 = "subagent";
        var batch_id: ?u64 = null;
        {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.tasks.get(task_id)) |state| {
                state.status = if (did_fail) .failed else .completed;
                state.result = owned_result;
                state.error_msg = owned_err;
                state.completed_at = std.time.milliTimestamp();
                label = state.label;
                batch_id = state.batch_id;
            }
        }

        // Update batch results if this task is part of a batch
        if (batch_id) |bid| {
            self.batch_mutex.lock();
            if (self.batches.get(bid)) |batch| {
                // Find the index for this task
                for (batch.task_ids, 0..) |tid, i| {
                    if (tid == task_id) {
                        const label_copy = self.allocator.dupe(u8, label) catch null;
                        const batch_result = if (result) |r| self.allocator.dupe(u8, r) catch null else null;
                        const batch_error = if (err_msg) |e| self.allocator.dupe(u8, e) catch null else null;

                        if (batch.results[i].result) |existing| self.allocator.free(existing);
                        if (batch.results[i].error_msg) |existing| self.allocator.free(existing);
                        if (batch.results[i].owns_label) self.allocator.free(batch.results[i].label);

                        batch.results[i] = .{
                            .task_id = task_id,
                            .label = label_copy orelse label,
                            .owns_label = label_copy != null,
                            .status = if (did_fail) .failed else .completed,
                            .result = batch_result,
                            .error_msg = batch_error,
                        };
                        batch.completed_count += 1;

                        // Check if batch is complete
                        if (batch.completed_count == batch.task_ids.len) {
                            batch.completed_at = std.time.milliTimestamp();
                            log.info("Batch {} completed with {} tasks", .{ bid, batch.task_ids.len });
                        }
                        break;
                    }
                }
            }
            self.batch_mutex.unlock();
        }

        // Route result via bus (outside lock)
        if (self.bus) |b| {
            const content = if (result) |r|
                std.fmt.allocPrint(self.allocator, "[Subagent '{s}' completed]\n{s}", .{ label, r }) catch return
            else if (err_msg) |e|
                std.fmt.allocPrint(self.allocator, "[Subagent '{s}' failed]\n{s}", .{ label, e }) catch return
            else
                std.fmt.allocPrint(self.allocator, "[Subagent '{s}' finished]", .{label}) catch return;

            const msg = bus_mod.makeInbound(
                self.allocator,
                "system",
                "subagent",
                "agent",
                content,
                "system:subagent",
            ) catch {
                self.allocator.free(content);
                return;
            };
            self.allocator.free(content);

            b.publishInbound(msg) catch |err| {
                log.err("subagent: failed to publish result to bus: {}", .{err});
            };
        }
    }
};

// ── Thread function ─────────────────────────────────────────────

fn subagentThreadFn(ctx: *ThreadContext) void {
    defer {
        ctx.manager.allocator.free(ctx.task);
        ctx.manager.allocator.free(ctx.label);
        ctx.manager.allocator.free(ctx.origin_channel);
        ctx.manager.allocator.free(ctx.origin_chat_id);
        ctx.manager.allocator.destroy(ctx);
    }

    // Use the legacy complete path — simple, works with any provider,
    // no need to replicate the full ProviderHolder pattern.
    // Build a config-like struct for providers.completeWithSystem().
    const system_prompt = "You are a background subagent. Complete the assigned task concisely and accurately. You have no access to interactive tools — focus on reasoning and analysis.";

    var cfg_arena = std.heap.ArenaAllocator.init(ctx.manager.allocator);
    defer cfg_arena.deinit();

    // Build a config-like struct that providers.completeWithSystem() accepts
    const cfg = .{
        .api_key = ctx.manager.api_key,
        .default_provider = ctx.manager.default_provider,
        .default_model = ctx.manager.default_model,
        .temperature = @as(f64, 0.7),
        .max_tokens = @as(?u64, null),
    };

    const result = providers.completeWithSystem(
        cfg_arena.allocator(),
        &cfg,
        system_prompt,
        ctx.task,
    ) catch |err| {
        ctx.manager.completeTask(ctx.task_id, null, @errorName(err));
        return;
    };

    ctx.manager.completeTask(ctx.task_id, result, null);
}

// ── Tests ───────────────────────────────────────────────────────

test "SubagentManager init and deinit" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();
    try std.testing.expectEqual(@as(u64, 1), mgr.next_id);
    try std.testing.expect(mgr.bus == null);
}

test "SubagentConfig defaults" {
    const sc = SubagentConfig{};
    try std.testing.expectEqual(@as(u32, 15), sc.max_iterations);
    try std.testing.expectEqual(@as(u32, 4), sc.max_concurrent);
}

test "TaskStatus enum values" {
    try std.testing.expect(@intFromEnum(TaskStatus.running) != @intFromEnum(TaskStatus.completed));
    try std.testing.expect(@intFromEnum(TaskStatus.completed) != @intFromEnum(TaskStatus.failed));
}

test "TaskState initial defaults" {
    const state = TaskState{
        .status = .running,
        .label = "test",
        .started_at = 0,
    };
    try std.testing.expect(state.result == null);
    try std.testing.expect(state.error_msg == null);
    try std.testing.expect(state.completed_at == null);
    try std.testing.expect(state.thread == null);
}

test "SubagentManager getRunningCount empty" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();
    try std.testing.expectEqual(@as(u32, 0), mgr.getRunningCount());
}

test "SubagentManager getTaskStatus unknown id" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();
    try std.testing.expect(mgr.getTaskStatus(999) == null);
}

test "SubagentManager getTaskResult unknown id" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();
    try std.testing.expect(mgr.getTaskResult(999) == null);
}

test "SubagentManager completeTask updates state" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();

    // Manually insert a task state to test completeTask
    const state = try std.testing.allocator.create(TaskState);
    state.* = .{
        .status = .running,
        .label = try std.testing.allocator.dupe(u8, "test-task"),
        .started_at = std.time.milliTimestamp(),
    };
    try mgr.tasks.put(std.testing.allocator, 1, state);

    mgr.completeTask(1, "done!", null);

    try std.testing.expectEqual(TaskStatus.completed, mgr.getTaskStatus(1).?);
    try std.testing.expectEqualStrings("done!", mgr.getTaskResult(1).?);
}

test "SubagentManager completeTask with error" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();

    const state = try std.testing.allocator.create(TaskState);
    state.* = .{
        .status = .running,
        .label = try std.testing.allocator.dupe(u8, "fail-task"),
        .started_at = std.time.milliTimestamp(),
    };
    try mgr.tasks.put(std.testing.allocator, 1, state);

    mgr.completeTask(1, null, "timeout");

    try std.testing.expectEqual(TaskStatus.failed, mgr.getTaskStatus(1).?);
    try std.testing.expect(mgr.getTaskResult(1) == null);
}

test "SubagentManager completeTask routes via bus" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var bus = bus_mod.Bus.init();
    defer bus.close();

    var mgr = SubagentManager.init(std.testing.allocator, &cfg, &bus, .{});
    defer mgr.deinit();

    const state = try std.testing.allocator.create(TaskState);
    state.* = .{
        .status = .running,
        .label = try std.testing.allocator.dupe(u8, "bus-task"),
        .started_at = std.time.milliTimestamp(),
    };
    try mgr.tasks.put(std.testing.allocator, 1, state);

    mgr.completeTask(1, "result text", null);

    // Check bus received the message — verify depth increased
    try std.testing.expect(bus.inboundDepth() > 0);

    // Drain the bus to avoid memory leak
    bus.close();
    if (bus.consumeInbound()) |msg| {
        msg.deinit(std.testing.allocator);
    }
}

test "SubagentManager spawnBatch rejects oversized batch before spawning" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{
        .max_concurrent = 1,
    });
    defer mgr.deinit();

    const batch_tasks = [_]BatchTask{
        .{ .task = "one", .label = "task-one" },
        .{ .task = "two", .label = "task-two" },
    };

    try std.testing.expectError(
        error.TooManyConcurrentSubagents,
        mgr.spawnBatch(&batch_tasks, "system", "agent"),
    );
    try std.testing.expectEqual(@as(u32, 0), mgr.getRunningCount());
    try std.testing.expectEqual(@as(usize, 0), mgr.batches.count());
}

test "SubagentManager completeTask aggregates batch results without aliasing task storage" {
    const cfg = config_mod.Config{
        .workspace_dir = "/tmp/yc",
        .config_path = "/tmp/yc/config.json",
        .allocator = std.testing.allocator,
    };
    var mgr = SubagentManager.init(std.testing.allocator, &cfg, null, .{});
    defer mgr.deinit();

    const batch = try std.testing.allocator.create(BatchState);
    batch.* = .{
        .id = 1,
        .task_ids = try std.testing.allocator.alloc(u64, 2),
        .completed_count = 0,
        .started_at = std.time.milliTimestamp(),
        .results = try std.testing.allocator.alloc(BatchTaskResult, 2),
        .allocator = std.testing.allocator,
    };
    batch.task_ids[0] = 1;
    batch.task_ids[1] = 2;
    for (batch.results) |*res| {
        res.* = .{
            .task_id = 0,
            .label = "",
            .owns_label = false,
            .status = .running,
            .result = null,
            .error_msg = null,
        };
    }
    try mgr.batches.put(std.testing.allocator, 1, batch);

    const state_one = try std.testing.allocator.create(TaskState);
    state_one.* = .{
        .status = .running,
        .label = try std.testing.allocator.dupe(u8, "task-one"),
        .started_at = std.time.milliTimestamp(),
        .batch_id = 1,
    };
    try mgr.tasks.put(std.testing.allocator, 1, state_one);

    const state_two = try std.testing.allocator.create(TaskState);
    state_two.* = .{
        .status = .running,
        .label = try std.testing.allocator.dupe(u8, "task-two"),
        .started_at = std.time.milliTimestamp(),
        .batch_id = 1,
    };
    try mgr.tasks.put(std.testing.allocator, 2, state_two);

    mgr.completeTask(1, "alpha", null);
    try std.testing.expectEqual(@as(u32, 1), mgr.getBatchStatus(1).?);
    try std.testing.expectEqual(@as(u32, 1), mgr.getBatchRunningCount(1));

    mgr.completeTask(2, null, "timeout");

    try std.testing.expect(mgr.isBatchComplete(1));
    const result = mgr.waitForBatch(1, 0).?;
    try std.testing.expectEqual(@as(u32, 1), result.completed_count);
    try std.testing.expectEqual(@as(u32, 1), result.failed_count);
    try std.testing.expectEqual(@as(usize, 2), result.tasks.len);

    try std.testing.expectEqualStrings("task-one", result.tasks[0].label);
    try std.testing.expect(result.tasks[0].owns_label);
    try std.testing.expect(result.tasks[0].label.ptr != state_one.label.ptr);
    try std.testing.expectEqualStrings("alpha", result.tasks[0].result.?);
    try std.testing.expect(result.tasks[0].result.?.ptr != state_one.result.?.ptr);

    try std.testing.expectEqualStrings("task-two", result.tasks[1].label);
    try std.testing.expect(result.tasks[1].owns_label);
    try std.testing.expect(result.tasks[1].label.ptr != state_two.label.ptr);
    try std.testing.expectEqualStrings("timeout", result.tasks[1].error_msg.?);
    try std.testing.expect(result.tasks[1].error_msg.?.ptr != state_two.error_msg.?.ptr);
}
