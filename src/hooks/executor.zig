//! Hook Executor — executes hooks with priority-based ordering.
//!
//! HookExecutor handles synchronous and asynchronous hook execution. Hooks are
//! sorted by priority (higher first) before execution. Errors are logged but
//! don't stop other hooks from running.

const std = @import("std");
const types = @import("types.zig");
const HookName = types.HookName;
const Hook = types.Hook;
const Context = types.Context;
const registry = @import("registry.zig");
const HookRegistry = registry.HookRegistry;
const Allocator = std.mem.Allocator;

const log = std.log.scoped(.hooks);

pub const HookExecutor = struct {
    registry: *HookRegistry,
    allocator: Allocator,

    pub fn init(allocator: Allocator, reg: *HookRegistry) HookExecutor {
        return .{
            .registry = reg,
            .allocator = allocator,
        };
    }

    /// Execute all hooks for an event with priority-based ordering.
    /// Hooks are executed synchronously in order of priority (highest first).
    pub fn execute(self: *const HookExecutor, event: HookName, context: *Context) void {
        const hooks_list = self.registry.getHooks(event);
        if (hooks_list.len == 0) return;

        // Sort hooks by priority (descending)
        const sorted = sortHooksByPriority(self.allocator, hooks_list) catch |err| {
            log.warn("Failed to sort hooks for {s}: {}", .{ event.toString(), err });
            return;
        };
        defer self.allocator.free(sorted);

        for (sorted) |hook| {
            if (hook.async) {
                // Async hooks - spawn a background task
                self.executeAsync(hook, event, context);
            } else {
                // Sync hooks - execute directly
                self.executeSync(hook, event, context);
            }
        }
    }

    /// Execute a single hook synchronously.
    fn executeSync(self: *const HookExecutor, hook: Hook, event: HookName, context: *Context) void {
        hook.handler(self.allocator, event, context) catch |err| {
            log.warn("Hook {s} failed: {}", .{ event.toString(), err });
        };
    }

    /// Execute a single hook asynchronously (spawn a thread).
    fn executeAsync(self: *const HookExecutor, hook: Hook, event: HookName, context: *Context) void {
        // Clone context for async execution so detached threads never borrow caller-owned state.
        const ctx_clone = context.clone(self.allocator) catch {
            log.warn("Failed to clone context for async hook {s}", .{event.toString()});
            return;
        };

        // Spawn thread for async execution
        const thread = std.Thread.spawn(
            .{},
            asyncHookWrapper,
            .{ self.allocator, hook, event, ctx_clone },
        ) catch |err| {
            log.warn("Failed to spawn async hook thread: {}", .{err});
            {
                var ctx_mut = @constCast(&ctx_clone);
                ctx_mut.deinit();
            }
            return;
        };
        thread.detach();
    }

    /// Execute hooks and wait for all synchronous hooks to complete.
    /// Async hooks are spawned in background.
    pub fn executeAndWait(self: *const HookExecutor, event: HookName, context: *Context) void {
        const hooks_list = self.registry.getHooks(event);
        if (hooks_list.len == 0) return;

        // Sort hooks by priority (descending)
        const sorted = sortHooksByPriority(self.allocator, hooks_list) catch |err| {
            log.warn("Failed to sort hooks for {s}: {}", .{ event.toString(), err });
            return;
        };
        defer self.allocator.free(sorted);

        for (sorted) |hook| {
            if (hook.async) {
                self.executeAsync(hook, event, context);
            } else {
                self.executeSync(hook, event, context);
            }
        }
    }

    /// Execute only synchronous hooks, skip async ones.
    pub fn executeSyncOnly(self: *const HookExecutor, event: HookName, context: *Context) void {
        const hooks_list = self.registry.getHooks(event);
        if (hooks_list.len == 0) return;

        // Sort hooks by priority (descending)
        const sorted = sortHooksByPriority(self.allocator, hooks_list) catch |err| {
            log.warn("Failed to sort hooks for {s}: {}", .{ event.toString(), err });
            return;
        };
        defer self.allocator.free(sorted);

        for (sorted) |hook| {
            if (!hook.async) {
                self.executeSync(hook, event, context);
            }
        }
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Helper Functions
// ═══════════════════════════════════════════════════════════════════════════

/// Sort hooks by priority in descending order (highest priority first).
fn sortHooksByPriority(allocator: Allocator, hooks: []const Hook) ![]Hook {
    if (hooks.len == 0) return &.{};

    const sorted = try allocator.alloc(Hook, hooks.len);
    @memcpy(sorted, hooks);

    // Sort by priority descending (insertion sort for simplicity)
    var i: usize = 1;
    while (i < sorted.len) : (i += 1) {
        const current = sorted[i];
        var j: usize = i;
        while (j > 0 and sorted[j - 1].priority < current.priority) : (j -= 1) {
            sorted[j] = sorted[j - 1];
        }
        sorted[j] = current;
    }

    return sorted;
}

/// Wrapper for async hook execution in a thread.
fn asyncHookWrapper(allocator: Allocator, hook: Hook, event: HookName, context: Context) void {
    var ctx = context; // Make mutable copy
    defer ctx.deinit();
    hook.handler(allocator, event, &ctx) catch |err| {
        log.warn("Async hook {s} failed: {}", .{ event.toString(), err });
    };
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

var test_call_count: u32 = 0;
var async_test_state: ?*AsyncHookTestState = null;

const AsyncHookTestState = struct {
    mutex: std.Thread.Mutex = .{},
    started_cond: std.Thread.Condition = .{},
    done_cond: std.Thread.Condition = .{},
    read_cond: std.Thread.Condition = .{},
    started: bool = false,
    allow_read: bool = false,
    done: bool = false,
    event_data: [32]u8 = [_]u8{0} ** 32,
    event_data_len: usize = 0,
    metadata: [32]u8 = [_]u8{0} ** 32,
    metadata_len: usize = 0,
};

test "HookExecutor init" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    const executor = HookExecutor.init(allocator, &reg);
    try std.testing.expectEqual(@as(usize, 0), executor.registry.count());
}

test "HookExecutor execute with no hooks" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    var executor = HookExecutor.init(allocator, &reg);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    // Should not crash with no hooks
    executor.execute(.agent_start, &ctx);
}

test "HookExecutor execute single hook" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    test_call_count = 0;
    try reg.register(Hook.init(.agent_start, incrementTestHandler));

    var executor = HookExecutor.init(allocator, &reg);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.execute(.agent_start, &ctx);
    try std.testing.expectEqual(@as(u32, 1), test_call_count);
}

test "HookExecutor execute multiple hooks" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    test_call_count = 0;
    try reg.register(Hook.init(.agent_start, incrementTestHandler));
    try reg.register(Hook.init(.agent_start, incrementTestHandler));
    try reg.register(Hook.init(.agent_start, incrementTestHandler));

    var executor = HookExecutor.init(allocator, &reg);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.execute(.agent_start, &ctx);
    try std.testing.expectEqual(@as(u32, 3), test_call_count);
}

test "HookExecutor priority order" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    var order_buf: [10]u32 = undefined;
    var order_index: usize = 0;

    // Create closures that capture values at registration time
    const Handler0 = struct {
        var buffer: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, context: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = context;
            if (index.* < buffer.len) {
                buffer[index.*] = 0;
                index.* += 1;
            }
        }
    };
    const Handler1 = struct {
        var buffer: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, context: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = context;
            if (index.* < buffer.len) {
                buffer[index.*] = 1;
                index.* += 1;
            }
        }
    };
    const Handler2 = struct {
        var buffer: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, context: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = context;
            if (index.* < buffer.len) {
                buffer[index.*] = 2;
                index.* += 1;
            }
        }
    };

    Handler0.buffer = &order_buf;
    Handler0.index = &order_index;
    Handler1.buffer = &order_buf;
    Handler1.index = &order_index;
    Handler2.buffer = &order_buf;
    Handler2.index = &order_index;

    try reg.register(Hook.withPriority(.agent_start, Handler0.handler, 0));
    try reg.register(Hook.withPriority(.agent_start, Handler1.handler, 100));
    try reg.register(Hook.withPriority(.agent_start, Handler2.handler, -50));

    var executor = HookExecutor.init(allocator, &reg);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.execute(.agent_start, &ctx);

    // Should execute in priority order: 100, 0, -50
    try std.testing.expectEqual(@as(u32, 1), order_buf[0]);
    try std.testing.expectEqual(@as(u32, 0), order_buf[1]);
    try std.testing.expectEqual(@as(u32, 2), order_buf[2]);
}

test "HookExecutor executeSyncOnly skips async" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    test_call_count = 0;
    try reg.register(Hook.init(.agent_start, incrementTestHandler));
    try reg.register(Hook.asyncInit(.agent_start, incrementTestHandler));

    var executor = HookExecutor.init(allocator, &reg);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.executeSyncOnly(.agent_start, &ctx);

    // Only sync hook should execute (async is skipped)
    try std.testing.expectEqual(@as(u32, 1), test_call_count);
}

test "HookExecutor async hook keeps event_data alive after source context deinit" {
    const allocator = std.testing.allocator;
    var reg = HookRegistry.init(allocator);
    defer reg.deinit();

    try reg.register(Hook.asyncInit(.agent_start, delayedAsyncReadHandler));

    var executor = HookExecutor.init(allocator, &reg);
    var state = AsyncHookTestState{};
    async_test_state = &state;
    defer async_test_state = null;

    var ctx = Context.init(allocator);
    try ctx.setEventData(.{ .string = "ephemeral" });
    try ctx.setMeta("origin", "turn");

    executor.execute(.agent_start, &ctx);

    state.mutex.lock();
    while (!state.started) {
        state.started_cond.wait(&state.mutex);
    }
    state.mutex.unlock();

    ctx.deinit();

    state.mutex.lock();
    state.allow_read = true;
    state.read_cond.signal();
    while (!state.done) {
        state.done_cond.wait(&state.mutex);
    }
    state.mutex.unlock();

    try std.testing.expectEqualStrings("ephemeral", state.event_data[0..state.event_data_len]);
    try std.testing.expectEqualStrings("turn", state.metadata[0..state.metadata_len]);
}

test "sortHooksByPriority descending" {
    const allocator = std.testing.allocator;

    const hooks = [_]Hook{
        Hook.withPriority(.agent_start, incrementTestHandler, 0),
        Hook.withPriority(.agent_start, incrementTestHandler, 100),
        Hook.withPriority(.agent_start, incrementTestHandler, -50),
        Hook.withPriority(.agent_start, incrementTestHandler, 50),
    };

    const sorted = try sortHooksByPriority(allocator, &hooks);
    defer allocator.free(sorted);

    try std.testing.expectEqual(@as(i32, 100), sorted[0].priority);
    try std.testing.expectEqual(@as(i32, 50), sorted[1].priority);
    try std.testing.expectEqual(@as(i32, 0), sorted[2].priority);
    try std.testing.expectEqual(@as(i32, -50), sorted[3].priority);
}

test "sortHooksByPriority empty" {
    const allocator = std.testing.allocator;
    const sorted = try sortHooksByPriority(allocator, &.{});
    try std.testing.expectEqual(@as(usize, 0), sorted.len);
}

fn incrementTestHandler(allocator: Allocator, event: HookName, context: *const Context) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
    _ = &test_call_count; // Capture to avoid unused variable warning
    test_call_count += 1;
}

fn delayedAsyncReadHandler(allocator: Allocator, event: HookName, context: *const Context) anyerror!void {
    _ = allocator;
    _ = event;

    const state = async_test_state orelse return error.TestUnexpectedResult;

    state.mutex.lock();
    defer state.mutex.unlock();

    state.started = true;
    state.started_cond.signal();

    while (!state.allow_read) {
        state.read_cond.wait(&state.mutex);
    }

    switch (context.event_data) {
        .string => |value| copyTestValue(&state.event_data, &state.event_data_len, value),
        else => return error.TestUnexpectedResult,
    }

    const meta = context.getMeta("origin") orelse return error.TestUnexpectedResult;
    copyTestValue(&state.metadata, &state.metadata_len, meta);

    state.done = true;
    state.done_cond.signal();
}

fn copyTestValue(dest: []u8, dest_len: *usize, value: []const u8) void {
    const len = @min(dest.len, value.len);
    @memcpy(dest[0..len], value[0..len]);
    dest_len.* = len;
}
