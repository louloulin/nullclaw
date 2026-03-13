//! Error Recovery — provides error recovery strategies for agent operations.
//!
//! This module implements various error recovery strategies including retry,
//! fallback to safe mode, asking the user, and aborting operations.
//!
//! ## Strategies
//!
//! - `retry`: Retry the operation with optional delay
//! - `fallback_to_safe_mode`: Switch to a safe mode (e.g., read-only)
//! - `ask_user`: Request guidance from the user
//! - `abort`: Abort the current operation
//!
//! ## Usage
//!
//! ```zig
//! var recovery = ErrorRecovery.init(allocator, .{
//!     .max_retries = 3,
//!     .retry_delay_ms = 1000,
//! });
//! defer recovery.deinit();
//!
//! const result = try recovery.recover(agent, error.TestError);
//! switch (result.action) {
//!     .retry => { ... },
//!     .fallback => { ... },
//!     .ask_user => { ... },
//!     .abort => { ... },
//! }
//! ```

const std = @import("std");
const log = std.log.scoped(.error_recovery);

/// Error recovery strategy types
pub const ErrorRecoveryStrategy = enum {
    retry,
    fallback_to_safe_mode,
    ask_user,
    abort,
};

/// Configuration for error recovery
pub const ErrorRecoveryConfig = struct {
    /// Maximum number of retry attempts
    max_retries: u32 = 3,
    /// Base delay between retries in milliseconds
    retry_delay_ms: u32 = 1000,
    /// Enable exponential backoff
    exponential_backoff: bool = true,
    /// Maximum delay cap in milliseconds
    max_retry_delay_ms: u32 = 30000,
    /// Enable fallback to safe mode
    fallback_enabled: bool = true,
    /// Maximum consecutive errors before asking user
    max_errors_before_ask: u32 = 5,
    /// P1-001 Fix: Maximum recovery history entries to prevent unbounded growth
    max_history_entries: u32 = 100,
};

/// Result of an error recovery operation
pub const ErrorRecoveryResult = struct {
    /// The recovery action taken
    action: ErrorRecoveryStrategy,
    /// Number of retry attempts made (for retry strategy)
    retry_count: u32 = 0,
    /// Delay applied before retry (for retry strategy)
    retry_delay_ms: u32 = 0,
    /// Description of the recovery action
    message: []const u8,
    /// Whether recovery was successful
    success: bool,

    /// Create a retry result
    pub fn retry(retry_count: u32, delay_ms: u32) ErrorRecoveryResult {
        return .{
            .action = .retry,
            .retry_count = retry_count,
            .retry_delay_ms = delay_ms,
            .message = "Retrying operation",
            .success = true,
        };
    }

    /// Create a fallback result
    pub fn fallback() ErrorRecoveryResult {
        return .{
            .action = .fallback_to_safe_mode,
            .retry_count = 0,
            .retry_delay_ms = 0,
            .message = "Falling back to safe_mode",
            .success = true,
        };
    }

    /// Create an ask_user result
    pub fn askUser() ErrorRecoveryResult {
        return .{
            .action = .ask_user,
            .retry_count = 0,
            .retry_delay_ms = 0,
            .message = "Asking user for guidance",
            .success = true,
        };
    }

    /// Create an abort result
    pub fn abort(reason: []const u8) ErrorRecoveryResult {
        return .{
            .action = .abort,
            .retry_count = 0,
            .retry_delay_ms = 0,
            .message = reason,
            .success = false,
        };
    }
};

/// Error classification for determining recovery strategy
pub const ErrorClassification = enum {
    /// Transient error that may succeed on retry
    transient,
    /// Permanent error that won't succeed on retry
    permanent,
    /// Rate limit error
    rate_limit,
    /// Authentication error
    authentication,
    /// Resource exhausted error
    resource_exhausted,
    /// Unknown error
    unknown,
};

/// Classify an error to determine the appropriate recovery strategy
pub fn classifyError(err: anyerror) ErrorClassification {
    const err_name = @errorName(err);

    // Check for common transient errors
    if (std.mem.indexOf(u8, err_name, "ConnectionReset") != null or
        std.mem.indexOf(u8, err_name, "Timeout") != null or
        std.mem.indexOf(u8, err_name, "Temporary") != null or
        std.mem.indexOf(u8, err_name, "WouldBlock") != null)
    {
        return .transient;
    }

    // Check for rate limit errors
    if (std.mem.indexOf(u8, err_name, "RateLimit") != null or
        std.mem.indexOf(u8, err_name, "TooManyRequests") != null)
    {
        return .rate_limit;
    }

    // Check for authentication errors
    if (std.mem.indexOf(u8, err_name, "Unauthorized") != null or
        std.mem.indexOf(u8, err_name, "Authentication") != null or
        std.mem.indexOf(u8, err_name, "Forbidden") != null)
    {
        return .authentication;
    }

    // Check for resource exhaustion
    if (std.mem.indexOf(u8, err_name, "OutOfMemory") != null or
        std.mem.indexOf(u8, err_name, "ContextExhausted") != null or
        std.mem.indexOf(u8, err_name, "Quota") != null)
    {
        return .resource_exhausted;
    }

    // Check for permanent errors
    if (std.mem.indexOf(u8, err_name, "Invalid") != null or
        std.mem.indexOf(u8, err_name, "NotFound") != null or
        std.mem.indexOf(u8, err_name, "Unsupported") != null)
    {
        return .permanent;
    }

    return .unknown;
}

/// Error recovery manager
pub const ErrorRecovery = struct {
    allocator: std.mem.Allocator,
    config: ErrorRecoveryConfig,
    consecutive_errors: u32,
    total_recoveries: u64,
    recovery_history: std.ArrayList(ErrorRecoveryResult),

    /// Initialize a new error recovery manager
    pub fn init(allocator: std.mem.Allocator, config: ErrorRecoveryConfig) ErrorRecovery {
        return ErrorRecovery{
            .allocator = allocator,
            .config = config,
            .consecutive_errors = 0,
            .total_recoveries = 0,
            .recovery_history = .empty,
        };
    }

    /// Cleanup resources
    pub fn deinit(self: *ErrorRecovery) void {
        self.recovery_history.deinit(self.allocator);
    }

    /// Get consecutive error count
    pub fn getConsecutiveErrors(self: *const ErrorRecovery) u32 {
        return self.consecutive_errors;
    }

    /// Get total recovery count
    pub fn getTotalRecoveries(self: *const ErrorRecovery) u64 {
        return self.total_recoveries;
    }

    /// Recover from an error
    /// P1-001 Fix: Added history size limit to prevent unbounded growth
    pub fn recover(self: *ErrorRecovery, err: anyerror) !ErrorRecoveryResult {
        self.consecutive_errors += 1;
        self.total_recoveries += 1;

        log.warn("Error recovery attempt #{d}: {s}", .{ self.consecutive_errors, @errorName(err) });

        // Classify the error
        const classification = classifyError(err);

        // P1-001 Fix: Trim history if it exceeds max entries
        if (self.recovery_history.items.len >= self.config.max_history_entries) {
            // Remove oldest entries, keeping the most recent half
            const keep_count = self.config.max_history_entries / 2;
            const remove_count = self.recovery_history.items.len - keep_count;
            for (0..remove_count) |_| {
                _ = self.recovery_history.orderedRemove(0);
            }
        }

        // Determine recovery strategy based on error classification and error count
        const result = switch (classification) {
            .transient => {
                // Try retry first for transient errors
                if (self.consecutive_errors <= self.config.max_retries) {
                    const delay = self.calculateDelay(self.consecutive_errors);
                    try self.recovery_history.append(self.allocator,ErrorRecoveryResult.retry(self.consecutive_errors, delay));
                    return ErrorRecoveryResult.retry(self.consecutive_errors, delay);
                }
                // Fall through to fallback
                if (self.config.fallback_enabled) {
                    const result = ErrorRecoveryResult.fallback();
                    try self.recovery_history.append(self.allocator,result);
                    return result;
                }
                // Ask user
                const result = ErrorRecoveryResult.askUser();
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
            .rate_limit => {
                // Longer delay for rate limits
                const delay = self.calculateDelay(self.consecutive_errors * 2);
                const result = ErrorRecoveryResult.retry(self.consecutive_errors, delay);
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
            .authentication => {
                // Cannot retry auth errors, must ask user or abort
                if (self.consecutive_errors < self.config.max_errors_before_ask) {
                    const result = ErrorRecoveryResult.askUser();
                    try self.recovery_history.append(self.allocator,result);
                    return result;
                }
                const result = ErrorRecoveryResult.abort("Authentication failed");
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
            .resource_exhausted => {
                // Try fallback for resource exhaustion
                if (self.config.fallback_enabled) {
                    const result = ErrorRecoveryResult.fallback();
                    try self.recovery_history.append(self.allocator,result);
                    return result;
                }
                const result = ErrorRecoveryResult.askUser();
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
            .permanent => {
                // Cannot retry permanent errors
                const result = ErrorRecoveryResult.abort(@errorName(err));
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
            .unknown => {
                // Default behavior for unknown errors
                if (self.consecutive_errors <= self.config.max_retries) {
                    const delay = self.calculateDelay(self.consecutive_errors);
                    const result = ErrorRecoveryResult.retry(self.consecutive_errors, delay);
                    try self.recovery_history.append(self.allocator,result);
                    return result;
                }
                if (self.consecutive_errors >= self.config.max_errors_before_ask) {
                    const result = ErrorRecoveryResult.askUser();
                    try self.recovery_history.append(self.allocator,result);
                    return result;
                }
                const result = ErrorRecoveryResult.fallback();
                try self.recovery_history.append(self.allocator,result);
                return result;
            },
        };

        return result;
    }

    /// Calculate retry delay with optional exponential backoff
    /// Public method to allow external calculation of delays
    pub fn calculateDelay(self: *const ErrorRecovery, attempt: u32) u32 {
        var delay = self.config.retry_delay_ms * attempt;
        if (self.config.exponential_backoff) {
            delay = self.config.retry_delay_ms * std.math.pow(u32, 2, attempt - 1);
        }
        return @min(delay, self.config.max_retry_delay_ms);
    }

    /// Reset error count after successful recovery
    pub fn resetErrorCount(self: *ErrorRecovery) void {
        self.consecutive_errors = 0;
    }

    /// Get recovery history
    pub fn getHistory(self: *const ErrorRecovery) []const ErrorRecoveryResult {
        return self.recovery_history.items;
    }

    /// Get the last recovery result
    pub fn getLastResult(self: *const ErrorRecovery) ?ErrorRecoveryResult {
        if (self.recovery_history.items.len > 0) {
            return self.recovery_history.items[self.recovery_history.items.len - 1];
        }
        return null;
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "ErrorRecoveryConfig defaults" {
    const config = ErrorRecoveryConfig{};
    try std.testing.expectEqual(@as(u32, 3), config.max_retries);
    try std.testing.expectEqual(@as(u32, 1000), config.retry_delay_ms);
    try std.testing.expect(config.exponential_backoff);
    try std.testing.expectEqual(@as(u32, 30000), config.max_retry_delay_ms);
    try std.testing.expect(config.fallback_enabled);
    try std.testing.expectEqual(@as(u32, 5), config.max_errors_before_ask);
}

test "classifyError transient" {
    const result = classifyError(error.ConnectionReset);
    try std.testing.expectEqual(ErrorClassification.transient, result);
}

test "classifyError rate_limit" {
    const result = classifyError(error.RateLimitExceeded);
    try std.testing.expectEqual(ErrorClassification.rate_limit, result);
}

test "classifyError authentication" {
    const result = classifyError(error.Unauthorized);
    try std.testing.expectEqual(ErrorClassification.authentication, result);
}

test "classifyError resource_exhausted" {
    const result = classifyError(error.OutOfMemory);
    try std.testing.expectEqual(ErrorClassification.resource_exhausted, result);
}

test "classifyError permanent" {
    const result = classifyError(error.InvalidArgument);
    try std.testing.expectEqual(ErrorClassification.permanent, result);
}

test "ErrorRecoveryResult factory methods" {
    const retry_result = ErrorRecoveryResult.retry(1, 1000);
    try std.testing.expectEqual(ErrorRecoveryStrategy.retry, retry_result.action);
    try std.testing.expectEqual(@as(u32, 1), retry_result.retry_count);
    try std.testing.expectEqual(@as(u32, 1000), retry_result.retry_delay_ms);
    try std.testing.expect(retry_result.success);

    const fallback_result = ErrorRecoveryResult.fallback();
    try std.testing.expectEqual(ErrorRecoveryStrategy.fallback_to_safe_mode, fallback_result.action);

    const ask_result = ErrorRecoveryResult.askUser();
    try std.testing.expectEqual(ErrorRecoveryStrategy.ask_user, ask_result.action);

    const abort_result = ErrorRecoveryResult.abort("test");
    try std.testing.expectEqual(ErrorRecoveryStrategy.abort, abort_result.action);
    try std.testing.expect(!abort_result.success);
}

test "ErrorRecovery init and deinit" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{});
    defer recovery.deinit();

    try std.testing.expectEqual(@as(u32, 0), recovery.getConsecutiveErrors());
    try std.testing.expectEqual(@as(u64, 0), recovery.getTotalRecoveries());
}

test "ErrorRecovery recover increments counters" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{ .max_retries = 3 });
    defer recovery.deinit();

    _ = try recovery.recover(error.TestError);
    try std.testing.expectEqual(@as(u32, 1), recovery.getConsecutiveErrors());
    try std.testing.expectEqual(@as(u64, 1), recovery.getTotalRecoveries());
}

test "ErrorRecovery resetErrorCount" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{});
    defer recovery.deinit();

    _ = try recovery.recover(error.TestError);
    try std.testing.expectEqual(@as(u32, 1), recovery.getConsecutiveErrors());

    recovery.resetErrorCount();
    try std.testing.expectEqual(@as(u32, 0), recovery.getConsecutiveErrors());
}

test "ErrorRecovery getHistory" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{ .max_retries = 1 });
    defer recovery.deinit();

    _ = try recovery.recover(error.TestError);
    _ = try recovery.recover(error.TestError);

    const history = recovery.getHistory();
    try std.testing.expectEqual(@as(usize, 2), history.len);
}

test "ErrorRecovery getLastResult" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{});
    defer recovery.deinit();

    try std.testing.expectEqual(null, recovery.getLastResult());

    _ = try recovery.recover(error.TestError);
    try std.testing.expect(recovery.getLastResult() != null);
}

test "ErrorRecovery calculateDelay linear" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{
        .exponential_backoff = false,
        .retry_delay_ms = 1000,
    });
    defer recovery.deinit();

    // With linear backoff, delay = base * attempt
    try std.testing.expectEqual(@as(u32, 1000), recovery.calculateDelay(1));
    try std.testing.expectEqual(@as(u32, 2000), recovery.calculateDelay(2));
    try std.testing.expectEqual(@as(u32, 3000), recovery.calculateDelay(3));
}

test "ErrorRecovery calculateDelay exponential" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{
        .exponential_backoff = true,
        .retry_delay_ms = 1000,
    });
    defer recovery.deinit();

    // With exponential backoff, delay = base * 2^(attempt-1)
    try std.testing.expectEqual(@as(u32, 1000), recovery.calculateDelay(1));
    try std.testing.expectEqual(@as(u32, 2000), recovery.calculateDelay(2));
    try std.testing.expectEqual(@as(u32, 4000), recovery.calculateDelay(3));
}

test "ErrorRecovery calculateDelay cap" {
    const allocator = std.testing.allocator;
    var recovery = ErrorRecovery.init(allocator, .{
        .exponential_backoff = true,
        .retry_delay_ms = 1000,
        .max_retry_delay_ms = 5000,
    });
    defer recovery.deinit();

    // Should be capped at max_retry_delay_ms
    try std.testing.expectEqual(@as(u32, 1000), recovery.calculateDelay(1));
    try std.testing.expectEqual(@as(u32, 5000), recovery.calculateDelay(10));
}
