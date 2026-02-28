//! TUI Configuration persistence
//! Handles saving and loading TUI settings to/from a config file

const std = @import("std");
const theme = @import("theme.zig");

/// TUI configuration that can be persisted
pub const TuiConfig = struct {
    /// Current theme name ("dark" or "light")
    theme_name: []const u8 = "dark",
    /// Whether to show line numbers in editor
    show_line_numbers: bool = true,
    /// Whether to enable mouse support
    mouse_enabled: bool = false,
    /// Whether to enable bracketed paste
    bracketed_paste: bool = true,
    /// Default model to use
    default_model: []const u8 = "claude-sonnet-4-20250514",
    /// Font size (for reference, actual terminal font size is managed externally)
    font_size: u8 = 14,
    /// Whether to show token count
    show_token_count: bool = true,
    /// Whether to show tool execution status
    show_tool_status: bool = true,
    /// Input buffer size
    input_buffer_size: u16 = 4096,
    /// Max history items to keep
    max_history_items: u16 = 100,
};

/// Key binding configuration
pub const KeyBindings = struct {
    /// Key combination strings (e.g., "ctrl+l", "escape")
    quit: []const u8 = "ctrl+c",
    submit: []const u8 = "enter",
    cancel: []const u8 = "escape",
    clear: []const u8 = "ctrl+l",
    up: []const u8 = "up",
    down: []const u8 = "down",
    left: []const u8 = "left",
    right: []const u8 = "right",
    page_up: []const u8 = "pageup",
    page_down: []const u8 = "pagedown",
    home: []const u8 = "home",
    end: []const u8 = "end",
    tab: []const u8 = "tab",
    backspace: []const u8 = "backspace",
    delete: []const u8 = "delete",
    toggle_tree: []const u8 = "ctrl+t",
    toggle_history: []const u8 = "escape",
    toggle_model_selector: []const u8 = "ctrl+m",
    autocomplete: []const u8 = "tab",
};

/// Complete TUI settings
pub const Settings = struct {
    config: TuiConfig = .{},
    keybindings: KeyBindings = .{},

    /// Get the theme based on config
    pub fn getTheme(self: *const Settings) theme.ColorScheme {
        if (std.mem.eql(u8, self.config.theme_name, "light")) {
            return theme.light;
        }
        return theme.dark;
    }
};

/// Get the config file path
pub fn getConfigPath(allocator: std.mem.Allocator) ![]const u8 {
    // Use XDG_CONFIG_HOME on Unix, or APPDATA on Windows
    const config_home = std.os.getenv("XDG_CONFIG_HOME") orelse {
        const home = std.os.getenv("HOME") orelse {
            return error.NoHomeDirectory;
        };
        try std.fmt.allocPrint(allocator, "{s}/.config", .{home});
    };

    return try std.fmt.allocPrint(allocator, "{s}/nullclaw/tui.json", .{config_home});
}

/// Load TUI settings from config file
pub fn loadSettings(allocator: std.mem.Allocator) !Settings {
    const config_path = try getConfigPath(allocator);
    defer allocator.free(config_path);

    // Try to read the config file
    const file = std.fs.cwd().openFile(config_path, .{}) catch |err| {
        if (err == error.FileNotFound) {
            // Return default settings if no config exists
            return Settings{};
        }
        return err;
    };
    defer file.close();

    // Read and parse JSON
    const content = try file.readToEndAlloc(allocator, 4096);
    defer allocator.free(content);

    // Parse the JSON
    var parsed = try std.json.parseFromSlice(Settings, allocator, content, .{});
    defer parsed.deinit();

    return parsed.value;
}

/// Save TUI settings to config file
pub fn saveSettings(allocator: std.mem.Allocator, settings: *const Settings) !void {
    const config_path = try getConfigPath(allocator);
    defer allocator.free(config_path);

    // Create parent directory if it doesn't exist
    const parent_dir = std.fs.path.dirname(config_path) orelse ".";
    try std.fs.cwd().makeDirPath(parent_dir) catch |err| {
        if (err != error.PathAlreadyExists) {
            return err;
        }
    };

    // Serialize settings to JSON
    var json_buf = std.ArrayList(u8).init(allocator);
    defer json_buf.deinit();

    try std.json.stringify(settings, .{
        .whitespace = .indent_tab,
    }, json_buf.writer());

    // Write to file
    const file = try std.fs.cwd().createFile(config_path, .{});
    defer file.close();

    try file.writeAll(json_buf.items);
}

/// Get theme from name string
pub fn themeFromName(name: []const u8) theme.ColorScheme {
    if (std.mem.eql(u8, name, "light")) {
        return theme.light;
    }
    return theme.dark;
}

test "default settings" {
    const settings = Settings{};
    try std.testing.expectEqualStrings("dark", settings.config.theme_name);
    try std.testing.expect(settings.config.show_line_numbers);
}
