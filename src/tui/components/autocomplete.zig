//! Autocomplete component
//! Provides command and tool name completion

const std = @import("std");
const screen = @import("../screen.zig");
const theme = @import("../theme.zig");

/// Autocomplete suggestions
pub const Suggestion = struct {
    text: []const u8,
    description: []const u8,
};

/// Autocomplete state
pub const Autocomplete = struct {
    allocator: std.mem.Allocator,
    /// Available suggestions
    suggestions: std.ArrayList(Suggestion),
    /// Current completion index
    selected: usize = 0,
    /// Whether autocomplete is active
    active: bool = false,
    /// Original text before completion
    original_text: []const u8 = "",

    /// Initialize autocomplete
    pub fn init(allocator: std.mem.Allocator) Autocomplete {
        return .{
            .allocator = allocator,
            .suggestions = .empty,
        };
    }

    /// Free resources
    pub fn deinit(self: *Autocomplete) void {
        self.suggestions.deinit(self.allocator);
    }

    /// Get suggestions based on input prefix
    pub fn getSuggestions(self: *Autocomplete, prefix: []const u8, all_commands: []const []const u8) void {
        self.suggestions.clearRetainingCapacity();
        self.selected = 0;

        if (prefix.len == 0) {
            // Show all commands if no prefix
            for (all_commands) |cmd| {
                self.suggestions.append(self.allocator, .{
                    .text = cmd,
                    .description = "",
                }) catch {};
            }
        } else {
            // Filter by prefix
            for (all_commands) |cmd| {
                if (cmd.len >= prefix.len and std.mem.eql(u8, cmd[0..prefix.len], prefix)) {
                    self.suggestions.append(self.allocator, .{
                        .text = cmd,
                        .description = "",
                    }) catch {};
                }
            }
        }

        self.active = self.suggestions.items.len > 0;
    }

    /// Get current suggestion
    pub fn getCurrentSuggestion(self: *const Autocomplete) ?[]const u8 {
        if (!self.active or self.suggestions.items.len == 0) {
            return null;
        }
        return self.suggestions.items[self.selected].text;
    }

    /// Select next suggestion
    pub fn next(self: *Autocomplete) void {
        if (self.suggestions.items.len > 0) {
            self.selected = (self.selected + 1) % self.suggestions.items.len;
        }
    }

    /// Select previous suggestion
    pub fn prev(self: *Autocomplete) void {
        if (self.suggestions.items.len > 0) {
            if (self.selected == 0) {
                self.selected = self.suggestions.items.len - 1;
            } else {
                self.selected -= 1;
            }
        }
    }

    /// Apply current suggestion
    pub fn applySuggestion(self: *Autocomplete) ?[]const u8 {
        return self.getCurrentSuggestion();
    }

    /// Cancel autocomplete
    pub fn cancel(self: *Autocomplete) void {
        self.active = false;
        self.suggestions.clearRetainingCapacity();
        self.selected = 0;
    }

    /// Render suggestions
    pub fn render(self: *const Autocomplete, row: u32) void {
        if (!self.active or self.suggestions.items.len == 0) {
            return;
        }

        screen.moveCursor(row, 0);
        screen.clearLine();

        // Build suggestion line
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(self.allocator);

        for (self.suggestions.items, 0..) |suggestion, i| {
            const prefix = if (i == self.selected) "▶ " else "  ";
            buffer.writer(self.allocator).print("{s}{s}", .{ prefix, suggestion.text }) catch {};
            if (i < self.suggestions.items.len - 1) {
                buffer.writer(self.allocator).print("  |  ", .{}) catch {};
            }
        }

        const theme_current = theme.getTheme();
        const slice: []const u8 = buffer.items;
        screen.writeStyled(slice, &theme.Style.fgColorScheme(theme_current.fg));
    }
};

/// Built-in slash commands for completion
pub fn getSlashCommands() []const []const u8 {
    return &[_][]const u8{
        "/help",
        "/context",
        "/clear",
        "/new",
        "/theme",
        "/model",
        "/session",
        "/fork",
        "/tree",
        "/plan",
        "/status",
        "/debug",
        "/stats",
    };
}

/// Built-in tool names for completion
pub fn getToolNames() []const []const u8 {
    return &[_][]const u8{
        "read_file",
        "write_file",
        "edit_file",
        "search_files",
        "search_content",
        "run_command",
        "list_directory",
        "create_directory",
        "delete_file",
        "delete_directory",
        "move_file",
        "copy_file",
        "get_file_info",
        "web_search",
        "web_fetch",
        "memory_read",
        "memory_write",
        "memory_search",
    };
}
