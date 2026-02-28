//! Model selector component
//! Allows selecting different LLM models

const std = @import("std");
const screen = @import("../screen.zig");
const theme = @import("../theme.zig");

/// Model entry
pub const ModelEntry = struct {
    /// Model ID
    id: []const u8,
    /// Display name
    name: []const u8,
    /// Description
    description: []const u8,
};

/// ModelSelector component for choosing LLM models
pub const ModelSelector = struct {
    allocator: std.mem.Allocator,
    /// Available models
    models: std.ArrayList(ModelEntry),
    /// Selected model index
    selected_index: usize = 0,
    /// Scroll offset
    scroll_offset: usize = 0,
    /// Whether the view is visible
    visible: bool = false,
    /// View width
    width: u32 = 60,
    /// View height
    height: u32 = 20,
    /// Current model (to show checkmark)
    current_model: []const u8 = "",

    /// Initialize ModelSelector
    pub fn init(allocator: std.mem.Allocator) ModelSelector {
        var selector = ModelSelector{
            .allocator = allocator,
            .models = .empty,
            .selected_index = 0,
            .scroll_offset = 0,
            .visible = false,
            .width = 60,
            .height = 20,
            .current_model = "",
        };

        // Add available models
        selector.addModel("claude-sonnet-4-20250514", "Claude Sonnet 4", "Latest Claude model with best balance") catch {};
        selector.addModel("claude-3-5-sonnet-20241022", "Claude 3.5 Sonnet", "Previous generation model") catch {};
        selector.addModel("claude-3-5-haiku-20241022", "Claude 3.5 Haiku", "Fast and efficient") catch {};
        selector.addModel("claude-3-opus-20240229", "Claude 3 Opus", "Most capable model") catch {};
        selector.addModel("gpt-4o", "GPT-4o", "OpenAI's flagship model") catch {};
        selector.addModel("gpt-4o-mini", "GPT-4o Mini", "Fast and cost-effective") catch {};
        selector.addModel("gpt-4-turbo", "GPT-4 Turbo", "Previous OpenAI model") catch {};
        selector.addModel("gemini-2.0-flash", "Gemini 2.0 Flash", "Google's fast model") catch {};
        selector.addModel("ollama/llama3", "Llama 3 (Ollama)", "Local Llama 3 model") catch {};
        selector.addModel("ollama/codellama", "CodeLlama (Ollama)", "Local CodeLlama model") catch {};

        return selector;
    }

    /// Free resources
    pub fn deinit(self: *ModelSelector) void {
        self.models.deinit(self.allocator);
    }

    /// Add a model
    pub fn addModel(self: *ModelSelector, id: []const u8, name: []const u8, description: []const u8) !void {
        try self.models.append(self.allocator, .{
            .id = id,
            .name = name,
            .description = description,
        });
    }

    /// Toggle visibility
    pub fn toggle(self: *ModelSelector) void {
        self.visible = !self.visible;
        // Reset selection when opening
        if (self.visible) {
            self.selected_index = 0;
            self.scroll_offset = 0;
        }
    }

    /// Set visibility
    pub fn setVisible(self: *ModelSelector, visible: bool) void {
        self.visible = visible;
        if (visible) {
            self.selected_index = 0;
            self.scroll_offset = 0;
        }
    }

    /// Set current model (to show checkmark)
    pub fn setCurrentModel(self: *ModelSelector, model: []const u8) void {
        self.current_model = model;
    }

    /// Move selection up
    pub fn moveUp(self: *ModelSelector) void {
        if (self.selected_index > 0) {
            self.selected_index -= 1;
            if (self.scroll_offset > 0 and self.selected_index < self.scroll_offset) {
                self.scroll_offset -= 1;
            }
        }
    }

    /// Move selection down
    pub fn moveDown(self: *ModelSelector) void {
        if (self.selected_index < self.models.items.len - 1) {
            self.selected_index += 1;
            if (self.scroll_offset + self.height - 5 <= self.selected_index) {
                self.scroll_offset += 1;
            }
        }
    }

    /// Get selected model
    pub fn getSelected(self: *const ModelEntry) ?ModelEntry {
        if (self.selected_index < self.models.items.len) {
            return self.models.items[self.selected_index];
        }
        return null;
    }

    /// Get model by index
    pub fn getModel(self: *const ModelSelector, index: usize) ?ModelEntry {
        if (index < self.models.items.len) {
            return self.models.items[index];
        }
        return null;
    }

    /// Render the model selector
    pub fn render(self: *ModelSelector, start_x: u32, start_y: u32) void {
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
        screen.writeStyled("│ ", &theme.Style.fgColorScheme(theme_current.fg));
        screen.writeStyled("Select Model", &theme.Style.fgColorScheme(theme_current.primary));
        screen.writeStyled(" (↑↓ navigate, Enter select, ESC close)", &theme.Style.fgColorScheme(theme_current.fg));
        for (self.width - 50..self.width - 1) |_| {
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
        const visible_count = @min(self.models.items.len, self.height - 5);

        for (0..visible_count) |i| {
            const entry_idx = self.scroll_offset + i;
            if (entry_idx >= self.models.items.len) break;

            const model = self.models.items[entry_idx];
            const is_selected = entry_idx == self.selected_index;

            // Check if this is the current model
            const is_current = std.mem.eql(u8, model.id, self.current_model);

            screen.moveCursor(y, start_x);
            screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));

            const prefix = if (is_selected) "▶ " else "  ";
            const checkmark = if (is_current) "✓ " else "  ";

            if (is_selected) {
                screen.writeStyled(prefix, &theme.Style.fgColorScheme(theme_current.primary));
            } else {
                screen.writeStyled(prefix, &theme.Style.fgColorScheme(theme_current.fg));
            }

            // Show checkmark for current model
            if (is_current) {
                screen.writeStyled(checkmark, &theme.Style.fgColorScheme(theme_current.success));
            } else {
                screen.writeStyled(checkmark, &theme.Style.fgColorScheme(theme_current.fg));
            }

            // Model name
            screen.writeStyled(model.name, if (is_selected)
                &theme.Style.fgColorScheme(theme_current.primary)
            else
                &theme.Style.fgColorScheme(theme_current.fg));

            // Fill space
            const used = 4 + model.name.len;
            for (used..self.width - 1) |_| {
                screen.writeStyled(" ", &theme.Style.fgColorScheme(theme_current.fg));
            }
            screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));

            // Description on next line
            y += 1;
            screen.moveCursor(y, start_x);
            screen.writeStyled("│   ", &theme.Style.fgColorScheme(theme_current.fg));
            screen.writeStyled(model.description, &theme.Style.fgColorScheme(theme_current.fg));

            // Fill remaining space
            const desc_used = 4 + model.description.len;
            for (desc_used..self.width - 1) |_| {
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
