//! Chat view component
//! Displays chat messages in a scrollable view

const std = @import("std");
const screen = @import("../screen.zig");
const theme = @import("../theme.zig");

/// Message role
pub const MessageRole = enum {
    user,
    assistant,
    system,
    tool,
};

/// A chat message
pub const Message = struct {
    role: MessageRole,
    content: []const u8,
    timestamp: i64 = 0,
};

/// Chat view component
pub const ChatView = struct {
    allocator: std.mem.Allocator,
    messages: std.ArrayList(Message),
    max_lines: u32 = 0,
    scroll_offset: u32 = 0,
    /// Current streaming message (being built)
    streaming_message: ?struct {
        role: MessageRole,
        content: std.ArrayList(u8),
    } = null,

    /// Create a new chat view
    pub fn init(allocator: std.mem.Allocator) ChatView {
        const messages: std.ArrayList(Message) = .empty;
        return .{
            .allocator = allocator,
            .messages = messages,
            .max_lines = 0,
            .scroll_offset = 0,
        };
    }

    /// Free resources
    pub fn deinit(self: *ChatView) void {
        for (self.messages.items) |msg| {
            self.allocator.free(msg.content);
        }
        self.messages.deinit(self.allocator);
        if (self.streaming_message) |*sm| {
            sm.content.deinit(self.allocator);
        }
    }

    /// Start streaming a new message
    pub fn startStreaming(self: *ChatView, role: MessageRole) !void {
        // Finish any existing streaming message first
        if (self.streaming_message != null) {
            try self.finalizeStreaming();
        }

        self.streaming_message = .{
            .role = role,
            .content = .{},
        };
    }

    /// Append token to current streaming message
    pub fn appendToken(self: *ChatView, token: []const u8) !void {
        if (self.streaming_message) |*sm| {
            try sm.content.appendSlice(self.allocator, token);
        }
    }

    /// Finalize the current streaming message
    pub fn finalizeStreaming(self: *ChatView) !void {
        if (self.streaming_message) |*sm| {
            try self.addMessage(sm.role, sm.content.items);
            sm.content.deinit(self.allocator);
            self.streaming_message = null;
        }
    }

    /// Cancel streaming without saving
    pub fn cancelStreaming(self: *ChatView) void {
        if (self.streaming_message) |*sm| {
            sm.content.deinit(self.allocator);
            self.streaming_message = null;
        }
    }

    /// Get current streaming content (for real-time display)
    pub fn getStreamingContent(self: *const ChatView) ?[]const u8 {
        if (self.streaming_message) |sm| {
            return sm.content.items;
        }
        return null;
    }

    /// Add a message to the chat
    pub fn addMessage(self: *ChatView, role: MessageRole, content: []const u8) !void {
        const content_copy = try self.allocator.dupe(u8, content);
        try self.messages.append(self.allocator, .{
            .role = role,
            .content = content_copy,
            .timestamp = std.time.timestamp(),
        });
    }

    /// Clear all messages
    pub fn clear(self: *ChatView) void {
        for (self.messages.items) |msg| {
            self.allocator.free(msg.content);
        }
        self.messages.clearRetainingCapacity();
        self.scroll_offset = 0;
    }

    /// Scroll up
    pub fn scrollUp(self: *ChatView) void {
        if (self.scroll_offset > 0) {
            self.scroll_offset -= 1;
        }
    }

    /// Scroll down
    pub fn scrollDown(self: *ChatView) void {
        const max_offset = self.getMaxScrollOffset();
        if (self.scroll_offset < max_offset) {
            self.scroll_offset += 1;
        }
    }

    /// Get maximum scroll offset
    pub fn getMaxScrollOffset(self: *const ChatView) u32 {
        const total_lines = self.estimateLineCount();
        if (total_lines > self.max_lines) {
            return total_lines - self.max_lines;
        }
        return 0;
    }

    /// Estimate total line count
    fn estimateLineCount(self: *const ChatView) u32 {
        var count: u32 = 0;
        for (self.messages.items) |msg| {
            count += @as(u32, @intCast(msg.content.len / 80 + 1));
        }
        return count;
    }

    /// Render the chat view
    pub fn render(self: *const ChatView) void {
        const theme_current = theme.getTheme();
        const fg_style = theme.Style.fgColorScheme(theme_current.fg);

        var row: u32 = 0;

        // Render each message
        for (self.messages.items) |msg| {
            const style = self.getStyleForRole(msg.role, theme_current);

            // Role label
            const role_label = self.getRoleLabel(msg.role);
            screen.writeStyled(role_label, style);
            screen.writeStyled(": ", &fg_style);

            // Content (with word wrapping)
            const lines = self.wrapContent(msg.content, 78);
            for (lines, 0..) |line, i| {
                if (i == 0) {
                    // First line after role label
                    screen.writeStyled(line, &fg_style);
                } else {
                    // Continuation lines
                    screen.moveCursor(row, 0);
                    screen.writeStyled(line, &fg_style);
                }
                row += 1;

                // Skip if would exceed max lines
                if (row >= self.max_lines) return;
            }

            // Blank line between messages
            row += 1;
        }
    }

    /// Get ANSI style for message role
    fn getStyleForRole(self: *const ChatView, role: MessageRole, theme_current: *const theme.ColorScheme) []const u8 {
        _ = self;
        return switch (role) {
            .user => &theme.Style.fgColorScheme(theme_current.primary),
            .assistant => &theme.Style.fgColorScheme(theme_current.secondary),
            .system => &theme.Style.fgColorScheme(theme_current.warning),
            .tool => &theme.Style.fgColorScheme(theme_current.success),
        };
    }

    /// Get role label
    fn getRoleLabel(self: *const ChatView, role: MessageRole) []const u8 {
        _ = self;
        return switch (role) {
            .user => "You",
            .assistant => "AI",
            .system => "System",
            .tool => "Tool",
        };
    }

    /// Wrap content to fit width
    fn wrapContent(self: *const ChatView, content: []const u8, width: u32) [][]const u8 {
        var lines: std.ArrayList([]const u8) = .{};
        var current_line: std.ArrayList(u8) = .{};
        var current_width: u32 = 0;

        var i: usize = 0;
        while (i < content.len) {
            const c = content[i];

            if (c == '\n') {
                // Newline in content
                const owned = current_line.toOwnedSlice(self.allocator) catch continue;
                lines.append(self.allocator, owned) catch continue;
                current_line = .{};
                current_width = 0;
                i += 1;
                continue;
            }

            if (current_width >= width) {
                // Line full, wrap
                const owned = current_line.toOwnedSlice(self.allocator) catch continue;
                lines.append(self.allocator, owned) catch continue;
                current_line = .{};
                current_width = 0;
            }

            current_line.append(self.allocator, c) catch continue;
            current_width += 1;
            i += 1;
        }

        if (current_width > 0) {
            const owned = current_line.toOwnedSlice(self.allocator) catch return &.{};
            lines.append(self.allocator, owned) catch return &.{};
        }

        return lines.items;
    }

    /// Update max lines based on terminal size
    pub fn updateSize(self: *ChatView) void {
        const size = screen.getScreenSize() catch screen.ScreenSize{ .width = 80, .height = 24 };
        // Reserve some lines for status bar and input
        self.max_lines = size.height -| 3;
    }
};
