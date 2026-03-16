//! Gateway Server — main server orchestration.
//!
//! Provides async-capable HTTP server with middleware support.
//! Currently uses std.http.Server, designed to migrate to Zap when available.

const std = @import("std");
const config_mod = @import("../../config.zig");
const health_mod = @import("../../health.zig");

const ChannelManager = @import("../channel_manager.zig").ChannelManager;
const NodeRegistry = @import("../node_registry.zig").NodeRegistry;
const HealthMonitor = @import("../health_monitor.zig").HealthMonitor;

pub const GatewayServer = struct {
    allocator: std.mem.Allocator,
    config: GatewayConfig,
    address: std.net.Address,
    channel_manager: ?*ChannelManager,
    node_registry: ?*NodeRegistry,
    health_monitor: ?*HealthMonitor,
    running: bool,

    pub const GatewayConfig = struct {
        host: []const u8 = "0.0.0.0",
        port: u16 = 8080,
        request_timeout_secs: u64 = 30,
        max_body_size: usize = 65_536,
        enable_cors: bool = true,
    };

    /// Initialize a new gateway server.
    pub fn init(allocator: std.mem.Allocator, config: GatewayConfig) !GatewayServer {
        const address = try std.net.Address.resolveIp(config.host, config.port);

        return .{
            .allocator = allocator,
            .config = config,
            .address = address,
            .channel_manager = null,
            .node_registry = null,
            .health_monitor = null,
            .running = false,
        };
    }

    /// Initialize with default configuration.
    pub fn initDefault(allocator: std.mem.Allocator) !GatewayServer {
        return init(allocator, .{});
    }

    /// Deinitialize the server and free resources.
    pub fn deinit(server: *GatewayServer) void {
        server.stop() catch {};
        if (server.channel_manager) |cm| {
            server.allocator.destroy(cm);
        }
        if (server.node_registry) |nr| {
            server.allocator.destroy(nr);
        }
        if (server.health_monitor) |hm| {
            server.allocator.destroy(hm);
        }
    }

    /// Start the gateway server.
    /// This is a synchronous wrapper that spawns the async server in a thread.
    pub fn start(server: *GatewayServer) !void {
        if (server.running) return error.AlreadyRunning;

        health_mod.markComponentOk("gateway");

        // Initialize components
        server.channel_manager = try server.allocator.create(ChannelManager);
        server.channel_manager.?.* = try ChannelManager.init(server.allocator);

        server.node_registry = try server.allocator.create(NodeRegistry);
        server.node_registry.?.* = try NodeRegistry.init(server.allocator);

        server.health_monitor = try server.allocator.create(HealthMonitor);
        server.health_monitor.?.* = try HealthMonitor.init(server.allocator);

        server.running = true;

        // Start the server in a separate thread for non-blocking operation
        const server_ptr = server;
        const thread = try std.Thread.spawn(.{}, runServer, .{server_ptr});
        thread.detach();
    }

    /// Stop the gateway server.
    pub fn stop(server: *GatewayServer) !void {
        if (!server.running) return;
        server.running = false;

        if (server.channel_manager) |cm| {
            cm.deinit();
        }
        if (server.node_registry) |nr| {
            nr.deinit();
        }
        if (server.health_monitor) |hm| {
            hm.deinit();
        }
    }

    /// Check if server is running.
    pub fn isRunning(server: *const GatewayServer) bool {
        return server.running;
    }

    /// Get the server address.
    pub fn getAddress(server: *const GatewayServer) std.net.Address {
        return server.address;
    }
};

/// Internal: Run the server accept loop.
fn runServer(server: *GatewayServer) void {
    const allocator = server.allocator;
    const config = server.config;

    var listener = server.address.listen(.{
        .reuse_address = true,
        .reuse_port = false,
    }) catch {
        health_mod.markComponentError("gateway", @errorName(error.ListenError));
        return;
    };
    defer listener.deinit();

    std.debug.print("Gateway listening on {}\n", .{server.address});

    while (server.running) {
        // Accept with timeout to allow checking running flag
        const conn = listener.accept() catch continue;
        defer conn.stream.close();

        // Handle request in a spawned thread for concurrency
        const server_ptr = server;
        const conn_copy = conn;
        _ = std.Thread.spawn(.{}, handleConnection, .{
            server_ptr,
            conn_copy,
        }) catch continue;
    }
}

/// Internal: Handle a single connection.
fn handleConnection(server: *GatewayServer, conn: std.net.Server.Connection) void {
    const allocator = server.allocator;
    const config = server.config;

    // Read request with timeout
    var req_buf: [8192]u8 = undefined;
    const n = conn.stream.read(&req_buf) catch return;
    if (n == 0) return;

    const raw = req_buf[0..n];

    // Parse request line
    const first_line_end = std.mem.indexOf(u8, raw, "\r\n") orelse return;
    const first_line = raw[0..first_line_end];
    var parts = std.mem.splitScalar(u8, first_line, ' ');
    const method = parts.next() orelse return;
    const target = parts.next() orelse return;

    // Route the request
    var response_body: []const u8 = "";
    var status: []const u8 = "200 OK";

    if (std.mem.eql(u8, target, "/health")) {
        response_body = health_mod.snapshot().formatJson(allocator) catch "{\"status\":\"error\"}";
    } else if (std.mem.eql(u8, target, "/ready")) {
        const readiness = health_mod.checkRegistryReadiness(allocator) catch null;
        if (readness) |r| {
            response_body = r.formatJson(allocator) catch "{\"status\":\"error\"}";
            if (r.status != .ready) {
                status = "503 Service Unavailable";
            }
        } else {
            response_body = "{\"status\":\"error\"}";
            status = "500 Internal Server Error";
        }
    } else if (std.mem.eql(u8, target, "/channels")) {
        // List registered channels
        if (server.channel_manager) |cm| {
            response_body = cm.listChannelsJson(allocator) catch "{}";
        } else {
            response_body = "{\"channels\":[]}";
        }
    } else if (std.mem.eql(u8, target, "/nodes")) {
        // List registered nodes
        if (server.node_registry) |nr| {
            response_body = nr.listNodesJson(allocator) catch "{}";
        } else {
            response_body = "{\"nodes\":[]}";
        }
    } else if (std.mem.eql(u8, target, "/metrics")) {
        // Prometheus metrics endpoint
        if (server.health_monitor) |hm| {
            response_body = hm.getPrometheusMetrics(allocator) catch "{}";
            status = "200 OK";
        } else {
            response_body = "# Health monitor not initialized\n";
            status = "500 Internal Server Error";
        }
    } else if (std.mem.eql(u8, target, "/healthz")) {
        // Detailed health monitor status
        if (server.health_monitor) |hm| {
            response_body = hm.getHealthJson(allocator) catch "{\"status\":\"error\"}";
        } else {
            response_body = "{\"error\":\"health monitor not initialized\"}";
            status = "500 Internal Server Error";
        }
    } else {
        status = "404 Not Found";
        response_body = "{\"error\":\"not found\"}";
    }

    // Send response
    var resp_buf: [2048]u8 = undefined;
    const resp = std.fmt.bufPrint(&resp_buf,
        "HTTP/1.1 {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
        .{ status, response_body.len, response_body }
    ) catch return;

    _ = conn.stream.write(resp) catch {};
}

// ── Tests ───────────────────────────────────────────────────────────

test "GatewayServer init with defaults" {
    const allocator = std.testing.allocator;
    const server = try GatewayServer.initDefault(allocator);
    defer server.deinit();

    try std.testing.expect(server.running == false);
    try std.testing.expect(server.channel_manager == null);
    try std.testing.expect(server.node_registry == null);
    try std.testing.expect(server.health_monitor == null);
}

test "GatewayServer init with custom config" {
    const allocator = std.testing.allocator;
    const config = GatewayServer.GatewayConfig{
        .host = "127.0.0.1",
        .port = 9090,
        .request_timeout_secs = 60,
    };
    const server = try GatewayServer.init(allocator, config);
    defer server.deinit();

    try std.testing.expectEqual(@as(u16, 9090), server.config.port);
    try std.testing.expectEqual(@as(u64, 60), server.config.request_timeout_secs);
}

test "GatewayServer initDefault uses correct defaults" {
    const allocator = std.testing.allocator;
    const server = try GatewayServer.initDefault(allocator);
    defer server.deinit();

    try std.testing.expectEqual(@as(u16, 8080), server.config.port);
    try std.testing.expectEqualStrings("0.0.0.0", server.config.host);
    try std.testing.expectEqual(@as(u64, 30), server.config.request_timeout_secs);
}
