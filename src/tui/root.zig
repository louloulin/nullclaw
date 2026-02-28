//! NullClaw TUI Module
//! A minimal TUI implementation using ANSI escape codes
//! This provides basic terminal UI capabilities without external dependencies

const std = @import("std");

pub const screen = @import("screen.zig");
pub const widgets = @import("widgets.zig");
pub const input = @import("input.zig");
pub const theme = @import("theme.zig");
pub const agent = @import("agent.zig");
pub const kitty_graphics = @import("kitty_graphics.zig");
pub const config = @import("config.zig");

pub const components = struct {
    pub const ChatView = @import("components/chatview.zig").ChatView;
    pub const StatusBar = @import("components/statusbar.zig").StatusBar;
    pub const Editor = @import("components/editor.zig").Editor;
    pub const Autocomplete = @import("components/autocomplete.zig").Autocomplete;
    pub const TreeView = @import("components/treeview.zig").TreeView;
    pub const HistoryView = @import("components/history.zig").HistoryView;
    pub const ModelSelector = @import("components/model_selector.zig").ModelSelector;
    pub const getSlashCommands = @import("components/autocomplete.zig").getSlashCommands;
    pub const getToolNames = @import("components/autocomplete.zig").getToolNames;
};

/// TUI initialization options
pub const Options = struct {
    /// Whether to enable mouse support
    mouse: bool = false,
    /// Whether to enable bracketed paste
    bracketed_paste: bool = true,
};

/// Initialize the terminal for TUI mode
pub fn initTty() !void {
    // Enable raw mode and other terminal settings
    try screen.enableRawMode();
    screen.enableBracketedPaste();
}

/// Restore terminal to normal mode
pub fn deinitTty() void {
    screen.disableBracketedPaste();
    screen.disableRawMode();
    screen.clearScreen();
}

/// TUI application state
pub const App = struct {
    allocator: std.mem.Allocator,
    chat_view: components.ChatView,
    status_bar: components.StatusBar,
    editor: components.Editor,
    autocomplete: components.Autocomplete,
    tree_view: components.TreeView,
    history_view: components.HistoryView,
    model_selector: components.ModelSelector,
    /// Screen buffer for differential rendering
    screen_buffer: screen.ScreenBuffer,
    running: bool = true,
    /// Whether a full redraw is needed (e.g., after terminal resize)
    needs_full_redraw: bool = true,
    /// Token count for current session
    token_count: u64 = 0,
    /// Current tool being executed
    current_tool: ?[]const u8 = null,
    /// Current model
    current_model: []const u8 = "claude-sonnet-4-20250514",
    /// Whether autocomplete is shown
    show_autocomplete: bool = false,
    /// Escape press count for ESC+ESC shortcut
    escape_count: u8 = 0,
    /// Whether to show session tree
    show_session_tree: bool = false,
    /// Whether to show history view
    show_history: bool = false,
    /// Whether to show model selector
    show_model_selector: bool = false,
    /// Current terminal size
    last_size: screen.ScreenSize = .{ .width = 80, .height = 24 },

    /// Initialize the TUI app
    pub fn init(allocator: std.mem.Allocator) !App {
        var app = App{
            .allocator = allocator,
            .chat_view = components.ChatView.init(allocator),
            .status_bar = components.StatusBar.init(allocator),
            .editor = components.Editor.init(allocator),
            .autocomplete = components.Autocomplete.init(allocator),
            .tree_view = components.TreeView.init(allocator),
            .history_view = components.HistoryView.init(allocator),
            .model_selector = components.ModelSelector.init(allocator),
            .screen_buffer = screen.ScreenBuffer.init(allocator),
        };

        // Get terminal size
        const size = screen.getScreenSize() catch .{ .width = 80, .height = 24 };
        app.status_bar.setWidth(size.width);
        app.chat_view.updateSize();

        // Initialize screen buffer
        try app.screen_buffer.resize(size.width, size.height);

        // Add sample session to tree view
        app.tree_view.addRoot("Main Session") catch {};

        // Set current model in selector
        app.model_selector.setCurrentModel(app.current_model);

        return app;
    }

    /// Free resources
    pub fn deinit(self: *App) void {
        self.chat_view.deinit();
        self.autocomplete.deinit();
        self.tree_view.deinit();
        self.history_view.deinit();
        self.model_selector.deinit();
        self.screen_buffer.deinit();
    }

    /// Update token count
    pub fn updateTokens(self: *App, count: u64) void {
        self.token_count = count;
        self.status_bar.setTokens(@truncate(count));
    }

    /// Update current tool
    pub fn updateTool(self: *App, tool: ?[]const u8) void {
        self.current_tool = tool;
        self.status_bar.setTool(tool);
    }

    /// Set streaming state
    pub fn setStreaming(self: *App, streaming: bool) void {
        self.status_bar.setStreaming(streaming);
    }

    /// Handle a key event
    pub fn handleKey(self: *App, key: input.Key) !void {
        switch (key) {
            .ctrl_c => {
                self.running = false;
            },
            .ctrl_l => {
                // Toggle model selector (Ctrl+L)
                self.show_model_selector = !self.show_model_selector;
                self.show_session_tree = false;
                self.show_history = false;
                self.autocomplete.cancel();
                self.show_autocomplete = false;
            },
            .ctrl_t => {
                // Toggle session tree view (Ctrl+T)
                self.show_session_tree = !self.show_session_tree;
                self.show_history = false;
                self.show_model_selector = false;
            },
            .escape => {
                // ESC+ESC to open history
                self.escape_count += 1;
                if (self.escape_count >= 2) {
                    self.show_history = !self.show_history;
                    self.show_session_tree = false;
                    self.show_model_selector = false;
                    self.escape_count = 0;
                }
                // Cancel autocomplete on ESC
                self.autocomplete.cancel();
                self.show_autocomplete = false;
            },
            .tab => {
                // Tab for autocomplete
                const current_text = self.editor.getText();

                if (!self.show_autocomplete) {
                    // Start autocomplete
                    self.autocomplete.getSuggestions(current_text, components.getSlashCommands());
                    if (self.autocomplete.active) {
                        self.show_autocomplete = true;
                    }
                } else {
                    // Cycle through suggestions
                    self.autocomplete.next();
                }
            },
            .shift_tab => {
                // Shift+Tab to go backwards in suggestions
                if (self.show_autocomplete) {
                    self.autocomplete.prev();
                }
            },
            .enter => {
                // Submit message
                if (self.show_autocomplete) {
                    // Apply current suggestion if active
                    if (self.autocomplete.applySuggestion()) |suggestion| {
                        self.editor.clear();
                        for (suggestion) |c| {
                            self.editor.insertChar(c);
                        }
                    }
                    self.autocomplete.cancel();
                    self.show_autocomplete = false;
                } else {
                    const text = self.editor.getText();
                    if (text.len > 0) {
                        try self.chat_view.addMessage(.user, text);
                        self.editor.clear();
                    }
                }
            },
            .backspace => {
                self.editor.deleteChar();
                // Update autocomplete suggestions
                if (self.show_autocomplete) {
                    const current_text = self.editor.getText();
                    self.autocomplete.getSuggestions(current_text, components.getSlashCommands());
                    if (!self.autocomplete.active) {
                        self.show_autocomplete = false;
                    }
                }
            },
            .char => |c| {
                self.editor.insertChar(c);
                // Update autocomplete suggestions
                const current_text = self.editor.getText();
                self.autocomplete.getSuggestions(current_text, components.getSlashCommands());
                if (self.autocomplete.active) {
                    self.show_autocomplete = true;
                }
            },
            .up => {
                if (self.show_autocomplete) {
                    self.autocomplete.prev();
                } else if (self.show_session_tree) {
                    self.tree_view.moveUp();
                } else if (self.show_history) {
                    self.history_view.moveUp();
                } else if (self.show_model_selector) {
                    self.model_selector.moveUp();
                } else {
                    // Editor history navigation
                    try self.editor.handleKey(key);
                }
            },
            .down => {
                if (self.show_autocomplete) {
                    self.autocomplete.next();
                } else if (self.show_session_tree) {
                    self.tree_view.moveDown();
                } else if (self.show_history) {
                    self.history_view.moveDown();
                } else if (self.show_model_selector) {
                    self.model_selector.moveDown();
                } else {
                    // Editor history navigation
                    try self.editor.handleKey(key);
                }
            },
            .page_up => {
                // Scroll chat view up by page
                self.chat_view.pageUp();
            },
            .page_down => {
                // Scroll chat view down by page
                self.chat_view.pageDown();
            },
            .home => {
                // Scroll to top
                self.chat_view.scrollToTop();
            },
            .end => {
                // Scroll to bottom
                self.chat_view.scrollToBottom();
            },
            .enter => {
                if (self.show_model_selector) {
                    // Select model
                    if (self.model_selector.getSelected()) |model| {
                        self.current_model = model.id;
                        self.model_selector.setCurrentModel(model.id);
                    }
                    self.show_model_selector = false;
                } else if (self.show_autocomplete) {
                    // Apply current suggestion if active
                    if (self.autocomplete.applySuggestion()) |suggestion| {
                        self.editor.clear();
                        for (suggestion) |c| {
                            self.editor.insertChar(c);
                        }
                    }
                    self.autocomplete.cancel();
                    self.show_autocomplete = false;
                } else {
                    const text = self.editor.getText();
                    if (text.len > 0) {
                        try self.chat_view.addMessage(.user, text);
                        self.editor.clear();
                    }
                }
            },
            else => {
                // Pass to editor for other keys
                try self.editor.handleKey(key);
            },
        }
    }

    /// Render the entire app with differential rendering optimization
    pub fn render(self: *App) void {
        const size = screen.getScreenSize() catch .{ .width = 80, .height = 24 };

        // Check if terminal size changed
        if (size.width != self.last_size.width or size.height != self.last_size.height) {
            self.last_size = size;
            self.needs_full_redraw = true;
            // Resize the buffer
            self.screen_buffer.resize(size.width, size.height) catch {};
        }

        // Full redraw on first render or after resize
        if (self.needs_full_redraw) {
            screen.clearScreen();
            screen.moveCursor(0, 0);
            self.needs_full_redraw = false;
        }

        // Render chat view
        self.chat_view.render();

        // Render editor at bottom
        screen.moveCursor(size.height - 2, 0);
        screen.writeStyled("> ", &theme.Style.fgColorScheme(theme.getTheme().primary));
        screen.writeStyled(self.editor.getText(), "");

        // Render autocomplete suggestions above the editor
        if (self.show_autocomplete) {
            screen.moveCursor(size.height - 3, 0);
            self.autocomplete.render(size.height - 3);
        }

        // Update and render tree view (session tree)
        if (self.show_session_tree) {
            self.tree_view.setVisible(true);
            self.tree_view.render(0, 1);
        } else {
            self.tree_view.setVisible(false);
        }

        // Update and render history view
        if (self.show_history) {
            self.history_view.setVisible(true);
            // Center the history view
            const start_x = (size.width - self.history_view.width) / 2;
            const start_y = (size.height - self.history_view.height) / 2;
            self.history_view.render(start_x, start_y);
        } else {
            self.history_view.setVisible(false);
        }

        // Update and render model selector
        if (self.show_model_selector) {
            self.model_selector.setVisible(true);
            // Center the model selector
            const start_x = (size.width - self.model_selector.width) / 2;
            const start_y = (size.height - self.model_selector.height) / 2;
            self.model_selector.render(start_x, start_y);
        } else {
            self.model_selector.setVisible(false);
        }

        // Render status bar at bottom
        screen.moveCursor(size.height - 1, 0);
        self.status_bar.render();

        screen.flush();
    }
};
