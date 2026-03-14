//! Lifecycle Manager — manages Agent and Session lifecycle with hooks.
//!
//! This module provides a centralized lifecycle management system that triggers
//! hooks at key lifecycle events for agents and sessions. It integrates with
//! the hooks system to enable extensibility without tight coupling.
//!
//! ## Architecture
//!
//! - LifecycleManager: Central coordinator for lifecycle events
//! - Agent lifecycle: agent_start, agent_end hooks
//! - Session lifecycle: session_start, session_end hooks
//! - State tracking: Track active agents and sessions
//!
//! ## Usage
//!
//! ```zig
//! var manager = try LifecycleManager.init(allocator, hook_registry);
//! defer manager.deinit();
//!
//! // Start an agent
//! try manager.startAgent("agent-1", agent_config);
//!
//! // Start a session
//! try manager.startSession("session-1", "agent-1", session_config);
//!
//! // End session
//! try manager.endSession("session-1");
//!
//! // End agent
//! try manager.endAgent("agent-1");
//! ```

const std = @import("std");
const log = std.log.scoped(.lifecycle);
const hooks = @import("../hooks/root.zig");
const HookName = hooks.types.HookName;
const Context = hooks.types.Context;
const HookRegistry = hooks.registry.HookRegistry;
const HookExecutor = hooks.executor.HookExecutor;

// ═══════════════════════════════════════════════════════════════════════════
// LifecycleManager
// ═══════════════════════════════════════════════════════════════════════════

/// Central lifecycle manager for agents and sessions
pub const LifecycleManager = struct {
    allocator: std.mem.Allocator,
    hook_registry: *HookRegistry,
    agents: std.StringHashMap(AgentState),
    sessions: std.StringHashMap(SessionState),

    /// Agent state tracking - note: id is stored in the hash map key, not here
    const AgentState = struct {
        config: []const u8, // JSON string of config (owned separately)
        started_at: i64,
        status: AgentStatus,

        const AgentStatus = enum {
            starting,
            running,
            stopping,
            stopped,
            error_state,
        };
    };

    /// Session state tracking - note: id is stored in the hash map key, not here
    const SessionState = struct {
        agent_id: []const u8, // Owned separately
        config: []const u8, // JSON string of config (owned separately)
        started_at: i64,
        status: SessionStatus,

        const SessionStatus = enum {
            starting,
            active,
            ending,
            ended,
            error_state,
        };
    };

    /// Initialize a new lifecycle manager
    pub fn init(allocator: std.mem.Allocator, hook_reg: *HookRegistry) !LifecycleManager {
        return LifecycleManager{
            .allocator = allocator,
            .hook_registry = hook_reg,
            .agents = std.StringHashMap(AgentState).init(allocator),
            .sessions = std.StringHashMap(SessionState).init(allocator),
        };
    }

    /// Cleanup resources
    pub fn deinit(self: *LifecycleManager) void {
        // Clean up agents
        var agent_iter = self.agents.iterator();
        while (agent_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*.config);
        }
        self.agents.deinit();

        // Clean up sessions
        var session_iter = self.sessions.iterator();
        while (session_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*.agent_id);
            self.allocator.free(entry.value_ptr.*.config);
        }
        self.sessions.deinit();
    }

    // ═══════════════════════════════════════════════════════════════════════
    // Agent Lifecycle
    // ═══════════════════════════════════════════════════════════════════════

    /// Start an agent with the given ID and configuration
    pub fn startAgent(
        self: *LifecycleManager,
        agent_id: []const u8,
        config: []const u8,
    ) !void {
        log.info("Starting agent: {s}", .{agent_id});

        // Check if agent already exists
        if (self.agents.contains(agent_id)) {
            return error.AgentAlreadyExists;
        }

        // Create agent state - id is stored in the hash map key
        const id_dup = try self.allocator.dupe(u8, agent_id);
        errdefer self.allocator.free(id_dup);

        const config_dup = try self.allocator.dupe(u8, config);
        errdefer self.allocator.free(config_dup);

        const state = AgentState{
            .config = config_dup,
            .started_at = std.time.timestamp(),
            .status = .starting,
        };

        try self.agents.put(id_dup, state);

        var ctx = Context.init(self.allocator);
        defer ctx.deinit();

        try ctx.setEventData(buildAgentEventData(agent_id, config));
        try ctx.setMeta("agent_id", agent_id);
        try ctx.setMeta("action", "start");

        self.emitHookSync(.agent_start, &ctx);

        // Update status to running
        if (self.agents.getPtr(agent_id)) |state_ptr| {
            state_ptr.status = .running;
        }

        log.info("Agent started: {s}", .{agent_id});
    }

    /// End an agent with the given ID
    pub fn endAgent(self: *LifecycleManager, agent_id: []const u8) !void {
        log.info("Ending agent: {s}", .{agent_id});

        // Check if agent exists
        const state_ptr = self.agents.getPtr(agent_id) orelse return error.AgentNotFound;

        // Update status to stopping
        state_ptr.status = .stopping;

        // Trigger agent_end hook
        var ctx = Context.init(self.allocator);
        defer ctx.deinit();

        try ctx.setEventData(buildAgentEventData(agent_id, state_ptr.config));
        try ctx.setMeta("agent_id", agent_id);
        try ctx.setMeta("action", "end");
        const duration_str = try std.fmt.allocPrint(
            self.allocator,
            "{d}",
            .{std.time.timestamp() - state_ptr.started_at},
        );
        defer self.allocator.free(duration_str);
        try ctx.setMeta("duration", duration_str);

        self.emitHookSync(.agent_end, &ctx);

        // Update status to stopped
        state_ptr.status = .stopped;

        log.info("Agent ended: {s}", .{agent_id});
    }

    /// Get agent status
    pub fn getAgentStatus(self: *const LifecycleManager, agent_id: []const u8) ?AgentState.AgentStatus {
        if (self.agents.get(agent_id)) |state| {
            return state.status;
        }
        return null;
    }

    /// List all active agents
    pub fn listActiveAgents(self: *const LifecycleManager, allocator: std.mem.Allocator) ![][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(allocator);

        var iter = self.agents.iterator();
        while (iter.next()) |entry| {
            if (entry.value_ptr.*.status == .running) {
                try list.append(allocator, try allocator.dupe(u8, entry.key_ptr.*));
            }
        }

        return list.toOwnedSlice(allocator);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // Session Lifecycle
    // ═══════════════════════════════════════════════════════════════════════

    /// Start a session with the given ID, agent ID, and configuration
    pub fn startSession(
        self: *LifecycleManager,
        session_id: []const u8,
        agent_id: []const u8,
        config: []const u8,
    ) !void {
        log.info("Starting session: {s} for agent: {s}", .{ session_id, agent_id });

        // Check if session already exists
        if (self.sessions.contains(session_id)) {
            return error.SessionAlreadyExists;
        }

        // Check if agent exists
        if (!self.agents.contains(agent_id)) {
            return error.AgentNotFound;
        }

        // Create session state
        const id_dup = try self.allocator.dupe(u8, session_id);
        errdefer self.allocator.free(id_dup);

        const agent_id_dup = try self.allocator.dupe(u8, agent_id);
        errdefer self.allocator.free(agent_id_dup);

        const config_dup = try self.allocator.dupe(u8, config);
        errdefer self.allocator.free(config_dup);

        const state = SessionState{
            .agent_id = agent_id_dup,
            .config = config_dup,
            .started_at = std.time.timestamp(),
            .status = .starting,
        };

        try self.sessions.put(id_dup, state);

        // Trigger session_start hook
        var ctx = Context.init(self.allocator);
        defer ctx.deinit();

        try ctx.setEventData(buildSessionEventData(session_id, agent_id, config));
        try ctx.setMeta("session_id", session_id);
        try ctx.setMeta("agent_id", agent_id);
        try ctx.setMeta("action", "start");

        self.emitHookSync(.session_start, &ctx);

        // Update status to active
        if (self.sessions.getPtr(session_id)) |state_ptr| {
            state_ptr.status = .active;
        }

        log.info("Session started: {s}", .{session_id});
    }

    /// End a session with the given ID
    pub fn endSession(self: *LifecycleManager, session_id: []const u8) !void {
        log.info("Ending session: {s}", .{session_id});

        // Check if session exists
        const state_ptr = self.sessions.getPtr(session_id) orelse return error.SessionNotFound;

        // Update status to ending
        state_ptr.status = .ending;

        // Trigger session_end hook
        var ctx = Context.init(self.allocator);
        defer ctx.deinit();

        try ctx.setEventData(buildSessionEventData(
            session_id,
            state_ptr.agent_id,
            state_ptr.config,
        ));
        try ctx.setMeta("session_id", session_id);
        try ctx.setMeta("agent_id", state_ptr.agent_id);
        try ctx.setMeta("action", "end");
        const duration_str = try std.fmt.allocPrint(
            self.allocator,
            "{d}",
            .{std.time.timestamp() - state_ptr.started_at},
        );
        defer self.allocator.free(duration_str);
        try ctx.setMeta("duration", duration_str);

        self.emitHookSync(.session_end, &ctx);

        // Update status to ended
        state_ptr.status = .ended;

        log.info("Session ended: {s}", .{session_id});
    }

    /// Get session status
    pub fn getSessionStatus(
        self: *const LifecycleManager,
        session_id: []const u8,
    ) ?SessionState.SessionStatus {
        if (self.sessions.get(session_id)) |state| {
            return state.status;
        }
        return null;
    }

    /// Get agent ID for a session
    pub fn getSessionAgent(self: *const LifecycleManager, session_id: []const u8) ?[]const u8 {
        if (self.sessions.get(session_id)) |state| {
            return state.agent_id;
        }
        return null;
    }

    /// List all active sessions for an agent
    pub fn listActiveSessions(
        self: *const LifecycleManager,
        allocator: std.mem.Allocator,
        agent_id: []const u8,
    ) ![][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(allocator);

        var iter = self.sessions.iterator();
        while (iter.next()) |entry| {
            if (entry.value_ptr.*.status == .active and
                std.mem.eql(u8, entry.value_ptr.*.agent_id, agent_id))
            {
                try list.append(allocator, try allocator.dupe(u8, entry.key_ptr.*));
            }
        }

        return list.toOwnedSlice(allocator);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // Helper Functions
    // ═══════════════════════════════════════════════════════════════════════

    /// Build event data for agent lifecycle events (simplified JSON string)
    fn buildAgentEventData(
        agent_id: []const u8,
        config: []const u8,
    ) std.json.Value {
        _ = config;
        // For simplicity, return a string representation
        // In production, you might want to build a proper JSON object
        return std.json.Value{ .string = agent_id };
    }

    /// Build event data for session lifecycle events (simplified JSON string)
    fn buildSessionEventData(
        session_id: []const u8,
        agent_id: []const u8,
        config: []const u8,
    ) std.json.Value {
        _ = agent_id;
        _ = config;
        // For simplicity, return a string representation
        return std.json.Value{ .string = session_id };
    }

    fn emitHookSync(
        self: *LifecycleManager,
        event: HookName,
        ctx: *Context,
    ) void {
        if (!self.hook_registry.hasHooks(event)) return;

        var executor = HookExecutor.init(self.allocator, self.hook_registry);
        executor.executeSyncOnly(event, ctx);
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "LifecycleManager init and deinit" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try std.testing.expectEqual(@as(usize, 0), manager.agents.count());
    try std.testing.expectEqual(@as(usize, 0), manager.sessions.count());
}

test "LifecycleManager startAgent" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");

    const status = manager.getAgentStatus("agent-1");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(LifecycleManager.AgentState.AgentStatus.running, status.?);
}

test "LifecycleManager startAgent duplicate fails" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");

    const err = manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try std.testing.expectError(error.AgentAlreadyExists, err);
}

test "LifecycleManager endAgent" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.endAgent("agent-1");

    const status = manager.getAgentStatus("agent-1");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(LifecycleManager.AgentState.AgentStatus.stopped, status.?);
}

test "LifecycleManager endAgent not found" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    const err = manager.endAgent("nonexistent");
    try std.testing.expectError(error.AgentNotFound, err);
}

test "LifecycleManager listActiveAgents" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startAgent("agent-2", "{\"model\":\"gpt-4\"}");
    try manager.startAgent("agent-3", "{\"model\":\"gpt-4\"}");
    try manager.endAgent("agent-2");

    const active = try manager.listActiveAgents(allocator);
    defer {
        for (active) |id| allocator.free(id);
        allocator.free(active);
    }

    try std.testing.expectEqual(@as(usize, 2), active.len);
}

test "LifecycleManager startSession" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");

    const status = manager.getSessionStatus("session-1");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(LifecycleManager.SessionState.SessionStatus.active, status.?);
}

test "LifecycleManager startSession without agent fails" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    const err = manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");
    try std.testing.expectError(error.AgentNotFound, err);
}

test "LifecycleManager startSession duplicate fails" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");

    const err = manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");
    try std.testing.expectError(error.SessionAlreadyExists, err);
}

test "LifecycleManager endSession" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");
    try manager.endSession("session-1");

    const status = manager.getSessionStatus("session-1");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(LifecycleManager.SessionState.SessionStatus.ended, status.?);
}

test "LifecycleManager getSessionAgent" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");

    const agent_id = manager.getSessionAgent("session-1");
    try std.testing.expect(agent_id != null);
    try std.testing.expectEqualStrings("agent-1", agent_id.?);
}

test "LifecycleManager listActiveSessions" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");
    try manager.startSession("session-2", "agent-1", "{\"channel\":\"telegram\"}");
    try manager.startSession("session-3", "agent-1", "{\"channel\":\"telegram\"}");
    try manager.endSession("session-2");

    const active = try manager.listActiveSessions(allocator, "agent-1");
    defer {
        for (active) |id| allocator.free(id);
        allocator.free(active);
    }

    try std.testing.expectEqual(@as(usize, 2), active.len);
}

var lifecycle_test_call_count: usize = 0;
var lifecycle_test_last_event: ?HookName = null;
var lifecycle_test_last_action: [16]u8 = [_]u8{0} ** 16;
var lifecycle_test_last_action_len: usize = 0;
var lifecycle_test_last_agent_id: [32]u8 = [_]u8{0} ** 32;
var lifecycle_test_last_agent_id_len: usize = 0;
var lifecycle_test_last_session_id: [32]u8 = [_]u8{0} ** 32;
var lifecycle_test_last_session_id_len: usize = 0;
var lifecycle_test_event_string: [32]u8 = [_]u8{0} ** 32;
var lifecycle_test_event_string_len: usize = 0;
var lifecycle_test_duration_present: bool = false;

fn resetLifecycleHookRecorder() void {
    lifecycle_test_call_count = 0;
    lifecycle_test_last_event = null;
    lifecycle_test_last_action_len = 0;
    lifecycle_test_last_agent_id_len = 0;
    lifecycle_test_last_session_id_len = 0;
    lifecycle_test_event_string_len = 0;
    lifecycle_test_duration_present = false;
}

fn copyIntoBuffer(dest: []u8, len_out: *usize, value: []const u8) void {
    const copy_len = @min(dest.len, value.len);
    @memcpy(dest[0..copy_len], value[0..copy_len]);
    len_out.* = copy_len;
}

fn lifecycleHookRecorder(
    allocator: std.mem.Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;

    lifecycle_test_call_count += 1;
    lifecycle_test_last_event = event;

    const action = context.getMeta("action") orelse return error.MissingAction;
    copyIntoBuffer(&lifecycle_test_last_action, &lifecycle_test_last_action_len, action);

    if (context.getMeta("agent_id")) |agent_id| {
        copyIntoBuffer(&lifecycle_test_last_agent_id, &lifecycle_test_last_agent_id_len, agent_id);
    }

    if (context.getMeta("session_id")) |session_id| {
        copyIntoBuffer(&lifecycle_test_last_session_id, &lifecycle_test_last_session_id_len, session_id);
    }

    lifecycle_test_duration_present = context.getMeta("duration") != null;

    switch (context.event_data) {
        .string => |value| copyIntoBuffer(&lifecycle_test_event_string, &lifecycle_test_event_string_len, value),
        else => return error.UnexpectedEventData,
    }
}

fn failingLifecycleHook(
    allocator: std.mem.Allocator,
    event: HookName,
    context: *const Context,
) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
    return error.TestHookFailure;
}

test "LifecycleManager startAgent emits agent_start hook" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_start, lifecycleHookRecorder));

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    resetLifecycleHookRecorder();
    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");

    try std.testing.expectEqual(@as(usize, 1), lifecycle_test_call_count);
    try std.testing.expectEqual(HookName.agent_start, lifecycle_test_last_event.?);
    try std.testing.expectEqualStrings("start", lifecycle_test_last_action[0..lifecycle_test_last_action_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_last_agent_id[0..lifecycle_test_last_agent_id_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_event_string[0..lifecycle_test_event_string_len]);
    try std.testing.expect(!lifecycle_test_duration_present);
}

test "LifecycleManager endAgent emits agent_end hook" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_end, lifecycleHookRecorder));

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    resetLifecycleHookRecorder();
    try manager.endAgent("agent-1");

    try std.testing.expectEqual(@as(usize, 1), lifecycle_test_call_count);
    try std.testing.expectEqual(HookName.agent_end, lifecycle_test_last_event.?);
    try std.testing.expectEqualStrings("end", lifecycle_test_last_action[0..lifecycle_test_last_action_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_last_agent_id[0..lifecycle_test_last_agent_id_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_event_string[0..lifecycle_test_event_string_len]);
    try std.testing.expect(lifecycle_test_duration_present);
}

test "LifecycleManager startSession emits session_start hook" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_start, lifecycleHookRecorder));

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    resetLifecycleHookRecorder();
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");

    try std.testing.expectEqual(@as(usize, 1), lifecycle_test_call_count);
    try std.testing.expectEqual(HookName.session_start, lifecycle_test_last_event.?);
    try std.testing.expectEqualStrings("start", lifecycle_test_last_action[0..lifecycle_test_last_action_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_last_agent_id[0..lifecycle_test_last_agent_id_len]);
    try std.testing.expectEqualStrings("session-1", lifecycle_test_last_session_id[0..lifecycle_test_last_session_id_len]);
    try std.testing.expectEqualStrings("session-1", lifecycle_test_event_string[0..lifecycle_test_event_string_len]);
    try std.testing.expect(!lifecycle_test_duration_present);
}

test "LifecycleManager endSession emits session_end hook" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.session_end, lifecycleHookRecorder));

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");
    try manager.startSession("session-1", "agent-1", "{\"channel\":\"telegram\"}");
    resetLifecycleHookRecorder();
    try manager.endSession("session-1");

    try std.testing.expectEqual(@as(usize, 1), lifecycle_test_call_count);
    try std.testing.expectEqual(HookName.session_end, lifecycle_test_last_event.?);
    try std.testing.expectEqualStrings("end", lifecycle_test_last_action[0..lifecycle_test_last_action_len]);
    try std.testing.expectEqualStrings("agent-1", lifecycle_test_last_agent_id[0..lifecycle_test_last_agent_id_len]);
    try std.testing.expectEqualStrings("session-1", lifecycle_test_last_session_id[0..lifecycle_test_last_session_id_len]);
    try std.testing.expectEqualStrings("session-1", lifecycle_test_event_string[0..lifecycle_test_event_string_len]);
    try std.testing.expect(lifecycle_test_duration_present);
}

test "LifecycleManager startAgent ignores hook failures" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.agent_start, failingLifecycleHook));

    var manager = try LifecycleManager.init(allocator, &hook_reg);
    defer manager.deinit();

    try manager.startAgent("agent-1", "{\"model\":\"gpt-4\"}");

    const status = manager.getAgentStatus("agent-1");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(LifecycleManager.AgentState.AgentStatus.running, status.?);
}
