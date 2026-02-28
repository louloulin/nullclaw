//! Text editor component
//! A simple line editor for user input

const std = @import("std");
const screen = @import("screen.zig");
const theme = @import("theme.zig");
const input = @import("../input.zig");

/// Editor component for text input
pub const Editor = struct {
    allocator: std.mem.Allocator,
    buffer: input.InputBuffer,
    cursor_pos: usize = 0,
    prompt: []const u8 = "> ",
    max_length: usize = 4096,
    history: std.ArrayList([]const u8),
    history_index: usize = 0,

    /// Create a new editor
    pub fn init(allocator: std.mem.Allocator) Editor {
        return .{
            .allocator = allocator,
            .buffer = input.InputBuffer.init(allocator),
            .prompt = "> ",
            .history = std.ArrayList([]const u8).init(allocator),
            .history_index = 0,
        };
    }

    /// Free resources
    pub fn deinit(self: *Editor) void {
        self.buffer.deinit();
        for (self.history.items) |item| {
            self.allocator.free(item);
        }
        self.history.deinit();
    }

    /// Set prompt
    pub fn setPrompt(self: *Editor, prompt: []const u8) void {
        self.prompt = prompt;
    }

    /// Get current content
    pub fn getContent(self: *const Editor) []const u8 {
        return self.buffer.slice();
    }

    /// Get current content (alias)
    pub fn getText(self: *const Editor) []const u8 {
        return self.buffer.slice();
    }

    /// Insert a character at cursor position
    pub fn insertChar(self: *Editor, c: u8) void {
        if (self.buffer.len() < self.max_length) {
            // Shift characters to the right
            const current = self.buffer.slice();
            const pos = self.cursor_pos;

            // Simple append for now - cursor always at end
            self.buffer.append(c) catch {};
            self.cursor_pos += 1;
        }
    }

    /// Clear the editor
    pub fn clear(self: *Editor) void {
        self.buffer.clear();
        self.cursor_pos = 0;
        self.history_index = self.history.items.len;
    }

    /// Add to history
    pub fn addToHistory(self: *Editor, line: []const u8) !void {
        if (line.len == 0) return;

        // Don't add duplicate of last entry
        if (self.history.items.len > 0 and std.mem.eql(u8, self.history.items[self.history.items.len - 1], line)) {
            return;
        }

        const copy = try self.allocator.dupe(u8, line);
        try self.history.append(copy);
        self.history_index = self.history.items.len;
    }

    /// Navigate history up
    pub fn historyUp(self: *Editor) void {
        if (self.history.items.len == 0) return;

        if (self.history_index > 0) {
            self.history_index -= 1;
            self.setFromHistory();
        }
    }

    /// Navigate history down
    pub fn historyDown(self: *Editor) void {
        if (self.history_index < self.history.items.len) {
            self.history_index += 1;
            self.setFromHistory();
        } else {
            // Clear input when going past end
            self.clear();
        }
    }

    /// Set input from history
    fn setFromHistory(self: *Editor) void {
        self.buffer.clear();
        if (self.history_index < self.history.items.len) {
            const hist_line = self.history.items[self.history_index];
            for (hist_line) |c| {
                self.buffer.append(c) catch {};
            }
            self.cursor_pos = self.buffer.len();
        }
    }

    /// Move cursor left
    pub fn cursorLeft(self: *Editor) void {
        if (self.cursor_pos > 0) {
            self.cursor_pos -= 1;
        }
    }

    /// Move cursor right
    pub fn cursorRight(self: *Editor) void {
        if (self.cursor_pos < self.buffer.len()) {
            self.cursor_pos += 1;
        }
    }

    /// Move cursor to start
    pub fn cursorStart(self: *Editor) void {
        self.cursor_pos = 0;
    }

    /// Move cursor to end
    pub fn cursorEnd(self: *Editor) void {
        self.cursor_pos = self.buffer.len();
    }

    /// Delete character at cursor
    pub fn delete(self: *Editor) void {
        if (self.cursor_pos < self.buffer.len()) {
            // Remove character at cursor
            const rest = self.buffer.slice()[self.cursor_pos + 1..];
            const new_len = self.buffer.len() - 1;

            // Rebuild buffer without the character
            var new_buffer: [4096]u8 = undefined;
            @memcpy(new_buffer[0..self.cursor_pos], self.buffer.slice()[0..self.cursor_pos]);
            @memcpy(new_buffer[self.cursor_pos..new_len], rest);

            self.buffer.clear();
            for (new_buffer[0..new_len]) |c| {
                self.buffer.append(c) catch {};
            }
        }
    }

    /// Delete character (alias)
    pub fn deleteChar(self: *Editor) void {
        self.delete();
    }

    /// Handle key press
    pub fn handleKey(self: *Editor, key: input.Key) !bool {
        switch (key) {
            .special => |special| {
                switch (special) {
                    .left => {
                        self.cursorLeft();
                    },
                    .right => {
                        self.cursorRight();
                    },
                    .home => {
                        self.cursorStart();
                    },
                    .end => {
                        self.cursorEnd();
                    },
                    .backspace => {
                        if (self.cursor_pos > 0) {
                            self.cursorLeft();
                            self.delete();
                        }
                    },
                    .delete => {
                        self.delete();
                    },
                    .up => {
                        self.historyUp();
                    },
                    .down => {
                        self.historyDown();
                    },
                    else => return false,
                }
            },
            .char => |c| {
                // Regular character
                if (self.buffer.len() < self.max_length) {
                    // Insert at cursor position
                    const rest = self.buffer.slice()[self.cursor_pos..];
                    try self.buffer.append(c);
                    // Note: For proper insert behavior, we'd need to shift the rest
                    // For simplicity, we append and let the cursor catch up
                    self.cursor_pos += 1;
                }
            },
            .ctrl => |c| {
                switch (c) {
                    'a' => self.cursorStart(),
                    'e' => self.cursorEnd(),
                    'k' => {
                        // Kill to end of line
                        const rest = self.buffer.slice()[self.cursor_pos..];
                        // Would need to implement properly
                        _ = rest;
                    },
                    'u' => {
                        // Clear line
                        self.clear();
                    },
                    else => return false,
                }
            },
            else => return false,
        }
        return true;
    }

    /// Render the editor
    pub fn render(self: *const Editor) void {
        const theme_current = theme.getTheme();

        // Prompt
        screen.writeStyled(self.prompt, theme.Style.fgColorScheme(theme_current.primary));

        // Content before cursor
        const content = self.buffer.slice();
        if (self.cursor_pos <= content.len) {
            screen.writeStyled(content[0..self.cursor_pos], theme.Style.fgColorScheme(theme_current.fg));
        }

        // Cursor
        if (self.cursor_pos < content.len) {
            // Cursor on character
            const cursor_char = content[self.cursor_pos..self.cursor_pos + 1];
            screen.writeStyled(cursor_char, screen.Ansi.bg_cyan ++ screen.Ansi.fg_black);
        } else {
            // Cursor at end (show blinking cursor)
            screen.writeStyled("_", screen.Ansi.bg_cyan ++ screen.Ansi.fg_black);
        }

        // Content after cursor
        if (self.cursor_pos < content.len) {
            screen.writeStyled(content[self.cursor_pos + 1..], theme.Style.fgColorScheme(theme_current.fg));
        }
    }

    /// Render at input line position
    pub fn renderAtLine(self: *const Editor, row: u32) void {
        screen.moveCursor(row, 0);
        screen.clearLine();
        self.render();
    }
};
