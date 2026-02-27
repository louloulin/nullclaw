//! Token Counter — improved token estimation for different content types.
//!
//! This module provides accurate token estimation for various content types
//! (English, Chinese, code) using language detection heuristics.

const std = @import("std");

/// Token counter with language detection heuristics.
pub const TokenCounter = struct {
    const Self = @This();

    /// Estimate tokens using heuristic: (total_chars + 3) / 4.
    /// This is a rough approximation.
    pub fn estimateSimple(text: []const u8) u64 {
        return (text.len + 3) / 4;
    }

    /// Estimate tokens with language detection.
    /// Uses different ratios for different content types:
    /// - English: ~4 chars/token
    /// - Chinese: ~1.5 chars/token
    /// - Code: ~2.5 chars/token
    pub fn estimate(text: []const u8) u64 {
        if (text.len == 0) return 0;

        var english_chars: u64 = 0;
        var chinese_chars: u64 = 0;
        var code_chars: u64 = 0;
        var other_chars: u64 = 0;

        var i: usize = 0;
        while (i < text.len) {
            const byte = text[i];
            if (byte < 0x80) {
                // ASCII
                if (byte == ' ' or byte == '\n' or byte == '\t') {
                    // Whitespace - count as English
                    english_chars += 1;
                } else if ((byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')) {
                    // English letters
                    english_chars += 1;
                } else if (byte >= '0' and byte <= '9') {
                    // Numbers - often in code
                    code_chars += 1;
                } else if (byte == '{' or byte == '}' or byte == '(' or byte == ')' or
                    byte == '[' or byte == ']' or byte == ';' or byte == ':' or
                    byte == '"' or byte == '\'' or byte == '=' or byte == '+' or
                    byte == '-' or byte == '*' or byte == '/' or byte == '<' or
                    byte == '>' or byte == '&' or byte == '|' or byte == '!' or
                    byte == '#' or byte == '@' or byte == '$' or byte == '%' or
                    byte == '^' or byte == '~' or byte == '`' or byte == '\\')
                {
                    // Code symbols
                    code_chars += 1;
                } else {
                    // Other ASCII
                    other_chars += 1;
                }
                i += 1;
            } else if (byte >= 0xE0 and byte <= 0xEF) {
                // UTF-8 Chinese (3 bytes)
                chinese_chars += 1;
                i += 3;
            } else if (byte >= 0xC0 and byte <= 0xDF) {
                // UTF-8 2-byte char (mostly European)
                english_chars += 1;
                i += 2;
            } else {
                // Other multi-byte
                other_chars += 1;
                i += 1;
            }
        }

        // Calculate tokens with language-specific ratios
        const english_tokens: u64 = @intFromFloat(@ceil(@as(f64, @floatFromInt(english_chars)) / 4.0));
        const chinese_tokens: u64 = @intFromFloat(@ceil(@as(f64, @floatFromInt(chinese_chars)) / 1.5));
        const code_tokens: u64 = @intFromFloat(@ceil(@as(f64, @floatFromInt(code_chars)) / 2.5));
        const other_tokens: u64 = @intFromFloat(@ceil(@as(f64, @floatFromInt(other_chars)) / 3.0));

        return english_tokens + chinese_tokens + code_tokens + other_tokens;
    }

    /// Estimate tokens in a message (includes role overhead).
    pub fn estimateMessage(text: []const u8) u64 {
        const content_tokens = estimate(text);
        const overhead: u64 = 4; // Role tag overhead
        return content_tokens + overhead;
    }

    /// Estimate tokens in multiple messages.
    pub fn estimateMessages(texts: []const []const u8) u64 {
        var total: u64 = 0;
        for (texts) |text| {
            total += estimateMessage(text);
        }
        return total;
    }

    /// Get language distribution as percentages.
    pub fn getLanguageDistribution(text: []const u8) LanguageDistribution {
        if (text.len == 0) {
            return .{
                .english = 0.0,
                .chinese = 0.0,
                .code = 0.0,
                .other = 0.0,
            };
        }

        var english_chars: u64 = 0;
        var chinese_chars: u64 = 0;
        var code_chars: u64 = 0;
        var other_chars: u64 = 0;

        var i: usize = 0;
        while (i < text.len) {
            const byte = text[i];
            if (byte < 0x80) {
                if (byte == ' ' or byte == '\n' or byte == '\t') {
                    english_chars += 1;
                } else if ((byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')) {
                    english_chars += 1;
                } else if (byte >= '0' and byte <= '9') {
                    code_chars += 1;
                } else if (byte == '{' or byte == '}' or byte == '(' or byte == ')' or
                    byte == '[' or byte == ']' or byte == ';' or byte == ':' or
                    byte == '"' or byte == '\'' or byte == '=')
                {
                    code_chars += 1;
                } else {
                    other_chars += 1;
                }
                i += 1;
            } else if (byte >= 0xE0 and byte <= 0xEF) {
                chinese_chars += 1;
                i += 3;
            } else if (byte >= 0xC0 and byte <= 0xDF) {
                english_chars += 1;
                i += 2;
            } else {
                other_chars += 1;
                i += 1;
            }
        }

        const total = english_chars + chinese_chars + code_chars + other_chars;
        if (total == 0) {
            return .{
                .english = 0.0,
                .chinese = 0.0,
                .code = 0.0,
                .other = 0.0,
            };
        }

        return .{
            .english = @as(f64, @floatFromInt(english_chars)) / @as(f64, @floatFromInt(total)) * 100.0,
            .chinese = @as(f64, @floatFromInt(chinese_chars)) / @as(f64, @floatFromInt(total)) * 100.0,
            .code = @as(f64, @floatFromInt(code_chars)) / @as(f64, @floatFromInt(total)) * 100.0,
            .other = @as(f64, @floatFromInt(other_chars)) / @as(f64, @floatFromInt(total)) * 100.0,
        };
    }
};

/// Language distribution percentages.
pub const LanguageDistribution = struct {
    english: f64,
    chinese: f64,
    code: f64,
    other: f64,
};

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "TokenCounter estimate empty" {
    try std.testing.expectEqual(@as(u64, 0), TokenCounter.estimate(""));
}

test "TokenCounter estimate simple english" {
    // "hello world" = 11 chars
    const tokens = TokenCounter.estimate("hello world");
    try std.testing.expect(tokens > 0);
}

test "TokenCounter estimate chinese" {
    // Chinese characters
    const tokens = TokenCounter.estimate("你好世界");
    try std.testing.expect(tokens > 0);
}

test "TokenCounter estimate code" {
    const code = "function test() { return 42; }";
    const tokens = TokenCounter.estimate(code);
    try std.testing.expect(tokens > 0);
}

test "TokenCounter estimateMessage includes overhead" {
    const text = "hello";
    const msg_tokens = TokenCounter.estimateMessage(text);
    const plain_tokens = TokenCounter.estimate(text);
    try std.testing.expect(msg_tokens >= plain_tokens);
}

test "TokenCounter estimateMessages multiple" {
    const texts = &[_][]const u8{ "hello", "world", "test" };
    const total = TokenCounter.estimateMessages(texts);
    try std.testing.expect(total > 0);
}

test "TokenCounter getLanguageDistribution" {
    const dist = TokenCounter.getLanguageDistribution("hello world");
    // Should be mostly English
    try std.testing.expect(dist.english > 50.0);
}

test "TokenCounter getLanguageDistribution chinese" {
    const dist = TokenCounter.getLanguageDistribution("你好世界");
    // Should be mostly Chinese
    try std.testing.expect(dist.chinese > 50.0);
}

test "TokenCounter getLanguageDistribution empty" {
    const dist = TokenCounter.getLanguageDistribution("");
    try std.testing.expectEqual(@as(f64, 0.0), dist.english);
    try std.testing.expectEqual(@as(f64, 0.0), dist.chinese);
}

test "TokenCounter estimateSimple vs estimate" {
    const text = "hello world";
    const simple = TokenCounter.estimateSimple(text);
    const smart = TokenCounter.estimate(text);
    // Both should be non-zero and reasonable
    try std.testing.expect(simple > 0);
    try std.testing.expect(smart > 0);
}
