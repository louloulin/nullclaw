//! Screen management module
//! Handles terminal screen operations using ANSI escape codes

const std = @import("std");

pub const kitty_graphics = @import("kitty_graphics.zig");

/// Screen buffer for differential rendering
/// Tracks previous screen state to only update changed lines
pub const ScreenBuffer = struct {
    allocator: std.mem.Allocator,
    /// Previous rendered lines
    lines: std.ArrayList([]const u8),
    /// Width of the screen when buffer was created
    width: u32 = 0,
    /// Height of the screen when buffer was created
    height: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) ScreenBuffer {
        return .{
            .allocator = allocator,
            .lines = .empty,
        };
    }

    pub fn deinit(self: *ScreenBuffer) void {
        for (self.lines.items) |line| {
            self.allocator.free(line);
        }
        self.lines.deinit(self.allocator);
    }

    /// Resize the buffer to match screen dimensions
    pub fn resize(self: *ScreenBuffer, width: u32, height: u32) !void {
        // Clear existing lines
        for (self.lines.items) |line| {
            self.allocator.free(line);
        }
        self.lines.clearRetainingCapacity();

        // Create empty lines
        self.width = width;
        self.height = height;
        try self.lines.ensureTotalCapacity(self.allocator, height);

        var i: u32 = 0;
        while (i < height) : (i += 1) {
            const empty_line = try self.allocator.alloc(u8, width);
            @memset(empty_line, ' ');
            try self.lines.append(self.allocator, empty_line);
        }
    }

    /// Get a line at the given row
    pub fn getLine(self: *const ScreenBuffer, row: u32) ?[]const u8 {
        if (row >= self.lines.items.len) return null;
        return self.lines.items[row];
    }

    /// Set a line at the given row
    pub fn setLine(self: *ScreenBuffer, row: u32, content: []const u8) !void {
        // Expand if needed
        while (row >= self.lines.items.len) {
            const empty_line = try self.allocator.alloc(u8, self.width);
            @memset(empty_line, ' ');
            try self.lines.append(self.allocator, empty_line);
        }

        // Free old line
        self.allocator.free(self.lines.items[row]);

        // Copy new line
        const new_line = try self.allocator.dupe(u8, content);
        self.lines.items[row] = new_line;
    }

    /// Clear all lines (mark all as needing update)
    pub fn clear(self: *ScreenBuffer) void {
        for (self.lines.items) |line| {
            @memset(line[0..], ' ');
        }
    }
};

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
    /// Buffer size 19 is sufficient for format "\x1b[38;2;RRR;GGG;BBBm" (max 19 chars)
    pub fn fgRGB(r: u8, g: u8, b: u8) [19]u8 {
        var buf: [19]u8 = undefined;
        // Safety: buffer size verified sufficient for all u8 values (max 3 digits each)
        const result = std.fmt.bufPrint(&buf, "\x1b[38;2;{d};{d};{d}m", .{ r, g, b }) catch unreachable;
        std.debug.assert(result.len <= buf.len);
        return buf;
    }

    /// RGB background (24-bit)
    /// Buffer size 19 is sufficient for format "\x1b[48;2;RRR;GGG;BBBm" (max 19 chars)
    pub fn bgRGB(r: u8, g: u8, b: u8) [19]u8 {
        var buf: [19]u8 = undefined;
        // Safety: buffer size verified sufficient for all u8 values (max 3 digits each)
        const result = std.fmt.bufPrint(&buf, "\x1b[48;2;{d};{d};{d}m", .{ r, g, b }) catch unreachable;
        std.debug.assert(result.len <= buf.len);
        return buf;
    }

    /// Cursor movement
    /// Buffer size 20 is sufficient for format "\x1b[ROW;COLH" (max ~15 chars for u32)
    pub fn moveTo(row: u32, col: u32) [20]u8 {
        var buf: [20]u8 = undefined;
        // Safety: buffer size verified sufficient for all u32 values
        const result = std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ row + 1, col + 1 }) catch unreachable;
        std.debug.assert(result.len <= buf.len);
        return buf;
    }

    /// Clear screen
    pub const clear_screen = "\x1b[2J";
    pub const clear_line = "\x1b[2K";
    pub const clear_eol = "\x1b[K";

    /// Cursor visibility
    pub const cursor_show = "\x1b[?25h";
    pub const cursor_hide = "\x1b[?25l";

    /// Scroll region
    /// Buffer size 20 is sufficient for format "\x1b[TOP;BOTTOMr" (max ~15 chars for u32)
    pub fn scrollRegion(top: u32, bottom: u32) [20]u8 {
        var buf: [20]u8 = undefined;
        // Safety: buffer size verified sufficient for all u32 values
        const result = std.fmt.bufPrint(&buf, "\x1b[{d};{d}r", .{ top + 1, bottom + 1 }) catch unreachable;
        std.debug.assert(result.len <= buf.len);
        return buf;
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

var original_termios: ?std.c.termios = null;

/// Enable raw mode for TUI
pub fn enableRawMode() !void {
    const tty = std.fs.File.stdin();
    original_termios = try std.posix.tcgetattr(tty.handle);

    var raw = original_termios.?;
    // Disable canonical mode (line buffering) and echo
    // ICANON = 0x0002, ECHO = 0x0008, ECHONL = 0x0100
    // On macOS, lflag is a packed struct with boolean fields
    raw.lflag.ICANON = false;
    raw.lflag.ECHO = false;
    raw.lflag.ECHONL = false;
    // Disable signal chars (Ctrl-C, Ctrl-Z)
    // VINTR = 2 (VINTR), VQUIT = 3 (VQUIT)
    if (raw.cc.len > 3) {
        raw.cc[2] = 0;
        raw.cc[3] = 0;
    }

    try std.posix.tcsetattr(tty.handle, .NOW, raw);
}

/// Disable raw mode and restore original settings
pub fn disableRawMode() void {
    if (original_termios) |orig| {
        const tty = std.fs.File.stdin();
        std.posix.tcsetattr(tty.handle, .NOW, orig) catch {};
        original_termios = null;
    }
}

/// Enable bracketed paste mode
pub fn enableBracketedPaste() void {
    std.fs.File.stdout().writeAll(Ansi.bracketed_paste_on) catch {};
}

/// Disable bracketed paste mode
pub fn disableBracketedPaste() void {
    std.fs.File.stdout().writeAll(Ansi.bracketed_paste_off) catch {};
}

/// Clear the entire screen
pub fn clearScreen() void {
    std.fs.File.stdout().writeAll(Ansi.clear_screen) catch {};
    std.fs.File.stdout().writeAll(&Ansi.moveTo(0, 0)) catch {};
}

/// Clear current line
pub fn clearLine() void {
    std.fs.File.stdout().writeAll(Ansi.clear_line) catch {};
}

/// Move cursor to position
pub fn moveCursor(row: u32, col: u32) void {
    std.fs.File.stdout().writeAll(&Ansi.moveTo(row, col)) catch {};
}

/// Show cursor
pub fn showCursor() void {
    std.fs.File.stdout().writeAll(Ansi.cursor_show) catch {};
}

/// Hide cursor
pub fn hideCursor() void {
    std.fs.File.stdout().writeAll(Ansi.cursor_hide) catch {};
}

/// Get terminal size
pub fn getScreenSize() !ScreenSize {
    var winsize = std.posix.winsize{
        .row = 0,
        .col = 0,
        .xpixel = 0,
        .ypixel = 0,
    };
    const result = std.posix.system.ioctl(std.fs.File.stdout().handle, std.posix.T.IOCGWINSZ, @intFromPtr(&winsize));

    if (result == 0) {
        return ScreenSize{
            .width = winsize.col,
            .height = winsize.row,
        };
    }

    // Fallback to default
    return ScreenSize{ .width = 80, .height = 24 };
}

/// Write styled text to terminal
pub fn writeStyled(text: []const u8, style: []const u8) void {
    std.fs.File.stdout().writeAll(style) catch {};
    std.fs.File.stdout().writeAll(text) catch {};
    std.fs.File.stdout().writeAll(Ansi.reset) catch {};
}

/// Flush output
pub fn flush() void {
    // In Zig 0.15, stdout is line-buffered by default
    // Explicit flush is not strictly necessary
}

/// Render only the changed lines using differential rendering
/// This is more efficient than clearing the entire screen
pub fn renderDifferential(buffer: *ScreenBuffer, new_lines: []const []const u8) !void {
    const stdout = std.fs.File.stdout();
    var last_row: i32 = -1;

    for (new_lines, 0..) |content, row| {
        const prev_line = buffer.getLine(@truncate(row));

        // Only update if line changed
        const needs_update = if (prev_line) |prev|
            !std.mem.eql(u8, prev, content)
        else
            true;

        if (needs_update) {
            // Move cursor to the line
            try stdout.writeAll(&Ansi.moveTo(@truncate(row), 0));
            // Clear the line first
            try stdout.writeAll(Ansi.clear_line);
            // Write new content
            if (content.len > 0) {
                try stdout.writeAll(content);
            }
            // Update buffer
            try buffer.setLine(@truncate(row), content);
            last_row = @truncate(row);
        }
    }

    // Move cursor to last updated position
    if (last_row >= 0) {
        try stdout.writeAll(&Ansi.moveTo(@truncate(last_row), 0));
    }
}

/// Force full redraw (clears screen and redraws everything)
pub fn renderFull(buffer: *ScreenBuffer, new_lines: []const []const u8) !void {
    // Clear entire screen
    clearScreen();
    moveCursor(0, 0);

    // Write all lines
    const stdout = std.fs.File.stdout();
    for (new_lines, 0..) |content, row| {
        if (content.len > 0) {
            try stdout.writeAll(content);
        }
        try stdout.writeAll("\n");
        try buffer.setLine(@truncate(row), content);
    }
}

/// Display an image using the Kitty graphics protocol
/// Returns error if terminal doesn't support it or image loading fails
pub fn displayImage(allocator: std.mem.Allocator, path: []const u8, width: u32, height: u32) !void {
    // Check if terminal supports Kitty graphics
    if (!kitty_graphics.KittyGraphics.supportsKittyGraphics()) {
        return error.TerminalNotSupported;
    }

    // Create image command
    const cmd = try kitty_graphics.loadAndCreateImageCommand(allocator, path, 1, width, height);
    defer allocator.free(cmd);

    // Send to terminal
    const stdout = std.fs.File.stdout();
    try stdout.writeAll(cmd);
}

/// Display raw image data using the Kitty graphics protocol
pub fn displayImageData(allocator: std.mem.Allocator, data: []const u8, id: u32, width: u32, height: u32, format: kitty_graphics.KittyGraphics.Format) !void {
    // Check if terminal supports Kitty graphics
    if (!kitty_graphics.KittyGraphics.supportsKittyGraphics()) {
        return error.TerminalNotSupported;
    }

    // Create image command
    const cmd = try kitty_graphics.KittyGraphics.createImageCommand(allocator, id, width, height, data, format, .file);
    defer allocator.free(cmd);

    // Send to terminal
    const stdout = std.fs.File.stdout();
    try stdout.writeAll(cmd);
}

/// Delete a displayed image by ID
pub fn deleteImage(id: u32) void {
    const cmd = kitty_graphics.KittyGraphics.deleteImage(id);
    const stdout = std.fs.File.stdout();
    stdout.writeAll(&cmd) catch {};
}

/// Delete all displayed images
pub fn deleteAllImages() void {
    const stdout = std.fs.File.stdout();
    stdout.writeAll(kitty_graphics.KittyGraphics.delete_all_images) catch {};
}
