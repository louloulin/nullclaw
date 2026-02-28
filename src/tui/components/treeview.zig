//! TreeView component
//! Displays session tree structure

const std = @import("std");
const screen = @import("../screen.zig");
const theme = @import("../theme.zig");

/// Tree node for displaying hierarchy
pub const TreeNode = struct {
    /// Node label
    label: []const u8,
    /// Child nodes
    children: std.ArrayList(TreeNode),
    /// Whether this node is expanded
    expanded: bool = true,
    /// Whether this node is selected
    selected: bool = false,

    /// Create a new tree node
    pub fn init(label: []const u8, allocator: std.mem.Allocator) TreeNode {
        _ = allocator;
        return .{
            .label = label,
            .children = .empty,
            .expanded = true,
            .selected = false,
        };
    }

    /// Free resources
    pub fn deinit(self: *TreeNode, allocator: std.mem.Allocator) void {
        for (self.children.items) |*child| {
            child.deinit(allocator);
        }
        self.children.deinit(allocator);
    }
};

/// TreeView component for displaying hierarchical data
pub const TreeView = struct {
    allocator: std.mem.Allocator,
    /// Root nodes
    root: std.ArrayList(TreeNode),
    /// Currently selected node path
    selected_path: std.ArrayList(usize),
    /// Scroll offset
    scroll_offset: usize = 0,
    /// Whether the view is visible
    visible: bool = false,
    /// View width
    width: u32 = 30,
    /// View height
    height: u32 = 20,

    /// Initialize TreeView
    pub fn init(allocator: std.mem.Allocator) TreeView {
        return .{
            .allocator = allocator,
            .root = .empty,
            .selected_path = .empty,
            .scroll_offset = 0,
            .visible = false,
            .width = 30,
            .height = 20,
        };
    }

    /// Free resources
    pub fn deinit(self: *TreeView) void {
        for (self.root.items) |*node| {
            node.deinit(self.allocator);
        }
        self.root.deinit(self.allocator);
        self.selected_path.deinit(self.allocator);
    }

    /// Toggle visibility
    pub fn toggle(self: *TreeView) void {
        self.visible = !self.visible;
    }

    /// Set visibility
    pub fn setVisible(self: *TreeView, visible: bool) void {
        self.visible = visible;
    }

    /// Add a root node
    pub fn addRoot(self: *TreeView, label: []const u8) !void {
        const node = TreeNode.init(label, self.allocator);
        try self.root.append(self.allocator, node);
    }

    /// Add a child node to a parent
    pub fn addChild(self: *TreeView, parent_index: usize, label: []const u8) !void {
        if (parent_index < self.root.items.len) {
            const node = try TreeNode.init(label, self.allocator);
            try self.root.items[parent_index].children.append(self.allocator, node);
        }
    }

    /// Move selection up
    pub fn moveUp(self: *TreeView) void {
        if (self.selected_path.items.len > 0) {
            // Navigate up in the tree
            const last_idx = self.selected_path.items.len - 1;
            if (self.selected_path.items[last_idx] > 0) {
                self.selected_path.items[last_idx] -= 1;
            }
        } else if (self.root.items.len > 0) {
            self.selected_path.append(self.allocator, 0) catch {};
        }
    }

    /// Move selection down
    pub fn moveDown(self: *TreeView) void {
        if (self.selected_path.items.len > 0) {
            // Navigate down in the tree
            const last_idx = self.selected_path.items.len - 1;
            self.selected_path.items[last_idx] += 1;
        } else if (self.root.items.len > 0) {
            self.selected_path.append(self.allocator, 0) catch {};
        }
    }

    /// Toggle expand/collapse
    pub fn toggleExpand(self: *TreeView) void {
        if (self.selected_path.items.len > 0) {
            // Would need to navigate to the node and toggle
        }
    }

    /// Render the tree view
    pub fn render(self: *TreeView, start_x: u32, start_y: u32) void {
        if (!self.visible) return;

        const theme_current = theme.getTheme();

        // Draw border
        screen.writeStyled("┌", &theme.Style.fgColorScheme(theme_current.fg));
        for (0..self.width - 2) |_| {
            screen.writeStyled("─", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("┐", &theme.Style.fgColorScheme(theme_current.fg));

        // Title
        screen.moveCursor(start_y + 1, start_x);
        screen.writeStyled("│ Sessions ", &theme.Style.fgColorScheme(theme_current.primary));
        for (self.width - 12..self.width - 1) |_| {
            screen.writeStyled(" ", &theme.Style.fgColorScheme(theme_current.fg));
        }
        screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));

        // Draw content
        var y: u32 = start_y + 2;
        const visible_count = @min(self.root.items.len, self.height - 3);

        for (0..visible_count) |i| {
            screen.moveCursor(y, start_x);
            const is_selected = self.selected_path.items.len > 0 and
                self.selected_path.items[0] == i;

            const prefix = if (self.root.items[i].expanded) "▼ " else "▶ ";
            const label = if (self.root.items[i].label.len > self.width - 5)
                self.root.items[i].label[0..self.width - 5]
            else
                self.root.items[i].label;

            if (is_selected) {
                screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.primary));
                screen.writeStyled(prefix, &theme.Style.fgColorScheme(theme_current.primary));
                screen.writeStyled(label, &theme.Style.fgColorScheme(theme_current.primary));
            } else {
                screen.writeStyled("│", &theme.Style.fgColorScheme(theme_current.fg));
                screen.writeStyled(prefix, &theme.Style.fgColorScheme(theme_current.fg));
                screen.writeStyled(label, &theme.Style.fgColorScheme(theme_current.fg));
            }

            // Fill remaining space
            const used = 3 + label.len;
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
