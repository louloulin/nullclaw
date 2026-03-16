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
const PairingGuard = @import("../../security/pairing.zig").PairingGuard;
const LogCollector = @import("../log_collector.zig").LogCollector;

pub const GatewayServer = struct {
    allocator: std.mem.Allocator,
    config: GatewayConfig,
    address: std.net.Address,
    channel_manager: ?*ChannelManager,
    node_registry: ?*NodeRegistry,
    health_monitor: ?*HealthMonitor,
    pairing_guard: ?*PairingGuard,
    log_collector: ?*LogCollector,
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
            .pairing_guard = null,
            .log_collector = null,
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
            hm.deinit();
            server.allocator.destroy(hm);
        }
        if (server.pairing_guard) |pg| {
            pg.deinit();
            server.allocator.destroy(pg);
        }
        if (server.log_collector) |lc| {
            lc.deinit();
            server.allocator.destroy(lc);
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

        // Initialize log collector with 1000 max entries
        server.log_collector = try server.allocator.create(LogCollector);
        server.log_collector.?.* = LogCollector.init(server.allocator, 1000);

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

    /// Configure pairing guard for device pairing.
    pub fn configurePairing(server: *GatewayServer, require_pairing: bool, existing_tokens: []const []const u8) !void {
        server.pairing_guard = try server.allocator.create(PairingGuard);
        server.pairing_guard.?.* = try PairingGuard.init(server.allocator, require_pairing, existing_tokens);
    }

    /// Get the current pairing code if available.
    pub fn getPairingCode(server: *const GatewayServer) ?[]const u8 {
        if (server.pairing_guard) |pg| {
            return pg.pairingCode();
        }
        return null;
    }

    /// Check if pairing is required.
    pub fn isPairingRequired(server: *const GatewayServer) bool {
        if (server.pairing_guard) |pg| {
            return pg.requirePairing();
        }
        return false;
    }

    /// Check if already paired.
    pub fn isPaired(server: *const GatewayServer) bool {
        if (server.pairing_guard) |pg| {
            return pg.isPaired();
        }
        return false;
    }

    /// Attempt to pair with a code.
    pub fn attemptPair(server: *GatewayServer, code: []const u8) PairingGuard.PairAttemptResult {
        if (server.pairing_guard) |pg| {
            return pg.attemptPair(code);
        }
        return .disabled;
    }

    /// Authenticate a request with bearer token.
    pub fn authenticate(server: *const GatewayServer, token: []const u8) bool {
        if (server.pairing_guard) |pg| {
            return pg.isAuthenticated(token);
        }
        return true; // No pairing means no auth required
    }

    /// Get the log collector for external logging.
    pub fn getLogCollector(server: *const GatewayServer) ?*LogCollector {
        return server.log_collector;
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
    } else if (std.mem.eql(u8, target, "/ui") or std.mem.eql(u8, target, "/")) {
        // Web Control UI
        status = "200 OK";
        response_body = control_ui_html;
    } else if (std.mem.eql(u8, target, "/api/status")) {
        // Comprehensive status endpoint
        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        // Build status JSON
        buf.appendSlice("{\"status\":\"") catch return;
        if (server.running) {
            buf.appendSlice("running") catch return;
        } else {
            buf.appendSlice("stopped") catch return;
        }
        buf.appendSlice("\",\"paired\":") catch return;
        if (server.isPaired()) {
            buf.appendSlice("true") catch return;
        } else {
            buf.appendSlice("false") catch return;
        }
        buf.appendSlice(",\"pairing_required\":") catch return;
        if (server.isPairingRequired()) {
            buf.appendSlice("true") catch return;
        } else {
            buf.appendSlice("false") catch return;
        }
        buf.appendSlice(",\"pairing_code\":") catch return;
        if (server.getPairingCode()) |code| {
            buf.appendSlice("\"") catch return;
            buf.appendSlice(code) catch return;
            buf.appendSlice("\"") catch return;
        } else {
            buf.appendSlice("null") catch return;
        }
        buf.appendSlice("}") catch return;
        response_body = buf.items;
    } else if (std.mem.eql(u8, target, "/api/pair")) {
        // Pairing endpoint
        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        // Extract code from request body
        var code: ?[]const u8 = null;
        if (n > 1024) {
            const body_start = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse 0;
            if (body_start > 0) {
                const body = raw[body_start + 4..];
                if (std.mem.indexOf(u8, body, "\"code\"")) |idx| {
                    const after_key = body[idx + 6..];
                    const colon_idx = std.mem.indexOf(u8, after_key, ":") orelse 0;
                    const after_colon = after_key[colon_idx + 1..];
                    const end = std.mem.indexOf(u8, after_colon, ",") orelse after_colon.len;
                    const trimmed = std.mem.trim(u8, after_colon[0..end], " \"\t\r\n");
                    code = trimmed;
                }
            }
        }

        const result = server.attemptPair(code orelse "");

        buf.appendSlice("{\"result\":\"") catch return;
        switch (result) {
            .paired => |token| {
                buf.appendSlice("paired\",\"token\":\"") catch return;
                buf.appendSlice(token) catch return;
                buf.appendSlice("\"") catch return;
                allocator.free(token);
            },
            .missing_code => buf.appendSlice("missing_code\"", .{}),
            .invalid_code => buf.appendSlice("invalid_code\"", .{}),
            .already_paired => buf.appendSlice("already_paired\"", .{}),
            .disabled => buf.appendSlice("disabled\"", .{}),
            .locked_out => buf.appendSlice("locked_out\"", .{}),
            .internal_error => buf.appendSlice("internal_error\"", .{}),
        }
        buf.appendSlice("}") catch return;
        response_body = buf.items;
    } else if (std.mem.startsWith(u8, target, "/api/config")) {
        // Configuration endpoint - supports GET and PUT
        if (std.mem.eql(u8, method, "PUT")) {
            // Update configuration from JSON body
            var buf = std.ArrayList(u8).init(allocator);
            defer buf.deinit();

            var body_start: usize = 0;
            var body: []const u8 = "";

            // Extract body from raw request
            if (n > 100) {
                body_start = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse 0;
                if (body_start > 0) {
                    body = raw[body_start + 4..];
                }
            }

            // Parse host if present
            var new_host: ?[]const u8 = null;
            if (std.mem.indexOf(u8, body, "\"host\"")) |idx| {
                const after_key = body[idx + 6..];
                const colon_idx = std.mem.indexOf(u8, after_key, ":") orelse 0;
                const after_colon = after_key[colon_idx + 1..];
                const end = std.mem.indexOf(u8, after_colon, ",") orelse after_colon.len;
                const trimmed = std.mem.trim(u8, after_colon[0..end], " \"\t\r\n");
                if (trimmed.len > 0) {
                    new_host = allocator.dupe(u8, trimmed) catch null;
                }
            }

            // Parse port if present
            var new_port: ?u16 = null;
            if (std.mem.indexOf(u8, body, "\"port\"")) |idx| {
                const after_key = body[idx + 6..];
                const colon_idx = std.mem.indexOf(u8, after_key, ":") orelse 0;
                const after_colon = after_key[colon_idx + 1..];
                const end = std.mem.indexOf(u8, after_colon, ",") orelse after_colon.len;
                const trimmed = std.mem.trim(u8, after_colon[0..end], " \"\t\r\n");
                new_port = std.fmt.parseInt(u16, trimmed, 10) catch null;
            }

            // Parse cors_enabled if present
            var new_cors: ?bool = null;
            if (std.mem.indexOf(u8, body, "\"cors_enabled\"")) |idx| {
                const after_key = body[idx + 14..];
                const colon_idx = std.mem.indexOf(u8, after_key, ":") orelse 0;
                const after_colon = after_key[colon_idx + 1..];
                const end = std.mem.indexOf(u8, after_colon, ",") orelse after_colon.len;
                const trimmed = std.mem.trim(u8, after_colon[0..end], " \"\t\r\n");
                new_cors = std.mem.eql(u8, trimmed, "true");
            }

            // Apply updates
            var updated = false;
            if (new_host) |h| {
                if (server.config.host.len > 0) allocator.free(server.config.host);
                server.config.host = h;
                updated = true;
            }
            if (new_port) |p| {
                server.config.port = p;
                // Update address
                server.address = std.net.Address.resolveIp(server.config.host, server.config.port) catch server.address;
                updated = true;
            }
            if (new_cors) |c| {
                server.config.enable_cors = c;
                updated = true;
            }

            // Return updated config
            buf.appendSlice("{\"host\":\"") catch {};
            buf.appendSlice(server.config.host) catch {};
            buf.appendSlice("\",\"port\":") catch {};
            const port_str = std.fmt.allocPrint(allocator, "{d}", .{server.config.port}) catch "8080";
            buf.appendSlice(port_str) catch {};
            if (port_str.len > 4) allocator.free(port_str);
            buf.appendSlice(",\"cors_enabled\":") catch {};
            if (server.config.enable_cors) {
                buf.appendSlice("true,\"updated\":") catch {};
            } else {
                buf.appendSlice("false,\"updated\":") catch {};
            }
            if (updated) {
                buf.appendSlice("true}") catch {};
            } else {
                buf.appendSlice("false}") catch {};
            }
            response_body = buf.items;
            status = if (updated) "200 OK" else "304 Not Modified";
        } else {
            // GET request - return current configuration
            var buf = std.ArrayList(u8).init(allocator);
            defer buf.deinit();

            buf.appendSlice("{\"host\":\"") catch return;
            buf.appendSlice(server.config.host) catch return;
            buf.appendSlice("\",\"port\":") catch return;
            const port_str = std.fmt.allocPrint(allocator, "{d}", .{server.config.port}) catch "8080";
            buf.appendSlice(port_str) catch return;
            if (port_str.len > 4) allocator.free(port_str);
            buf.appendSlice(",\"cors_enabled\":") catch return;
            if (server.config.enable_cors) {
                buf.appendSlice("true}") catch return;
            } else {
                buf.appendSlice("false}") catch return;
            }
            response_body = buf.items;
        }
    } else if (std.mem.eql(u8, target, "/api/logs")) {
        // Log query endpoint - supports query params: level, component, q (search), offset, limit
        if (server.log_collector) |lc| {
            var level: ?LogCollector.LogLevel = null;
            var component: ?[]const u8 = null;
            var query: ?[]const u8 = null;
            var offset: usize = 0;
            var limit: usize = 100;

            // Parse query parameters from target
            if (std.mem.indexOf(u8, target, "?")) |q_idx| {
                const params = target[q_idx + 1..];
                var param_iter = std.mem.splitScalar(u8, params, '&');
                while (param_iter.next()) |param| {
                    if (std.mem.startsWith(u8, param, "level=")) {
                        const level_str = param[6..];
                        level = LogCollector.LogLevel.fromStr(level_str);
                    } else if (std.mem.startsWith(u8, param, "component=")) {
                        component = param[10..];
                    } else if (std.mem.startsWith(u8, param, "q=")) {
                        query = param[2..];
                    } else if (std.mem.startsWith(u8, param, "offset=")) {
                        offset = std.fmt.parseInt(usize, param[7..], 10) catch 0;
                    } else if (std.mem.startsWith(u8, param, "limit=")) {
                        limit = std.fmt.parseInt(usize, param[6..], 10) catch 100;
                    }
                }
            }

            response_body = lc.formatFilteredJson(allocator, level, component, query, offset, limit) catch "{}";
        } else {
            response_body = "{\"error\":\"log collector not initialized\"}";
            status = "500 Internal Server Error";
        }
    } else if (std.mem.eql(u8, target, "/api/logs/stats")) {
        // Log statistics endpoint
        if (server.log_collector) |lc| {
            response_body = lc.getStats(allocator) catch "{}";
        } else {
            response_body = "{\"error\":\"log collector not initialized\"}";
            status = "500 Internal Server Error";
        }
    } else if (std.mem.eql(u8, target, "/api/logs/components")) {
        // Get unique components
        if (server.log_collector) |lc| {
            const components = lc.getComponents(allocator) catch &.{};
            var buf = std.ArrayList(u8).init(allocator);
            defer buf.deinit();
            buf.appendSlice("{\"components\":[") catch {};
            for (components, 0..) |comp, i| {
                if (i > 0) buf.appendSlice(",") catch {};
                buf.appendSlice("\"") catch {};
                buf.appendSlice(comp) catch {};
                buf.appendSlice("\"") catch {};
            }
            buf.appendSlice("]}") catch {};
            response_body = buf.items;
            for (components) |c| allocator.free(c);
            allocator.free(components);
        } else {
            response_body = "{\"error\":\"log collector not initialized\"}";
            status = "500 Internal Server Error";
        }
    } else if (std.mem.eql(u8, target, "/api/logs/clear")) {
        // Clear logs
        if (server.log_collector) |lc| {
            lc.clear();
            response_body = "{\"result\":\"cleared\"}";
        } else {
            response_body = "{\"error\":\"log collector not initialized\"}";
            status = "500 Internal Server Error";
        }
    } else {
        status = "404 Not Found";
        response_body = "{\"error\":\"not found\"}";
    }

    // Send response - check if this is the UI
    var resp_buf: [8192]u8 = undefined;
    const content_type = if (std.mem.eql(u8, target, "/ui") or std.mem.eql(u8, target, "/")) "text/html" else "application/json";
    const resp = std.fmt.bufPrint(&resp_buf,
        "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
        .{ status, content_type, response_body.len, response_body }
    ) catch return;

    _ = conn.stream.write(resp) catch {};
}

/// Control UI HTML - embedded web interface for gateway control
const control_ui_html =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head>
    \\    <meta charset="UTF-8">
    \\    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    \\    <title>NullClaw Gateway</title>
    \\    <style>
    \\        * { box-sizing: border-box; margin: 0; padding: 0; }
    \\        body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; background: linear-gradient(135deg, #1a1a2e 0%, #16213e 100%); min-height: 100vh; color: #e0e0e0; }
    \\        .container { max-width: 900px; margin: 0 auto; padding: 2rem; }
    \\        h1 { text-align: center; margin-bottom: 2rem; color: #00d4ff; font-size: 2.5rem; }
    \\        .card { background: rgba(255,255,255,0.05); border-radius: 12px; padding: 1.5rem; margin-bottom: 1rem; backdrop-filter: blur(10px); }
    \\        .card h2 { color: #00d4ff; margin-bottom: 1rem; font-size: 1.25rem; }
    \\        .status-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 1rem; }
    \\        .status-item { background: rgba(0,0,0,0.3); padding: 1rem; border-radius: 8px; text-align: center; }
    \\        .status-label { color: #888; font-size: 0.875rem; margin-bottom: 0.5rem; }
    \\        .status-value { font-size: 1.5rem; font-weight: bold; }
    \\        .status-value.running { color: #00ff88; }
    \\        .status-value.stopped { color: #ff4757; }
    \\        .status-value.paired { color: #00ff88; }
    \\        .status-value.unpaired { color: #ffa502; }
    \\        .code-display { background: #0d1117; padding: 1.5rem; border-radius: 8px; text-align: center; font-family: 'Courier New', monospace; font-size: 2rem; letter-spacing: 0.5rem; color: #00d4ff; margin: 1rem 0; }
    \\        .btn { background: #00d4ff; color: #1a1a2e; border: none; padding: 0.75rem 1.5rem; border-radius: 6px; cursor: pointer; font-size: 1rem; font-weight: 600; transition: all 0.2s; }
    \\        .btn:hover { background: #00b8e6; transform: translateY(-2px); }
    \\        .btn:disabled { background: #555; cursor: not-allowed; transform: none; }
    \\        input { background: #0d1117; border: 1px solid #333; padding: 0.75rem; border-radius: 6px; color: #e0e0e0; font-size: 1rem; width: 100%; }
    \\        .form-group { margin-bottom: 1rem; }
    \\        label { display: block; margin-bottom: 0.5rem; color: #aaa; }
    \\        .alert { padding: 1rem; border-radius: 6px; margin-bottom: 1rem; }
    \\        .alert.success { background: rgba(0,255,136,0.1); border: 1px solid #00ff88; color: #00ff88; }
    \\        .alert.error { background: rgba(255,71,87,0.1); border: 1px solid #ff4757; color: #ff4757; }
    \\        .alert.info { background: rgba(0,212,255,0.1); border: 1px solid #00d4ff; color: #00d4ff; }
    \\        .nav { display: flex; gap: 1rem; margin-bottom: 2rem; justify-content: center; }
    \\        .nav a { color: #888; text-decoration: none; padding: 0.5rem 1rem; border-radius: 6px; transition: all 0.2s; }
    \\        .nav a:hover, .nav a.active { color: #00d4ff; background: rgba(0,212,255,0.1); }
    \\        .hidden { display: none; }
    \\        table { width: 100%; border-collapse: collapse; }
    \\        th, td { padding: 0.75rem; text-align: left; border-bottom: 1px solid #333; }
    \\        th { color: #888; font-weight: normal; }
    \\    </style>
    \\</head>
    \\<body>
    \\    <div class="container">
    \\        <h1>NullClaw Gateway</h1>
    \\        <nav class="nav">
    \\            <a href="#" class="active" data-page="status">Status</a>
    \\            <a href="#" data-page="pairing">Pairing</a>
    \\            <a href="#" data-page="config">Config</a>
    \\            <a href="#" data-page="endpoints">Endpoints</a>
    \\        </nav>
    \\
    \\        <!-- Status Page -->
    \\        <div id="status-page">
    \\            <div class="card">
    \\                <h2>Gateway Status</h2>
    \\                <div class="status-grid">
    \\                    <div class="status-item">
    \\                        <div class="status-label">Status</div>
    \\                        <div class="status-value" id="gateway-status">Loading...</div>
    \\                    </div>
    \\                    <div class="status-item">
    \\                        <div class="status-label">Paired</div>
    \\                        <div class="status-value" id="paired-status">Loading...</div>
    \\                    </div>
    \\                    <div class="status-item">
    \\                        <div class="status-label">Pairing Required</div>
    \\                        <div class="status-value" id="pairing-required">Loading...</div>
    \\                    </div>
    \\                </div>
    \\            </div>
    \\
    \\            <div class="card">
    \\                <h2>Health Checks</h2>
    \\                <div id="health-checks">Loading...</div>
    \\            </div>
    \\
    \\            <div class="card">
    \\                <h2>Channels</h2>
    \\                <div id="channels-list">Loading...</div>
    \\            </div>
    \\
    \\            <div class="card">
    \\                <h2>Nodes</h2>
    \\                <div id="nodes-list">Loading...</div>
    \\            </div>
    \\        </div>
    \\
    \\        <!-- Pairing Page -->
    \\        <div id="pairing-page" class="hidden">
    \\            <div class="card">
    \\                <h2>Device Pairing</h2>
    \\                <div id="pairing-alert"></div>
    \\                <div id="pairing-code-section">
    \\                    <p>Enter this code on your device to pair:</p>
    \\                    <div class="code-display" id="pairing-code">Loading...</div>
    \\                </div>
    \\                <div id="already-paired-section" class="hidden">
    \\                    <p>Gateway is already paired with devices.</p>
    \\                </div>
    \\            </div>
    \\        </div>
    \\
    \\        <!-- Config Page -->
    \\        <div id="config-page" class="hidden">
    \\            <div class="card">
    \\                <h2>Gateway Configuration</h2>
    \\                <div id="config-display">Loading...</div>
    \\                <button onclick="showConfigEdit()" style="margin-top:10px;">Edit Configuration</button>
    \\                <div id="config-edit" class="hidden" style="margin-top:15px;">
    \\                    <form onsubmit="saveConfig(event)">
    \\                        <div style="margin-bottom:10px;">
    \\                            <label>Host: <input type="text" id="edit-host" style="width:200px;"></label>
    \\                        </div>
    \\                        <div style="margin-bottom:10px;">
    \\                            <label>Port: <input type="number" id="edit-port" style="width:100px;"></label>
    \\                        </div>
    \\                        <div style="margin-bottom:10px;">
    \\                            <label>CORS: <input type="checkbox" id="edit-cors"></label>
    \\                        </div>
    \\                        <button type="submit">Save</button>
    \\                        <button type="button" onclick="hideConfigEdit()">Cancel</button>
    \\                    </form>
    \\                </div>
    \\                <div id="config-message" style="margin-top:10px;"></div>
    \\            </div>
    \\        </div>
    \\
    \\        <!-- Endpoints Page -->
    \\        <div id="endpoints-page" class="hidden">
    \\            <div class="card">
    \\                <h2>API Endpoints</h2>
    \\                <table>
    \\                    <thead><tr><th>Endpoint</th><th>Description</th></tr></thead>
    \\                    <tbody>
    \\                        <tr><td>/health</td><td>Basic health check</td></tr>
    \\                        <tr><td>/ready</td><td>Readiness check</td></tr>
    \\                        <tr><td>/metrics</td><td>Prometheus metrics</td></tr>
    \\                        <tr><td>/healthz</td><td>Detailed health status</td></tr>
    \\                        <tr><td>/channels</td><td>List channels</td></tr>
    \\                        <tr><td>/nodes</td><td>List nodes</td></tr>
    \\                        <tr><td>/api/status</td><td>Gateway status (JSON)</td></tr>
    \\                        <tr><td>/api/pair</td><td>Device pairing</td></tr>
    \\                        <tr><td>/api/config</td><td>Gateway config</td></tr>
    \\                    </tbody>
    \\                </table>
    \\            </div>
    \\        </div>
    \\    </div>
    \\
    \\    <script>
    \\        // Navigation
    \\        document.querySelectorAll('.nav a').forEach(link => {
    \\            link.addEventListener('click', (e) => {
    \\                e.preventDefault();
    \\                document.querySelectorAll('.nav a').forEach(l => l.classList.remove('active'));
    \\                link.classList.add('active');
    \\                document.querySelectorAll('[id$="-page"]').forEach(p => p.classList.add('hidden'));
    \\                document.getElementById(link.dataset.page + '-page').classList.remove('hidden');
    \\            });
    \\        });
    \\
    \\        // Load status
    \\        async function loadStatus() {
    \\            try {
    \\                const res = await fetch('/api/status');
    \\                const data = await res.json();
    \\
    \\                document.getElementById('gateway-status').textContent = data.status;
    \\                document.getElementById('gateway-status').className = 'status-value ' + data.status;
    \\
    \\                document.getElementById('paired-status').textContent = data.paired ? 'Paired' : 'Unpaired';
    \\                document.getElementById('paired-status').className = 'status-value ' + (data.paired ? 'paired' : 'unpaired');
    \\
    \\                document.getElementById('pairing-required').textContent = data.pairing_required ? 'Yes' : 'No';
    \\
    \\                // Show pairing code if available
    \\                if (data.pairing_code) {
    \\                    document.getElementById('pairing-code').textContent = data.pairing_code;
    \\                    document.getElementById('pairing-code-section').classList.remove('hidden');
    \\                    document.getElementById('already-paired-section').classList.add('hidden');
    \\                } else {
    \\                    document.getElementById('pairing-code-section').classList.add('hidden');
    \\                    document.getElementById('already-paired-section').classList.remove('hidden');
    \\                }
    \\            } catch (err) {
    \\                console.error('Failed to load status:', err);
    \\            }
    \\        }
    \\
    \\        // Load health
    \\        async function loadHealth() {
    \\            try {
    \\                const res = await fetch('/healthz');
    \\                const data = await res.json();
    \\
    \\                let html = '<table><thead><tr><th>Check</th><th>Status</th></tr></thead><tbody>';
    \\                if (data.checks) {
    \\                    data.checks.forEach(check => {
    \\                        html += '<tr><td>' + check.name + '</td><td style="color:' + (check.healthy ? '#00ff88' : '#ff4757') + '">' + (check.healthy ? 'Healthy' : 'Unhealthy') + '</td></tr>';
    \\                    });
    \\                }
    \\                html += '</tbody></table>';
    \\                document.getElementById('health-checks').innerHTML = html;
    \\            } catch (err) {
    \\                document.getElementById('health-checks').textContent = 'Failed to load health checks';
    \\            }
    \\        }
    \\
    \\        // Load channels
    \\        async function loadChannels() {
    \\            try {
    \\                const res = await fetch('/channels');
    \\                const data = await res.json();
    \\
    \\                let html = '<table><thead><tr><th>Channel</th><th>Status</th></tr></thead><tbody>';
    \\                if (data.channels && data.channels.length > 0) {
    \\                    data.channels.forEach(ch => {
    \\                        html += '<tr><td>' + ch.id + '</td><td>' + (ch.running ? 'Running' : 'Stopped') + '</td></tr>';
    \\                    });
    \\                } else {
    \\                    html += '<tr><td colspan="2">No channels registered</td></tr>';
    \\                }
    \\                html += '</tbody></table>';
    \\                document.getElementById('channels-list').innerHTML = html;
    \\            } catch (err) {
    \\                document.getElementById('channels-list').textContent = 'Failed to load channels';
    \\            }
    \\        }
    \\
    \\        // Load nodes
    \\        async function loadNodes() {
    \\            try {
    \\                const res = await fetch('/nodes');
    \\                const data = await res.json();
    \\
    \\                let html = '<table><thead><tr><th>Node</th><th>Status</th></tr></thead><tbody>';
    \\                if (data.nodes && data.nodes.length > 0) {
    \\                    data.nodes.forEach(node => {
    \\                        html += '<tr><td>' + node.id + '</td><td>' + node.status + '</td></tr>';
    \\                    });
    \\                } else {
    \\                    html += '<tr><td colspan="2">No nodes registered</td></tr>';
    \\                }
    \\                html += '</tbody></table>';
    \\                document.getElementById('nodes-list').innerHTML = html;
    \\            } catch (err) {
    \\                document.getElementById('nodes-list').textContent = 'Failed to load nodes';
    \\            }
    \\        }
    \\
    \\        // Load config
    \\        async function loadConfig() {
    \\            try {
    \\                const res = await fetch('/api/config');
    \\                const data = await res.json();
    \\
    \\                let html = '<table>';
    \\                for (const [key, value] of Object.entries(data)) {
    \\                    if (key !== 'updated') {
    \\                        html += '<tr><td>' + key + '</td><td>' + value + '</td></tr>';
    \\                    }
    \\                }
    \\                html += '</table>';
    \\                document.getElementById('config-display').innerHTML = html;
    \\
    \\                // Also populate edit form
    \\                document.getElementById('edit-host').value = data.host || '';
    \\                document.getElementById('edit-port').value = data.port || 8080;
    \\                document.getElementById('edit-cors').checked = data.cors_enabled || false;
    \\            } catch (err) {
    \\                document.getElementById('config-display').textContent = 'Failed to load config';
    \\            }
    \\        }
    \\
    \\        function showConfigEdit() {
    \\            document.getElementById('config-edit').classList.remove('hidden');
    \\            document.getElementById('config-message').textContent = '';
    \\        }
    \\
    \\        function hideConfigEdit() {
    \\            document.getElementById('config-edit').classList.add('hidden');
    \\            document.getElementById('config-message').textContent = '';
    \\        }
    \\
    \\        async function saveConfig(e) {
    \\            e.preventDefault();
    \\            const host = document.getElementById('edit-host').value;
    \\            const port = parseInt(document.getElementById('edit-port').value) || 8080;
    \\            const cors_enabled = document.getElementById('edit-cors').checked;
    \\
    \\            try {
    \\                const res = await fetch('/api/config', {
    \\                    method: 'PUT',
    \\                    headers: { 'Content-Type': 'application/json' },
    \\                    body: JSON.stringify({ host, port, cors_enabled })
    \\                });
    \\                const data = await res.json();
    \\                if (data.updated) {
    \\                    document.getElementById('config-message').textContent = 'Configuration saved!';
    \\                    document.getElementById('config-message').style.color = 'green';
    \\                    hideConfigEdit();
    \\                    loadConfig();
    \\                } else {
    \\                    document.getElementById('config-message').textContent = 'No changes detected';
    \\                    document.getElementById('config-message').style.color = 'orange';
    \\                }
    \\            } catch (err) {
    \\                document.getElementById('config-message').textContent = 'Failed to save config';
    \\                document.getElementById('config-message').style.color = 'red';
    \\            }
    \\        }
    \\
    \\        // Initial load
    \\        loadStatus();
    \\        loadHealth();
    \\        loadChannels();
    \\        loadNodes();
    \\        loadConfig();
    \\
    \\        // Refresh every 10 seconds
    \\        setInterval(() => {
    \\            loadStatus();
    \\            loadHealth();
    \\            loadChannels();
    \\            loadNodes();
    \\        }, 10000);
    \\    </script>
    \\</body>
    \\</html>
;

// ── Tests ───────────────────────────────────────────────────────────

test "GatewayServer init with defaults" {
    const allocator = std.testing.allocator;
    const server = try GatewayServer.initDefault(allocator);
    defer server.deinit();

    try std.testing.expect(server.running == false);
    try std.testing.expect(server.channel_manager == null);
    try std.testing.expect(server.node_registry == null);
    try std.testing.expect(server.health_monitor == null);
    try std.testing.expect(server.pairing_guard == null);
    try std.testing.expect(server.log_collector == null);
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
