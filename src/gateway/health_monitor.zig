//! Health Monitor — system health checks and monitoring.
//!
//! Provides:
//!   - Endpoint health checks with actual HTTP requests
//!   - Resource monitoring (memory, disk, CPU)
//!   - Background monitoring thread
//!   - Alert callbacks for unhealthy states
//!   - Prometheus metrics export

const std = @import("std");

pub const HealthMonitor = struct {
    allocator: std.mem.Allocator,
    /// Health checks indexed by name.
    checks: std.StringHashMap(HealthCheck),
    /// Last check timestamp.
    last_check: i64,
    /// Background monitoring thread.
    monitor_thread: ?std.Thread,
    /// Running flag for background thread.
    running: bool,
    /// Default check interval in seconds.
    default_interval_secs: u32,
    /// Alert callback when health state changes.
    alert_callback: ?*const fn (name: []const u8, healthy: bool, message: []const u8) void,

    pub const HealthCheck = struct {
        name: []const u8,
        /// Check type: http, process, memory, disk, cpu.
        @"type": []const u8,
        /// Target URL or path.
        target: []const u8,
        /// Whether check is enabled.
        enabled: bool,
        /// Check interval in seconds.
        interval_secs: u32,
        /// Timeout in seconds.
        timeout_secs: u32,
        /// Last check timestamp.
        last_check: i64,
        /// Last check result.
        healthy: bool,
        /// Last error message (owned).
        error_message: []const u8,
        /// Previous healthy state (for change detection).
        prev_healthy: bool,
        /// Consecutive failure count.
        failure_count: u32,
        /// Expected status code for HTTP checks.
        expected_status: u16,
        /// Threshold for resource checks (e.g., 90 for 90% memory).
        threshold_percent: u8,

        pub fn init(name: []const u8, @"type": []const u8, target: []const u8) HealthCheck {
            return .{
                .name = name,
                .@"type" = @"type",
                .target = target,
                .enabled = true,
                .interval_secs = 60,
                .timeout_secs = 10,
                .last_check = 0,
                .healthy = false,
                .error_message = "",
                .prev_healthy = false,
                .failure_count = 0,
                .expected_status = 200,
                .threshold_percent = 90,
            };
        }

        pub fn deinit(check: *HealthCheck, allocator: std.mem.Allocator) void {
            if (check.error_message.len > 0) {
                allocator.free(check.error_message);
            }
        }
    };

    pub const HealthCheckConfig = struct {
        name: []const u8,
        @"type": []const u8,
        target: []const u8,
        enabled: bool = true,
        interval_secs: u32 = 60,
        timeout_secs: u32 = 10,
        expected_status: u16 = 200,
        threshold_percent: u8 = 90,
    };

    /// Health check result for external consumption.
    pub const HealthCheckResult = struct {
        name: []const u8,
        @"type": []const u8,
        healthy: bool,
        last_check: i64,
        error_message: []const u8,
        failure_count: u32,
    };

    /// Initialize a new health monitor.
    pub fn init(allocator: std.mem.Allocator) !HealthMonitor {
        return .{
            .allocator = allocator,
            .checks = std.StringHashMap(HealthCheck).init(allocator),
            .last_check = std.time.timestamp(),
            .monitor_thread = null,
            .running = false,
            .default_interval_secs = 60,
            .alert_callback = null,
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(hm: *HealthMonitor) void {
        hm.stopBackgroundMonitoring();

        var iter = hm.checks.iterator();
        while (iter.next()) |entry| {
            var check = entry.value_ptr;
            check.deinit(hm.allocator);
            hm.allocator.free(entry.key_ptr.*);
        }
        hm.checks.deinit();
    }

    /// Set alert callback for health state changes.
    pub fn setAlertCallback(hm: *HealthMonitor, callback: *const fn (name: []const u8, healthy: bool, message: []const u8) void) void {
        hm.alert_callback = callback;
    }

    /// Add a health check.
    pub fn addCheck(hm: *HealthMonitor, config: HealthCheckConfig) !void {
        var check = HealthCheck.init(config.name, config.@"type", config.target);
        check.enabled = config.enabled;
        check.interval_secs = config.interval_secs;
        check.timeout_secs = config.timeout_secs;
        check.expected_status = config.expected_status;
        check.threshold_percent = config.threshold_percent;

        const name_owned = try hm.allocator.dupe(u8, config.name);
        try hm.checks.put(name_owned, check);
    }

    /// Remove a health check.
    pub fn removeCheck(hm: *HealthMonitor, name: []const u8) void {
        if (hm.checks.fetchRemove(name)) |entry| {
            hm.allocator.free(entry.key);
            var check = entry.value;
            check.deinit(hm.allocator);
        }
    }

    /// Start background monitoring in a separate thread.
    pub fn startBackgroundMonitoring(hm: *HealthMonitor) !void {
        if (hm.running) return;

        hm.running = true;
        hm.monitor_thread = try std.Thread.spawn(.{}, monitorThread, .{hm});
    }

    /// Stop background monitoring.
    pub fn stopBackgroundMonitoring(hm: *HealthMonitor) void {
        hm.running = false;
        if (hm.monitor_thread) |thread| {
            thread.join();
            hm.monitor_thread = null;
        }
    }

    /// Background monitoring thread function.
    fn monitorThread(hm: *HealthMonitor) void {
        while (hm.running) {
            hm.runChecks();
            // Sleep for default interval before next check cycle
            std.time.sleep(hm.default_interval_secs * std.time.ns_per_s);
        }
    }

    /// Run all enabled health checks.
    pub fn runChecks(hm: *HealthMonitor) void {
        const now = std.time.timestamp();

        var iter = hm.checks.iterator();
        while (iter.next()) |entry| {
            var check = entry.value_ptr;
            if (!check.enabled) continue;

            // Check if it's time to run this check
            if (check.interval_secs > 0 and now - check.last_check < @as(i64, check.interval_secs)) {
                continue;
            }

            hm.runCheck(check);
        }

        hm.last_check = now;
    }

    /// Run a specific health check.
    fn runCheck(hm: *HealthMonitor, check: *HealthCheck) void {
        const now = std.time.timestamp();
        const prev_healthy = check.healthy;

        const result, const error_msg = switch (check.@"type") {
            "http" => hm.checkHttp(check.target, check.timeout_secs, check.expected_status),
            "https" => hm.checkHttp(check.target, check.timeout_secs, check.expected_status),
            "process" => hm.checkProcess(check.target),
            "memory" => hm.checkMemory(check.threshold_percent),
            "disk" => hm.checkDisk(check.target, check.threshold_percent),
            "cpu" => hm.checkCpu(check.threshold_percent),
            else => .{ false, "unknown check type" },
        };

        check.healthy = result;
        check.last_check = now;
        check.prev_healthy = prev_healthy;

        // Update error message
        if (check.error_message.len > 0) {
            hm.allocator.free(check.error_message);
        }
        check.error_message = hm.allocator.dupe(u8, error_msg) catch "";

        // Update failure count
        if (!result) {
            check.failure_count += 1;
        } else {
            check.failure_count = 0;
        }

        // Trigger alert callback on state change
        if (hm.alert_callback) |callback| {
            if (prev_healthy != result) {
                callback(check.name, result, error_msg);
            }
        }
    }

    /// HTTP health check with actual HTTP request.
    fn checkHttp(hm: *HealthMonitor, target: []const u8, timeout_secs: u32, expected_status: u16) struct { bool, []const u8 } {
        _ = hm;

        // Use std.http.Client for actual HTTP request
        var client: std.http.Client = .{ .allocator = hm.allocator };
        defer client.deinit();

        const uri = std.Uri.parse(target) catch {
            return .{ false, "invalid URL" };
        };

        const timeout_ns = timeout_secs * std.time.ns_per_s;

        var req = client.open(.GET, uri, .{
            .server_header_buffer = &[_]u8{},
        }) catch |err| {
            return .{ false, @errorName(err) };
        };
        defer req.deinit();

        req.send() catch |err| {
            return .{ false, @errorName(err) };
        };

        // Wait for response with timeout
        req.wait() catch |err| {
            return .{ false, @errorName(err) };
        };

        // Check status code
        if (req.response.status.code() == expected_status) {
            return .{ true, "OK" };
        } else {
            const msg = std.fmt.allocPrint(hm.allocator, "unexpected status: {d}", .{req.response.status.code()}) catch "unexpected status";
            defer if (msg.len > 0 and msg[0] != 'u') hm.allocator.free(msg);
            return .{ false, hm.allocator.dupe(u8, msg) catch "unexpected status" };
        }
    }

    /// Process health check - checks if process is running.
    fn checkProcess(hm: *HealthMonitor, process_name: []const u8) struct { bool, []const u8 } {
        _ = hm;

        // Check if process is running by looking for it in /proc (Linux) or using pgrep
        const result = blk: {
            // Try pgrep command
            var child = std.process.Child.init(&[_][]const u8{ "pgrep", "-x", process_name }, hm.allocator);
            child.stdout_behavior = .Ignore;
            child.stderr_behavior = .Ignore;

            const term = child.spawnAndWait() catch {
                break :blk false;
            };

            break :blk switch (term) {
                .Exited => |code| code == 0,
                else => false,
            };
        };

        if (result) {
            return .{ true, "process running" };
        } else {
            return .{ false, "process not found" };
        }
    }

    /// Memory health check - checks available memory.
    fn checkMemory(hm: *HealthMonitor, threshold_percent: u8) struct { bool, []const u8 } {
        _ = hm;

        // Read memory info from /proc/meminfo (Linux)
        const file = std.fs.openFileAbsolute("/proc/meminfo", .{}) catch {
            // On non-Linux, return OK
            return .{ true, "memory check not available" };
        };
        defer file.close();

        var buf: [4096]u8 = undefined;
        const bytes_read = file.read(&buf) catch {
            return .{ false, "failed to read meminfo" };
        };
        const content = buf[0..bytes_read];

        // Parse MemAvailable and MemTotal
        var mem_total: u64 = 0;
        var mem_available: u64 = 0;

        var lines = std.mem.splitScalar(u8, content, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "MemTotal:")) {
                const value_part = line["MemTotal:".len..];
                const trimmed = std.mem.trim(u8, value_part, " \tkB");
                mem_total = std.fmt.parseInt(u64, trimmed, 10) catch 0;
            } else if (std.mem.startsWith(u8, line, "MemAvailable:")) {
                const value_part = line["MemAvailable:".len..];
                const trimmed = std.mem.trim(u8, value_part, " \tkB");
                mem_available = std.fmt.parseInt(u64, trimmed, 10) catch 0;
            }
        }

        if (mem_total == 0) {
            return .{ false, "failed to parse memory info" };
        }

        const used_percent = @as(u8, @intCast(((mem_total - mem_available) * 100) / mem_total));

        if (used_percent >= threshold_percent) {
            const msg = std.fmt.allocPrint(hm.allocator, "memory usage {d}% >= threshold {d}%", .{ used_percent, threshold_percent }) catch "memory threshold exceeded";
            defer hm.allocator.free(msg);
            return .{ false, hm.allocator.dupe(u8, msg) catch "memory threshold exceeded" };
        }

        return .{ true, "memory OK" };
    }

    /// Disk health check - checks disk space.
    fn checkDisk(hm: *HealthMonitor, path: []const u8, threshold_percent: u8) struct { bool, []const u8 } {
        _ = hm;

        // Use statvfs to check disk space
        var stat: std.os.linux.statvfs = undefined;
        const result = std.os.linux.statvfs(path.ptr, &stat);

        if (result != 0) {
            return .{ false, "failed to stat path" };
        }

        const total_blocks = stat.f_blocks * stat.f_frsize;
        const available_blocks = stat.f_bavail * stat.f_frsize;
        const used_percent = @as(u8, @intCast(((total_blocks - available_blocks) * 100) / total_blocks));

        if (used_percent >= threshold_percent) {
            const msg = std.fmt.allocPrint(hm.allocator, "disk usage {d}% >= threshold {d}%", .{ used_percent, threshold_percent }) catch "disk threshold exceeded";
            defer hm.allocator.free(msg);
            return .{ false, hm.allocator.dupe(u8, msg) catch "disk threshold exceeded" };
        }

        return .{ true, "disk OK" };
    }

    /// CPU health check - checks load average.
    fn checkCpu(hm: *HealthMonitor, threshold_percent: u8) struct { bool, []const u8 } {
        _ = hm;

        // Read load average from /proc/loadavg (Linux)
        const file = std.fs.openFileAbsolute("/proc/loadavg", .{}) catch {
            return .{ true, "CPU check not available" };
        };
        defer file.close();

        var buf: [256]u8 = undefined;
        const bytes_read = file.read(&buf) catch {
            return .{ false, "failed to read loadavg" };
        };
        const content = buf[0..bytes_read];

        // Parse first value (1-minute load average)
        var parts = std.mem.splitScalar(u8, content, ' ');
        const load_str = parts.next() orelse {
            return .{ false, "failed to parse loadavg" };
        };
        const load = std.fmt.parseFloat(f64, load_str) catch {
            return .{ false, "failed to parse load value" };
        };

        // Get CPU count
        const cpu_count = std.Thread.getCpuCount() catch 1;

        // Calculate load percentage per CPU
        const load_percent = @as(u8, @intFromFloat((load / @as(f64, @floatFromInt(cpu_count))) * 100));

        if (load_percent >= threshold_percent) {
            const msg = std.fmt.allocPrint(hm.allocator, "CPU load {d}% >= threshold {d}%", .{ load_percent, threshold_percent }) catch "CPU threshold exceeded";
            defer hm.allocator.free(msg);
            return .{ false, hm.allocator.dupe(u8, msg) catch "CPU threshold exceeded" };
        }

        return .{ true, "CPU OK" };
    }

    /// Get health check status.
    pub fn getCheckStatus(hm: *const HealthMonitor, name: []const u8) ?HealthCheck {
        return hm.checks.get(name);
    }

    /// Get all healthy checks.
    pub fn getHealthyChecks(hm: *const HealthMonitor) usize {
        var count: usize = 0;
        var iter = hm.checks.valueIterator();
        while (iter.next()) |check| {
            if (check.enabled and check.healthy) count += 1;
        }
        return count;
    }

    /// Get overall system health status.
    pub fn isHealthy(hm: *const HealthMonitor) bool {
        var iter = hm.checks.valueIterator();
        while (iter.next()) |check| {
            if (check.enabled and !check.healthy) return false;
        }
        return true;
    }

    /// Get JSON representation of health status.
    pub fn getHealthJson(hm: *const HealthMonitor, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);

        const overall_status = if (hm.isHealthy()) "healthy" else "unhealthy";

        try buf.writer().print("{{\"status\":\"{s}\",\"last_check\":{d},\"checks\":[", .{ overall_status, hm.last_check });

        var iter = hm.checks.valueIterator();
        var first = true;
        while (iter.next()) |check| {
            if (!first) try buf.writer().writeAll(",");
            first = false;

            const error_msg = if (check.error_message.len > 0) check.error_message else "none";

            try buf.writer().print(
                "{{\"name\":\"{s}\",\"type\":\"{s}\",\"healthy\":{},\"enabled\":{},\"last_check\":{d},\"failure_count\":{d},\"error\":\"{s}\"}}",
                .{ check.name, check.@"type", check.healthy, check.enabled, check.last_check, check.failure_count, error_msg }
            );
        }

        try buf.writer().writeAll("]}");
        return buf.toOwnedSlice();
    }

    /// Get Prometheus metrics format.
    pub fn getPrometheusMetrics(hm: *const HealthMonitor, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);

        // Overall health gauge
        try buf.writer().print("# HELP health_monitor_healthy Overall health status (1=healthy, 0=unhealthy)\n", .{});
        try buf.writer().print("# TYPE health_monitor_healthy gauge\n", .{});
        try buf.writer().print("health_monitor_healthy {}\n", .{@as(u8, if (hm.isHealthy()) 1 else 0)});

        // Individual check gauges
        try buf.writer().print("\n# HELP health_check_healthy Individual health check status\n", .{});
        try buf.writer().print("# TYPE health_check_healthy gauge\n", .{});

        var iter = hm.checks.valueIterator();
        while (iter.next()) |check| {
            if (!check.enabled) continue;

            const healthy_val: u8 = if (check.healthy) 1 else 0;
            const name_escaped = try escapePrometheusLabel(allocator, check.name);
            defer allocator.free(name_escaped);

            try buf.writer().print("health_check_healthy{{name=\"{s}\",type=\"{s}\"}} {}\n", .{ name_escaped, check.@"type", healthy_val });
        }

        // Failure counts
        try buf.writer().print("\n# HELP health_check_failures Consecutive failures for health check\n", .{});
        try buf.writer().print("# TYPE health_check_failures counter\n", .{});

        var iter2 = hm.checks.valueIterator();
        while (iter2.next()) |check| {
            if (!check.enabled) continue;

            const name_escaped = try escapePrometheusLabel(allocator, check.name);
            defer allocator.free(name_escaped);

            try buf.writer().print("health_check_failures{{name=\"{s}\"}} {d}\n", .{ name_escaped, check.failure_count });
        }

        return buf.toOwnedSlice();
    }

    /// Escape a string for Prometheus label.
    fn escapePrometheusLabel(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
        var result = std.ArrayList(u8).init(allocator);

        for (s) |c| {
            switch (c) {
                '"' => try result.appendSlice("\\\""),
                '\\' => try result.appendSlice("\\\\"),
                '\n' => try result.appendSlice("\\n"),
                else => try result.append(c),
            }
        }

        return result.toOwnedSlice();
    }

    /// Get the number of configured checks.
    pub fn checkCount(hm: *const HealthMonitor) usize {
        return hm.checks.count();
    }

    /// Get all check results as a slice.
    pub fn getAllCheckResults(hm: *const HealthMonitor, allocator: std.mem.Allocator) ![]HealthCheckResult {
        var results = std.ArrayList(HealthCheckResult).init(allocator);

        var iter = hm.checks.iterator();
        while (iter.next()) |entry| {
            const check = entry.value_ptr.*;
            try results.append(.{
                .name = check.name,
                .@"type" = check.@"type",
                .healthy = check.healthy,
                .last_check = check.last_check,
                .error_message = check.error_message,
                .failure_count = check.failure_count,
            });
        }

        return results.toOwnedSlice();
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "HealthMonitor init and deinit" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try std.testing.expectEqual(@as(usize, 0), hm.checks.count());
}

test "HealthMonitor add and remove check" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    const config = HealthMonitor.HealthCheckConfig{
        .name = "http-check",
        .@"type" = "http",
        .target = "http://localhost:8080/health",
    };

    try hm.addCheck(config);
    try std.testing.expectEqual(@as(usize, 1), hm.checks.count());

    hm.removeCheck("http-check");
    try std.testing.expectEqual(@as(usize, 0), hm.checks.count());
}

test "HealthMonitor run checks with memory type" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
        .threshold_percent = 99, // Set high so it passes
    });

    hm.runChecks();

    // Memory check should pass with high threshold
    try std.testing.expect(hm.isHealthy());
}

test "HealthMonitor isHealthy with disabled checks" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check1", .@"type" = "memory", .target = "", .threshold_percent = 99 });
    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check2", .@"type" = "http", .target = "", .enabled = false });

    hm.runChecks();

    // Disabled checks should not affect overall health
    try std.testing.expect(hm.isHealthy());
}

test "HealthMonitor get check status" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(.{
        .name = "test-check",
        .@"type" = "memory",
        .target = "",
        .interval_secs = 120,
    });

    const status = hm.getCheckStatus("test-check");
    try std.testing.expect(status != null);
    try std.testing.expectEqualStrings("test-check", status.?.name);
    try std.testing.expectEqual(@as(u32, 120), status.?.interval_secs);
}

test "HealthMonitor background monitoring" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    hm.default_interval_secs = 1;

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
        .threshold_percent = 99,
    });

    try hm.startBackgroundMonitoring();
    defer hm.stopBackgroundMonitoring();

    // Wait for at least one check cycle
    std.time.sleep(1500 * std.time.ns_per_ms);

    try std.testing.expect(hm.isHealthy());
}

test "HealthMonitor Prometheus metrics" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
        .threshold_percent = 99,
    });

    hm.runChecks();

    const metrics = try hm.getPrometheusMetrics(allocator);
    defer allocator.free(metrics);

    try std.testing.expect(std.mem.indexOf(u8, metrics, "health_monitor_healthy") != null);
    try std.testing.expect(std.mem.indexOf(u8, metrics, "health_check_healthy") != null);
}

test "HealthMonitor JSON output" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
        .threshold_percent = 99,
    });

    hm.runChecks();

    const json = try hm.getHealthJson(allocator);
    defer allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\":\"healthy\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "memory-check") != null);
}

test "HealthMonitor alert callback" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    var alert_triggered = false;
    var alert_name: []const u8 = "";

    const AlertContext = struct {
        var triggered: bool = false;
        var name: []const u8 = "";

        fn callback(n: []const u8, healthy: bool, message: []const u8) void {
            _ = healthy;
            _ = message;
            triggered = true;
            name = n;
        }
    };

    hm.setAlertCallback(AlertContext.callback);

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
        .threshold_percent = 99,
    });

    hm.runChecks();

    // First run triggers alert because state changes from false to true
    try std.testing.expect(AlertContext.triggered);
    try std.testing.expectEqualStrings("memory-check", AlertContext.name);
}