//! Context Strategies - Pluggable context pruning/compression strategies (Phase 3.5.2).
//!
//! Provides concrete implementations of context transformation strategies that can be
//! used with the transformContext hook in Agent. Based on pi-mono architecture for
//! context management.
//!
//! Strategies:
//! - RecentMessagesStrategy: Keep N most recent messages
//! - TokenBudgetStrategy: Trim messages to fit token budget
//! - SummarizationStrategy: Compress old messages via LLM summarization

const std = @import("std");
const log = std.log.scoped(.agent);
const providers = @import("../providers/root.zig");
const ChatMessage = providers.ChatMessage;
const Provider = providers.Provider;
const Agent = @import("root.zig").Agent;
const TransformContextFn = Agent.TransformContextFn;

// ═══════════════════════════════════════════════════════════════════════════
// Strategy Interface
// ═══════════════════════════════════════════════════════════════════════════

/// Context strategy configuration.
pub const StrategyConfig = struct {
    /// Maximum number of messages to keep (for RecentMessagesStrategy).
    max_messages: usize = 20,

    /// Token budget limit (for TokenBudgetStrategy).
    /// 0 means no limit.
    token_budget: u64 = 0,

    /// Approximate token multiplier (chars / 4 = tokens).
    token_multiplier: u64 = 4,

    /// Number of recent messages to always preserve (for SummarizationStrategy).
    keep_recent: usize = 5,

    /// Maximum characters in summary (for SummarizationStrategy).
    max_summary_chars: usize = 2000,

    /// Provider for summarization (for SummarizationStrategy).
    summarizer_provider: ?Provider = null,
};

/// Base context strategy interface.
/// All strategies must implement the apply() method.
pub const ContextStrategy = struct {
    /// Strategy-specific configuration.
    config: StrategyConfig = .{},

    /// Apply the strategy to transform messages.
    /// Returns an owned slice that the caller must free.
    apply: *const fn (
        allocator: std.mem.Allocator,
        messages: []const ChatMessage,
        agent: *const Agent,
        config: StrategyConfig,
    ) anyerror![]ChatMessage,
};

// ═══════════════════════════════════════════════════════════════════════════
// Recent Messages Strategy
// ═══════════════════════════════════════════════════════════════════════════

/// Keep only the N most recent messages (plus system prompt if present).
/// Simple and predictable, no LLM calls required.
pub fn RecentMessagesStrategy(
    allocator: std.mem.Allocator,
    messages: []const ChatMessage,
    agent: *const Agent,
    config: StrategyConfig,
) anyerror![]ChatMessage {
    _ = agent; // Not used for this strategy

    const has_system = messages.len > 0 and messages[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = messages.len - start;

    // If already under limit, return a copy
    if (non_system_count <= config.max_messages) {
        const result = try allocator.alloc(ChatMessage, messages.len);
        for (messages, 0..) |msg, i| {
            result[i] = .{
                .role = msg.role,
                .content = try allocator.dupe(u8, msg.content),
            };
        }
        return result;
    }

    // Keep system prompt (if present) + most recent messages
    const keep_count = config.max_messages;
    const result_len = if (has_system) keep_count + 1 else keep_count;
    const result = try allocator.alloc(ChatMessage, result_len);

    var result_idx: usize = 0;

    // Copy system prompt if present
    if (has_system) {
        result[result_idx] = .{
            .role = messages[0].role,
            .content = try allocator.dupe(u8, messages[0].content),
        };
        result_idx += 1;
    }

    // Copy most recent messages (from the end)
    const copy_start = messages.len - keep_count;
    for (messages[copy_start..], 0..) |msg, i| {
        result[result_idx + i] = .{
            .role = msg.role,
            .content = try allocator.dupe(u8, msg.content),
        };
    }

    log.debug("RecentMessagesStrategy: reduced {} messages to {}", .{ messages.len, result_len });

    return result;
}

/// Create a TransformContextFn from RecentMessagesStrategy.
pub fn recentMessagesStrategyFn(config: StrategyConfig) TransformContextFn {
    const captured_config = config;
    return struct {
        fn hook(
            allocator: std.mem.Allocator,
            messages: []const ChatMessage,
            agent: *const Agent,
        ) anyerror![]ChatMessage {
            return RecentMessagesStrategy(allocator, messages, agent, captured_config);
        }
    }.hook;
}

// ═══════════════════════════════════════════════════════════════════════════
// Token Budget Strategy
// ═══════════════════════════════════════════════════════════════════════════

/// Trim messages from the beginning until we fit within the token budget.
/// Always preserves system prompt. Uses heuristic: (chars + 3) / 4 = tokens.
pub fn TokenBudgetStrategy(
    allocator: std.mem.Allocator,
    messages: []const ChatMessage,
    agent: *const Agent,
    config: StrategyConfig,
) anyerror![]ChatMessage {
    _ = agent; // Not used for this strategy

    if (config.token_budget == 0) {
        // No budget limit, return a copy
        const result = try allocator.alloc(ChatMessage, messages.len);
        for (messages, 0..) |msg, i| {
            result[i] = .{
                .role = msg.role,
                .content = try allocator.dupe(u8, msg.content),
            };
        }
        return result;
    }

    const has_system = messages.len > 0 and messages[0].role == .system;
    const start: usize = if (has_system) 1 else 0;

    // Calculate tokens from the end
    var total_tokens: u64 = 0;
    var end_idx: usize = messages.len;

    // Count backwards from the most recent message
    while (end_idx > start) {
        const msg_idx = end_idx - 1;
        const msg_tokens = (messages[msg_idx].content.len + 3) / config.token_multiplier;

        if (total_tokens + msg_tokens > config.token_budget) {
            break;
        }

        total_tokens += msg_tokens;
        end_idx -= 1;
    }

    // Preserve at least one non-system message if possible
    if (end_idx == start and messages.len > start) {
        end_idx = messages.len;
    }

    // Build result with system + fitting messages
    const result_len = if (has_system) (end_idx - start + 1) else end_idx;
    const result = try allocator.alloc(ChatMessage, result_len);

    var result_idx: usize = 0;

    if (has_system) {
        result[result_idx] = .{
            .role = messages[0].role,
            .content = try allocator.dupe(u8, messages[0].content),
        };
        result_idx += 1;
    }

    for (messages[start..end_idx]) |msg| {
        result[result_idx] = .{
            .role = msg.role,
            .content = try allocator.dupe(u8, msg.content),
        };
        result_idx += 1;
    }

    log.debug("TokenBudgetStrategy: reduced {} messages to {} ({} tokens)", .{ messages.len, result_len, total_tokens });

    return result;
}

/// Create a TransformContextFn from TokenBudgetStrategy.
pub fn tokenBudgetStrategyFn(config: StrategyConfig) TransformContextFn {
    const captured_config = config;
    return struct {
        fn hook(
            allocator: std.mem.Allocator,
            messages: []const ChatMessage,
            agent: *const Agent,
        ) anyerror![]ChatMessage {
            return TokenBudgetStrategy(allocator, messages, agent, captured_config);
        }
    }.hook;
}

// ═══════════════════════════════════════════════════════════════════════════
// Summarization Strategy
// ═══════════════════════════════════════════════════════════════════════════

/// Compress old messages by summarizing them via LLM.
/// Preserves recent messages and replaces older ones with a summary.
/// Requires a provider to be configured in StrategyConfig.
pub fn SummarizationStrategy(
    allocator: std.mem.Allocator,
    messages: []const ChatMessage,
    agent: *const Agent,
    config: StrategyConfig,
) anyerror![]ChatMessage {
    const has_system = messages.len > 0 and messages[0].role == .system;
    const start: usize = if (has_system) 1 else 0;
    const non_system_count = messages.len - start;

    // If already under limit, return a copy
    if (non_system_count <= config.keep_recent) {
        const result = try allocator.alloc(ChatMessage, messages.len);
        for (messages, 0..) |msg, i| {
            result[i] = .{
                .role = msg.role,
                .content = try allocator.dupe(u8, msg.content),
            };
        }
        return result;
    }

    // Get provider for summarization
    const provider = config.summarizer_provider orelse {
        log.warn("SummarizationStrategy: no provider configured, falling back to RecentMessagesStrategy", .{});
        return RecentMessagesStrategy(allocator, messages, agent, config);
    };

    // Summarize messages before the keep_recent window
    const compact_end = start + (non_system_count - config.keep_recent);

    // Build transcript to summarize
    var transcript = std.ArrayList(u8).init(allocator);
    defer transcript.deinit();

    const writer = transcript.writer();
    for (messages[start..compact_end]) |msg| {
        try writer.print("{s}: {s}\n\n", .{ @tagName(msg.role), msg.content });
    }

    // Truncate if too large
    const transcript_text = if (transcript.items.len > config.max_summary_chars * 2)
        transcript.items[0..config.max_summary_chars * 2]
    else
        transcript.items;

    // Generate summary using provider
    const summary_prompt = try std.fmt.allocPrint(allocator,
        \\Summarize the following conversation history concisely. Focus on:
        \\- Key decisions and conclusions
        \\- Important context and constraints
        \\- Action items and next steps
        \\- Any errors encountered and how they were resolved
        \\
        \\Keep the summary under {d} characters. Use plain text, no markdown formatting.
        \\
        \\Conversation:
        \\{s}
    , .{ config.max_summary_chars, transcript_text });
    defer allocator.free(summary_prompt);

    const summary_result = provider.chat(
        allocator,
        &.{.{
            .role = .user,
            .content = summary_prompt,
        }},
        null, // tools
        null, // tool_choice
        null, // temperature
    );

    const summary_content = summary_result catch |err| {
        log.warn("SummarizationStrategy: summarization failed ({}), falling back to RecentMessagesStrategy", .{err});
        return RecentMessagesStrategy(allocator, messages, agent, config);
    };
    defer {
        if (summary_result.value.choices.len > 0) {
            allocator.free(summary_content.value.choices[0].message.content);
            allocator.free(summary_content.value.choices);
        }
        allocator.free(summary_content.value.model);
    }

    const summary_text = if (summary_content.choices.len > 0)
        summary_content.choices[0].message.content
    else
        "Summary unavailable";

    // Build result: system + summary + recent messages
    const result_len = if (has_system) 1 + 1 + config.keep_recent else 1 + config.keep_recent;
    const result = try allocator.alloc(ChatMessage, result_len);

    var result_idx: usize = 0;

    if (has_system) {
        result[result_idx] = .{
            .role = messages[0].role,
            .content = try allocator.dupe(u8, messages[0].content),
        };
        result_idx += 1;
    }

    result[result_idx] = .{
        .role = .system,
        .content = try std.fmt.allocPrint(allocator, "[Previous conversation summary]\n\n{s}", .{summary_text}),
    };
    result_idx += 1;

    for (messages[messages.len - config.keep_recent ..]) |msg| {
        result[result_idx] = .{
            .role = msg.role,
            .content = try allocator.dupe(u8, msg.content),
        };
        result_idx += 1;
    }

    log.debug("SummarizationStrategy: summarized {} messages into {} (summary: {} bytes)", .{
        compact_end - start,
        result_len,
        summary_text.len,
    });

    return result;
}

/// Create a TransformContextFn from SummarizationStrategy.
pub fn summarizationStrategyFn(config: StrategyConfig) TransformContextFn {
    const captured_config = config;
    return struct {
        fn hook(
            allocator: std.mem.Allocator,
            messages: []const ChatMessage,
            agent: *const Agent,
        ) anyerror![]ChatMessage {
            return SummarizationStrategy(allocator, messages, agent, captured_config);
        }
    }.hook;
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "ContextStrategy: RecentMessagesStrategy preserves system prompt" {
    const allocator = std.testing.allocator;

    const messages = [_]ChatMessage{
        .{ .role = .system, .content = "You are a helpful assistant." },
        .{ .role = .user, .content = "Hello" },
        .{ .role = .assistant, .content = "Hi there!" },
        .{ .role = .user, .content = "How are you?" },
        .{ .role = .assistant, .content = "I'm doing well!" },
    };

    const config = StrategyConfig{ .max_messages = 2 };

    const result = try RecentMessagesStrategy(allocator, &messages, undefined, config);
    defer {
        for (result) |msg| {
            allocator.free(msg.content);
        }
        allocator.free(result);
    }

    try std.testing.expectEqual(@as(usize, 3), result.len); // system + 2 recent
    try std.testing.expectEqual(.system, result[0].role);
    try std.testing.expectEqual(.user, result[1].role);
    try std.testing.expectEqual(.assistant, result[2].role);
}

test "ContextStrategy: RecentMessagesStrategy works without system prompt" {
    const allocator = std.testing.allocator;

    const messages = [_]ChatMessage{
        .{ .role = .user, .content = "Hello" },
        .{ .role = .assistant, .content = "Hi there!" },
        .{ .role = .user, .content = "How are you?" },
        .{ .role = .assistant, .content = "I'm doing well!" },
    };

    const config = StrategyConfig{ .max_messages = 2 };

    const result = try RecentMessagesStrategy(allocator, &messages, undefined, config);
    defer {
        for (result) |msg| {
            allocator.free(msg.content);
        }
        allocator.free(result);
    }

    try std.testing.expectEqual(@as(usize, 2), result.len);
    try std.testing.expectEqual(.user, result[0].role);
    try std.testing.expectEqual(.assistant, result[1].role);
}

test "ContextStrategy: TokenBudgetStrategy respects budget" {
    const allocator = std.testing.allocator;

    const messages = [_]ChatMessage{
        .{ .role = .system, .content = "System prompt" },
        .{ .role = .user, .content = "This is a long message that uses many tokens" },
        .{ .role = .assistant, .content = "Another long message with lots of content" },
        .{ .role = .user, .content = "Final message" },
    };

    const config = StrategyConfig{
        .token_budget = 20, // Small budget to force trimming
        .token_multiplier = 4,
    };

    const result = try TokenBudgetStrategy(allocator, &messages, undefined, config);
    defer {
        for (result) |msg| {
            allocator.free(msg.content);
        }
        allocator.free(result);
    }

    // Should preserve system and fit as much as possible within budget
    try std.testing.expectEqual(.system, result[0].role);
    try std.testing.expect(result.len >= 2); // At least system + one message
}

test "ContextStrategy: TokenBudgetStrategy with no budget" {
    const allocator = std.testing.allocator;

    const messages = [_]ChatMessage{
        .{ .role = .user, .content = "Hello" },
        .{ .role = .assistant, .content = "Hi there!" },
    };

    const config = StrategyConfig{ .token_budget = 0 }; // No limit

    const result = try TokenBudgetStrategy(allocator, &messages, undefined, config);
    defer {
        for (result) |msg| {
            allocator.free(msg.content);
        }
        allocator.free(result);
    }

    try std.testing.expectEqual(@as(usize, 2), result.len);
}
