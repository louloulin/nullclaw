//! Agent core — struct definition, turn loop, tool execution.
//!
//! Sub-modules: dispatcher.zig (tool call parsing), compaction.zig (history
//! compaction/trimming), cli.zig (CLI entry point + REPL), prompt.zig
//! (system prompt), memory_loader.zig (memory enrichment).

const std = @import("std");
const log = std.log.scoped(.agent);
const Config = @import("../config.zig").Config;
const providers = @import("../providers/root.zig");
const Provider = providers.Provider;
const ChatMessage = providers.ChatMessage;
const ChatResponse = providers.ChatResponse;
const ToolSpec = providers.ToolSpec;
const tools_mod = @import("../tools/root.zig");
const Tool = tools_mod.Tool;
const memory_mod = @import("../memory/root.zig");
const Memory = memory_mod.Memory;
const observability = @import("../observability.zig");
const Observer = observability.Observer;
const ObserverEvent = observability.ObserverEvent;
const EventEmitter = observability.EventEmitter;
const SecurityPolicy = @import("../security/policy.zig").SecurityPolicy;
const SandboxManager = @import("../sandbox/manager.zig").SandboxManager;
const hooks = @import("../hooks/root.zig");
const HookName = hooks.HookName;
const HookContext = hooks.Context;
const HookRegistry = hooks.HookRegistry;
const HookExecutor = hooks.HookExecutor;

pub const dispatcher = @import("dispatcher.zig");
pub const compaction = @import("compaction.zig");
pub const prompt = @import("prompt.zig");
pub const memory_loader = @import("memory_loader.zig");
pub const registry = @import("registry.zig");
pub const binding = @import("binding.zig");
pub const messaging = @import("messaging.zig");
pub const lifecycle = @import("lifecycle.zig");
pub const state_machine = @import("state_machine.zig");
pub const error_recovery = @import("error_recovery.zig");
pub const context_strategies = @import("context_strategies.zig");
pub const context_guard = @import("context_guard.zig");
pub const token_counter = @import("token_counter.zig");
const ParsedToolCall = dispatcher.ParsedToolCall;
const ToolExecutionResult = dispatcher.ToolExecutionResult;

// ═══════════════════════════════════════════════════════════════════════════
// Constants
// ═══════════════════════════════════════════════════════════════════════════

/// Maximum agentic tool-use iterations per user message.
const DEFAULT_MAX_TOOL_ITERATIONS: u32 = 25;

/// Maximum non-system messages before trimming.
const DEFAULT_MAX_HISTORY: u32 = 50;

// ═══════════════════════════════════════════════════════════════════════════
// Context Transformation Hook (Phase 3.5)
// ═══════════════════════════════════════════════════════════════════════════

/// Function signature for transforming context messages before LLM calls.
/// Enables custom context pruning, compression, or enrichment strategies.
/// The callback receives a slice of messages and returns an owned slice
/// that will be freed by the caller using the provided allocator.
pub const TransformContextFn = *const fn (
    allocator: std.mem.Allocator,
    messages: []const ChatMessage,
    agent: *const Agent,
) anyerror![]ChatMessage;

// ═══════════════════════════════════════════════════════════════════════════
// Message Queue Mechanism (Phase 3.6)
// ═══════════════════════════════════════════════════════════════════════════

/// Steering mode: how to process multiple steering messages.
pub const SteeringMode = enum {
    /// Process all steering messages at once (default).
    all,
    /// Process one steering message per iteration.
    one_at_a_time,
};

/// Queue for steering messages that interrupt agent execution during tool loops.
/// Allows users to inject messages that redirect or halt agent behavior.
/// Based on pi-mono's steering mechanism.
pub const SteeringQueue = struct {
    messages: std.ArrayListUnmanaged(ChatMessage) = .empty,
    mode: SteeringMode = .all,

    /// Push a steering message onto the queue.
    pub fn push(queue: *SteeringQueue, allocator: std.mem.Allocator, msg: ChatMessage) !void {
        try queue.messages.append(allocator, .{
            .role = msg.role,
            .content = try allocator.dupe(u8, msg.content),
        });
    }

    /// Get steering messages based on current mode.
    /// Returns a slice of messages to process (caller does NOT own the memory).
    pub fn getSteeringMessages(queue: *const SteeringQueue) []ChatMessage {
        return switch (queue.mode) {
            .all => queue.messages.items,
            .one_at_a_time => if (queue.messages.items.len > 0)
                queue.messages.items[0..1]
            else
                &.{},
        };
    }

    /// Remove processed steering messages based on current mode.
    pub fn popProcessed(queue: *SteeringQueue, allocator: std.mem.Allocator) void {
        switch (queue.mode) {
            .all => {
                // Free and clear all messages
                for (queue.messages.items) |*msg| {
                    allocator.free(msg.content);
                }
                queue.messages.clearAndFree(allocator);
            },
            .one_at_a_time => {
                // Free and remove only the first message
                if (queue.messages.items.len > 0) {
                    allocator.free(queue.messages.items[0].content);
                    _ = queue.messages.orderedRemove(0);
                }
            },
        }
    }

    /// Check if there are any steering messages pending.
    pub fn hasPending(self: *const SteeringQueue) bool {
        return self.messages.items.len > 0;
    }

    /// Clear all steering messages.
    pub fn clear(queue: *SteeringQueue, allocator: std.mem.Allocator) void {
        for (queue.messages.items) |*msg| {
            allocator.free(msg.content);
        }
        queue.messages.clearAndFree(allocator);
    }

    /// Cleanup - free all messages.
    pub fn deinit(queue: *SteeringQueue, allocator: std.mem.Allocator) void {
        queue.clear(allocator);
    }
};

/// Follow-up mode: how to process multiple follow-up messages.
pub const FollowUpMode = enum {
    /// Process all follow-up messages at once (default).
    all,
    /// Process one follow-up message per iteration.
    one_at_a_time,
};

/// Queue for follow-up messages that trigger post-processing after turn completion.
/// Allows users to add tasks that should be processed after the agent finishes its current work.
/// Based on pi-mono's follow-up mechanism.
pub const FollowUpQueue = struct {
    messages: std.ArrayListUnmanaged(ChatMessage) = .empty,
    mode: FollowUpMode = .all,

    /// Push a follow-up message onto the queue.
    pub fn push(queue: *FollowUpQueue, allocator: std.mem.Allocator, msg: ChatMessage) !void {
        try queue.messages.append(allocator, .{
            .role = msg.role,
            .content = try allocator.dupe(u8, msg.content),
        });
    }

    /// Get follow-up messages based on current mode.
    /// Returns a slice of messages to process (caller does NOT own the memory).
    pub fn getFollowUpMessages(queue: *const FollowUpQueue) []ChatMessage {
        return switch (queue.mode) {
            .all => queue.messages.items,
            .one_at_a_time => if (queue.messages.items.len > 0)
                queue.messages.items[0..1]
            else
                &.{},
        };
    }

    /// Remove processed follow-up messages based on current mode.
    pub fn popProcessed(queue: *FollowUpQueue, allocator: std.mem.Allocator) void {
        switch (queue.mode) {
            .all => {
                // Free and clear all messages
                for (queue.messages.items) |*msg| {
                    allocator.free(msg.content);
                }
                queue.messages.clearAndFree(allocator);
            },
            .one_at_a_time => {
                // Free and remove only the first message
                if (queue.messages.items.len > 0) {
                    allocator.free(queue.messages.items[0].content);
                    _ = queue.messages.orderedRemove(0);
                }
            },
        }
    }

    /// Check if there are any follow-up messages pending.
    pub fn hasPending(self: *const FollowUpQueue) bool {
        return self.messages.items.len > 0;
    }

    /// Clear all follow-up messages.
    pub fn clear(queue: *FollowUpQueue, allocator: std.mem.Allocator) void {
        for (queue.messages.items) |*msg| {
            allocator.free(msg.content);
        }
        queue.messages.clearAndFree(allocator);
    }

    /// Cleanup - free all messages.
    pub fn deinit(queue: *FollowUpQueue, allocator: std.mem.Allocator) void {
        queue.clear(allocator);
    }
};

/// Streaming statistics for observability (Phase 2.8).
/// Tracks streaming performance metrics across all turns.
pub const StreamingStats = struct {
    /// Number of streaming turns executed.
    streaming_turns: u64 = 0,

    /// Total number of chunks received across all streaming turns.
    total_chunks: u64 = 0,

    /// Total bytes received across all streaming turns.
    total_bytes: u64 = 0,

    /// Total time spent streaming in milliseconds.
    total_streaming_ms: u64 = 0,

    /// Update stats with a new chunk.
    pub fn recordChunk(stats: *StreamingStats, chunk_size: usize) void {
        stats.total_chunks += 1;
        stats.total_bytes += @intCast(chunk_size);
    }

    /// Mark the start of a streaming turn.
    pub fn startTurn(stats: *StreamingStats) void {
        stats.streaming_turns += 1;
    }

    /// Record streaming duration for a turn.
    pub fn recordDuration(stats: *StreamingStats, duration_ms: u64) void {
        stats.total_streaming_ms += duration_ms;
    }

    /// Get average chunk size.
    pub fn avgChunkSize(stats: *StreamingStats) u64 {
        if (stats.total_chunks == 0) return 0;
        return stats.total_bytes / stats.total_chunks;
    }

    /// Get average streaming time per turn.
    pub fn avgStreamingTimeMs(stats: *StreamingStats) u64 {
        if (stats.streaming_turns == 0) return 0;
        return stats.total_streaming_ms / stats.streaming_turns;
    }

    /// Reset all statistics.
    pub fn reset(stats: *StreamingStats) void {
        stats.* = .{};
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Agent
// ═══════════════════════════════════════════════════════════════════════════

pub const Agent = struct {
    allocator: std.mem.Allocator,
    provider: Provider,
    tools: []const Tool,
    tool_specs: []const ToolSpec,
    mem: ?Memory,
    observer: Observer,
    model_name: []const u8,
    model_name_owned: bool = false,
    temperature: f64,
    workspace_dir: []const u8,
    max_tool_iterations: u32,
    max_history_messages: u32,
    auto_save: bool,
    token_limit: u64 = 0,
    max_tokens: ?u32 = null,
    reasoning_effort: ?[]const u8 = null,
    message_timeout_secs: u64 = 0,
    compaction_keep_recent: u32 = compaction.DEFAULT_COMPACTION_KEEP_RECENT,
    compaction_max_summary_chars: u32 = compaction.DEFAULT_COMPACTION_MAX_SUMMARY_CHARS,
    compaction_max_source_chars: u32 = compaction.DEFAULT_COMPACTION_MAX_SOURCE_CHARS,

    /// Optional security policy for autonomy checks and rate limiting.
    policy: ?*const SecurityPolicy = null,

    /// Optional sandbox manager for restricting agent operations.
    sandbox_manager: ?*SandboxManager = null,

    /// Optional streaming callback. When set, turn() uses streamChat() for streaming providers.
    stream_callback: ?providers.StreamCallback = null,
    /// Context pointer passed to stream_callback.
    stream_ctx: ?*anyopaque = null,

    /// Error recovery manager for retry/backoff strategies.
    /// Null means use default configuration.
    error_recovery: ?error_recovery.ErrorRecovery = null,

    /// Tracks live turn execution states for production agent loops.
    turn_state_machine: ?state_machine.AgentStateMachine = null,

    /// Conversation history — owned, growable list.
    history: std.ArrayListUnmanaged(OwnedMessage) = .empty,

    /// Total tokens used across all turns.
    total_tokens: u64 = 0,

    /// Whether the system prompt has been injected.
    has_system_prompt: bool = false,

    /// Whether compaction was performed during the last turn.
    last_turn_compacted: bool = false,

    /// Whether context was force-compacted due to exhaustion during the current turn.
    context_was_compacted: bool = false,

    /// Unique session identifier for session tree tracking.
    session_id: ?[]const u8 = null,

    /// Parent session ID for branching (when forked from another session).
    parent_session_id: ?[]const u8 = null,

    /// Borrowed durable runtime session key used for session-scoped memory I/O.
    /// Owned by the surrounding SessionManager/Session, never freed here.
    runtime_session_key: ?[]const u8 = null,

    /// Borrowed skills snapshot JSON for session-scoped skills caching.
    /// Owned by the surrounding Session/SessionManager, never freed here.
    skills_snapshot_json: ?[]const u8 = null,

    /// Event emitter for event-driven architecture (pi-mono alignment).
    event_emitter: EventEmitter,

    /// Optional runtime hook registry for live tool and compaction events.
    hook_registry: ?*HookRegistry = null,

    /// Agent start timestamp for agent_end event duration calculation.
    start_timestamp_ms: i64 = 0,

    /// Optional hook to transform context messages before sending to LLM (Phase 3.5).
    /// Allows custom context pruning, compression, or enrichment strategies.
    transform_context: ?TransformContextFn = null,

    /// Steering queue for interrupting agent execution during tool loops (Phase 3.6).
    /// Allows users to inject messages that redirect or halt agent behavior.
    steering_queue: SteeringQueue = .{},

    /// Follow-up queue for post-processing messages after turn completion (Phase 3.6).
    /// Allows users to add tasks that should be processed after the agent finishes its current work.
    followup_queue: FollowUpQueue = .{},

    /// Last tool execution results for TUI display (Phase 3.6.3).
    /// Stores formatted tool results from the last turn so TUI can display them.
    last_tool_results: ?[]const u8 = null,

    /// Streaming statistics for observability (Phase 2.8).
    /// Tracks streaming performance metrics across all turns.
    streaming_stats: StreamingStats = .{},

    /// An owned copy of a ChatMessage, where content is heap-allocated.
    pub const OwnedMessage = struct {
        role: providers.Role,
        content: []const u8,

        /// Optional parent session ID for session tree tracking.
        parent_session_id: ?[]const u8 = null,

        pub fn deinit(self: *const OwnedMessage, allocator: std.mem.Allocator) void {
            allocator.free(self.content);
            if (self.parent_session_id) |psid| allocator.free(psid);
        }

        fn toChatMessage(self: *const OwnedMessage) ChatMessage {
            return .{ .role = self.role, .content = self.content };
        }
    };

    /// Initialize agent from a loaded Config.
    pub fn fromConfig(
        allocator: std.mem.Allocator,
        cfg: *const Config,
        provider_i: Provider,
        tools: []const Tool,
        mem: ?Memory,
        observer_i: Observer,
    ) !Agent {
        // Build tool specs for function-calling APIs
        const specs = try allocator.alloc(ToolSpec, tools.len);
        for (tools, 0..) |t, i| {
            specs[i] = .{
                .name = t.name(),
                .description = t.description(),
                .parameters_json = t.parametersJson(),
            };
        }

        // Initialize event emitter
        var event_emitter = EventEmitter.init(allocator);

        // Record start timestamp
        const start_time = std.time.milliTimestamp();

        // Emit agent_start event
        const start_event = ObserverEvent{ .agent_start = .{
            .provider = provider_i.getName(),
            .model = cfg.default_model orelse "anthropic/claude-sonnet-4",
        } };
        event_emitter.emit(&start_event);

        return .{
            .allocator = allocator,
            .provider = provider_i,
            .tools = tools,
            .tool_specs = specs,
            .mem = mem,
            .observer = observer_i,
            .event_emitter = event_emitter,
            .start_timestamp_ms = start_time,
            .model_name = cfg.default_model orelse "anthropic/claude-sonnet-4",
            .temperature = cfg.default_temperature,
            .workspace_dir = cfg.workspace_dir,
            .max_tool_iterations = cfg.agent.max_tool_iterations,
            .max_history_messages = cfg.agent.max_history_messages,
            .auto_save = cfg.memory.auto_save,
            .token_limit = cfg.agent.token_limit,
            .max_tokens = cfg.max_tokens,
            .reasoning_effort = cfg.reasoning_effort,
            .message_timeout_secs = cfg.agent.message_timeout_secs,
            .compaction_keep_recent = cfg.agent.compaction_keep_recent,
            .compaction_max_summary_chars = cfg.agent.compaction_max_summary_chars,
            .compaction_max_source_chars = cfg.agent.compaction_max_source_chars,
            .transform_context = null,
            .steering_queue = .{},
            .followup_queue = .{}, // Phase 3.6: Initialize with default mode (all)
            .history = .empty,
            .total_tokens = 0,
            .has_system_prompt = false,
            .last_turn_compacted = false,
            .turn_state_machine = try state_machine.AgentStateMachine.init(allocator),
            .error_recovery = error_recovery.ErrorRecovery.init(allocator, .{
                .max_retries = cfg.reliability.provider_retries,
                .retry_delay_ms = @truncate(cfg.reliability.provider_backoff_ms),
                .exponential_backoff = true,
                .max_retry_delay_ms = 30000,
                .fallback_enabled = true,
                .max_errors_before_ask = 5,
            }),
        };
    }

    pub fn deinit(self: *Agent) void {
        // Calculate duration
        const duration_ms: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - self.start_timestamp_ms)));

        // Emit agent_end event before cleanup
        const end_event = ObserverEvent{ .agent_end = .{
            .duration_ms = duration_ms,
            .tokens_used = self.total_tokens,
            .messages = &.{},
        } };
        self.event_emitter.emit(&end_event);

        // Cleanup event emitter
        self.event_emitter.deinit();

        if (self.error_recovery) |*er| {
            er.deinit();
        }
        if (self.turn_state_machine) |*machine| {
            machine.deinit();
        }
        if (self.model_name_owned) self.allocator.free(self.model_name);
        for (self.history.items) |*msg| {
            msg.deinit(self.allocator);
        }
        self.history.deinit(self.allocator);
        self.allocator.free(self.tool_specs);
        // Cleanup steering queue (Phase 3.6)
        self.steering_queue.deinit(self.allocator);
        // Cleanup follow-up queue (Phase 3.6)
        self.followup_queue.deinit(self.allocator);
        // Free last tool results (Phase 3.6.3)
        if (self.last_tool_results) |results| {
            self.allocator.free(results);
        }
        // Free session IDs if owned
        if (self.session_id) |sid| self.allocator.free(sid);
        if (self.parent_session_id) |psid| self.allocator.free(psid);
    }

    /// Generate a unique session ID using timestamp + random hex.
    fn generateSessionId(allocator: std.mem.Allocator) ![]const u8 {
        const timestamp = @as(u64, @intCast(std.time.timestamp()));
        var random_part: [8]u8 = undefined;
        std.crypto.random.bytes(&random_part);

        // Format: timestamp_hex.random_hex (e.g., 679f8a3b.1a2b3c4d5e6f7a8b9)
        const hex_chars = "0123456789abcdef";
        var buf: [27]u8 = undefined; // 10 + 1 + 16 (timestamp + . + random)

        // Convert timestamp to hex (10 hex chars for 64-bit timestamp)
        buf[0] = hex_chars[(timestamp >> 36) & 0xf];
        buf[1] = hex_chars[(timestamp >> 32) & 0xf];
        buf[2] = hex_chars[(timestamp >> 28) & 0xf];
        buf[3] = hex_chars[(timestamp >> 24) & 0xf];
        buf[4] = hex_chars[(timestamp >> 20) & 0xf];
        buf[5] = hex_chars[(timestamp >> 16) & 0xf];
        buf[6] = hex_chars[(timestamp >> 12) & 0xf];
        buf[7] = hex_chars[(timestamp >> 8) & 0xf];
        buf[8] = hex_chars[(timestamp >> 4) & 0xf];
        buf[9] = hex_chars[timestamp & 0xf];
        buf[10] = '.';
        // Convert random bytes to hex (8 chars)
        for (0..8) |i| {
            buf[11 + i * 2] = hex_chars[random_part[i] >> 4];
            buf[12 + i * 2] = hex_chars[random_part[i] & 0x0f];
        }

        return allocator.dupe(u8, &buf);
    }

    /// Fork the current agent to create a new branch with its own session.
    /// The new agent inherits the current history but has a new session_id.
    pub fn fork(self: *Agent) !*Agent {
        // Generate new session ID for the fork
        const new_session_id = try generateSessionId(self.allocator);

        const forked_tool_specs = try self.allocator.alloc(ToolSpec, self.tool_specs.len);
        errdefer self.allocator.free(forked_tool_specs);
        @memcpy(forked_tool_specs, self.tool_specs);

        // Create the forked agent by copying current state
        var forked = try self.allocator.create(Agent);
        errdefer self.allocator.destroy(forked);
        forked.* = .{
            .allocator = self.allocator,
            .provider = self.provider,
            .tools = self.tools,
            .tool_specs = forked_tool_specs,
            .mem = self.mem,
            .observer = self.observer,
            .model_name = self.model_name,
            .model_name_owned = false,
            .temperature = self.temperature,
            .workspace_dir = self.workspace_dir,
            .max_tool_iterations = self.max_tool_iterations,
            .max_history_messages = self.max_history_messages,
            .auto_save = self.auto_save,
            .token_limit = self.token_limit,
            .max_tokens = self.max_tokens,
            .reasoning_effort = self.reasoning_effort,
            .message_timeout_secs = self.message_timeout_secs,
            .compaction_keep_recent = self.compaction_keep_recent,
            .compaction_max_summary_chars = self.compaction_max_summary_chars,
            .compaction_max_source_chars = self.compaction_max_source_chars,
            .policy = self.policy,
            .sandbox_manager = self.sandbox_manager,
            .stream_callback = self.stream_callback,
            .stream_ctx = self.stream_ctx,
            .error_recovery = if (self.error_recovery) |er|
                error_recovery.ErrorRecovery.init(self.allocator, er.config)
            else
                null,
            .turn_state_machine = if (self.turn_state_machine != null)
                try state_machine.AgentStateMachine.init(self.allocator)
            else
                null,
            .transform_context = self.transform_context,
            .history = .empty,
            .total_tokens = self.total_tokens,
            .has_system_prompt = self.has_system_prompt,
            .last_turn_compacted = self.last_turn_compacted,
            .context_was_compacted = self.context_was_compacted,
            .session_id = new_session_id,
            .parent_session_id = if (self.session_id) |sid|
                try self.allocator.dupe(u8, sid)
            else
                null,
            .runtime_session_key = self.runtime_session_key,
            .event_emitter = EventEmitter.init(self.allocator),
            .hook_registry = self.hook_registry,
            .start_timestamp_ms = std.time.milliTimestamp(),
            .steering_queue = .{
                .messages = .empty,
                .mode = self.steering_queue.mode,
            },
            .followup_queue = .{
                .messages = .empty,
                .mode = self.followup_queue.mode,
            },
        };
        errdefer forked.deinit();

        // Copy history from parent to forked agent
        // Mark messages with parent_session_id
        for (self.history.items) |msg| {
            const content_copy = try self.allocator.dupe(u8, msg.content);
            errdefer self.allocator.free(content_copy);

            const parent_sid = if (self.session_id) |sid|
                try self.allocator.dupe(u8, sid)
            else
                null;
            errdefer if (parent_sid) |psid| self.allocator.free(psid);

            try forked.history.append(self.allocator, .{
                .role = msg.role,
                .content = content_copy,
                .parent_session_id = parent_sid,
            });
        }

        return forked;
    }

    /// Initialize session ID if not already set.
    pub fn ensureSessionId(self: *Agent) !void {
        if (self.session_id == null) {
            self.session_id = try generateSessionId(self.allocator);
        }
    }

    /// Get session info for display (session_id and parent_session_id).
    pub fn getSessionInfo(self: *const Agent) struct { session_id: ?[]const u8, parent_session_id: ?[]const u8 } {
        return .{
            .session_id = self.session_id,
            .parent_session_id = self.parent_session_id,
        };
    }

    /// Format session tree as a string for display.
    pub fn formatSessionTree(self: *const Agent, allocator: std.mem.Allocator) ![]const u8 {
        if (self.session_id) |sid| {
            if (self.parent_session_id) |psid| {
                return std.fmt.allocPrint(allocator, "Session Tree:\n├── Current: {s}\n└── Parent: {s}\n", .{ sid, psid });
            } else {
                return std.fmt.allocPrint(allocator, "Session Tree:\n├── Current: {s}\n└── (root session)\n", .{sid});
            }
        } else {
            return allocator.dupe(u8, "No active session\n");
        }
    }

    /// Get error recovery config with sensible defaults
    fn getErrorRecoveryConfig(self: *const Agent) error_recovery.ErrorRecoveryConfig {
        if (self.error_recovery) |er| {
            return er.config;
        }
        return .{
            .max_retries = 3,
            .retry_delay_ms = 1000,
            .exponential_backoff = true,
            .max_retry_delay_ms = 30000,
            .fallback_enabled = true,
            .max_errors_before_ask = 5,
        };
    }

    /// Calculate retry delay with exponential backoff
    fn getRetryDelay(self: *const Agent, attempt: u32) u32 {
        const config = self.getErrorRecoveryConfig();
        var delay = config.retry_delay_ms * attempt;
        if (config.exponential_backoff) {
            delay = config.retry_delay_ms * std.math.pow(u32, 2, attempt - 1);
        }
        return @min(delay, config.max_retry_delay_ms);
    }

    /// Estimate total tokens in conversation history.
    pub fn tokenEstimate(self: *const Agent) u64 {
        return compaction.tokenEstimate(self.history.items);
    }

    fn ensureTurnStateMachine(self: *Agent) !*state_machine.AgentStateMachine {
        if (self.turn_state_machine) |*machine| {
            return machine;
        }

        self.turn_state_machine = try state_machine.AgentStateMachine.init(self.allocator);
        return &self.turn_state_machine.?;
    }

    fn transitionTurnState(self: *Agent, new_state: state_machine.AgentState, reason: []const u8) !void {
        const machine = try self.ensureTurnStateMachine();
        if (machine.getState() == new_state) return;
        try machine.transition(new_state, reason);
    }

    fn canTrackCompaction(self: *const Agent) bool {
        const machine = self.turn_state_machine orelse return false;
        return switch (machine.getState()) {
            .thinking, .tool_executing => true,
            else => false,
        };
    }

    fn maybeWarnCompactionPressure(pressure: compaction.HistoryPressure) void {
        switch (pressure.guard_action) {
            .ok => {},
            .warn => |remaining| log.warn(
                "context window low before auto-compaction: estimated_tokens={d} remaining_tokens={d}",
                .{ pressure.estimated_tokens, remaining },
            ),
            .force_compact => log.warn(
                "context window exhausted before auto-compaction: estimated_tokens={d} remaining_tokens={d}",
                .{ pressure.estimated_tokens, pressure.remaining_tokens },
            ),
        }
    }

    fn shouldAutoCompactHistory(self: *const Agent) bool {
        const pressure = compaction.evaluateHistoryPressure(self.history.items, .{
            .keep_recent = self.compaction_keep_recent,
            .max_summary_chars = self.compaction_max_summary_chars,
            .max_source_chars = self.compaction_max_source_chars,
            .token_limit = self.token_limit,
            .max_history_messages = self.max_history_messages,
        });
        maybeWarnCompactionPressure(pressure);
        return pressure.shouldCompact();
    }

    fn autoCompactTurnHistory(self: *Agent) !bool {
        if (!self.shouldAutoCompactHistory()) return false;

        const track_state = self.canTrackCompaction();
        const history_len_before = self.history.items.len;
        const estimated_tokens_before = self.tokenEstimate();
        if (track_state) {
            try self.transitionTurnState(.compacting, "auto_compacting_history");
        }

        self.emitCompactionHook(
            .compaction_before,
            "auto",
            history_len_before,
            null,
            estimated_tokens_before,
            null,
        );

        const compacted = try self.autoCompactHistory();

        self.emitCompactionHook(
            .compaction_after,
            "auto",
            history_len_before,
            self.history.items.len,
            estimated_tokens_before,
            compacted,
        );

        if (track_state and compacted) {
            try self.transitionTurnState(.thinking, "auto_compaction_complete");
        }
        return compacted;
    }

    fn shouldForceCompactHistory(self: *const Agent) bool {
        const has_system = self.history.items.len > 0 and self.history.items[0].role == .system;
        const start: usize = if (has_system) 1 else 0;
        const non_system_count = self.history.items.len - start;
        return non_system_count > compaction.CONTEXT_RECOVERY_KEEP;
    }

    fn forceCompactTurnHistory(self: *Agent) !bool {
        if (!self.shouldForceCompactHistory()) return false;

        const track_state = self.canTrackCompaction();
        const history_len_before = self.history.items.len;
        const estimated_tokens_before = self.tokenEstimate();
        if (track_state) {
            try self.transitionTurnState(.compacting, "force_compacting_history");
        }

        self.emitCompactionHook(
            .compaction_before,
            "force",
            history_len_before,
            null,
            estimated_tokens_before,
            null,
        );

        const compacted = self.forceCompressHistory();

        self.emitCompactionHook(
            .compaction_after,
            "force",
            history_len_before,
            self.history.items.len,
            estimated_tokens_before,
            compacted,
        );

        if (track_state and compacted) {
            try self.transitionTurnState(.thinking, "force_compaction_complete");
        }
        return compacted;
    }

    fn recordTurnError(self: *Agent, err: anyerror) void {
        if (self.turn_state_machine) |*machine| {
            switch (machine.getState()) {
                .thinking, .tool_executing, .compacting => {
                    _ = machine.handleError(err) catch |state_err| {
                        log.warn("failed to record agent turn error in state machine: {s}", .{@errorName(state_err)});
                    };
                },
                else => {},
            }
        }
    }

    fn emitHookSync(self: *Agent, event: HookName, ctx: *HookContext) void {
        const hook_registry = self.hook_registry orelse return;
        if (!hook_registry.hasHooks(event)) return;

        var executor = HookExecutor.init(self.allocator, hook_registry);
        executor.executeSyncOnly(event, ctx);
    }

    fn emitToolHook(self: *Agent, event: HookName, call: ParsedToolCall, result: ?ToolExecutionResult) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = call.name }) catch return;
        ctx.setMeta("tool_name", call.name) catch return;
        if (call.tool_call_id) |tool_call_id| {
            ctx.setMeta("tool_call_id", tool_call_id) catch return;
        }
        if (result) |tool_result| {
            ctx.setMeta("success", boolToMeta(tool_result.success)) catch return;
        }

        self.emitHookSync(event, &ctx);
    }

    fn emitToolResultPersistHook(
        self: *Agent,
        results: []const ToolExecutionResult,
        persisted_chars: usize,
        history_len_after: usize,
    ) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        var success_count: usize = 0;
        for (results) |result| {
            if (result.success) success_count += 1;
        }
        const failure_count = results.len - success_count;

        ctx.setEventData(.{ .string = "tool_results" }) catch return;
        setUnsignedHookMeta(&ctx, "tool_results_count", results.len) catch return;
        setUnsignedHookMeta(&ctx, "success_count", success_count) catch return;
        setUnsignedHookMeta(&ctx, "failure_count", failure_count) catch return;
        setUnsignedHookMeta(&ctx, "persisted_chars", persisted_chars) catch return;
        setUnsignedHookMeta(&ctx, "history_len_after", history_len_after) catch return;

        self.emitHookSync(.tool_result_persist, &ctx);
    }

    fn emitCompactionHook(
        self: *Agent,
        event: HookName,
        mode: []const u8,
        history_len_before: usize,
        history_len_after: ?usize,
        estimated_tokens_before: u64,
        compacted: ?bool,
    ) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        var history_before_buf: [32]u8 = undefined;
        var token_buf: [32]u8 = undefined;

        ctx.setEventData(.{ .string = mode }) catch return;
        ctx.setMeta("mode", mode) catch return;

        const history_before = std.fmt.bufPrint(&history_before_buf, "{d}", .{history_len_before}) catch return;
        ctx.setMeta("history_len_before", history_before) catch return;

        const token_count = std.fmt.bufPrint(&token_buf, "{d}", .{estimated_tokens_before}) catch return;
        ctx.setMeta("estimated_tokens_before", token_count) catch return;

        if (history_len_after) |len_after| {
            var history_after_buf: [32]u8 = undefined;
            const history_after = std.fmt.bufPrint(&history_after_buf, "{d}", .{len_after}) catch return;
            ctx.setMeta("history_len_after", history_after) catch return;
        }

        if (compacted) |did_compact| {
            ctx.setMeta("compacted", boolToMeta(did_compact)) catch return;
        }

        self.emitHookSync(event, &ctx);
    }

    fn emitLlmInputHook(
        self: *Agent,
        request_kind: []const u8,
        attempt: u32,
        messages_count: usize,
        is_streaming: bool,
        tools_enabled: bool,
    ) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = self.model_name }) catch return;
        ctx.setMeta("provider", self.provider.getName()) catch return;
        ctx.setMeta("model", self.model_name) catch return;
        ctx.setMeta("request_kind", request_kind) catch return;
        ctx.setMeta("streaming", boolToMeta(is_streaming)) catch return;
        ctx.setMeta("tools_enabled", boolToMeta(tools_enabled)) catch return;
        setUnsignedHookMeta(&ctx, "attempt", attempt) catch return;
        setUnsignedHookMeta(&ctx, "messages_count", messages_count) catch return;

        self.emitHookSync(.llm_input, &ctx);
    }

    fn emitLlmOutputHook(
        self: *Agent,
        request_kind: []const u8,
        attempt: u32,
        model: []const u8,
        is_streaming: bool,
        success: bool,
        duration_ms: u64,
        tool_calls_count: ?usize,
        total_tokens: ?u64,
        error_name: ?[]const u8,
    ) void {
        var ctx = HookContext.init(self.allocator);
        defer ctx.deinit();

        ctx.setEventData(.{ .string = model }) catch return;
        ctx.setMeta("provider", self.provider.getName()) catch return;
        ctx.setMeta("model", model) catch return;
        ctx.setMeta("request_kind", request_kind) catch return;
        ctx.setMeta("streaming", boolToMeta(is_streaming)) catch return;
        ctx.setMeta("success", boolToMeta(success)) catch return;
        setUnsignedHookMeta(&ctx, "attempt", attempt) catch return;
        setUnsignedHookMeta(&ctx, "duration_ms", duration_ms) catch return;

        if (tool_calls_count) |count| {
            setUnsignedHookMeta(&ctx, "tool_calls_count", count) catch return;
        }

        if (total_tokens) |count| {
            setUnsignedHookMeta(&ctx, "total_tokens", count) catch return;
        }

        if (error_name) |err_name| {
            ctx.setMeta("error", err_name) catch return;
        }

        self.emitHookSync(.llm_output, &ctx);
    }

    fn boolToMeta(value: bool) []const u8 {
        return if (value) "true" else "false";
    }

    fn setUnsignedHookMeta(ctx: *HookContext, key: []const u8, value: anytype) !void {
        var buf: [32]u8 = undefined;
        const formatted = try std.fmt.bufPrint(&buf, "{d}", .{value});
        try ctx.setMeta(key, formatted);
    }

    /// Auto-compact history when it exceeds thresholds.
    pub fn autoCompactHistory(self: *Agent) !bool {
        return compaction.autoCompactHistory(self.allocator, &self.history, self.provider, self.model_name, .{
            .keep_recent = self.compaction_keep_recent,
            .max_summary_chars = self.compaction_max_summary_chars,
            .max_source_chars = self.compaction_max_source_chars,
            .token_limit = self.token_limit,
            .max_history_messages = self.max_history_messages,
            .hook_registry = self.hook_registry,
        });
    }

    /// Force-compress history for context exhaustion recovery.
    pub fn forceCompressHistory(self: *Agent) bool {
        return compaction.forceCompressHistory(self.allocator, &self.history);
    }

    /// Handle slash commands that don't require LLM.
    /// Returns an owned response string, or null if not a slash command.
    pub fn handleSlashCommand(self: *Agent, message: []const u8) !?[]const u8 {
        const trimmed = std.mem.trim(u8, message, " \t\r\n");

        if (std.mem.eql(u8, trimmed, "/new")) {
            self.clearHistory();
            // Clear stale auto-saved memories to prevent re-injection
            if (self.mem) |mem| {
                if (mem.asSqlite()) |sqlite_mem| {
                    if (self.runtime_session_key) |session_key| {
                        sqlite_mem.clearAutoSavedForSession(session_key) catch {};
                    } else {
                        sqlite_mem.clearAutoSaved() catch {};
                    }
                }
            }
            return try self.allocator.dupe(u8, "Session cleared.");
        }

        if (std.mem.eql(u8, trimmed, "/help")) {
            return try self.allocator.dupe(u8,
                \\Available commands:
                \\  /new     — Clear conversation history and start fresh
                \\  /help    — Show this help message
                \\  /status  — Show current model, provider and session stats
                \\  /model <name> — Switch to a different model
                \\  exit, quit — Exit interactive mode
            );
        }

        if (std.mem.eql(u8, trimmed, "/status")) {
            return try std.fmt.allocPrint(
                self.allocator,
                "Model: {s}\nHistory: {d} messages\nTokens used: {d}\nTools: {d} available",
                .{
                    self.model_name,
                    self.history.items.len,
                    self.total_tokens,
                    self.tools.len,
                },
            );
        }

        if (std.mem.eql(u8, trimmed, "/model") or std.mem.startsWith(u8, trimmed, "/model ")) {
            const arg = if (trimmed.len > "/model".len)
                std.mem.trim(u8, trimmed["/model".len..], " \t")
            else
                "";
            if (arg.len == 0) {
                return try std.fmt.allocPrint(self.allocator, "Current model: {s}", .{self.model_name});
            }
            if (self.model_name_owned) self.allocator.free(self.model_name);
            self.model_name = try self.allocator.dupe(u8, arg);
            self.model_name_owned = true;
            return try std.fmt.allocPrint(self.allocator, "Switched to model: {s}", .{arg});
        }

        return null;
    }

    /// Execute a single conversation turn: send messages to LLM, parse tool calls,
    /// execute tools, and loop until a final text response is produced.
    pub fn turn(self: *Agent, user_message: []const u8) ![]const u8 {
        // Emit turn_start event
        const turn_start_event = ObserverEvent{ .turn_start = {} };
        self.event_emitter.emit(&turn_start_event);

        self.context_was_compacted = false;

        // Handle slash commands before sending to LLM (saves tokens)
        if (try self.handleSlashCommand(user_message)) |response| {
            return response;
        }

        try self.transitionTurnState(.thinking, "turn_started");
        errdefer |turn_err| {
            self.recordTurnError(turn_err);
        }

        // Inject system prompt on first turn
        if (!self.has_system_prompt) {
            const system_prompt = try prompt.buildSystemPrompt(self.allocator, .{
                .workspace_dir = self.workspace_dir,
                .model_name = self.model_name,
                .tools = self.tools,
                .skills_snapshot_json = self.skills_snapshot_json,
            });
            defer self.allocator.free(system_prompt);

            // Append tool instructions
            const tool_instructions = try dispatcher.buildToolInstructions(self.allocator, self.tools);
            defer self.allocator.free(tool_instructions);

            const full_system = try self.allocator.alloc(u8, system_prompt.len + tool_instructions.len);
            @memcpy(full_system[0..system_prompt.len], system_prompt);
            @memcpy(full_system[system_prompt.len..], tool_instructions);

            try self.history.append(self.allocator, .{
                .role = .system,
                .content = full_system,
            });
            self.has_system_prompt = true;
        }

        // Enrich message with memory context (always returns owned slice; ownership → history)
        // NOTE: Must happen BEFORE autosave to avoid same-turn self-echo
        const enriched = if (self.mem) |mem|
            try memory_loader.enrichMessage(self.allocator, mem, user_message, self.runtime_session_key)
        else
            try self.allocator.dupe(u8, user_message);
        var free_enriched_on_error = true;
        errdefer if (free_enriched_on_error) self.allocator.free(enriched);

        // Auto-save user message to memory (timestamp-based key to avoid overwriting)
        // NOTE: Must happen AFTER memory recall to avoid same-turn self-echo
        if (self.auto_save) {
            if (self.mem) |mem| {
                const ts = @as(u64, @intCast(std.time.timestamp()));
                // Include session key in save_key to prevent cross-session overwrites
                const save_key = if (self.runtime_session_key) |sk|
                    std.fmt.allocPrint(self.allocator, "autosave_user_{s}_{d}", .{ sk, ts }) catch null
                else
                    std.fmt.allocPrint(self.allocator, "autosave_user_{d}", .{ts}) catch null;
                if (save_key) |key| {
                    defer self.allocator.free(key);
                    mem.store(key, user_message, .conversation, self.runtime_session_key) catch {};
                }
            }
        }

        // Emit message_start event (pi-mono style)
        const user_msg = observability.AgentMessage{
            .role = "user",
            .content = enriched,
        };
        const msg_start_event = ObserverEvent{ .message_start = .{ .message = user_msg } };
        self.event_emitter.emit(&msg_start_event);

        try self.history.append(self.allocator, .{
            .role = .user,
            .content = enriched,
        });
        free_enriched_on_error = false;

        // Emit message_end event (pi-mono style)
        const msg_end_event = ObserverEvent{ .message_end = .{ .message = user_msg } };
        self.event_emitter.emit(&msg_end_event);

        // Record agent event
        const start_event = ObserverEvent{ .llm_request = .{
            .provider = self.provider.getName(),
            .model = self.model_name,
            .messages_count = self.history.items.len,
        } };
        self.observer.recordEvent(&start_event);

        // Tool call loop — reuse a single arena across iterations (retains pages)
        var iter_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer iter_arena.deinit();

        var iteration: u32 = 0;
        while (iteration < self.max_tool_iterations) : (iteration += 1) {
            _ = iter_arena.reset(.retain_capacity);
            const arena = iter_arena.allocator();

            // Build messages slice for provider (arena-owned; freed at end of iteration)
            var messages = blk: {
                const m = try arena.alloc(ChatMessage, self.history.items.len);
                for (self.history.items, 0..) |*msg, i| {
                    m[i] = msg.toChatMessage();
                }
                break :blk m;
            };

            // Phase 3.5: Track if we need to free transformed messages
            var need_free_transformed = false;
            var transformed_messages: []ChatMessage = &.{};

            // Phase 3.5: Apply transform_context hook if registered
            if (self.transform_context) |hook| {
                transformed_messages = try hook(self.allocator, messages, self);
                messages = transformed_messages;
                need_free_transformed = true;
            }

            // P0-001 Fix: Ensure transformed_messages is freed on any error path
            errdefer if (need_free_transformed) {
                for (transformed_messages) |*msg| {
                    if (msg.content.len > 0) self.allocator.free(msg.content);
                }
                self.allocator.free(transformed_messages);
            };

            const timer_start = std.time.milliTimestamp();
            // Disable streaming when tools are available - StreamChatResult doesn't support tool_calls
            const has_tools = self.tool_specs.len > 0;
            const is_streaming = !has_tools and self.stream_callback != null and self.provider.supportsStreaming();
            const tools_enabled = self.provider.supportsNativeTools() and self.tool_specs.len > 0;

            // Call provider: streaming (with retry) or blocking (with retry)
            var response: ChatResponse = undefined;
            if (is_streaming) {
                // Phase 2.8: Streaming with retry and exponential backoff
                // Record streaming turn start for stats
                self.streaming_stats.startTurn();

                var stream_retry_count: u32 = 0;
                const max_stream_retries = self.getErrorRecoveryConfig().max_retries;
                var stream_error: ?anyerror = null;

                while (true) {
                    stream_retry_count += 1;
                    const stream_attempt_start = std.time.milliTimestamp();
                    self.emitLlmInputHook("turn", stream_retry_count, messages.len, true, tools_enabled);

                    const stream_result = self.provider.streamChat(
                        self.allocator,
                        .{
                            .messages = messages,
                            .model = self.model_name,
                            .temperature = self.temperature,
                            .max_tokens = self.max_tokens,
                            .tools = if (self.provider.supportsNativeTools()) self.tool_specs else null,
                            .timeout_secs = self.message_timeout_secs,
                            .reasoning_effort = self.reasoning_effort,
                        },
                        self.model_name,
                        self.temperature,
                        self.stream_callback.?,
                        self.stream_ctx.?,
                    ) catch |err| {
                        const hook_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - stream_attempt_start)));
                        self.emitLlmOutputHook(
                            "turn",
                            stream_retry_count,
                            self.model_name,
                            true,
                            false,
                            hook_duration,
                            0,
                            null,
                            @errorName(err),
                        );

                        const fail_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - timer_start)));
                        const fail_event = ObserverEvent{ .llm_response = .{
                            .provider = self.provider.getName(),
                            .model = self.model_name,
                            .duration_ms = fail_duration,
                            .success = false,
                            .error_message = @errorName(err),
                        } };
                        self.observer.recordEvent(&fail_event);

                        // Check if we should retry
                        if (stream_retry_count > max_stream_retries) {
                            stream_error = err;
                            break;
                        }

                        // Calculate delay with exponential backoff
                        const delay_ms = self.getRetryDelay(stream_retry_count);
                        log.info("Streaming retry #{d} after {d}ms", .{ stream_retry_count, delay_ms });
                        std.Thread.sleep(delay_ms * std.time.ns_per_ms);
                        continue;
                    };

                    response = ChatResponse{
                        .content = stream_result.content,
                        .tool_calls = &.{},
                        .usage = stream_result.usage,
                        .model = stream_result.model,
                    };

                    // Record streaming stats (duration and bytes)
                    const stream_duration = @as(u64, @intCast(std.time.milliTimestamp() - timer_start));
                    self.streaming_stats.recordDuration(stream_duration);
                    if (stream_result.content) |content| {
                        self.streaming_stats.recordChunk(content.len);
                    }

                    const hook_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - stream_attempt_start)));
                    const response_model = if (response.model.len > 0) response.model else self.model_name;
                    self.emitLlmOutputHook(
                        "turn",
                        stream_retry_count,
                        response_model,
                        true,
                        true,
                        hook_duration,
                        0,
                        response.usage.total_tokens,
                        null,
                    );
                    break;
                }

                if (stream_error) |err| {
                    return @as(anyerror![]const u8, err);
                }
            } else {
                // Phase 2.7: Blocking with retry and exponential backoff
                var retry_count: u32 = 0;
                const max_retries = self.getErrorRecoveryConfig().max_retries;
                var provider_error: ?anyerror = null;

                while (true) {
                    retry_count += 1;
                    const attempt_start = std.time.milliTimestamp();
                    self.emitLlmInputHook("turn", retry_count, messages.len, false, tools_enabled);

                    response = self.provider.chat(
                        self.allocator,
                        .{
                            .messages = messages,
                            .model = self.model_name,
                            .temperature = self.temperature,
                            .max_tokens = self.max_tokens,
                            .tools = if (self.provider.supportsNativeTools()) self.tool_specs else null,
                            .timeout_secs = self.message_timeout_secs,
                            .reasoning_effort = self.reasoning_effort,
                        },
                        self.model_name,
                        self.temperature,
                    ) catch |err| {
                        const hook_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - attempt_start)));
                        self.emitLlmOutputHook(
                            "turn",
                            retry_count,
                            self.model_name,
                            false,
                            false,
                            hook_duration,
                            null,
                            null,
                            @errorName(err),
                        );

                        // Record the failed attempt
                        const fail_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - timer_start)));
                        const fail_event = ObserverEvent{ .llm_response = .{
                            .provider = self.provider.getName(),
                            .model = self.model_name,
                            .duration_ms = fail_duration,
                            .success = false,
                            .error_message = @errorName(err),
                        } };
                        self.observer.recordEvent(&fail_event);

                        // Check if we should retry
                        if (retry_count > max_retries) {
                            provider_error = err;
                            break;
                        }

                        // Context exhaustion: compact immediately before retry
                        const err_name = @errorName(err);
                        var recovered_context = false;
                        if (providers.reliable.isContextExhausted(err_name) and
                            self.history.items.len > compaction.CONTEXT_RECOVERY_MIN_HISTORY)
                        {
                            recovered_context = self.forceCompactTurnHistory() catch {
                                provider_error = err;
                                break;
                            };
                        }
                        if (recovered_context) {
                            self.context_was_compacted = true;
                            const recovery_msgs = self.buildMessageSlice() catch {
                                provider_error = err;
                                break;
                            };
                            defer self.allocator.free(recovery_msgs);
                            messages = recovery_msgs;
                            // Retry with compacted context - no delay needed
                            continue;
                        }

                        // Calculate delay with exponential backoff
                        const delay_ms = self.getRetryDelay(retry_count);
                        log.info("Retry #{d} after {d}ms for error: {s}", .{ retry_count, delay_ms, err_name });
                        std.Thread.sleep(delay_ms * std.time.ns_per_ms);
                        continue;
                    };

                    const hook_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - attempt_start)));
                    const response_model = if (response.model.len > 0) response.model else self.model_name;
                    self.emitLlmOutputHook(
                        "turn",
                        retry_count,
                        response_model,
                        false,
                        true,
                        hook_duration,
                        response.tool_calls.len,
                        response.usage.total_tokens,
                        null,
                    );
                    // Success - break out of retry loop
                    break;
                }

                if (provider_error) |err| {
                    return @as(anyerror![]const u8, err);
                }
            }

            const duration_ms: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - timer_start)));
            const resp_event = ObserverEvent{ .llm_response = .{
                .provider = self.provider.getName(),
                .model = self.model_name,
                .duration_ms = duration_ms,
                .success = true,
                .error_message = null,
            } };
            self.observer.recordEvent(&resp_event);

            // Phase 3.5: Free transformed messages after provider call
            if (need_free_transformed) {
                for (transformed_messages) |*msg| {
                    if (msg.content.len > 0) self.allocator.free(msg.content);
                }
                self.allocator.free(transformed_messages);
                need_free_transformed = false;
            }

            // Track tokens
            self.total_tokens += response.usage.total_tokens;

            const response_text = response.contentOrEmpty();
            const use_native = response.hasToolCalls();

            // Determine tool calls: structured (native) first, then XML fallback.
            // Mirrors ZeroClaw's run_tool_call_loop logic.
            var parsed_calls: []ParsedToolCall = &.{};
            var parsed_text: []const u8 = "";
            var assistant_history_content: []const u8 = "";

            // Track what we need to free
            var free_parsed_calls = false;
            var free_parsed_text = false;
            var free_assistant_history = false;

            defer {
                if (free_parsed_calls) {
                    for (parsed_calls) |call| {
                        self.allocator.free(call.name);
                        self.allocator.free(call.arguments_json);
                        if (call.tool_call_id) |id| self.allocator.free(id);
                    }
                    self.allocator.free(parsed_calls);
                }
                if (free_parsed_text and parsed_text.len > 0) self.allocator.free(parsed_text);
                if (free_assistant_history and assistant_history_content.len > 0) self.allocator.free(assistant_history_content);
            }

            if (use_native) {
                // Provider returned structured tool_calls — convert them
                parsed_calls = try dispatcher.parseStructuredToolCalls(self.allocator, response.tool_calls);
                free_parsed_calls = true;

                if (parsed_calls.len == 0) {
                    // Structured calls were empty (e.g. all had empty names) — try XML fallback
                    self.allocator.free(parsed_calls);
                    free_parsed_calls = false;

                    const xml_parsed = try dispatcher.parseToolCalls(self.allocator, response_text);
                    parsed_calls = xml_parsed.calls;
                    free_parsed_calls = true;
                    parsed_text = xml_parsed.text;
                    free_parsed_text = true;
                }

                // Build history content with serialized tool calls
                assistant_history_content = try dispatcher.buildAssistantHistoryWithToolCalls(
                    self.allocator,
                    response_text,
                    parsed_calls,
                );
                free_assistant_history = true;
            } else {
                // No native tool calls — parse response text for XML tool calls
                const xml_parsed = try dispatcher.parseToolCalls(self.allocator, response_text);
                parsed_calls = xml_parsed.calls;
                free_parsed_calls = true;
                parsed_text = xml_parsed.text;
                free_parsed_text = true;
                // For XML path, store the raw response text as history
                assistant_history_content = response_text;
            }

            // Determine display text
            const display_text = if (parsed_text.len > 0) parsed_text else response_text;

            if (parsed_calls.len == 0) {
                // No tool calls — final response
                const final_text = if (self.context_was_compacted) blk: {
                    self.context_was_compacted = false;
                    break :blk try std.fmt.allocPrint(self.allocator, "[Context compacted]\n\n{s}", .{display_text});
                } else try self.allocator.dupe(u8, display_text);

                // Emit message_start event (pi-mono style)
                const assistant_msg = observability.AgentMessage{
                    .role = "assistant",
                    .content = display_text,
                };
                const asst_msg_start = ObserverEvent{ .message_start = .{ .message = assistant_msg } };
                self.event_emitter.emit(&asst_msg_start);

                // Dupe from display_text directly (not from final_text) to avoid double-dupe
                try self.history.append(self.allocator, .{
                    .role = .assistant,
                    .content = try self.allocator.dupe(u8, display_text),
                });

                // Emit message_end event (pi-mono style)
                const asst_msg_end = ObserverEvent{ .message_end = .{ .message = assistant_msg } };
                self.event_emitter.emit(&asst_msg_end);

                // Auto-compaction before hard trimming to preserve context
                self.last_turn_compacted = self.autoCompactTurnHistory() catch false;
                self.trimHistory();

                // Auto-save assistant response
                if (self.auto_save) {
                    if (self.mem) |mem| {
                        const summary = if (final_text.len > 100) final_text[0..100] else final_text;
                        const ts = @as(u64, @intCast(std.time.timestamp()));
                        const save_key = try std.fmt.allocPrint(self.allocator, "autosave_assistant_{d}", .{ts});
                        defer self.allocator.free(save_key);
                        mem.store(save_key, summary, .daily, self.runtime_session_key) catch {};
                    }
                }

                try self.transitionTurnState(.waiting_for_user, "assistant_response_ready");

                const complete_event = ObserverEvent{ .turn_complete = {} };
                self.observer.recordEvent(&complete_event);

                // Emit turn_end event
                const turn_end_msg = observability.AgentMessage{
                    .role = "assistant",
                    .content = final_text,
                };
                const turn_end_event = ObserverEvent{ .turn_end = .{
                    .message = turn_end_msg,
                    .tool_results = &.{},
                } };
                self.event_emitter.emit(&turn_end_event);

                // Free provider response fields (content, tool_calls, model)
                // All borrows have been duped into final_text and history at this point.
                self.freeResponseFields(&response);

                return final_text;
            }

            // There are tool calls — print intermediary text
            if (display_text.len > 0 and parsed_calls.len > 0 and !is_streaming) {
                var out_buf: [4096]u8 = undefined;
                var bw = std.fs.File.stdout().writer(&out_buf);
                const w = &bw.interface;
                w.print("{s}", .{display_text}) catch {};
                w.flush() catch {};
            }

            // Record assistant message with tool calls in history.
            // Native path (free_assistant_history=true): transfer ownership directly to avoid
            // a redundant allocation; clear the flag so the outer defer does not double-free.
            // XML path (free_assistant_history=false): response_text is not owned, must dupe.
            const assistant_content: []const u8 = if (free_assistant_history) blk: {
                free_assistant_history = false;
                break :blk assistant_history_content;
            } else try self.allocator.dupe(u8, assistant_history_content);
            errdefer self.allocator.free(assistant_content);

            try self.history.append(self.allocator, .{
                .role = .assistant,
                .content = assistant_content,
            });

            // Execute each tool call
            try self.transitionTurnState(.tool_executing, "executing_tool_calls");

            var results_buf: std.ArrayListUnmanaged(ToolExecutionResult) = .empty;
            defer results_buf.deinit(self.allocator);
            try results_buf.ensureTotalCapacity(self.allocator, parsed_calls.len);

            for (parsed_calls) |call| {
                // Emit tool_execution_start (pi-mono style)
                const tool_call_id = call.tool_call_id orelse "unknown";
                const tool_exec_start = ObserverEvent{ .tool_execution_start = .{
                    .tool_call_id = tool_call_id,
                    .tool_name = call.name,
                    .args = call.arguments_json,
                } };
                self.event_emitter.emit(&tool_exec_start);

                // Emit legacy tool_call_start (backward compatibility)
                const tool_start_event = ObserverEvent{ .tool_call_start = .{ .tool = call.name } };
                self.observer.recordEvent(&tool_start_event);

                const tool_timer = std.time.milliTimestamp();
                const result = self.executeTool(call);
                const tool_duration: u64 = @as(u64, @intCast(@max(0, std.time.milliTimestamp() - tool_timer)));

                // Emit tool_execution_end (pi-mono style)
                const tool_exec_end = ObserverEvent{ .tool_execution_end = .{
                    .tool_call_id = tool_call_id,
                    .tool_name = call.name,
                    .result = result.output,
                    .is_error = !result.success,
                } };
                self.event_emitter.emit(&tool_exec_end);

                // Emit legacy tool_call (backward compatibility)
                const tool_event = ObserverEvent{ .tool_call = .{
                    .tool = call.name,
                    .duration_ms = tool_duration,
                    .success = result.success,
                } };
                self.observer.recordEvent(&tool_event);

                try results_buf.append(self.allocator, result);
            }

            // Format tool results, scrub credentials, add reflection prompt, and add to history
            const formatted_results = try dispatcher.formatToolResults(arena, results_buf.items);

            // Free tool result outputs that are owned (heap-allocated)
            // The `owned` field indicates whether the output string needs to be freed
            for (results_buf.items) |*res| {
                if (res.owned and res.output.len > 0) {
                    self.allocator.free(@constCast(res.output));
                }
            }

            // Print tool results to terminal so users can see tool output
            std.debug.print("{s}\n", .{formatted_results});

            // Save tool results for TUI display (Phase 3.6.3)
            // Free previous results if any
            if (self.last_tool_results) |prev| {
                self.allocator.free(prev);
            }
            // Save current results (dupe from arena to heap)
            self.last_tool_results = try self.allocator.dupe(u8, formatted_results);

            const scrubbed_results = try providers.scrubToolOutput(arena, formatted_results);
            const with_reflection = try std.fmt.allocPrint(
                arena,
                "{s}\n\nReflect on the tool results above and decide your next steps.",
                .{scrubbed_results},
            );
            try self.history.append(self.allocator, .{
                .role = .user,
                .content = try self.allocator.dupe(u8, with_reflection),
            });
            self.emitToolResultPersistHook(results_buf.items, with_reflection.len, self.history.items.len);

            // Phase 3.6: Check for steering messages after tool execution
            // This allows users to interrupt agent execution during tool loops
            if (self.steering_queue.hasPending()) {
                const steering_msgs = self.steering_queue.getSteeringMessages();

                // Inject steering messages into conversation
                for (steering_msgs) |steer_msg| {
                    // Emit message_start event for steering message
                    const steer_observability_msg = observability.AgentMessage{
                        .role = @tagName(steer_msg.role),
                        .content = steer_msg.content,
                    };
                    const steer_msg_start = ObserverEvent{ .message_start = .{ .message = steer_observability_msg } };
                    self.event_emitter.emit(&steer_msg_start);

                    // Add steering message to history
                    try self.history.append(self.allocator, .{
                        .role = steer_msg.role,
                        .content = try self.allocator.dupe(u8, steer_msg.content),
                    });

                    // Emit message_end event
                    const steer_msg_end = ObserverEvent{ .message_end = .{ .message = steer_observability_msg } };
                    self.event_emitter.emit(&steer_msg_end);
                }

                // Remove processed steering messages based on mode
                self.steering_queue.popProcessed(self.allocator);

                // Continue the turn loop to process steering messages
                // The LLM will see the steering messages and respond accordingly
            }

            try self.transitionTurnState(.thinking, "tool_results_ready");
            self.trimHistory();

            // Free provider response fields now that all borrows are consumed.
            self.freeResponseFields(&response);
        }

        // ── Graceful degradation: tool iterations exhausted ──────────
        // Instead of returning an error, ask the LLM to summarize what it
        // has accomplished so far and return that as the final response.
        const exhausted_event = ObserverEvent{ .tool_iterations_exhausted = .{ .iterations = self.max_tool_iterations } };
        self.observer.recordEvent(&exhausted_event);
        log.warn("Tool iterations exhausted ({d}/{d}), requesting summary", .{ self.max_tool_iterations, self.max_tool_iterations });

        // Append a pseudo-user message forcing a text-only summary
        try self.history.append(self.allocator, .{
            .role = .user,
            .content = try self.allocator.dupe(u8, "SYSTEM: You have reached the maximum number of tool iterations. " ++
                "You MUST NOT call any more tools. Summarize what you have accomplished " ++
                "so far and what remains to be done. Respond in the same language the user used."),
        });

        // Build messages for the summary call
        const summary_messages = self.buildMessageSlice() catch {
            const fallback = try std.fmt.allocPrint(self.allocator, "[Tool iteration limit: {d}/{d}] Could not produce a summary. Try /new and repeat your request.", .{ self.max_tool_iterations, self.max_tool_iterations });
            self.transitionTurnState(.waiting_for_user, "tool_iteration_limit_fallback") catch {};
            const complete_event = ObserverEvent{ .turn_complete = {} };
            self.observer.recordEvent(&complete_event);
            return fallback;
        };
        defer self.allocator.free(summary_messages);

        self.emitLlmInputHook("summary", 1, summary_messages.len, false, false);
        var summary_response = self.provider.chat(
            self.allocator,
            .{
                .messages = summary_messages,
                .model = self.model_name,
                .temperature = self.temperature,
                .max_tokens = self.max_tokens,
                .tools = null, // force text-only
                .timeout_secs = self.message_timeout_secs,
                .reasoning_effort = self.reasoning_effort,
            },
            self.model_name,
            self.temperature,
        ) catch |err| {
            self.emitLlmOutputHook(
                "summary",
                1,
                self.model_name,
                false,
                false,
                0,
                null,
                null,
                @errorName(err),
            );
            const fallback = try std.fmt.allocPrint(self.allocator, "[Tool iteration limit: {d}/{d}] Could not produce a summary. Try /new and repeat your request.", .{ self.max_tool_iterations, self.max_tool_iterations });
            self.transitionTurnState(.waiting_for_user, "tool_iteration_limit_fallback") catch {};
            const complete_event = ObserverEvent{ .turn_complete = {} };
            self.observer.recordEvent(&complete_event);
            return fallback;
        };
        defer self.freeResponseFields(&summary_response);

        const summary_model = if (summary_response.model.len > 0) summary_response.model else self.model_name;
        self.emitLlmOutputHook(
            "summary",
            1,
            summary_model,
            false,
            true,
            0,
            summary_response.tool_calls.len,
            summary_response.usage.total_tokens,
            null,
        );

        const summary_text = summary_response.contentOrEmpty();
        const prefixed = try std.fmt.allocPrint(self.allocator, "[Tool iteration limit: {d}/{d}]\n\n{s}", .{ self.max_tool_iterations, self.max_tool_iterations, summary_text });
        errdefer self.allocator.free(prefixed);

        // Store in history (dupe the raw summary, not the prefixed version)
        try self.history.append(self.allocator, .{
            .role = .assistant,
            .content = try self.allocator.dupe(u8, summary_text),
        });

        // Compact/trim history so the next turn doesn't start with bloated context
        self.last_turn_compacted = self.autoCompactTurnHistory() catch false;
        self.trimHistory();

        const complete_event = ObserverEvent{ .turn_complete = {} };
        self.observer.recordEvent(&complete_event);

        // Phase 3.6: Check for follow-up messages after turn completion
        // This allows users to add post-processing tasks that should be handled
        // after the agent completes its current work
        if (self.followup_queue.hasPending()) {
            const followup_msgs = self.followup_queue.getFollowUpMessages();

            // Inject follow-up messages into conversation
            for (followup_msgs) |followup_msg| {
                // Emit message_start event for follow-up message
                const followup_observability_msg = observability.AgentMessage{
                    .role = @tagName(followup_msg.role),
                    .content = followup_msg.content,
                };
                const followup_msg_start = ObserverEvent{ .message_start = .{ .message = followup_observability_msg } };
                self.event_emitter.emit(&followup_msg_start);

                // Add follow-up message to history
                try self.history.append(self.allocator, .{
                    .role = followup_msg.role,
                    .content = try self.allocator.dupe(u8, followup_msg.content),
                });

                // Emit message_end event
                const followup_msg_end = ObserverEvent{ .message_end = .{ .message = followup_observability_msg } };
                self.event_emitter.emit(&followup_msg_end);
            }

            // Remove processed follow-up messages based on mode
            self.followup_queue.popProcessed(self.allocator);

            // RECURSIVELY call turn() again to process follow-up messages
            // This creates the outer loop effect for follow-up processing
            try self.transitionTurnState(.waiting_for_user, "follow_up_messages_pending");
            return self.turn(user_message);
        }

        try self.transitionTurnState(.waiting_for_user, "turn_summary_ready");
        return prefixed;
    }

    /// Execute a tool by name lookup.
    /// Parses arguments_json once into a std.json.ObjectMap and passes it to the tool.
    fn executeTool(self: *Agent, call: ParsedToolCall) ToolExecutionResult {
        self.emitToolHook(.tool_before, call, null);

        const result: ToolExecutionResult = blk: {
            // Policy gate: check autonomy and rate limit
            if (self.policy) |pol| {
                if (!pol.canAct()) {
                    break :blk .{
                        .name = call.name,
                        .output = "Action blocked: agent is in read-only mode",
                        .success = false,
                        .tool_call_id = call.tool_call_id,
                    };
                }
                const allowed = pol.recordAction() catch true;
                if (!allowed) {
                    break :blk .{
                        .name = call.name,
                        .output = "Rate limit exceeded",
                        .success = false,
                        .tool_call_id = call.tool_call_id,
                    };
                }
            }

            // Sandbox gate: check if operation is allowed
            if (self.sandbox_manager) |sandbox| {
                if (sandbox.isActive()) {
                    // For file operations, check the path
                    if (std.mem.eql(u8, call.name, "read") or
                        std.mem.eql(u8, call.name, "read_file"))
                    {
                        // Could check the path from arguments
                    } else if (std.mem.eql(u8, call.name, "write") or
                        std.mem.eql(u8, call.name, "write_file"))
                    {
                        // Could check the path from arguments
                    }
                    // More granular checks would require parsing the arguments
                }
            }

            for (self.tools) |t| {
                if (std.mem.eql(u8, t.name(), call.name)) {
                    // Parse arguments JSON to ObjectMap ONCE
                    var parsed = std.json.parseFromSlice(
                        std.json.Value,
                        self.allocator,
                        call.arguments_json,
                        .{},
                    ) catch {
                        break :blk .{
                            .name = call.name,
                            .output = "Invalid arguments JSON",
                            .success = false,
                            .tool_call_id = call.tool_call_id,
                        };
                    };
                    defer parsed.deinit();

                    const parsed_args: std.json.ObjectMap = switch (parsed.value) {
                        .object => |o| o,
                        else => {
                            break :blk .{
                                .name = call.name,
                                .output = "Arguments must be a JSON object",
                                .success = false,
                                .tool_call_id = call.tool_call_id,
                            };
                        },
                    };

                    var args = std.json.ObjectMap.init(self.allocator);
                    defer args.deinit();

                    var args_it = parsed_args.iterator();
                    while (args_it.next()) |entry| {
                        args.put(entry.key_ptr.*, entry.value_ptr.*) catch {
                            break :blk .{
                                .name = call.name,
                                .output = "Failed to prepare tool arguments",
                                .success = false,
                                .tool_call_id = call.tool_call_id,
                            };
                        };
                    }

                    if (self.runtime_session_key) |session_key| {
                        if (std.mem.eql(u8, call.name, "memory_store") or
                            std.mem.eql(u8, call.name, "memory_recall") or
                            std.mem.eql(u8, call.name, "memory_forget"))
                        {
                            args.put(tools_mod.hidden_session_key_arg, .{ .string = session_key }) catch {
                                break :blk .{
                                    .name = call.name,
                                    .output = "Failed to attach session context",
                                    .success = false,
                                    .tool_call_id = call.tool_call_id,
                                };
                            };
                        }
                    }

                    const tool_result = t.execute(self.allocator, args) catch |err| {
                        break :blk .{
                            .name = call.name,
                            .output = @errorName(err),
                            .success = false,
                            .owned = false, // @errorName returns static string
                            .tool_call_id = call.tool_call_id,
                        };
                    };
                    // When result fails, we use error_msg if available.
                    // The owned flag tracks whether the selected output needs to be freed.
                    const output_to_use = if (tool_result.success) tool_result.output else (tool_result.error_msg orelse tool_result.output);
                    break :blk .{
                        .name = call.name,
                        .output = output_to_use,
                        .success = tool_result.success,
                        .owned = tool_result.owned, // Preserve ownership from ToolResult
                        .tool_call_id = call.tool_call_id,
                    };
                }
            }

            break :blk .{
                .name = call.name,
                .output = "Unknown tool",
                .success = false,
                .tool_call_id = call.tool_call_id,
            };
        };

        self.emitToolHook(.tool_after, call, result);
        return result;
    }

    /// Build a flat ChatMessage slice from owned history.
    fn buildMessageSlice(self: *Agent) ![]ChatMessage {
        const messages = try self.allocator.alloc(ChatMessage, self.history.items.len);
        for (self.history.items, 0..) |*msg, i| {
            messages[i] = msg.toChatMessage();
        }
        return messages;
    }

    /// Free heap-allocated fields of a ChatResponse.
    /// Providers allocate content, tool_calls, and model on the heap.
    /// After extracting/duping what we need, call this to prevent leaks.
    fn freeResponseFields(self: *Agent, resp: *ChatResponse) void {
        if (resp.content) |c| {
            if (c.len > 0) self.allocator.free(c);
        }
        for (resp.tool_calls) |tc| {
            if (tc.id.len > 0) self.allocator.free(tc.id);
            if (tc.name.len > 0) self.allocator.free(tc.name);
            if (tc.arguments.len > 0) self.allocator.free(tc.arguments);
        }
        if (resp.tool_calls.len > 0) self.allocator.free(resp.tool_calls);
        if (resp.model.len > 0) self.allocator.free(resp.model);
        if (resp.reasoning_content) |rc| {
            if (rc.len > 0) self.allocator.free(rc);
        }
        // Mark as consumed to prevent double-free
        resp.content = null;
        resp.tool_calls = &.{};
        resp.model = "";
        resp.reasoning_content = null;
    }

    /// Trim history to prevent unbounded growth.
    fn trimHistory(self: *Agent) void {
        compaction.trimHistory(self.allocator, &self.history, self.max_history_messages);
    }

    /// Run a single message through the agent and return the response.
    pub fn runSingle(self: *Agent, message: []const u8) ![]const u8 {
        return self.turn(message);
    }

    /// Clear conversation history (for starting a new session).
    pub fn clearHistory(self: *Agent) void {
        for (self.history.items) |*msg| {
            msg.deinit(self.allocator);
        }
        self.history.items.len = 0;
        self.has_system_prompt = false;
        if (self.turn_state_machine) |*machine| {
            machine.reset();
        }
    }

    /// Get total tokens used.
    pub fn tokensUsed(self: *const Agent) u64 {
        return self.total_tokens;
    }

    /// Get current history length.
    pub fn historyLen(self: *const Agent) usize {
        return self.history.items.len;
    }

    /// Load persisted messages into history (for session restore).
    /// Each entry has .role ("user"/"assistant") and .content.
    /// The agent takes ownership of the content strings.
    pub fn loadHistory(self: *Agent, entries: anytype) !void {
        for (entries) |entry| {
            const role: providers.Role = if (std.mem.eql(u8, entry.role, "assistant"))
                .assistant
            else if (std.mem.eql(u8, entry.role, "system"))
                .system
            else
                .user;
            try self.history.append(self.allocator, .{
                .role = role,
                .content = try self.allocator.dupe(u8, entry.content),
            });
        }
    }

    /// Get history entries as role-string + content pairs (for persistence).
    /// Caller owns the returned slice but NOT the inner strings (borrows from history).
    pub fn getHistory(self: *const Agent, allocator: std.mem.Allocator) ![]struct { role: []const u8, content: []const u8 } {
        const Pair = struct { role: []const u8, content: []const u8 };
        const result = try allocator.alloc(Pair, self.history.items.len);
        for (self.history.items, 0..) |*msg, i| {
            result[i] = .{
                .role = switch (msg.role) {
                    .system => "system",
                    .user => "user",
                    .assistant => "assistant",
                    .tool => "tool",
                },
                .content = msg.content,
            };
        }
        return result;
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // Event Subscription API (Phase 3.4.3)
    // ═══════════════════════════════════════════════════════════════════════════

    /// Subscribe to all agent events.
    /// Returns a subscription ID that can be used to unsubscribe.
    /// Callback is invoked synchronously when events are emitted.
    pub fn subscribe(self: *Agent, callback: observability.EventCallback) !usize {
        return self.event_emitter.subscribe(callback);
    }

    /// Subscribe to specific event type (filtered).
    /// Only events matching the tag will trigger the callback.
    /// Returns a subscription ID that can be used to unsubscribe.
    pub fn subscribeFiltered(self: *Agent, callback: observability.EventCallback, tag: observability.ObserverEventTag) !usize {
        return self.event_emitter.subscribeFiltered(callback, tag);
    }

    /// Unsubscribe from events using the subscription ID returned by subscribe/subscribeFiltered.
    /// Safe to call with invalid IDs (no-ops).
    pub fn unsubscribe(self: *Agent, index: usize) void {
        self.event_emitter.unsubscribe(index);
    }

    /// Emit an event to all subscribers (internal use).
    /// This is primarily used by the Agent itself during lifecycle events,
    /// but can also be used for custom event injection if needed.
    pub fn emitEvent(self: *Agent, event: *const ObserverEvent) void {
        self.event_emitter.emit(event);
    }

    /// Get current subscriber count (for monitoring/testing).
    pub fn getSubscriberCount(self: *Agent) usize {
        return self.event_emitter.getSubscriberCount();
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // Context Transformation API (Phase 3.5.1)
    // ═══════════════════════════════════════════════════════════════════════════

    /// Set a context transformation hook.
    /// The hook will be called before each LLM request to transform messages.
    /// Use null to remove an existing hook.
    pub fn setTransformContext(self: *Agent, hook: ?TransformContextFn) void {
        self.transform_context = hook;
    }

    /// Get the current context transformation hook (if any).
    pub fn getTransformContext(self: *const Agent) ?TransformContextFn {
        return self.transform_context;
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // Steering Queue API (Phase 3.6.1)
    // ═══════════════════════════════════════════════════════════════════════════

    /// Push a steering message onto the queue to interrupt agent execution.
    /// Steering messages are injected during tool execution loops to redirect or halt behavior.
    /// Example: "Stop what you're doing and focus on X" or "Cancel the current task"
    pub fn steer(self: *Agent, message: []const u8) !void {
        try self.steering_queue.push(self.allocator, .{
            .role = .user,
            .content = message,
        });
    }

    /// Set the steering mode (all vs one-at-a-time).
    pub fn setSteeringMode(self: *Agent, mode: SteeringMode) void {
        self.steering_queue.mode = mode;
    }

    /// Get the current steering mode.
    pub fn getSteeringMode(self: *const Agent) SteeringMode {
        return self.steering_queue.mode;
    }

    /// Get pending steering messages (does not consume them).
    /// Returns a slice of messages that will be processed on the next iteration.
    pub fn getSteeringMessages(self: *const Agent) []ChatMessage {
        return self.steering_queue.getSteeringMessages();
    }

    /// Check if there are pending steering messages.
    pub fn hasSteeringMessages(self: *const Agent) bool {
        return self.steering_queue.hasPending();
    }

    /// Clear all steering messages.
    pub fn clearSteeringMessages(self: *Agent) void {
        self.steering_queue.clear(self.allocator);
    }

    // ═══════════════════════════════════════════════════════════════════════════

    /// Push a follow-up message onto the queue for post-processing after turn completion.
    /// Follow-up messages are processed after the agent completes its current turn.
    /// Example: "After you're done, also check for security vulnerabilities"
    pub fn followUp(self: *Agent, message: []const u8) !void {
        try self.followup_queue.push(self.allocator, .{
            .role = .user,
            .content = message,
        });
    }

    /// Set the follow-up mode (all vs one-at-a-time).
    pub fn setFollowUpMode(self: *Agent, mode: FollowUpMode) void {
        self.followup_queue.mode = mode;
    }

    /// Get the current follow-up mode.
    pub fn getFollowUpMode(self: *const Agent) FollowUpMode {
        return self.followup_queue.mode;
    }

    /// Get pending follow-up messages (does not consume them).
    /// Returns a slice of messages that will be processed on the next iteration.
    pub fn getFollowUpMessages(self: *const Agent) []ChatMessage {
        return self.followup_queue.getFollowUpMessages();
    }

    /// Check if there are pending follow-up messages.
    pub fn hasFollowUpMessages(self: *const Agent) bool {
        return self.followup_queue.hasPending();
    }

    /// Clear all follow-up messages.
    pub fn clearFollowUpMessages(self: *Agent) void {
        self.followup_queue.clear(self.allocator);
    }
};

pub const cli = @import("cli.zig");

/// CLI entry point — re-exported for backward compatibility.
pub const run = cli.run;

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "Agent.OwnedMessage toChatMessage" {
    const msg = Agent.OwnedMessage{
        .role = .user,
        .content = "hello",
    };
    const chat = msg.toChatMessage();
    try std.testing.expect(chat.role == .user);
    try std.testing.expectEqualStrings("hello", chat.content);
}

test "Agent trim history preserves system prompt" {
    const allocator = std.testing.allocator;

    // Create a minimal agent config
    const cfg = Config{
        .workspace_dir = "/tmp/yc_test",
        .config_path = "/tmp/yc_test/config.json",
        .allocator = allocator,
    };

    var noop = observability.NoopObserver{};

    // We can't create a real provider in tests, but we can test trimHistory
    // by creating an Agent with minimal fields
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = cfg.default_model orelse "test",
        .temperature = 0.7,
        .workspace_dir = cfg.workspace_dir,
        .max_tool_iterations = 10,
        .max_history_messages = 5,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add system prompt
    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "system prompt"),
    });

    // Add more messages than max
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        try agent.history.append(allocator, .{
            .role = .user,
            .content = try std.fmt.allocPrint(allocator, "msg {d}", .{i}),
        });
    }

    try std.testing.expect(agent.history.items.len == 11); // 1 system + 10 user

    agent.trimHistory();

    // System prompt should be preserved
    try std.testing.expect(agent.history.items[0].role == .system);
    try std.testing.expectEqualStrings("system prompt", agent.history.items[0].content);

    // Should be trimmed to max + 1 (system)
    try std.testing.expect(agent.history.items.len <= 6); // 1 system + 5 messages

    // Most recent message should be the last one added
    const last = agent.history.items[agent.history.items.len - 1];
    try std.testing.expectEqualStrings("msg 9", last.content);
}

test "Agent clear history" {
    const allocator = std.testing.allocator;

    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = true,
    };
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "sys"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });

    try std.testing.expectEqual(@as(usize, 2), agent.historyLen());

    agent.clearHistory();

    try std.testing.expectEqual(@as(usize, 0), agent.historyLen());
    try std.testing.expect(!agent.has_system_prompt);
}

test "dispatcher module reexport" {
    _ = dispatcher.ParsedToolCall;
    _ = dispatcher.ToolExecutionResult;
    _ = dispatcher.parseToolCalls;
    _ = dispatcher.formatToolResults;
    _ = dispatcher.buildToolInstructions;
    _ = dispatcher.buildAssistantHistoryWithToolCalls;
}

test "compaction module reexport" {
    _ = compaction.tokenEstimate;
    _ = compaction.autoCompactHistory;
    _ = compaction.forceCompressHistory;
    _ = compaction.trimHistory;
    _ = compaction.CompactionConfig;
}

test "cli module reexport" {
    _ = cli.run;
}

test "prompt module reexport" {
    _ = prompt.buildSystemPrompt;
    _ = prompt.PromptContext;
}

test "memory_loader module reexport" {
    _ = memory_loader.loadContext;
    _ = memory_loader.enrichMessage;
}

test "lifecycle module reexport" {
    _ = lifecycle.LifecycleManager;
}

test "state_machine module reexport" {
    _ = state_machine.AgentStateMachine;
    _ = state_machine.AgentState;
    _ = state_machine.RecoveryAction;
}

test "error_recovery module reexport" {
    _ = error_recovery.ErrorRecovery;
    _ = error_recovery.ErrorRecoveryStrategy;
    _ = error_recovery.ErrorRecoveryResult;
}

test "context_guard module reexport" {
    _ = context_guard.ContextWindowGuard;
    _ = context_guard.GuardAction;
}

test "token_counter module reexport" {
    _ = token_counter.TokenCounter;
    _ = token_counter.LanguageDistribution;
}

test {
    _ = dispatcher;
    _ = compaction;
    _ = cli;
    _ = prompt;
    _ = memory_loader;
    _ = lifecycle;
    _ = state_machine;
    _ = error_recovery;
    _ = context_guard;
    _ = token_counter;
}

// ── Additional agent tests ──────────────────────────────────────

test "Agent.OwnedMessage system role" {
    const msg = Agent.OwnedMessage{
        .role = .system,
        .content = "system prompt",
    };
    const chat = msg.toChatMessage();
    try std.testing.expect(chat.role == .system);
    try std.testing.expectEqualStrings("system prompt", chat.content);
}

test "Agent.OwnedMessage assistant role" {
    const msg = Agent.OwnedMessage{
        .role = .assistant,
        .content = "I can help with that.",
    };
    const chat = msg.toChatMessage();
    try std.testing.expect(chat.role == .assistant);
    try std.testing.expectEqualStrings("I can help with that.", chat.content);
}

test "Agent initial state" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test-model",
        .temperature = 0.5,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    try std.testing.expectEqual(@as(usize, 0), agent.historyLen());
    try std.testing.expectEqual(@as(u64, 0), agent.tokensUsed());
    try std.testing.expect(!agent.has_system_prompt);
}

test "Agent tokens tracking" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    agent.total_tokens = 100;
    try std.testing.expectEqual(@as(u64, 100), agent.tokensUsed());
    agent.total_tokens += 50;
    try std.testing.expectEqual(@as(u64, 150), agent.tokensUsed());
}

test "Agent trimHistory no-op when under limit" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "sys"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });

    agent.trimHistory();
    try std.testing.expectEqual(@as(usize, 2), agent.historyLen());
}

test "Agent trimHistory without system prompt" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 3,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add 6 user messages (no system prompt)
    for (0..6) |i| {
        try agent.history.append(allocator, .{
            .role = .user,
            .content = try std.fmt.allocPrint(allocator, "msg {d}", .{i}),
        });
    }

    agent.trimHistory();
    // Should trim to max_history_messages (3) + 1 for system = 4, but no system
    try std.testing.expect(agent.history.items.len <= 4);
}

test "Agent clearHistory resets all state" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = true,
    };
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "system"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });
    try agent.history.append(allocator, .{
        .role = .assistant,
        .content = try allocator.dupe(u8, "hi"),
    });

    try std.testing.expectEqual(@as(usize, 3), agent.historyLen());
    try std.testing.expect(agent.has_system_prompt);

    agent.clearHistory();

    try std.testing.expectEqual(@as(usize, 0), agent.historyLen());
    try std.testing.expect(!agent.has_system_prompt);
}

test "Agent buildMessageSlice" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "sys"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });

    const messages = try agent.buildMessageSlice();
    defer allocator.free(messages);

    try std.testing.expectEqual(@as(usize, 2), messages.len);
    try std.testing.expect(messages[0].role == .system);
    try std.testing.expect(messages[1].role == .user);
    try std.testing.expectEqualStrings("sys", messages[0].content);
    try std.testing.expectEqualStrings("hello", messages[1].content);
}

test "Agent max_tool_iterations default" {
    try std.testing.expectEqual(@as(u32, 25), DEFAULT_MAX_TOOL_ITERATIONS);
}

test "Agent max_history default" {
    try std.testing.expectEqual(@as(u32, 50), DEFAULT_MAX_HISTORY);
}

test "Agent trimHistory keeps most recent messages" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 3,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add system + 5 messages
    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "system"),
    });
    for (0..5) |i| {
        try agent.history.append(allocator, .{
            .role = .user,
            .content = try std.fmt.allocPrint(allocator, "msg-{d}", .{i}),
        });
    }

    agent.trimHistory();

    // Should keep system + last 3 messages
    try std.testing.expectEqual(@as(usize, 4), agent.historyLen());
    try std.testing.expect(agent.history.items[0].role == .system);
    // Last message should be msg-4
    try std.testing.expectEqualStrings("msg-4", agent.history.items[3].content);
}

test "Agent clearHistory then add messages" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = true,
    };
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "old"),
    });
    agent.clearHistory();

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "new"),
    });
    try std.testing.expectEqual(@as(usize, 1), agent.historyLen());
    try std.testing.expectEqualStrings("new", agent.history.items[0].content);
}

// ── Slash Command Tests ──────────────────────────────────────────

fn makeTestAgent(allocator: std.mem.Allocator) !Agent {
    var noop = observability.NoopObserver{};
    return Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test-model",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
        .error_recovery = error_recovery.ErrorRecovery.init(allocator, .{
            .max_retries = 3,
            .retry_delay_ms = 1000,
            .exponential_backoff = true,
            .max_retry_delay_ms = 30000,
            .fallback_enabled = true,
            .max_errors_before_ask = 5,
        }),
    };
}

const ScriptedProviderStep = union(enum) {
    text: []const u8,
    tool_call: struct {
        id: []const u8,
        name: []const u8,
        arguments_json: []const u8,
        content: []const u8 = "",
    },
    fail: anyerror,
};

const ScriptedProvider = struct {
    steps: []const ScriptedProviderStep,
    index: usize = 0,
    native_tools: bool = false,

    fn provider(self: *ScriptedProvider) Provider {
        return .{
            .ptr = self,
            .vtable = &vtable,
        };
    }

    fn chatWithSystem(_: *anyopaque, allocator: std.mem.Allocator, _: ?[]const u8, message: []const u8, _: []const u8, _: f64) ![]const u8 {
        return allocator.dupe(u8, message);
    }

    fn chat(ptr: *anyopaque, allocator: std.mem.Allocator, _: providers.ChatRequest, _: []const u8, _: f64) !ChatResponse {
        const self: *ScriptedProvider = @ptrCast(@alignCast(ptr));
        if (self.index >= self.steps.len) return error.NoMoreScriptedProviderSteps;

        const step = self.steps[self.index];
        self.index += 1;

        return switch (step) {
            .text => |content| .{
                .content = try allocator.dupe(u8, content),
                .tool_calls = &.{},
                .usage = .{ .total_tokens = @intCast((content.len + 3) / 4) },
                .model = try allocator.dupe(u8, "scripted-model"),
            },
            .tool_call => |call| blk: {
                const tool_calls = try allocator.alloc(providers.ToolCall, 1);
                errdefer allocator.free(tool_calls);

                tool_calls[0].id = try allocator.dupe(u8, call.id);
                errdefer allocator.free(tool_calls[0].id);

                tool_calls[0].name = try allocator.dupe(u8, call.name);
                errdefer allocator.free(tool_calls[0].name);

                tool_calls[0].arguments = try allocator.dupe(u8, call.arguments_json);
                errdefer allocator.free(tool_calls[0].arguments);

                break :blk .{
                    .content = if (call.content.len > 0) try allocator.dupe(u8, call.content) else null,
                    .tool_calls = tool_calls,
                    .usage = .{ .total_tokens = 1 },
                    .model = try allocator.dupe(u8, "scripted-model"),
                };
            },
            .fail => |err| err,
        };
    }

    fn supportsNativeTools(ptr: *anyopaque) bool {
        const self: *ScriptedProvider = @ptrCast(@alignCast(ptr));
        return self.native_tools;
    }

    fn getName(_: *anyopaque) []const u8 {
        return "scripted";
    }

    fn deinit(_: *anyopaque) void {}

    const vtable = Provider.VTable{
        .chatWithSystem = chatWithSystem,
        .chat = chat,
        .supportsNativeTools = supportsNativeTools,
        .getName = getName,
        .deinit = deinit,
    };
};

const StaticEchoTool = struct {
    calls: usize = 0,

    fn tool(self: *StaticEchoTool) Tool {
        return .{
            .ptr = self,
            .vtable = &vtable,
        };
    }

    fn execute(ptr: *anyopaque, _: std.mem.Allocator, args: tools_mod.JsonObjectMap) !tools_mod.ToolResult {
        const self: *StaticEchoTool = @ptrCast(@alignCast(ptr));
        self.calls += 1;

        const value = tools_mod.getString(args, "value") orelse return tools_mod.ToolResult.fail("missing value");
        if (!std.mem.eql(u8, value, "42")) {
            return tools_mod.ToolResult.fail("unexpected value");
        }
        return tools_mod.ToolResult.ok("tool-result");
    }

    fn name(_: *anyopaque) []const u8 {
        return "echo";
    }

    fn description(_: *anyopaque) []const u8 {
        return "Test echo tool";
    }

    fn parametersJson(_: *anyopaque) []const u8 {
        return "{\"type\":\"object\",\"properties\":{\"value\":{\"type\":\"string\"}},\"required\":[\"value\"]}";
    }

    fn deinit(_: *anyopaque, _: std.mem.Allocator) void {}

    const vtable = Tool.VTable{
        .execute = execute,
        .name = name,
        .description = description,
        .parameters_json = parametersJson,
        .deinit = deinit,
    };
};

fn makeTurnTestAgent(allocator: std.mem.Allocator, provider_i: Provider, tools: []const Tool) !Agent {
    var noop = observability.NoopObserver{};
    const specs = try allocator.alloc(ToolSpec, tools.len);
    errdefer allocator.free(specs);

    for (tools, 0..) |tool_item, i| {
        specs[i] = .{
            .name = tool_item.name(),
            .description = tool_item.description(),
            .parameters_json = tool_item.parametersJson(),
        };
    }

    return Agent{
        .allocator = allocator,
        .provider = provider_i,
        .tools = tools,
        .tool_specs = specs,
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test-model",
        .temperature = 0.0,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 4,
        .max_history_messages = 50,
        .auto_save = false,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
        .turn_state_machine = try state_machine.AgentStateMachine.init(allocator),
        .error_recovery = error_recovery.ErrorRecovery.init(allocator, .{
            .max_retries = 0,
            .retry_delay_ms = 1,
            .exponential_backoff = false,
            .max_retry_delay_ms = 1,
            .fallback_enabled = true,
            .max_errors_before_ask = 5,
        }),
    };
}

const AgentHookRecord = struct {
    event: ?HookName = null,
    event_data: [32]u8 = [_]u8{0} ** 32,
    event_data_len: usize = 0,
    provider: [32]u8 = [_]u8{0} ** 32,
    provider_len: usize = 0,
    model: [32]u8 = [_]u8{0} ** 32,
    model_len: usize = 0,
    request_kind: [16]u8 = [_]u8{0} ** 16,
    request_kind_len: usize = 0,
    error_name: [64]u8 = [_]u8{0} ** 64,
    error_name_len: usize = 0,
    tool_name: [32]u8 = [_]u8{0} ** 32,
    tool_name_len: usize = 0,
    tool_call_id: [32]u8 = [_]u8{0} ** 32,
    tool_call_id_len: usize = 0,
    mode: [16]u8 = [_]u8{0} ** 16,
    mode_len: usize = 0,
    success: ?bool = null,
    streaming: ?bool = null,
    tools_enabled: ?bool = null,
    compacted: ?bool = null,
    attempt: ?u32 = null,
    messages_count: ?usize = null,
    duration_ms: ?u64 = null,
    tool_calls_count: ?usize = null,
    tool_results_count: ?usize = null,
    success_count: ?usize = null,
    failure_count: ?usize = null,
    persisted_chars: ?usize = null,
    total_tokens: ?u64 = null,
    history_len_before: ?usize = null,
    history_len_after: ?usize = null,
};

var agent_hook_records: [8]AgentHookRecord = undefined;
var agent_hook_record_count: usize = 0;

fn resetAgentHookRecorder() void {
    agent_hook_record_count = 0;
    for (&agent_hook_records) |*record| {
        record.* = .{};
    }
}

fn copyHookValue(dest: []u8, len_out: *usize, value: []const u8) void {
    const copy_len = @min(dest.len, value.len);
    @memcpy(dest[0..copy_len], value[0..copy_len]);
    len_out.* = copy_len;
}

fn parseBoolHookMeta(value: []const u8) !bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    return error.InvalidBoolHookMeta;
}

fn agentHookRecorder(
    allocator: std.mem.Allocator,
    event: HookName,
    context: *const HookContext,
) anyerror!void {
    _ = allocator;

    if (agent_hook_record_count >= agent_hook_records.len) {
        return error.TooManyAgentHookRecords;
    }

    var record = &agent_hook_records[agent_hook_record_count];
    record.* = .{ .event = event };

    switch (context.event_data) {
        .string => |value| copyHookValue(&record.event_data, &record.event_data_len, value),
        else => return error.UnexpectedHookEventData,
    }

    if (context.getMeta("tool_name")) |tool_name| {
        copyHookValue(&record.tool_name, &record.tool_name_len, tool_name);
    }

    if (context.getMeta("provider")) |provider| {
        copyHookValue(&record.provider, &record.provider_len, provider);
    }

    if (context.getMeta("model")) |model| {
        copyHookValue(&record.model, &record.model_len, model);
    }

    if (context.getMeta("request_kind")) |request_kind| {
        copyHookValue(&record.request_kind, &record.request_kind_len, request_kind);
    }

    if (context.getMeta("error")) |error_name| {
        copyHookValue(&record.error_name, &record.error_name_len, error_name);
    }

    if (context.getMeta("tool_call_id")) |tool_call_id| {
        copyHookValue(&record.tool_call_id, &record.tool_call_id_len, tool_call_id);
    }

    if (context.getMeta("mode")) |mode| {
        copyHookValue(&record.mode, &record.mode_len, mode);
    }

    if (context.getMeta("success")) |success| {
        record.success = try parseBoolHookMeta(success);
    }

    if (context.getMeta("streaming")) |streaming| {
        record.streaming = try parseBoolHookMeta(streaming);
    }

    if (context.getMeta("tools_enabled")) |tools_enabled| {
        record.tools_enabled = try parseBoolHookMeta(tools_enabled);
    }

    if (context.getMeta("compacted")) |compacted| {
        record.compacted = try parseBoolHookMeta(compacted);
    }

    if (context.getMeta("attempt")) |attempt| {
        record.attempt = try std.fmt.parseInt(u32, attempt, 10);
    }

    if (context.getMeta("messages_count")) |messages_count| {
        record.messages_count = try std.fmt.parseInt(usize, messages_count, 10);
    }

    if (context.getMeta("duration_ms")) |duration_ms| {
        record.duration_ms = try std.fmt.parseInt(u64, duration_ms, 10);
    }

    if (context.getMeta("tool_calls_count")) |tool_calls_count| {
        record.tool_calls_count = try std.fmt.parseInt(usize, tool_calls_count, 10);
    }

    if (context.getMeta("tool_results_count")) |tool_results_count| {
        record.tool_results_count = try std.fmt.parseInt(usize, tool_results_count, 10);
    }

    if (context.getMeta("success_count")) |success_count| {
        record.success_count = try std.fmt.parseInt(usize, success_count, 10);
    }

    if (context.getMeta("failure_count")) |failure_count| {
        record.failure_count = try std.fmt.parseInt(usize, failure_count, 10);
    }

    if (context.getMeta("persisted_chars")) |persisted_chars| {
        record.persisted_chars = try std.fmt.parseInt(usize, persisted_chars, 10);
    }

    if (context.getMeta("total_tokens")) |total_tokens| {
        record.total_tokens = try std.fmt.parseInt(u64, total_tokens, 10);
    }

    if (context.getMeta("history_len_before")) |history_len_before| {
        record.history_len_before = try std.fmt.parseInt(usize, history_len_before, 10);
    }

    if (context.getMeta("history_len_after")) |history_len_after| {
        record.history_len_after = try std.fmt.parseInt(usize, history_len_after, 10);
    }

    agent_hook_record_count += 1;
}

fn failingAgentHook(
    allocator: std.mem.Allocator,
    event: HookName,
    context: *const HookContext,
) anyerror!void {
    _ = allocator;
    _ = event;
    _ = context;
    return error.TestHookFailure;
}

test "Agent turn wires state machine through tool and compaction paths" {
    const allocator = std.testing.allocator;

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .tool_call = .{
                .id = "call-1",
                .name = "echo",
                .arguments_json = "{\"value\":\"42\"}",
            } },
            .{ .text = "Final answer" },
            .{ .text = "- compacted context" },
        },
        .native_tools = true,
    };
    var tool_impl = StaticEchoTool{};
    const tools = [_]Tool{tool_impl.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), tools[0..]);
    defer agent.deinit();

    agent.max_history_messages = 1;
    agent.compaction_keep_recent = 1;

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "older context"),
    });

    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 1), tool_impl.calls);
    try std.testing.expect(agent.turn_state_machine != null);

    const machine = &agent.turn_state_machine.?;
    try std.testing.expectEqual(state_machine.AgentState.waiting_for_user, machine.getState());

    var saw_tool_execution = false;
    var saw_compacting = false;
    for (machine.getHistory()) |entry| {
        if (entry.state == .tool_executing) saw_tool_execution = true;
        if (entry.state == .compacting) saw_compacting = true;
    }

    try std.testing.expect(saw_tool_execution);
    try std.testing.expect(saw_compacting);
}

test "Agent turn emits tool hooks" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.tool_before, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.tool_after, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .tool_call = .{
                .id = "call-1",
                .name = "echo",
                .arguments_json = "{\"value\":\"42\"}",
            } },
            .{ .text = "Final answer" },
        },
        .native_tools = true,
    };
    var tool_impl = StaticEchoTool{};
    const tools = [_]Tool{tool_impl.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), tools[0..]);
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    resetAgentHookRecorder();
    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 1), tool_impl.calls);
    try std.testing.expectEqual(@as(usize, 2), agent_hook_record_count);

    const before = agent_hook_records[0];
    try std.testing.expectEqual(HookName.tool_before, before.event.?);
    try std.testing.expectEqualStrings("echo", before.event_data[0..before.event_data_len]);
    try std.testing.expectEqualStrings("echo", before.tool_name[0..before.tool_name_len]);
    try std.testing.expectEqualStrings("call-1", before.tool_call_id[0..before.tool_call_id_len]);
    try std.testing.expect(before.success == null);

    const after = agent_hook_records[1];
    try std.testing.expectEqual(HookName.tool_after, after.event.?);
    try std.testing.expectEqualStrings("echo", after.event_data[0..after.event_data_len]);
    try std.testing.expectEqualStrings("echo", after.tool_name[0..after.tool_name_len]);
    try std.testing.expectEqualStrings("call-1", after.tool_call_id[0..after.tool_call_id_len]);
    try std.testing.expectEqual(true, after.success.?);
}

test "Agent turn emits tool result persistence hook" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.tool_result_persist, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .tool_call = .{
                .id = "call-1",
                .name = "echo",
                .arguments_json = "{\"value\":\"42\"}",
            } },
            .{ .text = "Final answer" },
        },
        .native_tools = true,
    };
    var tool_impl = StaticEchoTool{};
    const tools = [_]Tool{tool_impl.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), tools[0..]);
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    resetAgentHookRecorder();
    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 1), tool_impl.calls);
    try std.testing.expectEqual(@as(usize, 1), agent_hook_record_count);
    try std.testing.expect(agent.last_tool_results != null);

    const persist = agent_hook_records[0];
    try std.testing.expectEqual(HookName.tool_result_persist, persist.event.?);
    try std.testing.expectEqualStrings("tool_results", persist.event_data[0..persist.event_data_len]);
    try std.testing.expectEqual(@as(usize, 1), persist.tool_results_count.?);
    try std.testing.expectEqual(@as(usize, 1), persist.success_count.?);
    try std.testing.expectEqual(@as(usize, 0), persist.failure_count.?);
    try std.testing.expect(persist.persisted_chars.? > agent.last_tool_results.?.len);
    try std.testing.expectEqual(@as(usize, 4), persist.history_len_after.?);
}

test "Agent turn emits compaction hooks" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.compaction_before, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.compaction_after, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Done" },
            .{ .text = "- compacted numeric context" },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;
    agent.token_limit = 10;
    agent.compaction_keep_recent = 1;
    agent.max_history_messages = 50;

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "12345678901234567890"),
    });

    resetAgentHookRecorder();
    const response = try agent.turn("go");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Done", response);
    try std.testing.expect(agent.last_turn_compacted);
    try std.testing.expectEqual(@as(usize, 2), agent_hook_record_count);

    const before = agent_hook_records[0];
    try std.testing.expectEqual(HookName.compaction_before, before.event.?);
    try std.testing.expectEqualStrings("auto", before.event_data[0..before.event_data_len]);
    try std.testing.expectEqualStrings("auto", before.mode[0..before.mode_len]);
    try std.testing.expect(before.history_len_before != null);
    try std.testing.expect(before.history_len_before.? > 0);
    try std.testing.expect(before.compacted == null);

    const after = agent_hook_records[1];
    try std.testing.expectEqual(HookName.compaction_after, after.event.?);
    try std.testing.expectEqualStrings("auto", after.event_data[0..after.event_data_len]);
    try std.testing.expectEqualStrings("auto", after.mode[0..after.mode_len]);
    try std.testing.expectEqual(true, after.compacted.?);
    try std.testing.expect(after.history_len_before != null);
    try std.testing.expect(after.history_len_after != null);
    try std.testing.expect(after.history_len_after.? < after.history_len_before.?);
}

test "Agent turn emits llm hooks" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.llm_output, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Final answer" },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    resetAgentHookRecorder();
    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 2), agent_hook_record_count);

    const input = agent_hook_records[0];
    try std.testing.expectEqual(HookName.llm_input, input.event.?);
    try std.testing.expectEqualStrings("test-model", input.event_data[0..input.event_data_len]);
    try std.testing.expectEqualStrings("scripted", input.provider[0..input.provider_len]);
    try std.testing.expectEqualStrings("test-model", input.model[0..input.model_len]);
    try std.testing.expectEqualStrings("turn", input.request_kind[0..input.request_kind_len]);
    try std.testing.expectEqual(false, input.streaming.?);
    try std.testing.expectEqual(false, input.tools_enabled.?);
    try std.testing.expectEqual(@as(u32, 1), input.attempt.?);
    try std.testing.expect(input.messages_count.? >= 2);

    const output = agent_hook_records[1];
    try std.testing.expectEqual(HookName.llm_output, output.event.?);
    try std.testing.expectEqualStrings("scripted-model", output.event_data[0..output.event_data_len]);
    try std.testing.expectEqualStrings("scripted", output.provider[0..output.provider_len]);
    try std.testing.expectEqualStrings("scripted-model", output.model[0..output.model_len]);
    try std.testing.expectEqualStrings("turn", output.request_kind[0..output.request_kind_len]);
    try std.testing.expectEqual(false, output.streaming.?);
    try std.testing.expectEqual(true, output.success.?);
    try std.testing.expectEqual(@as(u32, 1), output.attempt.?);
    try std.testing.expectEqual(@as(usize, 0), output.tool_calls_count.?);
    try std.testing.expect(output.total_tokens.? > 0);
    try std.testing.expect(output.duration_ms.? >= 0);
}

test "Agent turn emits summary llm hooks when tool iterations are exhausted immediately" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.llm_output, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Summary answer" },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;
    agent.max_tool_iterations = 0;

    resetAgentHookRecorder();
    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expect(std.mem.startsWith(u8, response, "[Tool iteration limit: 0/0]"));
    try std.testing.expectEqual(@as(usize, 2), agent_hook_record_count);

    const input = agent_hook_records[0];
    try std.testing.expectEqual(HookName.llm_input, input.event.?);
    try std.testing.expectEqualStrings("summary", input.request_kind[0..input.request_kind_len]);
    try std.testing.expectEqual(@as(u32, 1), input.attempt.?);
    try std.testing.expect(input.messages_count.? >= 3);

    const output = agent_hook_records[1];
    try std.testing.expectEqual(HookName.llm_output, output.event.?);
    try std.testing.expectEqualStrings("summary", output.request_kind[0..output.request_kind_len]);
    try std.testing.expectEqual(true, output.success.?);
    try std.testing.expectEqual(@as(u32, 1), output.attempt.?);
}

test "Agent turn emits compaction llm hooks during auto-compaction" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.llm_output, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Done" },
            .{ .text = "- compacted numeric context" },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;
    agent.token_limit = 10;
    agent.compaction_keep_recent = 1;
    agent.max_history_messages = 50;

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "12345678901234567890"),
    });

    resetAgentHookRecorder();
    const response = try agent.turn("go");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Done", response);
    try std.testing.expect(agent.last_turn_compacted);
    try std.testing.expectEqual(@as(usize, 4), agent_hook_record_count);

    const compaction_input = agent_hook_records[2];
    try std.testing.expectEqual(HookName.llm_input, compaction_input.event.?);
    try std.testing.expectEqualStrings("test-model", compaction_input.event_data[0..compaction_input.event_data_len]);
    try std.testing.expectEqualStrings("scripted", compaction_input.provider[0..compaction_input.provider_len]);
    try std.testing.expectEqualStrings("test-model", compaction_input.model[0..compaction_input.model_len]);
    try std.testing.expectEqualStrings("compaction", compaction_input.request_kind[0..compaction_input.request_kind_len]);
    try std.testing.expectEqual(false, compaction_input.streaming.?);
    try std.testing.expectEqual(false, compaction_input.tools_enabled.?);
    try std.testing.expectEqual(@as(u32, 1), compaction_input.attempt.?);
    try std.testing.expectEqual(@as(usize, 2), compaction_input.messages_count.?);

    const compaction_output = agent_hook_records[3];
    try std.testing.expectEqual(HookName.llm_output, compaction_output.event.?);
    try std.testing.expectEqualStrings("scripted-model", compaction_output.event_data[0..compaction_output.event_data_len]);
    try std.testing.expectEqualStrings("scripted", compaction_output.provider[0..compaction_output.provider_len]);
    try std.testing.expectEqualStrings("scripted-model", compaction_output.model[0..compaction_output.model_len]);
    try std.testing.expectEqualStrings("compaction", compaction_output.request_kind[0..compaction_output.request_kind_len]);
    try std.testing.expectEqual(false, compaction_output.streaming.?);
    try std.testing.expectEqual(true, compaction_output.success.?);
    try std.testing.expectEqual(@as(u32, 1), compaction_output.attempt.?);
    try std.testing.expectEqual(@as(usize, 0), compaction_output.tool_calls_count.?);
    try std.testing.expect(compaction_output.total_tokens.? > 0);
    try std.testing.expect(compaction_output.duration_ms.? >= 0);
}

test "Agent turn emits failed compaction llm output hook when summarizer falls back" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.llm_output, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Done" },
            .{ .fail = error.ScriptedProviderFailure },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;
    agent.token_limit = 10;
    agent.compaction_keep_recent = 1;
    agent.max_history_messages = 50;

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "12345678901234567890"),
    });

    resetAgentHookRecorder();
    const response = try agent.turn("go");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Done", response);
    try std.testing.expect(agent.last_turn_compacted);
    try std.testing.expectEqual(@as(usize, 4), agent_hook_record_count);

    const compaction_input = agent_hook_records[2];
    try std.testing.expectEqual(HookName.llm_input, compaction_input.event.?);
    try std.testing.expectEqualStrings("compaction", compaction_input.request_kind[0..compaction_input.request_kind_len]);
    try std.testing.expectEqual(@as(u32, 1), compaction_input.attempt.?);
    try std.testing.expectEqual(@as(usize, 2), compaction_input.messages_count.?);

    const compaction_output = agent_hook_records[3];
    try std.testing.expectEqual(HookName.llm_output, compaction_output.event.?);
    try std.testing.expectEqualStrings("test-model", compaction_output.event_data[0..compaction_output.event_data_len]);
    try std.testing.expectEqualStrings("test-model", compaction_output.model[0..compaction_output.model_len]);
    try std.testing.expectEqualStrings("compaction", compaction_output.request_kind[0..compaction_output.request_kind_len]);
    try std.testing.expectEqual(false, compaction_output.success.?);
    try std.testing.expectEqualStrings("ScriptedProviderFailure", compaction_output.error_name[0..compaction_output.error_name_len]);
    try std.testing.expectEqual(@as(u32, 1), compaction_output.attempt.?);
    try std.testing.expect(compaction_output.duration_ms.? >= 0);
}

test "Agent turn ignores tool hook failures" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.tool_before, failingAgentHook));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .tool_call = .{
                .id = "call-1",
                .name = "echo",
                .arguments_json = "{\"value\":\"42\"}",
            } },
            .{ .text = "Final answer" },
        },
        .native_tools = true,
    };
    var tool_impl = StaticEchoTool{};
    const tools = [_]Tool{tool_impl.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), tools[0..]);
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 1), tool_impl.calls);
}

test "Agent turn ignores tool result persistence hook failures" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.tool_result_persist, failingAgentHook));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .tool_call = .{
                .id = "call-1",
                .name = "echo",
                .arguments_json = "{\"value\":\"42\"}",
            } },
            .{ .text = "Final answer" },
        },
        .native_tools = true,
    };
    var tool_impl = StaticEchoTool{};
    const tools = [_]Tool{tool_impl.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), tools[0..]);
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    const response = try agent.turn("current request");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Final answer", response);
    try std.testing.expectEqual(@as(usize, 1), tool_impl.calls);
    try std.testing.expect(agent.last_tool_results != null);
    try std.testing.expectEqual(@as(usize, 5), agent.history.items.len);
}

test "Agent turn emits failed llm output hook on provider error" {
    const allocator = std.testing.allocator;
    var hook_reg = HookRegistry.init(allocator);
    defer hook_reg.deinit();

    try hook_reg.register(hooks.Hook.init(.llm_input, agentHookRecorder));
    try hook_reg.register(hooks.Hook.init(.llm_output, agentHookRecorder));

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .fail = error.ScriptedProviderFailure },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();
    agent.hook_registry = &hook_reg;

    resetAgentHookRecorder();
    try std.testing.expectError(error.ScriptedProviderFailure, agent.turn("hello"));
    try std.testing.expectEqual(@as(usize, 2), agent_hook_record_count);

    const input = agent_hook_records[0];
    try std.testing.expectEqual(HookName.llm_input, input.event.?);
    try std.testing.expectEqualStrings("turn", input.request_kind[0..input.request_kind_len]);
    try std.testing.expectEqual(@as(u32, 1), input.attempt.?);

    const output = agent_hook_records[1];
    try std.testing.expectEqual(HookName.llm_output, output.event.?);
    try std.testing.expectEqualStrings("turn", output.request_kind[0..output.request_kind_len]);
    try std.testing.expectEqual(false, output.success.?);
    try std.testing.expectEqualStrings("ScriptedProviderFailure", output.error_name[0..output.error_name_len]);
    try std.testing.expectEqual(@as(u32, 1), output.attempt.?);
}

test "Agent turn records provider failures in state machine" {
    const allocator = std.testing.allocator;

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .fail = error.ScriptedProviderFailure },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();

    try std.testing.expectError(error.ScriptedProviderFailure, agent.turn("hello"));
    try std.testing.expect(agent.turn_state_machine != null);

    const machine = &agent.turn_state_machine.?;
    try std.testing.expectEqual(state_machine.AgentState.error_state, machine.getState());
    try std.testing.expectEqual(@as(u32, 1), machine.getErrorCount());
}

test "Agent turn auto-compacts when token pressure crosses TokenCounter threshold" {
    const allocator = std.testing.allocator;

    var provider_impl = ScriptedProvider{
        .steps = &.{
            .{ .text = "Done" },
            .{ .text = "- compacted numeric context" },
        },
    };

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &.{});
    defer agent.deinit();

    agent.token_limit = 10;
    agent.compaction_keep_recent = 1;
    agent.max_history_messages = 50;

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "12345678901234567890"),
    });

    const response = try agent.turn("go");
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Done", response);
    try std.testing.expect(agent.last_turn_compacted);
    try std.testing.expectEqual(@as(usize, 2), agent.history.items.len);
    try std.testing.expectEqualStrings("[Compaction summary]\n- compacted numeric context", agent.history.items[0].content);
}

test "slash /new clears history" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Add some history
    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "sys"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });
    agent.has_system_prompt = true;

    const response = (try agent.handleSlashCommand("/new")).?;
    defer allocator.free(response);

    try std.testing.expectEqualStrings("Session cleared.", response);
    try std.testing.expectEqual(@as(usize, 0), agent.historyLen());
    try std.testing.expect(!agent.has_system_prompt);
}

test "slash /help returns help text" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const response = (try agent.handleSlashCommand("/help")).?;
    defer allocator.free(response);

    try std.testing.expect(std.mem.indexOf(u8, response, "/new") != null);
    try std.testing.expect(std.mem.indexOf(u8, response, "/help") != null);
    try std.testing.expect(std.mem.indexOf(u8, response, "/status") != null);
    try std.testing.expect(std.mem.indexOf(u8, response, "/model") != null);
}

test "slash /status returns agent info" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    agent.total_tokens = 42;
    const response = (try agent.handleSlashCommand("/status")).?;
    defer allocator.free(response);

    try std.testing.expect(std.mem.indexOf(u8, response, "test-model") != null);
    try std.testing.expect(std.mem.indexOf(u8, response, "42") != null);
}

test "slash /model switches model" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const response = (try agent.handleSlashCommand("/model gpt-4o")).?;
    defer allocator.free(response);

    try std.testing.expect(std.mem.indexOf(u8, response, "gpt-4o") != null);
    try std.testing.expectEqualStrings("gpt-4o", agent.model_name);
}

test "slash /model without name shows current" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const response = (try agent.handleSlashCommand("/model ")).?;
    defer allocator.free(response);

    try std.testing.expect(std.mem.indexOf(u8, response, "test-model") != null);
}

test "non-slash message returns null" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const response = try agent.handleSlashCommand("hello world");
    try std.testing.expect(response == null);
}

test "slash command with whitespace" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const response = (try agent.handleSlashCommand("  /help  ")).?;
    defer allocator.free(response);

    try std.testing.expect(std.mem.indexOf(u8, response, "/new") != null);
}

test "Agent streaming fields default to null" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    try std.testing.expect(agent.stream_callback == null);
    try std.testing.expect(agent.stream_ctx == null);
}

// ── Bug regression tests ─────────────────────────────────────────

// Bug 1: /model command should dupe the arg to avoid use-after-free.
// model_name must survive past the stack buffer that held the original message.
test "slash /model dupe prevents use-after-free" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Build message in a buffer that we then invalidate (simulate stack lifetime end)
    var msg_buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, "/model new-model-xyz", .{}) catch unreachable;
    const response = (try agent.handleSlashCommand(msg)).?;
    defer allocator.free(response);

    // Overwrite the source buffer to verify model_name is an independent copy
    @memset(&msg_buf, 0);
    try std.testing.expectEqualStrings("new-model-xyz", agent.model_name);
}

// Bug 2: @intCast on negative i64 duration should not panic.
// Simulate by verifying the @max(0, ...) clamping logic.
test "milliTimestamp negative difference clamps to zero" {
    // Simulate: timer_start is in the future relative to "now" (negative diff)
    const timer_start = std.time.milliTimestamp() + 10_000;
    const diff = std.time.milliTimestamp() - timer_start;
    // diff < 0 here; @max(0, diff) must clamp to 0 without panic
    const clamped = @max(0, diff);
    const duration: u64 = @as(u64, @intCast(clamped));
    try std.testing.expectEqual(@as(u64, 0), duration);
}

test "Agent fork survives parent deinit with distinct tool specs" {
    const allocator = std.testing.allocator;

    var provider_impl = ScriptedProvider{ .steps = &.{} };
    var echo_tool = StaticEchoTool{};
    const tools = [_]Tool{echo_tool.tool()};

    var agent = try makeTurnTestAgent(allocator, provider_impl.provider(), &tools);
    var parent_alive = true;
    defer if (parent_alive) agent.deinit();

    try agent.ensureSessionId();
    const parent_session_id = try allocator.dupe(u8, agent.session_id.?);
    defer allocator.free(parent_session_id);

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "fork me"),
    });

    const forked_agent = try agent.fork();
    var forked_alive = true;
    defer if (forked_alive) {
        forked_agent.deinit();
        allocator.destroy(forked_agent);
    };

    try std.testing.expectEqual(@as(usize, 1), forked_agent.tool_specs.len);
    try std.testing.expect(@intFromPtr(agent.tool_specs.ptr) != @intFromPtr(forked_agent.tool_specs.ptr));
    try std.testing.expectEqualStrings(agent.tool_specs[0].name, forked_agent.tool_specs[0].name);
    try std.testing.expectEqualStrings(parent_session_id, forked_agent.parent_session_id.?);
    try std.testing.expect(!std.mem.eql(u8, parent_session_id, forked_agent.session_id.?));
    try std.testing.expectEqual(@as(usize, 1), forked_agent.history.items.len);
    try std.testing.expectEqualStrings(parent_session_id, forked_agent.history.items[0].parent_session_id.?);

    // Match the REPL/TUI lifecycle: the old agent is destroyed before the forked agent exits later.
    agent.deinit();
    parent_alive = false;

    const tree = try forked_agent.formatSessionTree(allocator);
    defer allocator.free(tree);
    try std.testing.expect(std.mem.indexOf(u8, tree, parent_session_id) != null);

    forked_agent.deinit();
    allocator.destroy(forked_agent);
    forked_alive = false;
}

test "Agent streaming fields can be set" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    var ctx: u8 = 42;
    const test_cb: providers.StreamCallback = struct {
        fn cb(_: *anyopaque, _: providers.StreamChunk) void {}
    }.cb;
    agent.stream_callback = test_cb;
    agent.stream_ctx = @ptrCast(&ctx);

    try std.testing.expect(agent.stream_callback != null);
    try std.testing.expect(agent.stream_ctx != null);
}

test "StreamingStats records chunks and duration" {
    var stats: StreamingStats = .{};

    // Initially all zeros
    try std.testing.expectEqual(@as(u64, 0), stats.streaming_turns);
    try std.testing.expectEqual(@as(u64, 0), stats.total_chunks);
    try std.testing.expectEqual(@as(u64, 0), stats.total_bytes);
    try std.testing.expectEqual(@as(u64, 0), stats.total_streaming_ms);

    // Record some chunks
    stats.recordChunk(100);
    stats.recordChunk(200);
    stats.recordChunk(150);

    try std.testing.expectEqual(@as(u64, 3), stats.total_chunks);
    try std.testing.expectEqual(@as(u64, 450), stats.total_bytes);
    try std.testing.expectEqual(@as(u64, 150), stats.avgChunkSize());

    // Record streaming turn and duration
    stats.startTurn();
    stats.recordDuration(1000);

    try std.testing.expectEqual(@as(u64, 1), stats.streaming_turns);
    try std.testing.expectEqual(@as(u64, 1000), stats.total_streaming_ms);
    try std.testing.expectEqual(@as(u64, 1000), stats.avgStreamingTimeMs());

    // Another turn
    stats.startTurn();
    stats.recordDuration(500);

    try std.testing.expectEqual(@as(u64, 2), stats.streaming_turns);
    try std.testing.expectEqual(@as(u64, 1500), stats.total_streaming_ms);
    try std.testing.expectEqual(@as(u64, 750), stats.avgStreamingTimeMs());

    // Reset
    stats.reset();
    try std.testing.expectEqual(@as(u64, 0), stats.streaming_turns);
    try std.testing.expectEqual(@as(u64, 0), stats.total_chunks);
    try std.testing.expectEqual(@as(u64, 0), stats.total_bytes);
    try std.testing.expectEqual(@as(u64, 0), stats.total_streaming_ms);
}

// ═══════════════════════════════════════════════════════════════════════════
// Phase 3.6.1: Steering Queue Tests
// ═══════════════════════════════════════════════════════════════════════════

test "Steering queue push and retrieval" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{},
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Test steering message push
    try agent.steer("Stop and focus on X");

    // Verify message is queued
    try std.testing.expect(agent.hasSteeringMessages());
    try std.testing.expectEqual(@as(usize, 1), agent.getSteeringMessages().len);
    try std.testing.expectEqualStrings("Stop and focus on X", agent.getSteeringMessages()[0].content);
}

test "Steering queue mode all" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{ .mode = .all },
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add multiple steering messages
    try agent.steer("Message 1");
    try agent.steer("Message 2");
    try agent.steer("Message 3");

    // In 'all' mode, all messages should be returned
    try std.testing.expectEqual(@as(usize, 3), agent.getSteeringMessages().len);

    // Clear should remove all
    agent.clearSteeringMessages();
    try std.testing.expect(!agent.hasSteeringMessages());
}

test "Steering queue mode one_at_a_time" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{ .mode = .one_at_a_time },
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add multiple steering messages
    try agent.steer("Message 1");
    try agent.steer("Message 2");
    try agent.steer("Message 3");

    // In 'one_at_a_time' mode, only one message should be returned
    try std.testing.expectEqual(@as(usize, 1), agent.getSteeringMessages().len);

    // Pop processed and verify only first was removed
    agent.steering_queue.popProcessed(allocator);
    try std.testing.expectEqual(@as(usize, 2), agent.steering_queue.messages.items.len);
}

test "Steering mode getter/setter" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{},
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Default mode should be 'all'
    try std.testing.expectEqual(SteeringMode.all, agent.getSteeringMode());

    // Change mode
    agent.setSteeringMode(.one_at_a_time);
    try std.testing.expectEqual(SteeringMode.one_at_a_time, agent.getSteeringMode());
}

test "Follow-up queue basic operations" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{},
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add follow-up message
    try agent.followUp("Follow-up task 1");

    // Verify message is pending
    try std.testing.expect(agent.hasFollowUpMessages());

    // Get messages
    const msgs = agent.getFollowUpMessages();
    try std.testing.expectEqual(@as(usize, 1), msgs.len);
    try std.testing.expectEqualStrings("Follow-up task 1", msgs[0].content);
}

test "Follow-up queue mode all" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{ .mode = .all },
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add multiple follow-up messages
    try agent.followUp("Task 1");
    try agent.followUp("Task 2");
    try agent.followUp("Task 3");

    // In 'all' mode, all messages should be returned
    try std.testing.expectEqual(@as(usize, 3), agent.getFollowUpMessages().len);

    // Clear should remove all
    agent.clearFollowUpMessages();
    try std.testing.expect(!agent.hasFollowUpMessages());
}

test "Follow-up queue mode one_at_a_time" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{ .mode = .one_at_a_time },
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Add multiple follow-up messages
    try agent.followUp("Task 1");
    try agent.followUp("Task 2");
    try agent.followUp("Task 3");

    // In 'one_at_a_time' mode, only one message should be returned
    try std.testing.expectEqual(@as(usize, 1), agent.getFollowUpMessages().len);

    // Pop processed and verify only first was removed
    agent.followup_queue.popProcessed(allocator);
    try std.testing.expectEqual(@as(usize, 2), agent.followup_queue.messages.items.len);
}

test "Follow-up mode getter/setter" {
    const allocator = std.testing.allocator;
    var noop = observability.NoopObserver{};
    var agent = Agent{
        .allocator = allocator,
        .provider = undefined,
        .tools = &.{},
        .tool_specs = try allocator.alloc(ToolSpec, 0),
        .mem = null,
        .observer = noop.observer(),
        .model_name = "test",
        .temperature = 0.7,
        .workspace_dir = "/tmp",
        .max_tool_iterations = 10,
        .max_history_messages = 50,
        .auto_save = false,
        .transform_context = null,
        .event_emitter = EventEmitter.init(allocator),
        .steering_queue = .{},
        .followup_queue = .{},
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
    defer agent.deinit();

    // Default mode should be 'all'
    try std.testing.expectEqual(FollowUpMode.all, agent.getFollowUpMode());

    // Change mode
    agent.setFollowUpMode(.one_at_a_time);
    try std.testing.expectEqual(FollowUpMode.one_at_a_time, agent.getFollowUpMode());
}
