//! Log Diagnostic System — Centralized log collection and querying.
//!
//! Provides in-memory log collection with filtering, querying, and export capabilities.

const std = @import("std");

/// Log level enumeration
pub const LogLevel = enum(u8) {
    err = 0,
    warn = 1,
    info = 2,
    debug = 3,

    pub fn fromStr(s: []const u8) LogLevel {
        if (std.mem.eql(u8, s, "err") or std.mem.eql(u8, s, "error")) return .err;
        if (std.mem.eql(u8, s, "warn") or std.mem.eql(u8, s, "warning")) return .warn;
        if (std.mem.eql(u8, s, "debug")) return .debug;
        return .info;
    }

    pub fn toString(level: LogLevel) []const u8 {
        return switch (level) {
            .err => "error",
            .warn => "warn",
            .info => "info",
            .debug => "debug",
        };
    }
};

/// A single log entry
pub const LogEntry = struct {
    timestamp: i64,
    level: LogLevel,
    component: []const u8,
    message: []const u8,

    pub fn formatJson(entry: *const LogEntry, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        try buf.append('{');
        try buf.appendSlice("\"timestamp\":");
        try std.fmt.formatInt(entry.timestamp, 10, .lower, .{}, buf.writer());
        try buf.append(',');
        try buf.appendSlice("\"level\":\"");
        try buf.appendSlice(LogLevel.toString(entry.level));
        try buf.appendSlice("\",\"component\":\"");
        try buf.appendSlice(entry.component);
        try buf.appendSlice("\",\"message\":\"");
        try buf.appendSlice(entry.message);
        try buf.appendSlice("\"}");

        return buf.toOwnedSlice();
    }
};

/// Log collector with in-memory storage
pub const LogCollector = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(LogEntry),
    max_entries: usize,
    min_level: LogLevel,

    pub fn init(allocator: std.mem.Allocator, max_entries: usize) LogCollector {
        return .{
            .allocator = allocator,
            .entries = std.ArrayList(LogEntry).init(allocator),
            .max_entries = max_entries,
            .min_level = .info,
        };
    }

    pub fn deinit(collector: *LogCollector) void {
        collector.entries.deinit();
    }

    /// Log a message
    pub fn log(collector: *LogCollector, level: LogLevel, component: []const u8, message: []const u8) !void {
        // Skip if below minimum level
        if (@intFromEnum(level) < @intFromEnum(collector.min_level)) {
            return;
        }

        const entry = LogEntry{
            .timestamp = std.time.timestamp(),
            .level = level,
            .component = try collector.allocator.dupe(u8, component),
            .message = try collector.allocator.dupe(u8, message),
        };
        try collector.entries.append(entry);

        // Trim if over max
        if (collector.entries.items.len > collector.max_entries) {
            const removed = collector.entries.orderedRemove(0);
            collector.allocator.free(removed.component);
            collector.allocator.free(removed.message);
        }
    }

    /// Log error
    pub fn err(collector: *LogCollector, component: []const u8, message: []const u8) !void {
        try collector.log(.err, component, message);
    }

    /// Log warning
    pub fn warn(collector: *LogCollector, component: []const u8, message: []const u8) !void {
        try collector.log(.warn, component, message);
    }

    /// Log info
    pub fn info(collector: *LogCollector, component: []const u8, message: []const u8) !void {
        try collector.log(.info, component, message);
    }

    /// Log debug
    pub fn debug(collector: *LogCollector, component: []const u8, message: []const u8) !void {
        try collector.log(.debug, component, message);
    }

    /// Get all entries
    pub fn getEntries(collector: *const LogCollector) []const LogEntry {
        return collector.entries.items;
    }

    /// Get entries filtered by level
    pub fn getEntriesByLevel(collector: *const LogCollector, level: LogLevel) []LogEntry {
        var result = std.ArrayList(LogEntry).init(collector.allocator);
        for (collector.entries.items) |entry| {
            if (entry.level == level) {
                result.append(entry) catch {};
            }
        }
        return result.toOwnedSlice() catch &.{};
    }

    /// Get entries filtered by component
    pub fn getEntriesByComponent(collector: *const LogCollector, component: []const u8) []LogEntry {
        var result = std.ArrayList(LogEntry).init(collector.allocator);
        for (collector.entries.items) |entry| {
            if (std.mem.eql(u8, entry.component, component)) {
                result.append(entry) catch {};
            }
        }
        return result.toOwnedSlice() catch &.{};
    }

    /// Search entries by message content
    pub fn search(collector: *const LogCollector, query: []const u8) []LogEntry {
        var result = std.ArrayList(LogEntry).init(collector.allocator);
        for (collector.entries.items) |entry| {
            if (std.mem.indexOf(u8, entry.message, query) != null) {
                result.append(entry) catch {};
            }
        }
        return result.toOwnedSlice() catch &.{};
    }

    /// Get entries with pagination
    pub fn getPage(collector: *const LogCollector, offset: usize, limit: usize) []LogEntry {
        const start = if (offset < collector.entries.items.len) offset else collector.entries.items.len;
        const end = if (start + limit < collector.entries.items.len) start + limit else collector.entries.items.len;
        if (start >= end) return &.{};

        return collector.entries.items[start..end];
    }

    /// Format all entries as JSON array
    pub fn formatJson(collector: *const LogCollector, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        try buf.append('[');
        for (collector.entries.items, 0..) |entry, i| {
            if (i > 0) try buf.append(',');
            const json = try entry.formatJson(allocator);
            defer allocator.free(json);
            try buf.appendSlice(json);
        }
        try buf.append(']');

        return buf.toOwnedSlice();
    }

    /// Format filtered entries as JSON
    pub fn formatFilteredJson(
        collector: *const LogCollector,
        allocator: std.mem.Allocator,
        level: ?LogLevel,
        component: ?[]const u8,
        query: ?[]const u8,
        offset: usize,
        limit: usize,
    ) ![]u8 {
        var filtered = std.ArrayList(LogEntry).init(allocator);
        defer filtered.deinit();

        for (collector.entries.items) |entry| {
            var matches = true;
            if (level) |l| {
                matches = matches and entry.level == l;
            }
            if (component) |c| {
                matches = matches and std.mem.eql(u8, entry.component, c);
            }
            if (query) |q| {
                matches = matches and std.mem.indexOf(u8, entry.message, q) != null;
            }
            if (matches) {
                try filtered.append(entry);
            }
        }

        const start = if (offset < filtered.items.len) offset else filtered.items.len;
        const end = if (start + limit < filtered.items.len) start + limit else filtered.items.len;

        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        try buf.appendSlice("{\"total\":");
        try std.fmt.formatInt(filtered.items.len, 10, .lower, .{}, buf.writer());
        try buf.appendSlice(",\"entries\":[');
        for (filtered.items[start..end], 0..) |entry, i| {
            if (i > 0) try buf.append(',');
            const json = try entry.formatJson(allocator);
            defer allocator.free(json);
            try buf.appendSlice(json);
        }
        try buf.appendSlice("]}");

        return buf.toOwnedSlice();
    }

    /// Get log statistics
    pub fn getStats(collector: *const LogCollector, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);
        defer buf.deinit();

        var err_count: usize = 0;
        var warn_count: usize = 0;
        var info_count: usize = 0;
        var debug_count: usize = 0;

        for (collector.entries.items) |entry| {
            switch (entry.level) {
                .err => err_count += 1,
                .warn => warn_count += 1,
                .info => info_count += 1,
                .debug => debug_count += 1,
            }
        }

        try buf.appendSlice("{\"total\":");
        try std.fmt.formatInt(collector.entries.items.len, 10, .lower, .{}, buf.writer());
        try buf.appendSlice(",\"by_level\":{");
        try buf.appendSlice("\"error\":");
        try std.fmt.formatInt(err_count, 10, .lower, .{}, buf.writer());
        try buf.appendSlice(",\"warn\":");
        try std.fmt.formatInt(warn_count, 10, .lower, .{}, buf.writer());
        try buf.appendSlice(",\"info\":");
        try std.fmt.formatInt(info_count, 10, .lower, .{}, buf.writer());
        try buf.appendSlice(",\"debug\":");
        try std.fmt.formatInt(debug_count, 10, .lower, .{}, buf.writer());
        try buf.appendSlice("}}");

        return buf.toOwnedSlice();
    }

    /// Clear all entries
    pub fn clear(collector: *LogCollector) void {
        for (collector.entries.items) |entry| {
            collector.allocator.free(entry.component);
            collector.allocator.free(entry.message);
        }
        collector.entries.clearRetainingCapacity();
    }

    /// Set minimum log level
    pub fn setMinLevel(collector: *LogCollector, level: LogLevel) void {
        collector.min_level = level;
    }

    /// Get unique component names
    pub fn getComponents(collector: *const LogCollector, allocator: std.mem.Allocator) ![]const []const u8 {
        var components = std.StringHashMap(void).init(allocator);
        defer components.deinit();

        for (collector.entries.items) |entry| {
            try components.put(entry.component, {});
        }

        var result = try allocator.alloc([]const u8, components.count());
        var i: usize = 0;
        var iter = components.keyIterator();
        while (iter.next()) |key| {
            result[i] = key.*;
            i += 1;
        }

        return result;
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "LogCollector init" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    try std.testing.expectEqual(@as(usize, 0), collector.entries.items.len);
    try std.testing.expectEqual(@as(usize, 100), collector.max_entries);
}

test "LogCollector log entries" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    try collector.info("test", "Hello world");
    try collector.err("test", "Error occurred");

    try std.testing.expectEqual(@as(usize, 2), collector.entries.items.len);
}

test "LogCollector level filtering" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    collector.min_level = .warn;

    try collector.debug("test", "Debug message");
    try collector.info("test", "Info message");
    try collector.warn("test", "Warn message");
    try collector.err("test", "Error message");

    try std.testing.expectEqual(@as(usize, 2), collector.entries.items.len);
}

test "LogCollector search" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    try collector.info("test", "Hello world");
    try collector.info("test", "Error in code");
    try collector.info("test", "Another message");

    const results = collector.search("Error");
    defer allocator.free(results);

    try std.testing.expectEqual(@as(usize, 1), results.len);
}

test "LogCollector pagination" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    for (0..10) |i| {
        try collector.info("test", try std.fmt.allocPrint(allocator, "Message {d}", .{i}));
    }

    const page = collector.getPage(2, 3);
    defer allocator.free(page);

    try std.testing.expectEqual(@as(usize, 3), page.len);
}

test "LogCollector formatJson" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    try collector.info("test", "Hello");

    const json = try collector.formatJson(allocator);
    defer allocator.free(json);

    try std.testing.expect(json.len > 0);
}

test "LogCollector getStats" {
    const allocator = std.testing.allocator;
    var collector = LogCollector.init(allocator, 100);
    defer collector.deinit();

    try collector.info("test", "Info 1");
    try collector.warn("test", "Warn 1");
    try collector.err("test", "Err 1");
    try collector.info("test", "Info 2");

    const stats = try collector.getStats(allocator);
    defer allocator.free(stats);

    try std.testing.expect(std.mem.indexOf(u8, stats, "\"total\":4") != null);
}
