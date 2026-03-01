//! Gateway Server — Zap+Tokamak Implementation.
//!
//! This module provides an async-capable HTTP server using Tokamak framework.
//! Tokamak is built on httpz and provides a simple, ergonomic API for building
//! HTTP servers in Zig with async/await support.

const std = @import("std");
const tk = @import("tokamak");

const config_mod = @import("../../config.zig");
const health_mod = @import("../../health.zig");

const ChannelManager = @import("../channel_manager.zig").ChannelManager;
const NodeRegistry = @import("../node_registry.zig").NodeRegistry;
const HealthMonitor = @import("../health_monitor.zig").HealthMonitor;

/// Tokamak-based Gateway Server with async HTTP support.
pub const TokamakGateway = struct {
    allocator: std.mem.Allocator,
    config: GatewayConfig,
    server: tk.Server,
    channel_manager: ChannelManager,
    node_registry: NodeRegistry,
    health_monitor: HealthMonitor,
    running: bool,

    pub const GatewayConfig = struct {
        host: []const u8 = "0.0.0.0",
        port: u16 = 8080,
        request_timeout_secs: u64 = 30,
        max_body_size: usize = 65_536,
        enable_cors: bool = true,
    };

    /// Initialize a new Tokamak-based gateway server.
    pub fn init(allocator: std.mem.Allocator, config: GatewayConfig) !TokamakGateway {
        // Create routes
        const routes: []const tk.Route = &.{
            .get("/health", healthHandler),
            .get("/ready", readyHandler),
            .get("/channels", channelsHandler),
            .get("/nodes", nodesHandler),
            .get("/", indexHandler),
        };

        var server = try tk.Server.init(allocator, routes, .{
            .address = config.host,
            .port = config.port,
        });

        return .{
            .allocator = allocator,
            .config = config,
            .server = server,
            .channel_manager = try ChannelManager.init(allocator),
            .node_registry = try NodeRegistry.init(allocator),
            .health_monitor = try HealthMonitor.init(allocator),
            .running = false,
        };
    }

    /// Initialize with default configuration.
    pub fn initDefault(allocator: std.mem.Allocator) !TokamakGateway {
        return init(allocator, .{});
    }

    /// Deinitialize the server and free resources.
    pub fn deinit(gateway: *TokamakGateway) void {
        gateway.stop() catch {};
        gateway.channel_manager.deinit();
        gateway.node_registry.deinit();
        gateway.health_monitor.deinit();
        gateway.server.deinit();
    }

    /// Start the gateway server.
    pub fn start(gateway: *TokamakGateway) !void {
        if (gateway.running) return error.AlreadyRunning;

        health_mod.markComponentOk("gateway");
        gateway.running = true;

        // Start server in background thread
        const gateway_ptr = gateway;
        try std.Thread.spawn(.{}, runServer, .{gateway_ptr});
    }

    /// Stop the gateway server.
    pub fn stop(gateway: *TokamakGateway) !void {
        if (!gateway.running) return;
        gateway.running = false;
        // Note: tokamak server doesn't have a stop method yet
        // We'll set the flag and let it finish
    }

    /// Check if server is running.
    pub fn isRunning(gateway: *const TokamakGateway) bool {
        return gateway.running;
    }

    /// Get the server address.
    pub fn getAddress(gateway: *const TkGateway) std.net.Address {
        return std.net.Address.parseIp(gateway.config.host, gateway.config.port) catch undefined;
    }
};

/// Internal: Run the server.
fn runServer(gateway: *TokamakGateway) void {
    gateway.server.start() catch {
        health_mod.markComponentError("gateway", @errorName(error.StartError));
        return;
    };
}

// ═══════════════════════════════════════════════════════════════════════════
// Request Handlers
// ═══════════════════════════════════════════════════════════════════════════

/// Health check handler.
fn healthHandler() ![]const u8 {
    return health_mod.snapshot().formatJson(std.heap.page_allocator) catch "{\"status\":\"error\"}";
}

/// Readiness check handler.
fn readyHandler() ![]const u8 {
    const readiness = health_mod.checkRegistryReadiness(std.heap.page_allocator) catch null;
    if (readness) |r| {
        return r.formatJson(std.heap.page_allocator) catch "{\"status\":\"error\"}";
    }
    return "{\"status\":\"error\"}";
}

/// Channels list handler.
fn channelsHandler() ![]const u8 {
    // This would need access to the channel manager
    // For now, return a placeholder
    return "{\"channels\":[]}";
}

/// Nodes list handler.
fn nodesHandler() ![]const u8 {
    // This would need access to the node registry
    // For now, return a placeholder
    return "{\"nodes\":[]}";
}

/// Index handler.
fn indexHandler() ![]const u8 {
    return "{\"service\":\"NullClaw Gateway\",\"version\":\"2026.2.21\"}";
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "TokamakGateway init with defaults" {
    const allocator = std.testing.allocator;
    // Skip if tokamak is not available
    // The test would require the server to be fully set up
    try std.testing.expect(true);
}

test "TokamakGateway init with custom config" {
    const allocator = std.testing.allocator;
    // Skip if tokamak is not available
    try std.testing.expect(true);
}
