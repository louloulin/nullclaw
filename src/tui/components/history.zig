//! History view component
//! Displays message history navigation

const std = @import("std");
const screen = @import("../screen.zig");
const theme = @import("../theme.zig");

/// History entry
pub const HistoryEntry = struct {
    /// Role (user/assistant/system)
    role: []const u8,
    /// Message preview
    preview: []const u8,
    /// Timestamp
    timestamp: i64,
};

/// HistoryView component for browsing message history
pub const HistoryView = struct {
    allocator: std.mem.Allocator,
    /// History entries
    entries: std.ArrayList(HistoryEntry),
    /// Selected entry index
    selected_index: usize = 0,
    /// Scroll offset
    scroll_offset: usize = 0,
    /// Whether the view is visible
    visible: bool = false,
    /// View width
    width: u32 = 50,
    /// View height
    height: u32 = 15,

    /// Initialize HistoryView
    pub fn init(allocator: std.mem.Allocator) HistoryView {
        return .{
            .allocator = allocator,
            .entries = .empty,
            .selected_index = 0,
            .scroll_offset = 0,
            .visible = false,
            .width = 50,
            .height = 15,
        };
    }

    /// Free resources
    pub fn deinit(self: *HistoryView) void {
        self.entries.deinit(self.allocator);
    }

    /// Toggle visibility
    pub fn toggle(self: *HistoryView) void {
        self.visible = !self.visible;
    }

    /// Set visibility
    pub fn setVisible(self: *HistoryView, visible: bool) void {
        self.visible = visible;
    }

    /// Add a history entry
    pub fn addEntry(self: *HistoryView, role: []const u8, preview: []const u8, timestamp: i64) !void {
        try self.entries.append(.{
            .role = role,
            .preview = preview,
            .timestamp = timestamp,
        });
    }

    /// Move selection up
    pub fn moveUp(self: *HistoryView) void {
        if (self.selected_index > 0) {
            self.selected_index -= 1;
            if (self.scroll_offset > 0 and self.selected_index < self.scroll_offset) {
                self.scroll_offset -= 1;
            }
        }
    }

    /// Move selection down
    pub fn moveDown(self: *HistoryView) void {
        if (self.selected_index < self.entries.items.len - 1) {
            self.selected_index += 1;
            if (self.scroll_offset + self.height - 3 <= self.selected_index) {
                self.scroll_offset += 1;
            }
        }
    }

    /// Get selected entry
    pub fn getSelected(self: *const HistoryView) ?HistoryEntry {
        if (self.selected_index < self.entries.items.len) {
            return self.entries.items[self.selected_index];
        }
        return null;
    }

    /// Render the history view
    pub fn render(self: *HistoryView, start_x: u32, start_y: u32) void {
        if (!self.visible) return;

        const theme_current = theme.getTheme();

        // Draw border
        screen.moveCursor(start_y, start_x);
        screen.writeStyled("┌", &theme.Style.fgColorScheme(theme_current.fg));
        for (0..self.width - 2) |_| {
            screen.writeStyled("─", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("┐", &theme.Style.fgColorScheme(theme_current.fg));

        // Title
        screen.moveCursor(start_y + 1, start_x);
        screen.writeStyled("│ History ", &theme.Style.fgColorScheme(theme_current.primary));
        screen.writeStyled("(↑↓ navigate, Enter select, ESC close)", &theme.Style.fgColorScheme(theme_current.fg));
        for (self.width - 40..self.width - 1) |_| {
            screen.writeStyled(" ", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));

        // Draw separator
        screen.moveCursor(start_y + 2, start_x);
        screen.writeStyled("├", &theme.Style.fgColorScheme(theme_current.fg));
        for (0..self.width - 2) |_| {
            screen.writeStyled("─", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("┤", &theme.Style.fgColorScheme(theme_current.fg));

        // Draw content
        var y: u32 = start_y + 3;
        const visible_count = @min(self.entries.items.len, self.height - 5);

        for (0..visible_count) |i| {
            const entry_idx = self.scroll_offset + i;
            if (entry_idx >= self.entries.items.len) break;

            const entry = self.entries.items[entry_idx];
            const is_selected = entry_idx == self.selected_index;

            screen.moveCursor(y, start_x);
            const role_style = if (std.mem.eql(u8, entry.role, "user"))
                &theme.Style.fgColorScheme(theme_current.primary)
            else if (std.mem.eql(u8, entry.role, "assistant"))
                &theme.Style.fgColorScheme(theme_current.secondary)
            else
                &theme.Style.fgColorScheme(theme_current.warning);

            const prefix = if (is_selected) "▶ " else "  ";

            screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));
            screen.writeStyled(prefix, if (is_selected) role_style else &theme.Style.fgColorScheme(theme_current.fg));
            screen.writeStyled(entry.role, role_style);
            screen.writeStyled(": ", &theme.Style.fgColorScheme(theme_current.fg));

            // Truncate preview if needed
            const preview = if (entry.preview.len > self.width - 10)
                entry.preview[0..self.width - 10]
            else
                entry.preview;
            screen.writeStyled(preview, &theme.Style.fgColorScheme(theme_current.fg));

            // Fill remaining space
            const used = 4 + entry.role.len + 1 + preview.len;
            for (used..self.width - 1) |_| {
                screen.writeStyled(" ", &theme.Style.fgColorScheme(theme_current.fg));
            }
            screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));
            y += 1;
        }

        // Draw bottom border
        screen.moveCursor(start_y + self.height - 1, start_x);
        screen.writeStyled("└", &theme.Style.fgColorScheme(theme_current.fg));
        for (0..self.width - 2) |_| {
            screen.writeStyled("─", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("┘", &theme.Style.fgColorScheme(theme_current.fg));
    }
};
