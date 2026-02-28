//! TUI Agent Integration Module
//! Provides streaming callback and event handling for TUI rendering

const std = @import("std");
const Agent = @import("../agent/root.zig").Agent;
const ObserverEvent = @import("../observability.zig").ObserverEvent;

/// TUI Stream Callback Context
/// Connects Agent streaming to TUI rendering
pub const TuiStreamCallback = struct {
    allocator: std.mem.Allocator,
    /// Buffer for accumulating streaming tokens
    buffer: std.ArrayList(u8),
    /// Token count for current response
    token_count: u64 = 0,
    /// Whether we're currently in thinking mode
    is_thinking: bool = false,
    /// Current tool being executed (if any)
    current_tool: ?[]const u8 = null,
    /// Callback to update TUI (set by integration)
    on_token: ?*const fn (allocator: std.mem.Allocator, token: []const u8, is_thinking: bool) void = null,
    /// Callback for tool execution updates
    on_tool_start: ?*const fn (allocator: std.mem.Allocator, tool_name: []const u8) void = null,
    on_tool_end: ?*const fn (allocator: std.mem.Allocator, tool_name: []const u8, success: bool) void = null,

    /// Initialize the callback context
    pub fn init(allocator: std.mem.Allocator) !TuiStreamCallback {
        return .{
            .allocator = allocator,
            .buffer = std.ArrayList(u8).init(allocator),
        };
    }

    /// Free allocated memory
    pub fn deinit(self: *TuiStreamCallback) void {
        self.buffer.deinit();
    }

    /// Handle streaming token
    pub fn onToken(self: *TuiStreamCallback, token: []const u8, is_thinking: bool) void {
        // Accumulate tokens
        self.buffer.appendSlice(token) catch return;
        self.token_count += 1;
        self.is_thinking = is_thinking;

        // Notify TUI if callback set
        if (self.on_token) |callback| {
            callback(self.allocator, token, is_thinking);
        }
    }

    /// Handle tool execution start
    pub fn onToolStart(self: *TuiStreamCallback, tool_name: []const u8) void {
        self.current_tool = tool_name;
        if (self.on_tool_start) |callback| {
            callback(self.allocator, tool_name);
        }
    }

    /// Handle tool execution end
    pub fn onToolEnd(self: *TuiStreamCallback, tool_name: []const u8, success: bool) void {
        self.current_tool = null;
        if (self.on_tool_end) |callback| {
            callback(self.allocator, tool_name, success);
        }
    }

    /// Get accumulated text
    pub fn getText(self: *TuiStreamCallback) []const u8 {
        return self.buffer.items;
    }

    /// Reset for next response
    pub fn reset(self: *TuiStreamCallback) void {
        self.buffer.clearRetainingCapacity();
        self.token_count = 0;
        self.is_thinking = false;
        self.current_tool = null;
    }
};

/// Convert ObserverEvent to TUI update
pub fn handleObserverEvent(
    event: *const ObserverEvent,
    token_count: *u64,
    current_tool: *?[]const u8,
) void {
    switch (event.*) {
        .message_update => |msg| {
            // Update token count from streaming
            token_count.* += 1;
        },
        .tool_execution_start => |tool| {
            current_tool.* = tool.tool_name;
        },
        .tool_execution_end => |tool| {
            _ = tool;
            current_tool.* = null;
        },
        .llm_response => |resp| {
            // Final token count after response complete
            _ = resp;
        },
        else => {},
    }
}
