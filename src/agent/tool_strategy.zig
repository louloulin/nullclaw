//! Tool Strategy System — tool policy pipeline and permission management.
//!
//! This module provides a layered policy system for tool execution, including
//! visibility policies, permission checks, and sandbox restrictions.

const std = @import("std");

// ═══════════════════════════════════════════════════════════════════════════
// Tool Visibility Policy
// ═══════════════════════════════════════════════════════════════════════════

/// Tool visibility policy — controls which tools are visible to the agent.
pub const ToolVisibilityPolicy = struct {
    /// Set of visible tool names
    visible_tools: std.StringHashMap(void),
    /// Set of hidden tool names
    hidden_tools: std.StringHashMap(void),
    /// Whether to show hidden tools as unavailable (vs completely invisible)
    show_hidden_as_unavailable: bool = true,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .visible_tools = std.StringHashMap(void).init(allocator),
            .hidden_tools = std.StringHashMap(void).init(allocator),
        };
    }

    pub fn deinit(policy: *Self) void {
        const allocator = policy.visible_tools.allocator;
        // Free visible_tools keys
        var iter = policy.visible_tools.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        policy.visible_tools.deinit();
        // Free hidden_tools keys
        var iter2 = policy.hidden_tools.iterator();
        while (iter2.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        policy.hidden_tools.deinit();
    }

    /// Make a tool visible.
    pub fn showTool(policy: *Self, tool_name: []const u8) !void {
        const allocator = policy.visible_tools.allocator;
        const key = try allocator.dupe(u8, tool_name);
        try policy.visible_tools.put(key, {});
        // Remove from hidden if present - fetchRemove gives us ownership of the key
        if (policy.hidden_tools.fetchRemove(tool_name)) |kv| {
            allocator.free(kv.key); // Free the key allocated by hidden_tools
        }
    }

    /// Make a tool hidden.
    pub fn hideTool(policy: *Self, tool_name: []const u8) !void {
        const allocator = policy.hidden_tools.allocator;
        const key = try allocator.dupe(u8, tool_name);
        try policy.hidden_tools.put(key, {});
        // Remove from visible if present - fetchRemove gives us ownership of the key
        if (policy.visible_tools.fetchRemove(tool_name)) |kv| {
            allocator.free(kv.key); // Free the key allocated by visible_tools
        }
    }

    /// Check if a tool is visible.
    pub fn isToolVisible(policy: *const Self, tool_name: []const u8) bool {
        // If explicit visible list is set, only those are visible
        if (policy.visible_tools.count() > 0) {
            return policy.visible_tools.contains(tool_name);
        }
        // Otherwise, if in hidden list, not visible
        return !policy.hidden_tools.contains(tool_name);
    }

    /// Check if a tool is hidden.
    pub fn isToolHidden(policy: *const Self, tool_name: []const u8) bool {
        return !policy.isToolVisible(tool_name);
    }

    /// Get visibility status for a tool.
    pub fn getToolVisibility(policy: *const Self, tool_name: []const u8) ToolVisibility {
        if (policy.isToolVisible(tool_name)) {
            return .visible;
        }
        if (policy.show_hidden_as_unavailable) {
            return .unavailable;
        }
        return .hidden;
    }
};

/// Tool visibility status.
pub const ToolVisibility = enum {
    visible,
    hidden,
    unavailable,
};

// ═══════════════════════════════════════════════════════════════════════════
// Tool Permission Policy
// ═══════════════════════════════════════════════════════════════════════════

/// Permission level for tool execution.
pub const PermissionLevel = enum(u8) {
    /// Tool cannot be executed
    none = 0,
    /// Tool can only be listed (not executed)
    read = 1,
    /// Tool can be executed with restrictions
    restricted = 2,
    /// Tool can be executed freely
    full = 3,
};

/// Tool permission entry.
pub const ToolPermission = struct {
    tool_name: []const u8,
    level: PermissionLevel,
    /// Optional reason for restriction
    reason: ?[]const u8 = null,
};

/// Tool permission policy — controls execution permissions.
pub const ToolPermissionPolicy = struct {
    /// Map of tool name -> permission level
    permissions: std.StringHashMap(PermissionLevel),
    /// Default permission for unknown tools
    default_level: PermissionLevel = .full,
    /// Map of tool name -> restriction reason
    reasons: std.StringHashMap([]const u8),

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .permissions = std.StringHashMap(PermissionLevel).init(allocator),
            .default_level = .full,
            .reasons = std.StringHashMap([]const u8).init(allocator),
        };
    }

    pub fn deinit(policy: *Self) void {
        const allocator = policy.permissions.allocator;
        var iter = policy.permissions.iterator();
        while (iter.next()) |entry| {
            allocator.free(entry.key_ptr.*);
        }
        policy.permissions.deinit();

        var iter2 = policy.reasons.iterator();
        while (iter2.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        policy.reasons.deinit();
    }

    /// Set permission for a specific tool.
    pub fn setPermission(policy: *Self, tool_name: []const u8, level: PermissionLevel) !void {
        const allocator = policy.permissions.allocator;
        // If already exists, free the old key
        if (policy.permissions.fetchRemove(tool_name)) |kv| {
            allocator.free(kv.key);
        }
        const key = try allocator.dupe(u8, tool_name);
        try policy.permissions.put(key, level);
    }

    /// Get permission for a tool.
    pub fn getPermission(policy: *const Self, tool_name: []const u8) PermissionLevel {
        return policy.permissions.get(tool_name) orelse policy.default_level;
    }

    /// Check if tool can be executed (at least restricted level).
    pub fn canExecute(policy: *const Self, tool_name: []const u8) bool {
        const level = policy.getPermission(tool_name);
        return @intFromEnum(level) >= @intFromEnum(PermissionLevel.restricted);
    }

    /// Check if tool can be listed (at least read level).
    pub fn canList(policy: *const Self, tool_name: []const u8) bool {
        const level = policy.getPermission(tool_name);
        return @intFromEnum(level) >= @intFromEnum(PermissionLevel.read);
    }

    /// Set reason for restriction.
    pub fn setRestrictionReason(policy: *Self, tool_name: []const u8, reason: []const u8) !void {
        const key = try policy.reasons.allocator.dupe(u8, tool_name);
        const value = try policy.reasons.allocator.dupe(u8, reason);
        try policy.reasons.put(key, value);
    }

    /// Get restriction reason.
    pub fn getRestrictionReason(policy: *const Self, tool_name: []const u8) ?[]const u8 {
        return policy.reasons.get(tool_name);
    }

    /// Revoke all permissions (set to none).
    pub fn revokeAll(policy: *Self) void {
        var iter = policy.permissions.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.* = .none;
        }
    }

    /// Grant full permissions to all tools.
    pub fn grantAll(policy: *Self) void {
        policy.default_level = .full;
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Tool Policy Pipeline
// ═══════════════════════════════════════════════════════════════════════════

/// Policy evaluation result.
pub const PolicyResult = struct {
    allowed: bool,
    reason: ?[]const u8 = null,
};

/// Tool policy pipeline — chains multiple policies together.
pub const ToolPolicyPipeline = struct {
    allocator: std.mem.Allocator,
    /// Visibility policy
    visibility: ToolVisibilityPolicy,
    /// Permission policy
    permission: ToolPermissionPolicy,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .visibility = ToolVisibilityPolicy.init(allocator),
            .permission = ToolPermissionPolicy.init(allocator),
        };
    }

    pub fn deinit(pipeline: *Self) void {
        pipeline.visibility.deinit();
        pipeline.permission.deinit();
    }

    /// Evaluate all policies for a tool.
    pub fn evaluate(pipeline: *const Self, tool_name: []const u8) PolicyResult {
        // First check visibility
        const visibility = pipeline.visibility.getToolVisibility(tool_name);
        switch (visibility) {
            .hidden => {
                return PolicyResult{
                    .allowed = false,
                    .reason = "Tool is hidden by policy",
                };
            },
            .unavailable => {
                return PolicyResult{
                    .allowed = false,
                    .reason = "Tool is unavailable",
                };
            },
            .visible => {},
        }

        // Then check permission
        if (!pipeline.permission.canExecute(tool_name)) {
            const reason = pipeline.permission.getRestrictionReason(tool_name);
            return PolicyResult{
                .allowed = false,
                .reason = reason orelse "Permission denied",
            };
        }

        return PolicyResult{
            .allowed = true,
            .reason = null,
        };
    }

    /// Check if tool can be listed.
    pub fn canListTool(pipeline: *const Self, tool_name: []const u8) bool {
        // Check visibility first
        const visibility = pipeline.visibility.getToolVisibility(tool_name);
        if (visibility == .hidden or visibility == .unavailable) return false;

        // Then check permission
        return pipeline.permission.canList(tool_name);
    }

    /// Check if tool can be executed.
    pub fn canExecuteTool(pipeline: *const Self, tool_name: []const u8) bool {
        return pipeline.evaluate(tool_name).allowed;
    }

    /// Hide a tool completely.
    pub fn hideTool(pipeline: *Self, tool_name: []const u8) !void {
        try pipeline.visibility.hideTool(tool_name);
    }

    /// Show a tool.
    pub fn showTool(pipeline: *Self, tool_name: []const u8) !void {
        try pipeline.visibility.showTool(tool_name);
    }

    /// Restrict a tool (require approval or block).
    pub fn restrictTool(pipeline: *Self, tool_name: []const u8, reason: []const u8) !void {
        try pipeline.permission.setPermission(tool_name, .restricted);
        try pipeline.permission.setRestrictionReason(tool_name, reason);
    }

    /// Block a tool completely.
    pub fn blockTool(pipeline: *Self, tool_name: []const u8, reason: []const u8) !void {
        try pipeline.permission.setPermission(tool_name, .none);
        try pipeline.permission.setRestrictionReason(tool_name, reason);
    }

    /// Allow a tool (full permissions).
    pub fn allowTool(pipeline: *Self, tool_name: []const u8) !void {
        try pipeline.permission.setPermission(tool_name, .full);
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Predefined Policies
// ═══════════════════════════════════════════════════════════════════════════

/// Create a strict policy (minimal tools visible).
pub fn createStrictPolicy(allocator: std.mem.Allocator) !ToolPolicyPipeline {
    var pipeline = ToolPolicyPipeline.init(allocator);
    errdefer pipeline.deinit();

    // Hide dangerous tools by default in strict mode
    try pipeline.hideTool("shell");
    try pipeline.hideTool("spawn");
    try pipeline.hideTool("file_write");
    try pipeline.hideTool("file_edit");
    try pipeline.hideTool("file_delete");
    try pipeline.hideTool("http_request");
    try pipeline.hideTool("web_fetch");

    // Restrict remaining tools
    try pipeline.restrictTool("file_read", "Limited in strict mode");

    return pipeline;
}

/// Create a permissive policy (all tools allowed).
pub fn createPermissivePolicy(allocator: std.mem.Allocator) !ToolPolicyPipeline {
    var pipeline = ToolPolicyPipeline.init(allocator);
    errdefer pipeline.deinit();

    // Grant full permissions to all
    pipeline.permission.grantAll();

    return pipeline;
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "ToolVisibilityPolicy init" {
    const allocator = std.testing.allocator;
    var policy = ToolVisibilityPolicy.init(allocator);
    defer policy.deinit();

    try std.testing.expect(policy.isToolVisible("any_tool"));
}

test "ToolVisibilityPolicy hideTool" {
    const allocator = std.testing.allocator;
    var policy = ToolVisibilityPolicy.init(allocator);
    defer policy.deinit();

    try policy.hideTool("secret");
    try std.testing.expect(!policy.isToolVisible("secret"));
}

test "ToolVisibilityPolicy showTool" {
    const allocator = std.testing.allocator;
    var policy = ToolVisibilityPolicy.init(allocator);
    defer policy.deinit();

    try policy.hideTool("test");
    try policy.showTool("test");
    try std.testing.expect(policy.isToolVisible("test"));
}

test "ToolVisibilityPolicy explicit visible list" {
    const allocator = std.testing.allocator;
    var policy = ToolVisibilityPolicy.init(allocator);
    defer policy.deinit();

    try policy.showTool("allowed1");
    try policy.showTool("allowed2");

    try std.testing.expect(policy.isToolVisible("allowed1"));
    try std.testing.expect(policy.isToolVisible("allowed2"));
    try std.testing.expect(!policy.isToolVisible("other"));
}

test "ToolPermissionPolicy init default full" {
    const allocator = std.testing.allocator;
    var policy = ToolPermissionPolicy.init(allocator);
    defer policy.deinit();

    try std.testing.expect(policy.getPermission("any_tool") == .full);
}

test "ToolPermissionPolicy setPermission" {
    const allocator = std.testing.allocator;
    var policy = ToolPermissionPolicy.init(allocator);
    defer policy.deinit();

    try policy.setPermission("dangerous", .restricted);
    try std.testing.expect(policy.getPermission("dangerous") == .restricted);
}

test "ToolPermissionPolicy canExecute" {
    const allocator = std.testing.allocator;
    var policy = ToolPermissionPolicy.init(allocator);
    defer policy.deinit();

    try policy.setPermission("dangerous", .none);
    try std.testing.expect(!policy.canExecute("dangerous"));
    try std.testing.expect(policy.canExecute("safe"));
}

test "ToolPermissionPolicy restriction reason" {
    const allocator = std.testing.allocator;
    var policy = ToolPermissionPolicy.init(allocator);
    defer policy.deinit();

    try policy.setRestrictionReason("tool", "Requires approval");
    const reason = policy.getRestrictionReason("tool");
    try std.testing.expect(reason != null);
    try std.testing.expectEqualStrings("Requires approval", reason.?);
}

test "ToolPolicyPipeline evaluate allowed" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    const result = pipeline.evaluate("any_tool");
    try std.testing.expect(result.allowed);
}

test "ToolPolicyPipeline evaluate hidden" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    try pipeline.hideTool("hidden_tool");
    const result = pipeline.evaluate("hidden_tool");
    try std.testing.expect(!result.allowed);
    try std.testing.expect(result.reason != null);
}

test "ToolPolicyPipeline evaluate blocked" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    try pipeline.blockTool("blocked", "Security policy");
    const result = pipeline.evaluate("blocked");
    try std.testing.expect(!result.allowed);
    try std.testing.expectEqualStrings("Security policy", result.reason.?);
}

test "ToolPolicyPipeline hideTool" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    try pipeline.hideTool("secret");
    try std.testing.expect(!pipeline.canExecuteTool("secret"));
    try std.testing.expect(!pipeline.canListTool("secret"));
}

test "ToolPolicyPipeline restrictTool" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    try pipeline.restrictTool("restricted", "Needs approval");
    try std.testing.expect(pipeline.canExecuteTool("restricted"));
}

test "ToolPolicyPipeline canListTool hidden" {
    const allocator = std.testing.allocator;
    var pipeline = ToolPolicyPipeline.init(allocator);
    defer pipeline.deinit();

    try pipeline.hideTool("secret");
    try std.testing.expect(!pipeline.canListTool("secret"));
}

test "createStrictPolicy hides dangerous tools" {
    const allocator = std.testing.allocator;
    var pipeline = try createStrictPolicy(allocator);
    defer pipeline.deinit();

    try std.testing.expect(!pipeline.canExecuteTool("shell"));
    try std.testing.expect(!pipeline.canExecuteTool("spawn"));
}

test "createPermissivePolicy allows all" {
    const allocator = std.testing.allocator;
    var pipeline = try createPermissivePolicy(allocator);
    defer pipeline.deinit();

    try std.testing.expect(pipeline.canExecuteTool("shell"));
    try std.testing.expect(pipeline.canExecuteTool("any_tool"));
}
