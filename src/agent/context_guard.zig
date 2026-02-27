//! Context Window Guard — monitors token usage and triggers compaction.
//!
//! This module provides context window protection inspired by OpenClaw's
//! context-window-guard.ts. It evaluates token usage against limits and
//! recommends compaction actions.

const std = @import("std");

/// Default minimum tokens to keep available (hard limit).
pub const CONTEXT_WINDOW_HARD_MIN_TOKENS: u64 = 4096;

/// Default warning threshold (soft limit).
pub const CONTEXT_WINDOW_WARN_BELOW_TOKENS: u64 = 8192;

/// Action to take based on context window evaluation.
pub const GuardAction = union(enum) {
    /// Context is OK, no action needed
    ok: void,
    /// Warning: context is getting low
    warn: u64, // remaining tokens
    /// Force compaction required
    force_compact: void,
};

/// Context window guard for monitoring token usage.
pub const ContextWindowGuard = struct {
    /// Hard minimum - compaction is forced below this
    hard_min_tokens: u64,
    /// Warning threshold - emit warning below this
    warn_below_tokens: u64,
    /// Maximum context tokens (model limit)
    max_tokens: u64,

    const Self = @This();

    /// Initialize with defaults.
    pub fn init(max_tokens: u64) Self {
        return .{
            .hard_min_tokens = CONTEXT_WINDOW_HARD_MIN_TOKENS,
            .warn_below_tokens = CONTEXT_WINDOW_WARN_BELOW_TOKENS,
            .max_tokens = max_tokens,
        };
    }

    /// Initialize with custom thresholds.
    pub fn initWithThresholds(max_tokens: u64, hard_min: u64, warn_below: u64) Self {
        return .{
            .hard_min_tokens = hard_min,
            .warn_below_tokens = warn_below,
            .max_tokens = max_tokens,
        };
    }

    /// Evaluate current token usage and return recommended action.
    pub fn evaluate(guard: *const Self, current_tokens: u64) GuardAction {
        const remaining = if (current_tokens >= guard.max_tokens)
            0
        else
            guard.max_tokens - current_tokens;

        if (remaining < guard.hard_min_tokens) {
            return GuardAction{ .force_compact = {} };
        } else if (remaining < guard.warn_below_tokens) {
            return GuardAction{ .warn = remaining };
        }
        return GuardAction{ .ok = {} };
    }

    /// Check if compaction should be forced.
    pub fn shouldForceCompact(guard: *const Self, current_tokens: u64) bool {
        return switch (guard.evaluate(current_tokens)) {
            .force_compact => true,
            else => false,
        };
    }

    /// Check if a warning should be emitted.
    pub fn shouldWarn(guard: *const Self, current_tokens: u64) bool {
        return switch (guard.evaluate(current_tokens)) {
            .warn => true,
            else => false,
        };
    }

    /// Get remaining tokens before hitting the limit.
    pub fn remainingTokens(guard: *const Self, current_tokens: u64) u64 {
        return if (current_tokens >= guard.max_tokens)
            0
        else
            guard.max_tokens - current_tokens;
    }

    /// Get percentage of context window used.
    pub fn usagePercent(guard: *const Self, current_tokens: u64) f64 {
        if (guard.max_tokens == 0) return 0.0;
        return (@as(f64, @floatFromInt(current_tokens)) / @as(f64, @floatFromInt(guard.max_tokens))) * 100.0;
    }

    /// Get a status string for logging.
    pub fn getStatusString(guard: *const Self, allocator: std.mem.Allocator, current_tokens: u64) ![]const u8 {
        const remaining = guard.remainingTokens(current_tokens);
        const pct = guard.usagePercent(current_tokens);

        return switch (guard.evaluate(current_tokens)) {
            .ok => std.fmt.allocPrint(allocator, "OK ({d:.1}% used, {d} remaining)", .{ pct, remaining }),
            .warn => |tokens| std.fmt.allocPrint(allocator, "WARNING ({d:.1}% used, {d} remaining)", .{ pct, tokens }),
            .force_compact => std.fmt.allocPrint(allocator, "CRITICAL ({d:.1}% used, compaction required)", .{pct}),
        };
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "ContextWindowGuard init with defaults" {
    const guard = ContextWindowGuard.init(128000);
    try std.testing.expectEqual(@as(u64, 128000), guard.max_tokens);
    try std.testing.expectEqual(@as(u64, CONTEXT_WINDOW_HARD_MIN_TOKENS), guard.hard_min_tokens);
    try std.testing.expectEqual(@as(u64, CONTEXT_WINDOW_WARN_BELOW_TOKENS), guard.warn_below_tokens);
}

test "ContextWindowGuard init with custom thresholds" {
    const guard = ContextWindowGuard.initWithThresholds(100000, 2000, 5000);
    try std.testing.expectEqual(@as(u64, 100000), guard.max_tokens);
    try std.testing.expectEqual(@as(u64, 2000), guard.hard_min_tokens);
    try std.testing.expectEqual(@as(u64, 5000), guard.warn_below_tokens);
}

test "ContextWindowGuard evaluate OK" {
    const guard = ContextWindowGuard.init(128000);
    // Using 50% = 64000 tokens, remaining = 64000
    const action = guard.evaluate(64000);
    try std.testing.expect(action == .ok);
}

test "ContextWindowGuard evaluate warn" {
    const guard = ContextWindowGuard.init(128000);
    // Using 95% = 121600 tokens, remaining = 6400 (below warn threshold of 8192)
    const action = guard.evaluate(121600);
    try std.testing.expect(action == .warn);
    try std.testing.expectEqual(@as(u64, 6400), action.warn);
}

test "ContextWindowGuard evaluate force_compact" {
    const guard = ContextWindowGuard.init(128000);
    // Using 99% = 126720 tokens, remaining = 1280 (below hard min of 4096)
    const action = guard.evaluate(126720);
    try std.testing.expect(action == .force_compact);
}

test "ContextWindowGuard shouldForceCompact" {
    const guard = ContextWindowGuard.init(128000);
    try std.testing.expect(!guard.shouldForceCompact(64000)); // 50%
    try std.testing.expect(!guard.shouldForceCompact(121600)); // 95%
    try std.testing.expect(guard.shouldForceCompact(126720)); // 99%
}

test "ContextWindowGuard shouldWarn" {
    const guard = ContextWindowGuard.init(128000);
    try std.testing.expect(!guard.shouldWarn(64000)); // 50%
    try std.testing.expect(guard.shouldWarn(121600)); // 95%
    try std.testing.expect(!guard.shouldWarn(126720)); // 99% - past warning into force
}

test "ContextWindowGuard remainingTokens" {
    const guard = ContextWindowGuard.init(100000);
    try std.testing.expectEqual(@as(u64, 50000), guard.remainingTokens(50000));
    try std.testing.expectEqual(@as(u64, 0), guard.remainingTokens(100000));
    try std.testing.expectEqual(@as(u64, 0), guard.remainingTokens(150000)); // over limit
}

test "ContextWindowGuard usagePercent" {
    const guard = ContextWindowGuard.init(100000);
    try std.testing.expectEqual(@as(f64, 0.0), guard.usagePercent(0));
    try std.testing.expectEqual(@as(f64, 50.0), guard.usagePercent(50000));
    try std.testing.expectEqual(@as(f64, 100.0), guard.usagePercent(100000));
}

test "ContextWindowGuard getStatusString" {
    const allocator = std.testing.allocator;
    const guard = ContextWindowGuard.init(100000);

    const ok_status = try guard.getStatusString(allocator, 50000);
    defer allocator.free(ok_status);
    try std.testing.expect(std.mem.indexOf(u8, ok_status, "OK") != null);

    const warn_status = try guard.getStatusString(allocator, 95000);
    defer allocator.free(warn_status);
    try std.testing.expect(std.mem.indexOf(u8, warn_status, "WARNING") != null);

    const critical_status = try guard.getStatusString(allocator, 99000);
    defer allocator.free(critical_status);
    try std.testing.expect(std.mem.indexOf(u8, critical_status, "CRITICAL") != null);
}
