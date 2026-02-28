//! NullClaw TUI Module
//! A minimal TUI implementation using ANSI escape codes
//! This provides basic terminal UI capabilities without external dependencies

const std = @import("std");

pub const screen = @import("screen.zig");
pub const widgets = @import("widgets.zig");
pub const input = @import("input.zig");
pub const theme = @import("theme.zig");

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
