//! Screen management module
//! Handles terminal screen operations using ANSI escape codes

const std = @import("std");

/// ANSI escape code constants
pub const Ansi = struct {
    /// Escape character
    pub const ESC: u8 = 0x1b;

    /// Reset all attributes
    pub const reset = "\x1b[0m";

    /// Bold text
    pub const bold = "\x1b[1m";
    pub const dim = "\x1b[2m";
    pub const italic = "\x1b[3m";
    pub const underline = "\x1b[4m";

    /// Text colors (foreground)
    pub const fg_black = "\x1b[30m";
    pub const fg_red = "\x1b[31m";
    pub const fg_green = "\x1b[32m";
    pub const fg_yellow = "\x1b[33m";
    pub const fg_blue = "\x1b[34m";
    pub const fg_magenta = "\x1b[35m";
    pub const fg_cyan = "\x1b[36m";
    pub const fg_white = "\x1b[37m";

    /// Text colors (background)
    pub const bg_black = "\x1b[40m";
    pub const bg_red = "\x1b[41m";
    pub const bg_green = "\x1b[42m";
    pub const bg_yellow = "\x1b[43m";
    pub const bg_blue = "\x1b[44m";
    pub const bg_magenta = "\x1b[45m";
    pub const bg_cyan = "\x1b[46m";
    pub const bg_white = "\x1b[47m";

    /// 256-color foreground
    pub fn fg256(n: u8) [8]u8 {
        return std.fmt.comptimePrint("\x1b[38;5;{}m", .{n});
    }

    /// 256-color background
    pub fn bg256(n: u8) [8]u8 {
        return std.fmt.comptimePrint("\x1b[48;5;{}m", .{n});
    }

    /// RGB color (24-bit)
    pub fn fgRGB(r: u8, g: u8, b: u8) [15]u8 {
        return std.fmt.comptimePrint("\x1b[38;2;{};{};{}m", .{ r, g, b });
    }

    /// RGB background (24-bit)
    pub fn bgRGB(r: u8, g: u8, b: u8) [15]u8 {
        return std.fmt.comptimePrint("\x1b[48;2;{};{};{}m", .{ r, g, b });
    }

    /// Cursor movement
    pub fn moveTo(row: u32, col: u32) [16]u8 {
        return std.fmt.comptimePrint("\x1b[{};{}H", .{ row + 1, col + 1 });
    }

    /// Clear screen
    pub const clear_screen = "\x1b[2J";
    pub const clear_line = "\x1b[2K";
    pub const clear_eol = "\x1b[K";

    /// Cursor visibility
    pub const cursor_show = "\x1b[?25h";
    pub const cursor_hide = "\x1b[?25l";

    /// Scroll region
    pub fn scrollRegion(top: u32, bottom: u32) [16]u8 {
        return std.fmt.comptimePrint("\x1b[{};{}r", .{ top + 1, bottom + 1 });
    }
    pub const scroll_reset = "\x1b[r";

    /// Bracketed paste mode
    pub const bracketed_paste_on = "\x1b[?2004h";
    pub const bracketed_paste_off = "\x1b[?2004l";

    /// Mouse tracking
    pub const mouse_on = "\x1b[?1000h";
    pub const mouse_off = "\x1b[?1000l";
};

/// Screen dimensions
pub const ScreenSize = struct {
    width: u32,
    height: u32,
};

var original_termios: ?std.os.termios = null;

/// Enable raw mode for TUI
pub fn enableRawMode() !void {
    const tty = std.io.getStdIn();
    original_termios = try std.os.tcgetattr(tty.handle);

    var raw = original_termios.?;
    // Disable canonical mode (line buffering) and echo
    raw.lflag &= ~(std.os.lflag.ICANON | std.os.lflag.ECHO | std.os.lflag.ECHONL);
    // Disable signal chars (Ctrl-C, Ctrl-Z, etc.)
    raw.cc[std.os.linux.V.INTR] = 0;
    raw.cc[std.os.linux.V.QUIT] = 0;
    raw.cc[std.os.linux.V.SUSP] = 0;

    try std.os.tcsetattr(tty.handle, .NOW, raw);
}

/// Disable raw mode and restore original settings
pub fn disableRawMode() void {
    if (original_termios) |orig| {
        const tty = std.io.getStdIn();
        std.os.tcsetattr(tty.handle, .NOW, orig) catch {};
        original_termios = null;
    }
}

/// Enable bracketed paste mode
pub fn enableBracketedPaste() void {
    std.io.getStdOut().writeAll(Ansi.bracketed_paste_on) catch {};
}

/// Disable bracketed paste mode
pub fn disableBracketedPaste() void {
    std.io.getStdOut().writeAll(Ansi.bracketed_paste_off) catch {};
}

/// Clear the entire screen
pub fn clearScreen() void {
    std.io.getStdOut().writeAll(Ansi.clear_screen) catch {};
    std.io.getStdOut().writeAll(Ansi.moveTo(0, 0)) catch {};
}

/// Clear current line
pub fn clearLine() void {
    std.io.getStdOut().writeAll(Ansi.clear_line) catch {};
}

/// Move cursor to position
pub fn moveCursor(row: u32, col: u32) void {
    std.io.getStdOut().writeAll(&Ansi.moveTo(row, col)) catch {};
}

/// Show cursor
pub fn showCursor() void {
    std.io.getStdOut().writeAll(Ansi.cursor_show) catch {};
}

/// Hide cursor
pub fn hideCursor() void {
    std.io.getStdOut().writeAll(Ansi.cursor_hide) catch {};
}

/// Get terminal size
pub fn getScreenSize() !ScreenSize {
    const winsize = std.os.linux.winsize{};
    const result = std.os.ioctl(std.io.getStdOut().handle, std.os.linux.TIOCGWINSZ, @ptrCast(&winsize));

    if (result == 0) {
        return ScreenSize{
            .width = winsize.ws_col,
            .height = winsize.ws_row,
        };
    }

    // Fallback to default
    return ScreenSize{ .width = 80, .height = 24 };
}

/// Write styled text to terminal
pub fn writeStyled(text: []const u8, style: []const u8) void {
    std.io.getStdOut().writeAll(style) catch {};
    std.io.getStdOut().writeAll(text) catch {};
    std.io.getStdOut().writeAll(Ansi.reset) catch {};
}

/// Flush output
pub fn flush() void {
    std.io.getStdOut().flush() catch {};
}
