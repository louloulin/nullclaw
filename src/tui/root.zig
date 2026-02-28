//! NullClaw TUI Module
//! A minimal TUI implementation using ANSI escape codes
//! This provides basic terminal UI capabilities without external dependencies

const std = @import("std");

pub const screen = @import("screen.zig");
pub const widgets = @import("widgets.zig");
pub const input = @import("input.zig");
pub const theme = @import("theme.zig");
pub const agent = @import("agent.zig");

pub const components = struct {
    pub const ChatView = @import("components/chatview.zig").ChatView;
    pub const StatusBar = @import("components/statusbar.zig").StatusBar;
    pub const Editor = @import("components/editor.zig").Editor;
};

/// TUI initialization options
pub const Options = struct {
    /// Whether to enable mouse support
    mouse: bool = false,
    /// Whether to enable bracketed paste
    bracketed_paste: bool = true,
};

/// Initialize the terminal for TUI mode
pub fn initTty() !void {
    // Enable raw mode and other terminal settings
    try screen.enableRawMode();
    try screen.enableBracketedPaste();
}

/// Restore terminal to normal mode
pub fn deinitTty() void {
    screen.disableBracketedPaste();
    screen.disableRawMode();
    screen.clearScreen();
}

/// TUI application state
pub const App = struct {
    allocator: std.mem.Allocator,
    chat_view: components.ChatView,
    status_bar: components.StatusBar,
    editor: components.Editor,
    running: bool = true,
    /// Token count for current session
    token_count: u64 = 0,
    /// Current tool being executed
    current_tool: ?[]const u8 = null,

    /// Initialize the TUI app
    pub fn init(allocator: std.mem.Allocator) !App {
        var app = App{
            .allocator = allocator,
            .chat_view = components.ChatView.init(allocator),
            .status_bar = components.StatusBar.init(allocator),
            .editor = components.Editor.init(allocator),
        };

        // Get terminal size
        const size = screen.getScreenSize() catch .{ .width = 80, .height = 24 };
        app.status_bar.setWidth(size.width);
        app.chat_view.updateSize();

        return app;
    }

    /// Free resources
    pub fn deinit(self: *App) void {
        self.chat_view.deinit();
    }

    /// Update token count
    pub fn updateTokens(self: *App, count: u64) void {
        self.token_count = count;
        self.status_bar.setTokens(@truncate(count));
    }

    /// Update current tool
    pub fn updateTool(self: *App, tool: ?[]const u8) void {
        self.current_tool = tool;
        self.status_bar.setTool(tool);
    }

    /// Set streaming state
    pub fn setStreaming(self: *App, streaming: bool) void {
        self.status_bar.setStreaming(streaming);
    }

    /// Handle a key event
    pub fn handleKey(self: *App, key: input.Key) !void {
        switch (key) {
            .ctrl_c => {
                self.running = false;
            },
            .ctrl_l => {
                // Redraw screen
                screen.clearScreen();
            },
            .enter => {
                // Submit message
                const text = self.editor.getText();
                if (text.len > 0) {
                    try self.chat_view.addMessage(.user, text);
                    self.editor.clear();
                }
            },
            .backspace => {
                self.editor.deleteChar();
            },
            .char => |c| {
                self.editor.insertChar(c);
            },
            else => {},
        }
    }

    /// Render the entire app
    pub fn render(self: *App) void {
        screen.clearScreen();
        screen.moveCursor(0, 0);

        // Render chat view
        self.chat_view.render();

        // Render editor at bottom
        const size = screen.getScreenSize() catch .{ .width = 80, .height = 24 };
        screen.moveCursor(size.height - 2, 0);
        screen.writeStyled("> ", theme.Style.fgColorScheme(theme.getTheme().primary));
        screen.writeStyled(self.editor.getText(), .{});

        // Render status bar at bottom
        screen.moveCursor(size.height - 1, 0);
        self.status_bar.render();

        screen.flush();
    }
};
