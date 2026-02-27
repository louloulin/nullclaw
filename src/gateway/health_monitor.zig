//! Health Monitor — system health checks and monitoring.
//!
//! Provides:
//!   - Endpoint health checks
//!   - Resource monitoring
//!   - Alert generation

const std = @import("std");

pub const HealthMonitor = struct {
    allocator: std.mem.Allocator,
    /// Health checks indexed by name.
    checks: std.StringHashMap(HealthCheck),
    /// Last check timestamp.
    last_check: i64,

    pub const HealthCheck = struct {
        name: []const u8,
        /// Check type: http, process, memory, disk.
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
        /// Last error message.
        error_message: []const u8,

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
            };
        }
    };

    pub const HealthCheckConfig = struct {
        name: []const u8,
        @"type": []const u8,
        target: []const u8,
        enabled: bool = true,
        interval_secs: u32 = 60,
        timeout_secs: u32 = 10,
    };

    /// Initialize a new health monitor.
    pub fn init(allocator: std.mem.Allocator) !HealthMonitor {
        return .{
            .allocator = allocator,
            .checks = std.StringHashMap(HealthCheck).init(allocator),
            .last_check = std.time.timestamp(),
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(hm: *HealthMonitor) void {
        hm.checks.deinit();
    }

    /// Add a health check.
    pub fn addCheck(hm: *HealthMonitor, config: HealthCheckConfig) !void {
        var check = HealthCheck.init(config.name, config.@"type", config.target);
        check.enabled = config.enabled;
        check.interval_secs = config.interval_secs;
        check.timeout_secs = config.timeout_secs;

        try hm.checks.put(try hm.allocator.dupe(u8, config.name), check);
    }

    /// Remove a health check.
    pub fn removeCheck(hm: *HealthMonitor, name: []const u8) void {
        _ = hm.checks.remove(name);
    }

    /// Run all enabled health checks.
    pub fn runChecks(hm: *HealthMonitor) void {
        const now = std.time.timestamp();

        var iter = hm.checks.valueIterator();
        while (iter.next()) |check| {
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

        const result = switch (check.@"type") {
            "http" => hm.checkHttp(check.target),
            "process" => hm.checkProcess(check.target),
            "memory" => hm.checkMemory(),
            "disk" => hm.checkDisk(check.target),
            else => false,
        };

        check.healthy = result;
        check.last_check = now;
    }

    /// HTTP health check (simple connection test).
    fn checkHttp(hm: *HealthMonitor, target: []const u8) bool {
        _ = hm;
        // Simple HTTP check - in production, would make actual HTTP request
        // For now, just return true if target is not empty
        return target.len > 0;
    }

    /// Process health check.
    fn checkProcess(hm: *HealthMonitor, process_name: []const u8) bool {
        _ = hm;
        // Would check if process is running
        // For now, return true if name is not empty
        return process_name.len > 0;
    }

    /// Memory health check.
    fn checkMemory(hm: *HealthMonitor) bool {
        _ = hm;
        // Would check memory usage
        // For now, always return true
        return true;
    }

    /// Disk health check.
    fn checkDisk(hm: *HealthMonitor, path: []const u8) bool {
        _ = hm;
        // Would check disk space
        // For now, return true if path is not empty
        return path.len > 0;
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

        try buf.writer().print("{{\"status\":\"{s}\",\"checks\":[", .{overall_status});

        var iter = hm.checks.valueIterator();
        var first = true;
        while (iter.next()) |check| {
            if (!first) try buf.writer().writeAll(",");
            first = false;

            try buf.writer().print(
                "{{\"name\":\"{s}\",\"type\":\"{s}\",\"healthy\":{},\"last_check\":{d}}}",
                .{ check.name, check.@"type", check.healthy, check.last_check }
            );
        }

        try buf.writer().writeAll("]}");
        return buf.toOwnedSlice();
    }

    /// Get the number of configured checks.
    pub fn checkCount(hm: *const HealthMonitor) usize {
        return hm.checks.count();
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

test "HealthMonitor run checks" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(.{
        .name = "http-check",
        .@"type" = "http",
        .target = "http://localhost:8080/health",
    });

    try hm.addCheck(.{
        .name = "memory-check",
        .@"type" = "memory",
        .target = "",
    });

    hm.runChecks();

    // Basic checks should pass (they just check if target is non-empty)
    try std.testing.expect(hm.isHealthy());
}

test "HealthMonitor healthy check count" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check1", .@"type" = "http", .target = "http://a.com" });
    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check2", .@"type" = "http", .target = "http://b.com" });
    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check3", .@"type" = "http", .target = "", .enabled = false });

    hm.runChecks();

    try std.testing.expectEqual(@as(usize, 2), hm.getHealthyChecks());
}

test "HealthMonitor isHealthy with disabled checks" {
    const allocator = std.testing.allocator;
    var hm = try HealthMonitor.init(allocator);
    defer hm.deinit();

    try hm.addCheck(HealthMonitor.HealthCheckConfig{ .name = "check1", .@"type" = "http", .target = "http://a.com" });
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
