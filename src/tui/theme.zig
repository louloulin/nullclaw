//! Theme system for TUI
//! Provides color schemes and styling options

const std = @import("std");
const screen = @import("screen.zig");

/// Color scheme
pub const ColorScheme = struct {
    /// Background color (RGB)
    bg: [3]u8,
    /// Foreground/text color (RGB)
    fg: [3]u8,
    /// Primary accent color (RGB)
    primary: [3]u8,
    /// Secondary accent color (RGB)
    secondary: [3]u8,
    /// Error color (RGB)
    err: [3]u8,
    /// Success color (RGB)
    success: [3]u8,
    /// Warning color (RGB)
    warning: [3]u8,
    /// Border color (RGB)
    border: [3]u8,
    /// Selection background color
    selection_bg: [3]u8,
    /// Selection foreground color
    selection_fg: [3]u8,
};

/// Dark theme (default)
pub const dark = ColorScheme{
    .bg = .{ 30, 30, 35 },
    .fg = .{ 220, 220, 220 },
    .primary = .{ 97, 175, 239 },
    .secondary = .{ 86, 182, 194 },
    .err = .{ 224, 108, 117 },
    .success = .{ 152, 195, 121 },
    .warning = .{ 229, 192, 123 },
    .border = .{ 80, 80, 90 },
    .selection_bg = .{ 51, 110, 123 },
    .selection_fg = .{ 220, 220, 220 },
};

/// Light theme
pub const light = ColorScheme{
    .bg = .{ 245, 245, 245 },
    .fg = .{ 50, 50, 50 },
    .primary = .{ 0, 95, 189 },
    .secondary = .{ 0, 134, 179 },
    .err = .{ 185, 0, 0 },
    .success = .{ 0, 128, 0 },
    .warning = .{ 180, 135, 0 },
    .border = .{ 180, 180, 180 },
    .selection_bg = .{ 0, 120, 215 },
    .selection_fg = .{ 255, 255, 255 },
};

/// Terminal colors (16-color palette)
pub const TerminalColors = struct {
    pub const black = screen.Ansi.fg_black;
    pub const red = screen.Ansi.fg_red;
    pub const green = screen.Ansi.fg_green;
    pub const yellow = screen.Ansi.fg_yellow;
    pub const blue = screen.Ansi.fg_blue;
    pub const magenta = screen.Ansi.fg_magenta;
    pub const cyan = screen.Ansi.fg_cyan;
    pub const white = screen.Ansi.fg_white;

    pub const bg_black = screen.Ansi.bg_black;
    pub const bg_red = screen.Ansi.bg_red;
    pub const bg_green = screen.Ansi.bg_green;
    pub const bg_yellow = screen.Ansi.bg_yellow;
    pub const bg_blue = screen.Ansi.bg_blue;
    pub const bg_magenta = screen.Ansi.bg_magenta;
    pub const bg_cyan = screen.Ansi.bg_cyan;
    pub const bg_white = screen.Ansi.bg_white;
};

/// Style functions
pub const Style = struct {
    /// Create foreground color style from RGB
    pub fn fg(r: u8, g: u8, b: u8) [19]u8 {
        return screen.Ansi.fgRGB(r, g, b);
    }

    /// Create background color style from RGB
    pub fn bg(r: u8, g: u8, b: u8) [19]u8 {
        return screen.Ansi.bgRGB(r, g, b);
    }

    /// Create foreground color style from scheme
    pub fn fgColorScheme(color: [3]u8) [19]u8 {
        return fg(color[0], color[1], color[2]);
    }

    /// Create background color style from scheme
    pub fn bgColorScheme(color: [3]u8) [19]u8 {
        return bg(color[0], color[1], color[2]);
    }

    /// Combine multiple styles (simplified version)
    pub fn combine(styles: []const []const u8) []const u8 {
        // This is a simplified version - in practice you'd want to concatenate strings
        var result: [256]u8 = undefined;
        var len: usize = 0;

        for (styles) |style| {
            @memcpy(result[len .. len + style.len], style);
            len += style.len;
        }

        return result[0..len];
    }
};

/// Current active theme (default: dark)
var current_theme: *const ColorScheme = &dark;

/// Get the current theme
pub fn getTheme() *const ColorScheme {
    return current_theme;
}

/// Get the stable name for a theme pointer.
pub fn getThemeName(theme_ptr: *const ColorScheme) []const u8 {
    return if (theme_ptr == &light) "light" else "dark";
}

/// Get the name of the currently active theme.
pub fn currentThemeName() []const u8 {
    return getThemeName(current_theme);
}

/// Set the current theme
pub fn setTheme(theme: *const ColorScheme) void {
    current_theme = theme;
}

/// Toggle between the built-in dark and light themes.
pub fn toggleTheme() []const u8 {
    current_theme = if (current_theme == &light) &dark else &light;
    return currentThemeName();
}

/// Apply theme colors to screen
pub fn applyTheme() void {
    // Set default colors
    screen.writeStyled("\x1b[39m", ""); // Default foreground
    screen.writeStyled("\x1b[49m", ""); // Default background
}

test "toggleTheme switches between built-in themes" {
    setTheme(&dark);
    defer setTheme(&dark);

    try std.testing.expectEqualStrings("dark", currentThemeName());
    try std.testing.expectEqualStrings("light", toggleTheme());
    try std.testing.expect(getTheme() == &light);
    try std.testing.expectEqualStrings("dark", toggleTheme());
    try std.testing.expect(getTheme() == &dark);
}

test "getThemeName maps built-in themes" {
    try std.testing.expectEqualStrings("dark", getThemeName(&dark));
    try std.testing.expectEqualStrings("light", getThemeName(&light));
}
