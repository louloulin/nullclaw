//! Agent State Machine — manages agent state transitions and error handling.
//!
//! This module provides a state machine for tracking agent execution states,
//! handling state transitions, and managing error recovery actions.
//!
//! ## States
//!
//! - `idle`: Agent is waiting for input
//! - `thinking`: Agent is processing a request
//! - `tool_executing`: Agent is executing a tool
//! - `waiting_for_user`: Agent is waiting for user input
//! - `error`: Agent encountered an error
//! - `compacting`: Agent is compacting context
//!
//! ## Usage
//!
//! ```zig
//! var machine = try AgentStateMachine.init(allocator);
//! defer machine.deinit();
//!
//! try machine.transition(.thinking);
//! // ... do work ...
//! try machine.transition(.idle);
//! ```

const std = @import("std");
const log = std.log.scoped(.state_machine);

/// Agent execution states
pub const AgentState = enum {
    idle,
    thinking,
    tool_executing,
    waiting_for_user,
    error_state,
    compacting,

    /// Human-readable state name
    pub fn name(self: AgentState) []const u8 {
        return switch (self) {
            .idle => "idle",
            .thinking => "thinking",
            .tool_executing => "tool_executing",
            .waiting_for_user => "waiting_for_user",
            .error_state => "error",
            .compacting => "compacting",
        };
    }
};

/// Valid state transitions
const ValidTransition = struct {
    from: AgentState,
    to: AgentState,
};

/// State transition table - defines which transitions are valid
const transition_table = [_]ValidTransition{
    // From idle
    .{ .from = .idle, .to = .thinking },
    // From thinking
    .{ .from = .thinking, .to = .tool_executing },
    .{ .from = .thinking, .to = .waiting_for_user },
    .{ .from = .thinking, .to = .error_state },
    .{ .from = .thinking, .to = .compacting },
    // From tool_executing
    .{ .from = .tool_executing, .to = .thinking },
    .{ .from = .tool_executing, .to = .waiting_for_user },
    .{ .from = .tool_executing, .to = .error_state },
    .{ .from = .tool_executing, .to = .compacting },
    // From waiting_for_user
    .{ .from = .waiting_for_user, .to = .thinking },
    .{ .from = .waiting_for_user, .to = .idle },
    // From error
    .{ .from = .error_state, .to = .idle },
    .{ .from = .error_state, .to = .thinking },
    // From compacting
    .{ .from = .compacting, .to = .thinking },
    .{ .from = .compacting, .to = .idle },
};

/// Check if a state transition is valid
fn isValidTransition(from: AgentState, to: AgentState) bool {
    for (transition_table) |t| {
        if (t.from == from and t.to == to) return true;
    }
    return false;
}

/// Recovery action to take after an error
pub const RecoveryAction = union(enum) {
    /// Retry the current operation with optional delay
    retry: RetryConfig,
    /// Fall back to a safe mode (e.g., read-only)
    fallback: FallbackConfig,
    /// Ask the user for guidance
    ask_user,
    /// Abort the current operation
    abort: AbortConfig,

    /// Retry configuration
    pub const RetryConfig = struct {
        delay_ms: u32 = 1000,
        max_retries: u32 = 3,
    };

    /// Fallback configuration
    pub const FallbackConfig = struct {
        mode: []const u8,
    };

    /// Abort configuration
    pub const AbortConfig = struct {
        reason: []const u8,
    };
};

/// Agent state machine for tracking and managing agent states
pub const AgentStateMachine = struct {
    allocator: std.mem.Allocator,
    current_state: AgentState,
    previous_state: ?AgentState,
    error_count: u32,
    total_transitions: u64,
    state_history: std.ArrayList(StateEntry),
    /// P1-004 Fix: Maximum state history entries to prevent unbounded growth
    max_history_entries: u32 = 100,

    /// A single state entry for history tracking
    pub const StateEntry = struct {
        state: AgentState,
        timestamp: i64,
        transition_reason: []const u8,
    };

    /// Default maximum history entries
    pub const DEFAULT_MAX_HISTORY: u32 = 100;

    /// Initialize a new state machine
    pub fn init(allocator: std.mem.Allocator) !AgentStateMachine {
        return AgentStateMachine{
            .allocator = allocator,
            .current_state = .idle,
            .previous_state = null,
            .error_count = 0,
            .total_transitions = 0,
            .state_history = .empty,
            .max_history_entries = DEFAULT_MAX_HISTORY,
        };
    }

    /// Initialize with custom max history
    pub fn initWithMaxHistory(allocator: std.mem.Allocator, max_history: u32) !AgentStateMachine {
        return AgentStateMachine{
            .allocator = allocator,
            .current_state = .idle,
            .previous_state = null,
            .error_count = 0,
            .total_transitions = 0,
            .state_history = .empty,
            .max_history_entries = max_history,
        };
    }

    /// Cleanup resources
    pub fn deinit(self: *AgentStateMachine) void {
        for (self.state_history.items) |entry| {
            self.allocator.free(entry.transition_reason);
        }
        self.state_history.deinit(self.allocator);
    }

    /// Get current state
    pub fn getState(self: *const AgentStateMachine) AgentState {
        return self.current_state;
    }

    /// Get previous state
    pub fn getPreviousState(self: *const AgentStateMachine) ?AgentState {
        return self.previous_state;
    }

    /// Get error count
    pub fn getErrorCount(self: *const AgentStateMachine) u32 {
        return self.error_count;
    }

    /// Get total transition count
    pub fn getTransitionCount(self: *const AgentStateMachine) u64 {
        return self.total_transitions;
    }

    /// Transition to a new state
    /// Returns error if transition is invalid
    /// P1-004 Fix: Added history size limit to prevent unbounded growth
    pub fn transition(self: *AgentStateMachine, new_state: AgentState, reason: []const u8) !void {
        const from = self.current_state;
        const to = new_state;

        // Check if transition is valid
        if (!isValidTransition(from, to)) {
            log.debug("Invalid state transition rejected: {s} -> {s}", .{ from.name(), to.name() });
            return error.InvalidStateTransition;
        }

        // Record the transition
        self.previous_state = from;
        self.current_state = to;
        self.total_transitions += 1;

        if (self.max_history_entries > 0) {
            const history_limit: usize = self.max_history_entries;
            while (self.state_history.items.len >= history_limit) {
                const removed = self.state_history.orderedRemove(0);
                self.allocator.free(removed.transition_reason);
            }

            const reason_dup = try self.allocator.dupe(u8, reason);
            errdefer self.allocator.free(reason_dup);

            try self.state_history.append(self.allocator, StateEntry{
                .state = to,
                .timestamp = std.time.timestamp(),
                .transition_reason = reason_dup,
            });
        }

        log.info("State transition: {s} -> {s} ({s})", .{ from.name(), to.name(), reason });

        // Reset error count on successful transition away from error state
        if (from == .error_state and to != .error_state) {
            self.error_count = 0;
        }
    }

    /// Handle an error and determine recovery action
    pub fn handleError(self: *AgentStateMachine, err: anyerror) !RecoveryAction {
        self.error_count += 1;

        log.warn("Error #{d}: {s}", .{ self.error_count, @errorName(err) });

        // Transition to error state
        try self.transition(.error_state, @errorName(err));

        // Determine recovery action based on error count
        if (self.error_count < 3) {
            // Retry with exponential backoff
            const delay = self.error_count * 1000;
            return RecoveryAction{ .retry = .{
                .delay_ms = delay,
                .max_retries = 3 - self.error_count,
            } };
        } else if (self.error_count < 5) {
            // Fall back to safe mode
            return RecoveryAction{ .fallback = .{
                .mode = "safe_mode",
            } };
        } else {
            // Too many errors, ask user
            return RecoveryAction.ask_user;
        }
    }

    /// Reset the state machine to idle
    pub fn reset(self: *AgentStateMachine) void {
        self.current_state = .idle;
        self.previous_state = null;
        self.error_count = 0;
        self.total_transitions = 0;

        // Clear history
        for (self.state_history.items) |entry| {
            self.allocator.free(entry.transition_reason);
        }
        self.state_history.clearAndFree(self.allocator);
    }

    /// Get state history
    pub fn getHistory(self: *const AgentStateMachine) []const StateEntry {
        return self.state_history.items;
    }

    /// Check if agent is in a terminal state
    pub fn isTerminal(self: *const AgentStateMachine) bool {
        return self.current_state == .idle or self.current_state == .error_state;
    }

    /// Check if agent can execute tools
    pub fn canExecuteTools(self: *const AgentStateMachine) bool {
        return self.current_state == .thinking or self.current_state == .tool_executing;
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "AgentState name" {
    try std.testing.expectEqualStrings("idle", AgentState.idle.name());
    try std.testing.expectEqualStrings("thinking", AgentState.thinking.name());
    try std.testing.expectEqualStrings("tool_executing", AgentState.tool_executing.name());
    try std.testing.expectEqualStrings("waiting_for_user", AgentState.waiting_for_user.name());
    try std.testing.expectEqualStrings("error", AgentState.error_state.name());
    try std.testing.expectEqualStrings("compacting", AgentState.compacting.name());
}

test "AgentStateMachine init and deinit" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    try std.testing.expectEqual(AgentState.idle, machine.getState());
    try std.testing.expectEqual(@as(u32, 0), machine.getErrorCount());
    try std.testing.expectEqual(@as(u64, 0), machine.getTransitionCount());
}

test "AgentStateMachine valid transitions" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // Valid: idle -> thinking
    try machine.transition(.thinking, "user message");
    try std.testing.expectEqual(AgentState.thinking, machine.getState());
    try std.testing.expectEqual(AgentState.idle, machine.getPreviousState());

    // Valid: thinking -> tool_executing
    try machine.transition(.tool_executing, "executing tool");
    try std.testing.expectEqual(AgentState.tool_executing, machine.getState());

    // Valid: tool_executing -> thinking
    try machine.transition(.thinking, "tool complete");
    try std.testing.expectEqual(AgentState.thinking, machine.getState());
}

test "AgentStateMachine invalid transition" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // Invalid: idle -> tool_executing (must go through thinking)
    const err = machine.transition(.tool_executing, "invalid");
    try std.testing.expectError(error.InvalidStateTransition, err);
}

test "AgentStateMachine handleError" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // Transition to thinking first
    try machine.transition(.thinking, "test");

    // Handle first error
    const action = try machine.handleError(error.TestError);
    try std.testing.expectEqual(AgentState.error_state, machine.getState());
    try std.testing.expectEqual(@as(u32, 1), machine.getErrorCount());

    // First error should trigger retry
    switch (action) {
        .retry => |config| {
            try std.testing.expectEqual(@as(u32, 1000), config.delay_ms);
        },
        else => return error.TestUnexpected,
    }
}

test "AgentStateMachine reset" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // Make some transitions
    try machine.transition(.thinking, "test");
    try machine.transition(.tool_executing, "test");

    // Reset
    machine.reset();

    try std.testing.expectEqual(AgentState.idle, machine.getState());
    try std.testing.expectEqual(null, machine.getPreviousState());
    try std.testing.expectEqual(@as(u32, 0), machine.getErrorCount());
}

test "AgentStateMachine isTerminal" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // idle is terminal
    try std.testing.expect(machine.isTerminal());

    // thinking is not terminal
    try machine.transition(.thinking, "test");
    try std.testing.expect(!machine.isTerminal());

    // error is terminal
    try machine.transition(.error_state, "test");
    try std.testing.expect(machine.isTerminal());
}

test "AgentStateMachine canExecuteTools" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.init(allocator);
    defer machine.deinit();

    // idle cannot execute tools
    try std.testing.expect(!machine.canExecuteTools());

    // thinking can execute tools
    try machine.transition(.thinking, "test");
    try std.testing.expect(machine.canExecuteTools());

    // tool_executing can execute tools
    try machine.transition(.tool_executing, "test");
    try std.testing.expect(machine.canExecuteTools());

    // waiting_for_user cannot execute tools
    try machine.transition(.waiting_for_user, "test");
    try std.testing.expect(!machine.canExecuteTools());
}

test "AgentStateMachine history cap keeps newest transitions" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.initWithMaxHistory(allocator, 2);
    defer machine.deinit();

    try machine.transition(.thinking, "first");
    try machine.transition(.tool_executing, "second");
    try machine.transition(.thinking, "third");

    const history = machine.getHistory();
    try std.testing.expectEqual(@as(usize, 2), history.len);
    try std.testing.expectEqual(AgentState.tool_executing, history[0].state);
    try std.testing.expectEqualStrings("second", history[0].transition_reason);
    try std.testing.expectEqual(AgentState.thinking, history[1].state);
    try std.testing.expectEqualStrings("third", history[1].transition_reason);
}

test "AgentStateMachine zero history cap disables retention" {
    const allocator = std.testing.allocator;
    var machine = try AgentStateMachine.initWithMaxHistory(allocator, 0);
    defer machine.deinit();

    try machine.transition(.thinking, "first");
    try machine.transition(.tool_executing, "second");

    try std.testing.expectEqual(@as(u64, 2), machine.getTransitionCount());
    try std.testing.expectEqual(@as(usize, 0), machine.getHistory().len);
}
