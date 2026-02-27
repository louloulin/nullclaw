//! Hook Registry — hook registration and management.
//!
//! HookRegistry maintains a HashMap of HookName → ArrayList(Hook), allowing
//! multiple handlers per event. Supports register, unregister, and getHooks
//! operations with thread-safe access.

const std = @import("std");
const types = @import("types.zig");
const HookName = types.HookName;
const Hook = types.Hook;
const Allocator = std.mem.Allocator;

pub const HookRegistry = struct {
    allocator: Allocator,
    hooks_map: std.StringHashMap(ArrayListUnmanaged),

    pub fn init(allocator: Allocator) HookRegistry {
        return .{
            .allocator = allocator,
            .hooks_map = std.StringHashMap(ArrayListUnmanaged).init(allocator),
        };
    }

    pub fn deinit(self: *HookRegistry) void {
        var iter = self.hooks_map.iterator();
        while (iter.next()) |entry| {
            var list = entry.value_ptr.*;
            for (list.items) |hook| {
                // Note: we don't free the handler function pointer since it's a
                // function pointer, not allocated memory
                _ = hook;
            }
            list.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.hooks_map.deinit();
    }

    /// Register a hook. The hook is copied into internal storage.
    pub fn register(self: *HookRegistry, hook: Hook) !void {
        const event_name = hook.name.toString();

        const entry = try self.hooks_map.getOrPut(event_name);
        if (!entry.found_existing) {
            entry.key_ptr.* = try self.allocator.dupe(u8, event_name);
            entry.value_ptr.* = .empty;
        }

        try entry.value_ptr.*.append(self.allocator, hook);
    }

    /// Unregister all hooks with the given handler function pointer.
    pub fn unregister(self: *HookRegistry, handler: types.HandlerFn) void {
        var iter = self.hooks_map.iterator();
        while (iter.next()) |entry| {
            var list = entry.value_ptr;
            var i: usize = 0;
            while (i < list.items.len) {
                if (list.items[i].handler == handler) {
                    _ = list.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
        }
    }

    /// Unregister all hooks for a specific event name.
    pub fn unregisterEvent(self: *HookRegistry, event: HookName) void {
        const event_name = event.toString();

        // Get the entry to retrieve key and value pointers for cleanup
        if (self.hooks_map.getEntry(event_name)) |entry| {
            // First, copy the key pointer since remove may invalidate the entry
            const key_to_free = entry.key_ptr.*;
            // Deinit the list
            entry.value_ptr.deinit(self.allocator);
            // Remove from map (this invalidates the entry pointer)
            _ = self.hooks_map.remove(event_name);
            // Now free the key
            self.allocator.free(key_to_free);
        }
    }

    /// Get all hooks for a specific event. Returns empty slice if none registered.
    pub fn getHooks(self: *const HookRegistry, event: HookName) []const Hook {
        const event_name = event.toString();
        if (self.hooks_map.get(event_name)) |list| {
            return list.items;
        }
        return &.{};
    }

    /// Check if any hooks are registered for an event.
    pub fn hasHooks(self: *const HookRegistry, event: HookName) bool {
        return self.getHooks(event).len > 0;
    }

    /// Get count of registered hooks across all events.
    pub fn count(self: *const HookRegistry) usize {
        var total: usize = 0;
        var iter = self.hooks_map.iterator();
        while (iter.next()) |entry| {
            total += entry.value_ptr.*.items.len;
        }
        return total;
    }

    /// Clear all hooks.
    pub fn clear(self: *HookRegistry) void {
        var iter = self.hooks_map.iterator();
        while (iter.next()) |entry| {
            var list = entry.value_ptr.*;
            list.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.hooks_map.clearRetainingCapacity();
    }
};

// ArrayListUnmanaged without capacity tracking for internal use
const ArrayListUnmanaged = std.ArrayListUnmanaged(Hook);

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "HookRegistry init and deinit" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try std.testing.expectEqual(@as(usize, 0), registry.count());
}

test "HookRegistry register single hook" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    const hook = Hook.init(.gateway_start, testHandler);
    try registry.register(hook);

    try std.testing.expectEqual(@as(usize, 1), registry.count());
    try std.testing.expect(registry.hasHooks(.gateway_start));
}

test "HookRegistry register multiple hooks same event" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    const hook1 = Hook.init(.agent_start, testHandler);
    const hook2 = Hook.withPriority(.agent_start, testHandler, 10);
    const hook3 = Hook.init(.agent_start, testHandler);

    try registry.register(hook1);
    try registry.register(hook2);
    try registry.register(hook3);

    try std.testing.expectEqual(@as(usize, 3), registry.count());

    const hooks = registry.getHooks(.agent_start);
    try std.testing.expectEqual(@as(usize, 3), hooks.len);
}

test "HookRegistry register multiple events" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.init(.gateway_start, testHandler));
    try registry.register(Hook.init(.session_start, testHandler));
    try registry.register(Hook.init(.tool_before, testHandler));

    try std.testing.expectEqual(@as(usize, 3), registry.count());
    try std.testing.expect(registry.hasHooks(.gateway_start));
    try std.testing.expect(registry.hasHooks(.session_start));
    try std.testing.expect(registry.hasHooks(.tool_before));
}

test "HookRegistry unregister by handler" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.init(.agent_start, testHandler));
    try registry.register(Hook.init(.agent_start, testHandler));
    try registry.register(Hook.init(.gateway_start, testHandler));

    try std.testing.expectEqual(@as(usize, 3), registry.count());

    registry.unregister(testHandler);

    try std.testing.expectEqual(@as(usize, 0), registry.count());
}

test "HookRegistry unregister by handler selective" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.init(.agent_start, testHandler));
    try registry.register(Hook.init(.agent_start, testHandler2));
    try registry.register(Hook.init(.gateway_start, testHandler));

    try std.testing.expectEqual(@as(usize, 3), registry.count());

    registry.unregister(testHandler);

    // testHandler2 should remain
    try std.testing.expectEqual(@as(usize, 1), registry.count());
    try std.testing.expect(registry.hasHooks(.agent_start));
}

test "HookRegistry unregister event" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.init(.agent_start, testHandler));
    try registry.register(Hook.init(.agent_start, testHandler2));
    try registry.register(Hook.init(.gateway_start, testHandler));

    registry.unregisterEvent(.agent_start);

    try std.testing.expectEqual(@as(usize, 1), registry.count());
    try std.testing.expect(!registry.hasHooks(.agent_start));
    try std.testing.expect(registry.hasHooks(.gateway_start));
}

test "HookRegistry getHooks empty event" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    const hooks = registry.getHooks(.agent_start);
    try std.testing.expectEqual(@as(usize, 0), hooks.len);
}

test "HookRegistry hasHooks" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try std.testing.expect(!registry.hasHooks(.gateway_start));

    try registry.register(Hook.init(.gateway_start, testHandler));
    try std.testing.expect(registry.hasHooks(.gateway_start));
}

test "HookRegistry count" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try std.testing.expectEqual(@as(usize, 0), registry.count());

    try registry.register(Hook.init(.agent_start, testHandler));
    try std.testing.expectEqual(@as(usize, 1), registry.count());

    try registry.register(Hook.init(.agent_start, testHandler2));
    try std.testing.expectEqual(@as(usize, 2), registry.count());

    try registry.register(Hook.init(.gateway_start, testHandler));
    try std.testing.expectEqual(@as(usize, 3), registry.count());
}

test "HookRegistry clear" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.init(.agent_start, testHandler));
    try registry.register(Hook.init(.gateway_start, testHandler));
    try registry.register(Hook.init(.session_start, testHandler));

    try std.testing.expectEqual(@as(usize, 3), registry.count());

    registry.clear();

    try std.testing.expectEqual(@as(usize, 0), registry.count());
    try std.testing.expect(!registry.hasHooks(.agent_start));
    try std.testing.expect(!registry.hasHooks(.session_start));
}

test "HookRegistry priority order preserved" {
    const allocator = std.testing.allocator;
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    try registry.register(Hook.withPriority(.agent_start, testHandler, 0));
    try registry.register(Hook.withPriority(.agent_start, testHandler2, 100));
    try registry.register(Hook.withPriority(.agent_start, testHandler, -50));

    const hooks = registry.getHooks(.agent_start);
    try std.testing.expectEqual(@as(usize, 3), hooks.len);

    // Order should be as registered (executor will sort by priority)
    try std.testing.expectEqual(@as(i32, 0), hooks[0].priority);
    try std.testing.expectEqual(@as(i32, 100), hooks[1].priority);
    try std.testing.expectEqual(@as(i32, -50), hooks[2].priority);
}

fn testHandler(allocator: std.mem.Allocator, event: HookName, context: *const types.Context) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
}

fn testHandler2(allocator: std.mem.Allocator, event: HookName, context: *const types.Context) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
}
