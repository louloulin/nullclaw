//! Basic UI widgets using ANSI escape codes

const std = @import("std");
const screen = @import("screen.zig");

/// A text label widget
pub const Label = struct {
    text: []const u8,
    style: []const u8 = "",

    /// Render the label
    pub fn render(self: *const Label) void {
        screen.writeStyled(self.text, self.style);
    }

    /// Render at specific position
    pub fn renderAt(self: *const Label, row: u32, col: u32) void {
        screen.moveCursor(row, col);
        self.render();
    }
};

/// A button widget
pub const Button = struct {
    label: []const u8,
    focused: bool = false,
    enabled: bool = true,

    const focused_style = screen.Ansi.bg_blue ++ screen.Ansi.fg_white ++ screen.Ansi.bold;
    const normal_style = screen.Ansi.fg_white;
    const disabled_style = screen.Ansi.dim;

    /// Render the button
    pub fn render(self: *const Button) void {
        const style = if (!self.enabled) disabled_style
        else if (self.focused) focused_style
        else normal_style;

        const prefix: u8 = if (self.focused) '[' else ' ';
        const suffix: u8 = if (self.focused) ']' else ' ';

        screen.writeStyled(&.{prefix}, style);
        screen.writeStyled(self.label, style);
        screen.writeStyled(&.{suffix}, style);
    }
};

/// A progress bar widget
pub const ProgressBar = struct {
    current: u32 = 0,
    total: u32 = 100,
    width: u32 = 40,
    show_percentage: bool = true,

    /// Render the progress bar
    pub fn render(self: *const ProgressBar) void {
        const percentage = if (self.total > 0)
            @as(f32, @floatFromInt(self.current)) / @as(f32, @floatFromInt(self.total))
        else
            0.0;

        const filled = @as(u32, @intFromFloat(percentage * @as(f32, @floatFromInt(self.width))));
        const empty = self.width -| filled;

        // Draw filled portion
        screen.writeStyled("[" ++ std.mem.repeatedElement(u8, filled, '#'), screen.Ansi.fg_green);

        // Draw empty portion
        screen.writeStyled(std.mem.repeatedElement(u8, empty, '-'), screen.Ansi.dim);

        screen.writeStyled("]", screen.Ansi.reset);

        // Show percentage
        if (self.show_percentage) {
            const percent = @as(u32, @intFromFloat(percentage * 100));
            const text = std.fmt.comptimePrint(" {}%", .{percent});
            screen.writeStyled(text, screen.Ansi.fg_cyan);
        }
    }
};

/// A text input field
pub const Input = struct {
    value: []const u8 = "",
    placeholder: []const u8 = "",
    cursor_pos: usize = 0,
    focused: bool = false,

    const focused_style = screen.Ansi.fg_white;
    const placeholder_style = screen.Ansi.dim;
    const cursor_style = screen.Ansi.bg_cyan ++ screen.Ansi.fg_black;

    /// Render the input field
    pub fn render(self: *const Input) void {
        if (self.value.len == 0 and self.placeholder.len > 0) {
            screen.writeStyled(self.placeholder, placeholder_style);
            return;
        }

        const before_cursor = self.value[0..@min(self.cursor_pos, self.value.len)];
        const after_cursor = if (self.cursor_pos < self.value.len)
            self.value[self.cursor_pos..]
        else
            "";

        const style = if (self.focused) focused_style else screen.Ansi.reset;

        screen.writeStyled(before_cursor, style);
        if (self.focused) {
            screen.writeStyled("|", cursor_style);
        }
        screen.writeStyled(after_cursor, style);
    }
};

/// A container for multiple lines of text
pub const TextBlock = struct {
    lines: []const []const u8,
    style: []const u8 = "",
    max_width: ?u32 = null,

    /// Render the text block with word wrapping
    pub fn render(self: *const TextBlock) void {
        for (self.lines) |line| {
            if (self.max_width) |max| {
                const wrapped = wrapText(line, max);
                for (wrapped) |wrapped_line| {
                    screen.writeStyled(wrapped_line, self.style);
                    screen.writeStyled("\n", screen.Ansi.reset);
                }
            } else {
                screen.writeStyled(line, self.style);
                screen.writeStyled("\n", screen.Ansi.reset);
            }
        }
    }
};

/// Word wrap text to fit within width
pub fn wrapText(text: []const u8, width: u32) [][]const u8 {
    var lines = std.ArrayList([]const u8).init(std.heap.page_allocator);
    var current_line = std.ArrayList(u8).init(std.heap.page_allocator);
    var current_width: u32 = 0;

    var i: usize = 0;
    while (i < text.len) {
        // Find next word boundary
        var j = i;
        while (j < text.len and text[j] == ' ') : (j += 1) {}

        var word_end = j;
        while (word_end < text.len and text[word_end] != ' ') : (word_end += 1) {}

        const word = text[j..word_end];
        const word_len = @as(u32, @intCast(word.len));

        if (current_width + word_len > width and current_width > 0) {
            // New line
            lines.append(current_line.toOwnedSlice()) catch {};
            current_line = std.ArrayList(u8).init(std.heap.page_allocator);
            current_width = 0;
        }

        if (word.len > 0) {
            if (current_width > 0) {
                current_line.append(' ') catch {};
                current_width += 1;
            }
            current_line.appendSlice(word) catch {};
            current_width += word_len;
        }

        i = word_end;
    }

    if (current_width > 0) {
        lines.append(current_line.toOwnedSlice()) catch {};
    }

    return lines.items;
}

/// Border styles
pub const BorderStyle = enum {
    none,
    single,
    double,
    rounded,
};

/// A box container with optional border
pub const Box = struct {
    title: ?[]const u8 = null,
    border: BorderStyle = .single,
    width: u32 = 0,
    height: u32 = 0,
    style: []const u8 = screen.Ansi.fg_white,

    const border_chars_single = struct {
        const top_left = '┌';
        const top_right = '┐';
        const bottom_left = '└';
        const bottom_right = '┘';
        const horizontal = '─';
        const vertical = '│';
    };

    const border_chars_double = struct {
        const top_left = '╔';
        const top_right = '╗';
        const bottom_left = '╚';
        const bottom_right = '╝';
        const horizontal = '═';
        const vertical = '║';
    };

    /// Render the box
    pub fn render(self: *const Box) void {
        if (self.border == .none) return;

        const chars = if (self.border == .double) border_chars_double else border_chars_single;

        // Top border
        screen.writeStyled(&.{chars.top_left}, self.style);
        if (self.width > 2) {
            screen.writeStyled(std.mem.repeatedElement(u8, self.width - 2, chars.horizontal), self.style);
        }
        screen.writeStyled(&.{chars.top_right}, self.style);
        screen.writeStyled("\n", screen.Ansi.reset);

        // Title if present
        if (self.title) |title| {
            screen.writeStyled(&.{chars.vertical}, self.style);
            screen.writeStyled(" ", screen.Ansi.reset);
            screen.writeStyled(title, screen.Ansi.bold);
            screen.writeStyled("\n", screen.Ansi.reset);
        }
    }
};
