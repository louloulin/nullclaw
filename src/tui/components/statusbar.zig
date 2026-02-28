//! Status bar component
//! Displays status information at the bottom of the screen

const std = @import("std");
const screen = @import("screen.zig");
const theme = @import("theme.zig");

/// Status information to display
pub const StatusInfo = struct {
    /// Current mode (e.g., "chat", "command")
    mode: []const u8 = "chat",
    /// Token count
    tokens: u32 = 0,
    /// Message count
    messages: u32 = 0,
    /// Current tool being executed (null if none)
    tool: ?[]const u8 = null,
    /// Whether streaming is active
    streaming: bool = false,
    /// Session ID
    session_id: ?[]const u8 = null,
};

/// Status bar component
pub const StatusBar = struct {
    allocator: std.mem.Allocator,
    info: StatusInfo,
    width: u32 = 80,

    /// Create a new status bar
    pub fn init(allocator: std.mem.Allocator) StatusBar {
        return .{
            .allocator = allocator,
            .info = .{},
            .width = 80,
        };
    }

    /// Update status info
    pub fn setInfo(self: *StatusBar, info: StatusInfo) void {
        self.info = info;
    }

    /// Update mode
    pub fn setMode(self: *StatusBar, mode: []const u8) void {
        self.info.mode = mode;
    }

    /// Update token count
    pub fn setTokens(self: *StatusBar, tokens: u32) void {
        self.info.tokens = tokens;
    }

    /// Update message count
    pub fn setMessages(self: *StatusBar, messages: u32) void {
        self.info.messages = messages;
    }

    /// Set current tool
    pub fn setTool(self: *StatusBar, tool: ?[]const u8) void {
        self.info.tool = tool;
    }

    /// Set streaming state
    pub fn setStreaming(self: *StatusBar, streaming: bool) void {
        self.info.streaming = streaming;
    }

    /// Update width
    pub fn setWidth(self: *StatusBar, width: u32) void {
        self.width = width;
    }

    /// Render the status bar
    pub fn render(self: *const StatusBar) void {
        const theme_current = theme.getTheme();
        const bg_style = theme.Style.bgColorScheme(theme_current.border);
        const fg_style = theme.Style.fgColorScheme(theme_current.fg);

        // Use dim style for status bar
        const style = screen.Ansi.dim;

        screen.writeStyled(" ", style);
        screen.writeStyled(self.info.mode, style);
        screen.writeStyled(" | ", style);

        // Tokens
        const token_str = std.fmt.comptimePrint("{} tokens", .{self.info.tokens});
        screen.writeStyled(token_str, style);
        screen.writeStyled(" | ", style);

        // Messages
        const msg_str = std.fmt.comptimePrint("{} msgs", .{self.info.messages});
        screen.writeStyled(msg_str, style);

        // Tool (if running)
        if (self.info.tool) |tool| {
            screen.writeStyled(" | ", style);
            screen.writeStyled("Running: ", theme.Style.fgColorScheme(theme_current.warning));
            screen.writeStyled(tool, theme.Style.fgColorScheme(theme_current.warning));
        }

        // Streaming indicator
        if (self.info.streaming) {
            screen.writeStyled(" | ", style);
            screen.writeStyled("Streaming...", theme.Style.fgColorScheme(theme_current.primary));
        }

        // Fill rest of line
        const current_len = self.estimateLength();
        if (current_len < self.width) {
            const fill_len = self.width - current_len;
            screen.writeStyled(std.mem.repeatedElement(u8, fill_len, ' '), style);
        }
    }

    /// Estimate current content length
    fn estimateLength(self: *const StatusBar) u32 {
        var len: u32 = 0;
        len += 1 + @as(u32, @intCast(self.info.mode.len)); // space + mode
        len += 3; // " | "
        len += 10; // "xxx tokens"
        len += 3; // " | "
        len += 10; // "xxx msgs"

        if (self.info.tool) |tool| {
            len += 3; // " | "
            len += 8 + @as(u32, @intCast(tool.len)); // "Running: " + tool
        }

        if (self.info.streaming) {
            len += 3; // " | "
            len += 12; // "Streaming..."
        }

        return len;
    }

    /// Render at bottom of screen
    pub fn renderAtBottom(self: *const StatusBar) void {
        screen.moveCursor(self.width - 1, 0);
        self.render();
    }
};
