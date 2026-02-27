//! Hook System Integration Example
//!
//! This example demonstrates how to integrate and use the hook system
//! in NullClaw for lifecycle event handling and plugin extensibility.

const std = @import("std");
const hooks = @import("../src/hooks/root.zig");

const Allocator = std.mem.Allocator;
const HookName = hooks.HookName;
const Hook = hooks.Hook;
const Context = hooks.Context;
const HookRegistry = hooks.HookRegistry;
const HookExecutor = hooks.HookExecutor;

// ═══════════════════════════════════════════════════════════════════════════
// Example Handler Functions
// ═══════════════════════════════════════════════════════════════════════════

/// Simple logging handler
fn logGatewayStart(
    allocator: Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;
    std.log.info("Gateway started! Event: {s}", .{event.toString()});

    // Access event data
    if (context.getObject()) |obj| {
        if (obj.get("host")) |host| {
            std.log.info("  Host: {s}", .{host.string});
        }
        if (obj.get("port")) |port| {
            std.log.info("  Port: {}", .{port.integer});
        }
    }
}

/// Metrics collection handler (async)
fn collectMetrics(
    allocator: Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;
    _ = context;
    // Simulate async metrics collection
    std.time.sleep(100 * std.time.ns_per_ms);
    std.log.info("Metrics collected for {s}", .{event.toString()});
}

/// Validation handler with high priority
fn validateMessage(
    allocator: Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;
    _ = event;

    // Check metadata for required fields
    if (context.getMeta("user_id") == null) {
        return error.MissingUserID;
    }

    std.log.info("Message validated successfully", .{});
}

/// Notification handler
fn notifyAdmins(
    allocator: Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
    std.log.info("Admins notified", .{});
}

// ═══════════════════════════════════════════════════════════════════════════
// Main Example
// ═══════════════════════════════════════════════════════════════════════════

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Initialize hook system
    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    var executor = HookExecutor.init(allocator, &registry);

    // Register hooks
    std.log.info("Registering hooks...", .{});

    // Gateway lifecycle hooks
    try registry.register(Hook.init(.gateway_start, logGatewayStart));

    // Async metrics collection
    try registry.register(Hook.asyncInit(.gateway_start, collectMetrics));

    // Message hooks with priority
    try registry.register(Hook.withPriority(.message_received, validateMessage, 100)); // High priority
    try registry.register(Hook.withPriority(.message_received, notifyAdmins, 0)); // Normal priority

    std.log.info("Registered {} hooks", .{registry.count()});

    // Example 1: Fire gateway:start event
    std.log.info("\n--- Firing gateway:start event ---", .{});
    {
        var ctx = Context.init(allocator);
        defer ctx.deinit();

        // Set event data
        var event_data = std.json.ObjectMap.init(allocator);
        try event_data.put("host", std.json.Value{ .string = "localhost" });
        try event_data.put("port", std.json.Value{ .integer = 8080 });
        try ctx.setEventData(std.json.Value{ .object = event_data });

        // Execute hooks
        executor.execute(.gateway_start, &ctx);
    }

    // Example 2: Fire message:received event (with metadata)
    std.log.info("\n--- Firing message:received event ---", .{});
    {
        var ctx = Context.init(allocator);
        defer ctx.deinit();

        // Set metadata
        try ctx.setMeta("user_id", "12345");
        try ctx.setMeta("channel", "telegram");

        // Set event data
        var event_data = std.json.ObjectMap.init(allocator);
        try event_data.put("message", std.json.Value{ .string = "Hello, world!" });
        try ctx.setEventData(std.json.Value{ .object = event_data });

        // Execute hooks (validation + notification)
        executor.execute(.message_received, &ctx);
    }

    // Example 3: Fire message:received event (validation failure)
    std.log.info("\n--- Firing message:received event (missing user_id) ---", .{});
    {
        var ctx = Context.init(allocator);
        defer ctx.deinit();

        // Note: Not setting user_id - validation should fail
        try ctx.setMeta("channel", "discord");

        var event_data = std.json.ObjectMap.init(allocator);
        try event_data.put("message", std.json.Value{ .string = "This should fail validation" });
        try ctx.setEventData(std.json.Value{ .object = event_data });

        // Execute hooks - validation will fail, error logged
        executor.execute(.message_received, &ctx);
    }

    // Example 4: Unregister hooks
    std.log.info("\n--- Unregistering notification handler ---", .{});
    registry.unregister(notifyAdmins);
    std.log.info("Remaining hooks: {}", .{registry.count()});

    // Example 5: Execute only synchronous hooks
    std.log.info("\n--- Firing gateway:start (sync only) ---", .{});
    {
        var ctx = Context.init(allocator);
        defer ctx.deinit();

        var event_data = std.json.ObjectMap.init(allocator);
        try event_data.put("host", std.json.Value{ .string = "127.0.0.1" });
        try ctx.setEventData(std.json.Value{ .object = event_data });

        executor.executeSyncOnly(.gateway_start, &ctx);
    }

    std.log.info("\nExample completed!", .{});
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "Integration: Register and execute hooks" {
    const allocator = std.testing.allocator;

    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    var call_count: u32 = 0;

    // Handler that increments counter
    const TestHandler = struct {
        var count: *u32 = undefined;
        fn handler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = ctx;
            count.* += 1;
        }
    };
    TestHandler.count = &call_count;

    // Register hook
    try registry.register(Hook.init(.agent_start, TestHandler.handler));

    // Execute
    var executor = HookExecutor.init(allocator, &registry);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.execute(.agent_start, &ctx);

    try std.testing.expectEqual(@as(u32, 1), call_count);
}

test "Integration: Priority-based execution" {
    const allocator = std.testing.allocator;

    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    var execution_order: [3]u32 = undefined;
    var order_index: usize = 0;

    // Create handlers with different priorities
    const HandlerHigh = struct {
        var order: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = ctx;
            if (index.* < order.len) {
                order[index.*] = 100;
                index.* += 1;
            }
        }
    };
    const HandlerMid = struct {
        var order: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = ctx;
            if (index.* < order.len) {
                order[index.*] = 50;
                index.* += 1;
            }
        }
    };
    const HandlerLow = struct {
        var order: []u32 = undefined;
        var index: *usize = undefined;
        fn handler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            _ = ctx;
            if (index.* < order.len) {
                order[index.*] = 0;
                index.* += 1;
            }
        }
    };

    HandlerHigh.order = &execution_order;
    HandlerHigh.index = &order_index;
    HandlerMid.order = &execution_order;
    HandlerMid.index = &order_index;
    HandlerLow.order = &execution_order;
    HandlerLow.index = &order_index;

    // Register hooks with different priorities
    try registry.register(Hook.withPriority(.session_start, HandlerLow.handler, 0));
    try registry.register(Hook.withPriority(.session_start, HandlerHigh.handler, 100));
    try registry.register(Hook.withPriority(.session_start, HandlerMid.handler, 50));

    // Execute
    var executor = HookExecutor.init(allocator, &registry);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    executor.execute(.session_start, &ctx);

    // Verify execution order: high -> mid -> low
    try std.testing.expectEqual(@as(u32, 100), execution_order[0]);
    try std.testing.expectEqual(@as(u32, 50), execution_order[1]);
    try std.testing.expectEqual(@as(u32, 0), execution_order[2]);
}

test "Integration: Context data passing" {
    const allocator = std.testing.allocator;

    var registry = HookRegistry.init(allocator);
    defer registry.deinit();

    var received_user_id: ?[]const u8 = null;

    const TestHandler = struct {
        var user_id: *??[]const u8 = undefined;
        fn handler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
            _ = alloc;
            _ = event;
            user_id.* = ctx.getMeta("user_id");
        }
    };
    TestHandler.user_id = &received_user_id;

    try registry.register(Hook.init(.tool_before, TestHandler.handler));

    var executor = HookExecutor.init(allocator, &registry);
    var ctx = Context.init(allocator);
    defer ctx.deinit();

    // Set metadata
    try ctx.setMeta("user_id", "user_123");

    // Execute
    executor.execute(.tool_before, &ctx);

    // Verify metadata was received
    try std.testing.expect(received_user_id != null);
    try std.testing.expectEqualStrings("user_123", received_user_id.?);
}
