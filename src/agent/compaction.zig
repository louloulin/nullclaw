//! History compaction — token estimation, auto-compaction, force-compression, trimming.
//!
//! Extracted from agent/root.zig. All functions operate on history slices
//! passed by the caller; no dependency on the Agent struct.

const std = @import("std");
const log = std.log.scoped(.agent);
const providers = @import("../providers/root.zig");
const Provider = providers.Provider;
const ChatMessage = providers.ChatMessage;
const hooks = @import("../hooks/root.zig");
const HookName = hooks.HookName;
const HookContext = hooks.Context;
const HookRegistry = hooks.HookRegistry;
const HookExecutor = hooks.HookExecutor;

const Agent = @import("root.zig").Agent;
const OwnedMessage = Agent.OwnedMessage;
const EventEmitter = @import("../observability.zig").EventEmitter;
const context_guard = @import("context_guard.zig");
const token_counter = @import("token_counter.zig");

// ═══════════════════════════════════════════════════════════════════════════
// Constants
// ═══════════════════════════════════════════════════════════════════════════

/// Default: keep this many most-recent non-system messages after compaction.
pub const DEFAULT_COMPACTION_KEEP_RECENT: u32 = 20;

/// Default: max characters retained in stored compaction summary.
pub const DEFAULT_COMPACTION_MAX_SUMMARY_CHARS: u32 = 2_000;

/// Default: max characters in source transcript passed to the summarizer.
pub const DEFAULT_COMPACTION_MAX_SOURCE_CHARS: u32 = 12_000;

/// Default token limit for context window (used by token-based compaction trigger).
pub const DEFAULT_TOKEN_LIMIT: u64 = 128_000;

/// Minimum history length before context exhaustion recovery is attempted.
pub const CONTEXT_RECOVERY_MIN_HISTORY: usize = 6;

/// Number of recent messages to keep during force compression.
pub const CONTEXT_RECOVERY_KEEP: usize = 4;

// ═══════════════════════════════════════════════════════════════════════════
// Config
// ═══════════════════════════════════════════════════════════════════════════

pub const CompactionConfig = struct {
    keep_recent: u32 = DEFAULT_COMPACTION_KEEP_RECENT,
    max_summary_chars: u32 = DEFAULT_COMPACTION_MAX_SUMMARY_CHARS,
    max_source_chars: u32 = DEFAULT_COMPACTION_MAX_SOURCE_CHARS,
    token_limit: u64 = DEFAULT_TOKEN_LIMIT,
    max_history_messages: u32 = 50,
    hook_registry: ?*HookRegistry = null,
};

/// Shared history pressure evaluation used by live agent code and compaction.
pub const HistoryPressure = struct {
    estimated_tokens: u64,
    remaining_tokens: u64,
    count_trigger: bool,
    token_trigger: bool,
    guard_action: context_guard.GuardAction,
    can_compact: bool,

    pub fn shouldCompact(self: HistoryPressure) bool {
        return self.can_compact and (self.count_trigger or self.token_trigger or switch (self.guard_action) {
            .force_compact => true,
            else => false,
        });
    }

    pub fn shouldWarn(self: HistoryPressure) bool {
        return switch (self.guard_action) {
            .warn, .force_compact => true,
            else => false,
        };
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Public functions
// ═══════════════════════════════════════════════════════════════════════════

/// Estimate total tokens in conversation history using language-aware heuristics.
pub fn tokenEstimate(history: []const OwnedMessage) u64 {
    var total_tokens: u64 = 0;
    for (history) |*msg| {
        total_tokens += token_counter.TokenCounter.estimate(msg.content);
    }
    return total_tokens;
}

/// Evaluate whether history pressure should trigger warnings or compaction.
pub fn evaluateHistoryPressure(history: []const OwnedMessage, config: CompactionConfig) HistoryPressure {
    const has_system = history.len > 0 and history[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = history.len - start;
    const keep_recent = @min(config.keep_recent, @as(u32, @intCast(non_system_count)));
    const estimated_tokens = tokenEstimate(history);
    const count_trigger = non_system_count > config.max_history_messages;
    const token_threshold = (config.token_limit * 3) / 4;
    const token_trigger = config.token_limit > 0 and estimated_tokens > token_threshold;

    if (config.token_limit == 0) {
        return .{
            .estimated_tokens = estimated_tokens,
            .remaining_tokens = 0,
            .count_trigger = count_trigger,
            .token_trigger = false,
            .guard_action = .{ .ok = {} },
            .can_compact = non_system_count > keep_recent,
        };
    }

    const guard = buildContextWindowGuard(config.token_limit);
    return .{
        .estimated_tokens = estimated_tokens,
        .remaining_tokens = guard.remainingTokens(estimated_tokens),
        .count_trigger = count_trigger,
        .token_trigger = token_trigger,
        .guard_action = guard.evaluate(estimated_tokens),
        .can_compact = non_system_count > keep_recent,
    };
}

/// Auto-compact history when it exceeds max_history_messages or when
/// estimated token usage exceeds 75% of the configured token limit.
/// For large histories (>10 messages to summarize), uses multi-part strategy:
/// splits into halves, summarizes each independently, then merges.
/// Returns true if compaction was performed.
pub fn autoCompactHistory(
    allocator: std.mem.Allocator,
    history: *std.ArrayListUnmanaged(OwnedMessage),
    provider: Provider,
    model_name: []const u8,
    config: CompactionConfig,
) !bool {
    const has_system = history.items.len > 0 and history.items[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = history.items.len - start;
    const pressure = evaluateHistoryPressure(history.items, config);
    if (!pressure.shouldCompact()) return false;

    const keep_recent = @min(config.keep_recent, @as(u32, @intCast(non_system_count)));
    const compact_count = non_system_count - keep_recent;
    if (compact_count == 0) return false;

    const compact_end = start + compact_count;

    // Multi-part strategy: if >10 messages to summarize, split into halves
    const summary = if (compact_count > 10) blk: {
        const mid = start + compact_count / 2;

        // Summarize first half
        const summary_a = try summarizeSlice(allocator, provider, model_name, history.items, start, mid, config, 1);
        defer allocator.free(summary_a);

        // Summarize second half
        const summary_b = try summarizeSlice(allocator, provider, model_name, history.items, mid, compact_end, config, 2);
        defer allocator.free(summary_b);

        // Merge the two summaries
        const merged = try std.fmt.allocPrint(
            allocator,
            "Earlier context:\n{s}\n\nMore recent context:\n{s}",
            .{ summary_a, summary_b },
        );

        // Truncate if too long
        if (merged.len > config.max_summary_chars) {
            const truncated = try allocator.dupe(u8, merged[0..config.max_summary_chars]);
            allocator.free(merged);
            break :blk truncated;
        }

        break :blk merged;
    } else try summarizeSlice(allocator, provider, model_name, history.items, start, compact_end, config, 1);
    defer allocator.free(summary);

    // Create the compaction summary message
    const summary_content = try std.fmt.allocPrint(allocator, "[Compaction summary]\n{s}", .{summary});

    // Free old messages being compacted
    for (history.items[start..compact_end]) |*msg| {
        msg.deinit(allocator);
    }

    // Replace compacted messages with summary
    history.items[start] = .{
        .role = .assistant,
        .content = summary_content,
    };

    // Shift remaining messages
    if (compact_end > start + 1) {
        const src = history.items[compact_end..];
        std.mem.copyForwards(OwnedMessage, history.items[start + 1 ..], src);
        history.items.len -= (compact_end - start - 1);
    }

    return true;
}

/// Force-compress history for context exhaustion recovery.
/// Keeps system prompt (if any) + last CONTEXT_RECOVERY_KEEP messages.
/// Everything in between is dropped without LLM summarization (we can't call
/// the LLM since the context is exhausted). Returns true if compression was performed.
pub fn forceCompressHistory(
    allocator: std.mem.Allocator,
    history: *std.ArrayListUnmanaged(OwnedMessage),
) bool {
    const has_system = history.items.len > 0 and history.items[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = history.items.len - start;

    if (non_system_count <= CONTEXT_RECOVERY_KEEP) return false;

    const keep_start = history.items.len - CONTEXT_RECOVERY_KEEP;
    const to_remove = keep_start - start;

    // Free messages being removed
    for (history.items[start..keep_start]) |*msg| {
        msg.deinit(allocator);
    }

    // Shift remaining elements
    const src = history.items[keep_start..];
    std.mem.copyForwards(OwnedMessage, history.items[start..], src);
    history.items.len -= to_remove;

    return true;
}

/// Trim history to prevent unbounded growth.
/// Preserves the system prompt (first message) and the most recent messages.
pub fn trimHistory(
    allocator: std.mem.Allocator,
    history: *std.ArrayListUnmanaged(OwnedMessage),
    max_history_messages: u32,
) void {
    const max = max_history_messages;
    if (history.items.len <= max + 1) return; // +1 for system prompt

    const has_system = history.items.len > 0 and history.items[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = history.items.len - start;

    if (non_system_count <= max) return;

    const to_remove = non_system_count - max;
    // Free the messages being removed
    for (history.items[start .. start + to_remove]) |*msg| {
        msg.deinit(allocator);
    }

    // Shift remaining elements
    const src = history.items[start + to_remove ..];
    std.mem.copyForwards(OwnedMessage, history.items[start..], src);
    history.items.len -= to_remove;

    // Shrink backing array if capacity is much larger than needed
    if (history.capacity > history.items.len * 2 + 8) {
        history.shrinkAndFree(allocator, history.items.len);
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// Internal helpers
// ═══════════════════════════════════════════════════════════════════════════

fn buildContextWindowGuard(token_limit: u64) context_guard.ContextWindowGuard {
    std.debug.assert(token_limit > 0);

    const scaled_hard_min = @max(@as(u64, 1), token_limit / 8);
    const scaled_warn_below = @max(@as(u64, 1), token_limit / 4);
    const hard_min: u64 = @min(@as(u64, context_guard.CONTEXT_WINDOW_HARD_MIN_TOKENS), scaled_hard_min);
    var warn_below: u64 = @min(@as(u64, context_guard.CONTEXT_WINDOW_WARN_BELOW_TOKENS), scaled_warn_below);

    if (warn_below <= hard_min and token_limit > hard_min) {
        warn_below = hard_min + 1;
    } else if (warn_below > token_limit) {
        warn_below = token_limit;
    }

    return context_guard.ContextWindowGuard.initWithThresholds(token_limit, hard_min, warn_below);
}

/// Build a compaction transcript from a slice of history messages.
fn buildCompactionTranscript(
    allocator: std.mem.Allocator,
    history_items: []const OwnedMessage,
    start: usize,
    end: usize,
    max_source_chars: u32,
) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    for (history_items[start..end]) |*msg| {
        const role_str: []const u8 = switch (msg.role) {
            .system => "SYSTEM",
            .user => "USER",
            .assistant => "ASSISTANT",
            .tool => "TOOL",
        };
        try buf.appendSlice(allocator, role_str);
        try buf.appendSlice(allocator, ": ");
        // Truncate very long messages in transcript
        const content = if (msg.content.len > 500) msg.content[0..500] else msg.content;
        try buf.appendSlice(allocator, content);
        try buf.append(allocator, '\n');

        // Safety cap
        if (buf.items.len > max_source_chars) break;
    }

    if (buf.items.len > max_source_chars) {
        buf.items.len = max_source_chars;
    }

    return buf.toOwnedSlice(allocator);
}

/// Summarize a slice of history messages via the LLM provider.
/// Returns an owned summary string. Falls back to transcript truncation on error.
fn summarizeSlice(
    allocator: std.mem.Allocator,
    provider: Provider,
    model_name: []const u8,
    history_items: []const OwnedMessage,
    start: usize,
    end: usize,
    config: CompactionConfig,
    attempt: u32,
) ![]u8 {
    const transcript = try buildCompactionTranscript(allocator, history_items, start, end, config.max_source_chars);
    defer allocator.free(transcript);

    const summarizer_system = "You are a conversation compaction engine. Summarize older chat history into concise context for future turns. Preserve: user preferences, commitments, decisions, unresolved tasks, key facts. Omit: filler, repeated chit-chat, verbose tool logs. Output plain text bullet points only.";
    const summarizer_user = try std.fmt.allocPrint(allocator, "Summarize the following conversation history for context preservation. Keep it short (max 12 bullet points).\n\n{s}", .{transcript});
    defer allocator.free(summarizer_user);

    var summary_messages: [2]ChatMessage = .{
        .{ .role = .system, .content = summarizer_system },
        .{ .role = .user, .content = summarizer_user },
    };

    const messages_slice = summary_messages[0..2];
    emitCompactionLlmInputHook(allocator, config.hook_registry, provider, model_name, attempt, messages_slice.len);
    const request_started_ms = std.time.milliTimestamp();

    const summary_resp = provider.chat(
        allocator,
        .{
            .messages = messages_slice,
            .model = model_name,
            .temperature = 0.2,
            .tools = null,
        },
        model_name,
        0.2,
    ) catch |err| {
        const duration_ms = elapsedDurationMs(request_started_ms);
        emitCompactionLlmOutputHook(allocator, config.hook_registry, provider, model_name, attempt, false, duration_ms, null, null, @errorName(err));
        // Fallback: use a local truncation of the transcript
        const max_len = @min(transcript.len, config.max_summary_chars);
        return try allocator.dupe(u8, transcript[0..max_len]);
    };
    // Free response's heap-allocated fields after extracting what we need
    defer {
        if (summary_resp.content) |c| {
            if (c.len > 0) allocator.free(c);
        }
        if (summary_resp.model.len > 0) allocator.free(summary_resp.model);
        if (summary_resp.reasoning_content) |rc| {
            if (rc.len > 0) allocator.free(rc);
        }
    }

    const duration_ms = elapsedDurationMs(request_started_ms);
    const summary_model = if (summary_resp.model.len > 0) summary_resp.model else model_name;
    emitCompactionLlmOutputHook(
        allocator,
        config.hook_registry,
        provider,
        summary_model,
        attempt,
        true,
        duration_ms,
        summary_resp.tool_calls.len,
        summary_resp.usage.total_tokens,
        null,
    );

    const raw_summary = summary_resp.contentOrEmpty();
    const max_len = @min(raw_summary.len, config.max_summary_chars);
    return try allocator.dupe(u8, raw_summary[0..max_len]);
}

fn emitHookSync(allocator: std.mem.Allocator, hook_registry: ?*HookRegistry, event: HookName, ctx: *HookContext) void {
    const registry = hook_registry orelse return;
    if (!registry.hasHooks(event)) return;

    var executor = HookExecutor.init(allocator, registry);
    executor.executeSyncOnly(event, ctx);
}

fn emitCompactionLlmInputHook(
    allocator: std.mem.Allocator,
    hook_registry: ?*HookRegistry,
    provider: Provider,
    model_name: []const u8,
    attempt: u32,
    messages_count: usize,
) void {
    var ctx = HookContext.init(allocator);
    defer ctx.deinit();

    ctx.setEventData(.{ .string = model_name }) catch return;
    ctx.setMeta("provider", provider.getName()) catch return;
    ctx.setMeta("model", model_name) catch return;
    ctx.setMeta("request_kind", "compaction") catch return;
    ctx.setMeta("streaming", "false") catch return;
    ctx.setMeta("tools_enabled", "false") catch return;
    setUnsignedHookMeta(&ctx, "attempt", attempt) catch return;
    setUnsignedHookMeta(&ctx, "messages_count", messages_count) catch return;

    emitHookSync(allocator, hook_registry, .llm_input, &ctx);
}

fn emitCompactionLlmOutputHook(
    allocator: std.mem.Allocator,
    hook_registry: ?*HookRegistry,
    provider: Provider,
    model_name: []const u8,
    attempt: u32,
    success: bool,
    duration_ms: u64,
    tool_calls_count: ?usize,
    total_tokens: ?u64,
    error_name: ?[]const u8,
) void {
    var ctx = HookContext.init(allocator);
    defer ctx.deinit();

    ctx.setEventData(.{ .string = model_name }) catch return;
    ctx.setMeta("provider", provider.getName()) catch return;
    ctx.setMeta("model", model_name) catch return;
    ctx.setMeta("request_kind", "compaction") catch return;
    ctx.setMeta("streaming", "false") catch return;
    ctx.setMeta("success", if (success) "true" else "false") catch return;
    setUnsignedHookMeta(&ctx, "attempt", attempt) catch return;
    setUnsignedHookMeta(&ctx, "duration_ms", duration_ms) catch return;

    if (tool_calls_count) |count| {
        setUnsignedHookMeta(&ctx, "tool_calls_count", count) catch return;
    }

    if (total_tokens) |count| {
        setUnsignedHookMeta(&ctx, "total_tokens", count) catch return;
    }

    if (error_name) |name| {
        ctx.setMeta("error", name) catch return;
    }

    emitHookSync(allocator, hook_registry, .llm_output, &ctx);
}

fn setUnsignedHookMeta(ctx: *HookContext, key: []const u8, value: anytype) !void {
    var buf: [32]u8 = undefined;
    const formatted = try std.fmt.bufPrint(&buf, "{d}", .{value});
    try ctx.setMeta(key, formatted);
}

fn elapsedDurationMs(start_ms: i64) u64 {
    return @as(u64, @intCast(@max(0, std.time.milliTimestamp() - start_ms)));
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

const observability = @import("../observability.zig");
const ToolSpec = providers.ToolSpec;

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
        .event_emitter = EventEmitter.init(allocator),
        .history = .empty,
        .total_tokens = 0,
        .has_system_prompt = false,
    };
}

test "tokenEstimate empty history" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Empty history: (0 + 3) / 4 = 0
    try std.testing.expectEqual(@as(u64, 0), tokenEstimate(agent.history.items));
}

test "tokenEstimate with messages" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // TokenCounter estimates each 5-character English word as 2 tokens.
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });
    try agent.history.append(allocator, .{
        .role = .assistant,
        .content = try allocator.dupe(u8, "world"),
    });

    try std.testing.expectEqual(@as(u64, 4), tokenEstimate(agent.history.items));
}

test "tokenEstimate heuristic accuracy" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // 400 chars should estimate ~100 tokens
    const content = try allocator.alloc(u8, 400);
    defer allocator.free(content);
    @memset(content, 'a');

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, content),
    });

    // (400 + 3) / 4 = 100
    try std.testing.expectEqual(@as(u64, 100), tokenEstimate(agent.history.items));
}

test "tokenEstimate uses TokenCounter heuristics" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const content = "1234567890{}[]()=+-*/1234567890";
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, content),
    });

    try std.testing.expectEqual(token_counter.TokenCounter.estimate(content), tokenEstimate(agent.history.items));
}

test "evaluateHistoryPressure reports context guard force_compact" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    const content = try allocator.alloc(u8, 400);
    defer allocator.free(content);
    @memset(content, 'a');

    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, content),
    });
    try agent.history.append(allocator, .{
        .role = .assistant,
        .content = try allocator.dupe(u8, "reply"),
    });

    const pressure = evaluateHistoryPressure(agent.history.items, .{
        .keep_recent = 1,
        .token_limit = 104,
        .max_history_messages = 50,
    });

    try std.testing.expect(pressure.shouldCompact());
    try std.testing.expect(pressure.shouldWarn());
    try std.testing.expect(pressure.guard_action == .force_compact);
}

test "autoCompactHistory no-op below count and token thresholds" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Add a few small messages — well below both thresholds
    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "system"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });

    const compacted = try autoCompactHistory(allocator, &agent.history, agent.provider, agent.model_name, .{
        .token_limit = DEFAULT_TOKEN_LIMIT,
    });
    try std.testing.expect(!compacted);
    try std.testing.expectEqual(@as(usize, 2), agent.history.items.len);
}

test "DEFAULT_TOKEN_LIMIT constant" {
    try std.testing.expectEqual(@as(u64, 128_000), DEFAULT_TOKEN_LIMIT);
}

test "forceCompressHistory keeps system + last 4 messages" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Add system prompt + 8 messages
    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "system prompt"),
    });
    for (0..8) |i| {
        try agent.history.append(allocator, .{
            .role = .user,
            .content = try std.fmt.allocPrint(allocator, "msg-{d}", .{i}),
        });
    }
    try std.testing.expectEqual(@as(usize, 9), agent.history.items.len);

    const compressed = forceCompressHistory(allocator, &agent.history);
    try std.testing.expect(compressed);

    // Should keep system + last 4
    try std.testing.expectEqual(@as(usize, 5), agent.history.items.len);
    try std.testing.expect(agent.history.items[0].role == .system);
    try std.testing.expectEqualStrings("system prompt", agent.history.items[0].content);
    try std.testing.expectEqualStrings("msg-4", agent.history.items[1].content);
    try std.testing.expectEqualStrings("msg-7", agent.history.items[4].content);
}

test "forceCompressHistory without system prompt" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    // Add 8 messages (no system prompt)
    for (0..8) |i| {
        try agent.history.append(allocator, .{
            .role = .user,
            .content = try std.fmt.allocPrint(allocator, "msg-{d}", .{i}),
        });
    }

    const compressed = forceCompressHistory(allocator, &agent.history);
    try std.testing.expect(compressed);

    // Should keep last 4
    try std.testing.expectEqual(@as(usize, 4), agent.history.items.len);
    try std.testing.expectEqualStrings("msg-4", agent.history.items[0].content);
    try std.testing.expectEqualStrings("msg-7", agent.history.items[3].content);
}

test "forceCompressHistory no-op when history is small" {
    const allocator = std.testing.allocator;
    var agent = try makeTestAgent(allocator);
    defer agent.deinit();

    try agent.history.append(allocator, .{
        .role = .system,
        .content = try allocator.dupe(u8, "sys"),
    });
    try agent.history.append(allocator, .{
        .role = .user,
        .content = try allocator.dupe(u8, "hello"),
    });

    const compressed = forceCompressHistory(allocator, &agent.history);
    try std.testing.expect(!compressed);
    try std.testing.expectEqual(@as(usize, 2), agent.history.items.len);
}

test "CONTEXT_RECOVERY constants" {
    try std.testing.expectEqual(@as(usize, 6), CONTEXT_RECOVERY_MIN_HISTORY);
    try std.testing.expectEqual(@as(usize, 4), CONTEXT_RECOVERY_KEEP);
}
