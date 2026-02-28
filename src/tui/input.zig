//! Input handling module
//! Handles keyboard input and events

const std = @import("std");

/// Key types
pub const Key = union(enum) {
    /// Regular character
    char: u8,
    /// Special key
    special: SpecialKey,
    /// Ctrl+key combination
    ctrl: u8,
    /// Alt+key combination
    alt: u8,
    /// Unicode codepoint
    unicode: u21,
};

/// Special keys
pub const SpecialKey = enum {
    enter,
    escape,
    backspace,
    tab,
    shift_tab,
    up,
    down,
    left,
    right,
    home,
    end,
    page_up,
    page_down,
    delete,
    insert,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
};

/// Input event
pub const InputEvent = union(enum) {
    key: Key,
    paste: []const u8,
    resize: struct { width: u32, height: u32 },
    mouse: MouseEvent,
};

/// Mouse event
pub const MouseEvent = struct {
    x: u32,
    y: u32,
    button: MouseButton,
    action: MouseAction,
};

/// Mouse button
pub const MouseButton = enum {
    left,
    middle,
    right,
    scroll_up,
    scroll_down,
};

/// Mouse action
pub const MouseAction = enum {
    press,
    release,
    drag,
};

/// Input buffer for reading characters
pub const InputBuffer = struct {
    allocator: std.mem.Allocator,
    buffer: std.ArrayList(u8),

    pub fn init(allocator: std.mem.Allocator) InputBuffer {
        return .{
            .allocator = allocator,
            .buffer = .{},
        };
    }

    pub fn deinit(self: *InputBuffer) void {
        self.buffer.deinit(self.allocator);
    }

    /// Append a character to the buffer
    pub fn append(self: *InputBuffer, c: u8) !void {
        try self.buffer.append(self.allocator, c);
    }

    /// Remove last character
    pub fn pop(self: *InputBuffer) ?u8 {
        return self.buffer.popOrNull();
    }

    /// Get the content as a slice
    pub fn slice(self: *const InputBuffer) []const u8 {
        return self.buffer.items;
    }

    /// Clear the buffer
    pub fn clear(self: *InputBuffer) void {
        self.buffer.clearRetainingCapacity();
    }

    /// Get length
    pub fn len(self: *const InputBuffer) usize {
        return self.buffer.items.len;
    }
};

/// Parse escape sequence
pub fn parseEscapeSequence(bytes: []const u8) ?Key {
    if (bytes.len < 2) return null;

    if (bytes[1] == '[') {
        // CSI sequence
        if (bytes.len < 3) return null;

        switch (bytes[2]) {
            'A' => return Key{ .special = .up },
            'B' => return Key{ .special = .down },
            'C' => return Key{ .special = .right },
            'D' => return Key{ .special = .left },
            'H' => return Key{ .special = .home },
            'F' => return Key{ .special = .end },
            'Z' => return Key{ .special = .shift_tab }, // Shift+Tab
            '1' => {
                if (bytes.len >= 4) {
                    switch (bytes[3]) {
                        '~' => return Key{ .special = .home },
                        else => {},
                    }
                }
            },
            '2' => {
                if (bytes.len >= 4) {
                    switch (bytes[3]) {
                        '~' => return Key{ .special = .insert },
                        else => {},
                    }
                }
            },
            '3' => {
                if (bytes.len >= 4) {
                    switch (bytes[3]) {
                        '~' => return Key{ .special = .delete },
                        else => {},
                    }
                }
            },
            '5' => {
                if (bytes.len >= 4) {
                    switch (bytes[3]) {
                        '~' => return Key{ .special = .page_up },
                        else => {},
                    }
                }
            },
            '6' => {
                if (bytes.len >= 4) {
                    switch (bytes[3]) {
                        '~' => return Key{ .special = .page_down },
                        else => {},
                    }
                }
            },
            else => {},
        }

        // Function keys (F1-F12)
        if (bytes.len >= 5 and bytes[4] == '~') {
            switch (bytes[2]) {
                '1' => return Key{ .special = .f1 },
                '2' => return Key{ .special = .f2 },
                '3' => return Key{ .special = .f3 },
                '4' => return Key{ .special = .f4 },
                '5' => return Key{ .special = .f5 },
                '6' => return Key{ .special = .f6 },
                '7' => return Key{ .special = .f7 },
                '8' => return Key{ .special = .f8 },
                '9' => return Key{ .special = .f9 },
                '0' => return Key{ .special = .f10 },
                else => {},
            }
        }
    } else if (bytes[1] == 'O') {
        // SS3 sequence (some terminals use this for function keys)
        if (bytes.len >= 3) {
            switch (bytes[2]) {
                'P' => return Key{ .special = .f1 },
                'Q' => return Key{ .special = .f2 },
                'R' => return Key{ .special = .f3 },
                'S' => return Key{ .special = .f4 },
                else => {},
            }
        }
    }

    return null;
}

/// Read a single key press from stdin (blocking)
pub fn readKey() !Key {
    var buf: [16]u8 = undefined;
    const n = try std.fs.File.stdin().read(buf[0..1]);

    if (n == 0) {
        return error.Closed;
    }

    const c = buf[0];

    // Regular ASCII characters
    if (c >= 32 and c < 127) {
        return Key{ .char = c };
    }

    // Escape sequence
    if (c == 0x1b) {
        const more = try std.fs.File.stdin().read(buf[1..3]);

        if (more == 0) {
            return Key{ .special = .escape };
        }

        if (buf[1] == '[') {
            // CSI sequence
            var seq_end: usize = 2;
            while (seq_end < buf.len) {
                const additional = try std.fs.File.stdin().read(buf[seq_end .. seq_end + 1]);
                if (additional == 0) break;
                seq_end += 1;

                // Check if sequence is complete (letter or ~)
                if (buf[seq_end - 1] >= 'A' and buf[seq_end - 1] <= 'Z') break;
                if (buf[seq_end - 1] == '~') break;
            }

            if (parseEscapeSequence(buf[0..seq_end])) |key| {
                return key;
            }
        } else if (buf[1] == 'O') {
            // SS3 sequence
            if (parseEscapeSequence(buf[0..3])) |key| {
                return key;
            }
        } else if (buf[1] == 0x1b) {
            // Alt+Escape
            return Key{ .alt = c };
        }
    }

    // Control characters
    switch (c) {
        0x0d => return Key{ .special = .enter }, // CR
        0x0a => return Key{ .special = .enter }, // LF
        0x7f => return Key{ .special = .backspace }, // DEL
        0x09 => return Key{ .special = .tab }, // TAB
        0x1b => return Key{ .special = .escape }, // ESC
        else => {},
    }

    // Ctrl+key (ASCII 1-26)
    if (c >= 1 and c <= 26) {
        return Key{ .ctrl = c + 96 }; // Convert to letter
    }

    // Unknown
    return Key{ .char = c };
}

/// Check if key matches a character (case insensitive for letters)
pub fn keyMatches(key: Key, char: u8, opts: struct { ctrl: bool = false, alt: bool = false }) bool {
    switch (key) {
        .char => |c| {
            const target = if (c >= 'A' and c <= 'Z') c + 32 else c;
            const key_target = if (char >= 'A' and char <= 'Z') char + 32 else char;
            return target == key_target;
        },
        .ctrl => |c| {
            return opts.ctrl and c == char;
        },
        .alt => |c| {
            return opts.alt and c == char;
        },
        else => false,
    }
}
