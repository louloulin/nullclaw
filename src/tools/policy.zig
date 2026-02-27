//! Tool Policy System — fine-grained access control for LLM tools.
//!
//! This module provides a policy-based security layer for tool execution,
//! allowing fine-grained control over which tools are visible, executable,
//! and how their parameters can be modified.
//!
//! ## Architecture
//!
//! The policy system uses a pipeline pattern:
//! 1. Multiple policies are registered in a ToolPolicyPipeline
//! 2. Each policy implements the ToolPolicy trait
//! 3. When checking tool access, all policies are evaluated in order
//! 4. The final decision is based on the most restrictive policy result
//!
//! ## Policy Types
//!
//! - **DisplayPolicy**: Controls tool visibility in LLM context
//! - **SandboxPolicy**: Restricts tools in sandboxed environments
//! - **PermissionPolicy**: Fine-grained allowlist/denylist control
//!
//! ## Example
//!
//! ```zig
//! const policy = @import("tools/policy");
//!
//! // Create pipeline with policies
//! var pipeline = policy.ToolPolicyPipeline.init(allocator);
//! defer pipeline.deinit(allocator);
//!
//! // Add policies
//! try pipeline.addPolicy(&display_policy);
//! try pipeline.addPolicy(&permission_policy);
//!
//! // Check tool access
//! var ctx = policy.Context.init(allocator);
//! defer ctx.deinit();
//! ctx.sandbox_mode = true;
//! ctx.user_id = "user123";
//!
//! const decision = try pipeline.check("shell", &ctx);
//! if (decision == .allow) {
//!     // Tool can be executed
//! }
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Policy decision result.
///
/// Ordered from most permissive to most restrictive:
/// - allow: Tool can be executed
/// - deny: Tool cannot be executed
/// - hide: Tool is hidden from LLM context
/// - modify: Tool parameters should be modified
pub const PolicyDecision = enum {
    allow,
    deny,
    hide,
    modify,

    /// Combine two decisions, returning the more restrictive one.
    pub fn combine(self: PolicyDecision, other: PolicyDecision) PolicyDecision {
        // Order matters: hide < deny < modify < allow (most to least restrictive)
        const order = [_]PolicyDecision{ .hide, .deny, .modify, .allow };
        const self_idx = std.mem.indexOfScalar(PolicyDecision, &order, self) orelse 3;
        const other_idx = std.mem.indexOfScalar(PolicyDecision, &order, other) orelse 3;
        return order[@min(self_idx, other_idx)];
    }
};

/// Policy evaluation context.
///
/// Provides contextual information for policy decisions.
pub const Context = struct {
    allocator: Allocator,
    user_id: ?[]const u8 = null,
    sandbox_mode: bool = false,
    autonomy_level: u8 = 50, // 0-100
    workspace_allowed: bool = false,
    metadata: std.StringHashMap([]const u8),

    /// Initialize a new policy context.
    pub fn init(allocator: Allocator) Context {
        return .{
            .allocator = allocator,
            .metadata = std.StringHashMap([]const u8).init(allocator),
        };
    }

    /// Clean up context resources.
    pub fn deinit(self: *Context) void {
        var iter = self.metadata.iterator();
        while (iter.next()) |entry| {
            self.allocator.free(entry.value_ptr.*);
        }
        self.metadata.deinit();
        if (self.user_id) |uid| {
            self.allocator.free(uid);
        }
    }

    /// Set a metadata key-value pair.
    pub fn setMetadata(self: *Context, key: []const u8, value: []const u8) !void {
        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);

        if (try self.metadata.fetchPut(key_copy, value_copy)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
    }

    /// Get a metadata value.
    pub fn getMetadata(self: *const Context, key: []const u8) ?[]const u8 {
        return self.metadata.get(key);
    }
};

/// Tool policy trait.
///
/// All policies must implement this interface.
pub const ToolPolicy = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        check: *const fn (ptr: *anyopaque, tool: []const u8, ctx: *Context) anyerror!PolicyDecision,
        name: *const fn (ptr: *anyopaque) []const u8,
        deinit: *const fn (ptr: *anyopaque, allocator: Allocator) void,
    };

    /// Check if a tool should be allowed/hidden/denied/modified.
    pub fn check(self: ToolPolicy, tool: []const u8, ctx: *Context) !PolicyDecision {
        return self.vtable.check(self.ptr, tool, ctx);
    }

    /// Get the policy name.
    pub fn name(self: ToolPolicy) []const u8 {
        return self.vtable.name(self.ptr);
    }

    /// Clean up policy resources.
    pub fn deinit(self: ToolPolicy, allocator: Allocator) void {
        self.vtable.deinit(self.ptr, allocator);
    }
};

/// Policy pipeline that evaluates multiple policies.
///
/// Policies are evaluated in order, and the most restrictive
/// decision is returned.
pub const ToolPolicyPipeline = struct {
    policies: std.ArrayList(ToolPolicy),
    allocator: Allocator,

    /// Initialize an empty policy pipeline.
    pub fn init(allocator: Allocator) ToolPolicyPipeline {
        return .{
            .policies = .{},
            .allocator = allocator,
        };
    }

    /// Clean up pipeline resources.
    pub fn deinit(self: *ToolPolicyPipeline, allocator: Allocator) void {
        for (self.policies.items) |policy| {
            policy.deinit(allocator);
        }
        self.policies.deinit(allocator);
    }

    /// Add a policy to the pipeline.
    pub fn addPolicy(self: *ToolPolicyPipeline, policy: ToolPolicy) !void {
        try self.policies.append(self.allocator, policy);
    }

    /// Check if a tool should be allowed/hidden/denied/modified.
    ///
    /// Evaluates all policies in order and returns the most restrictive decision.
    pub fn check(self: *ToolPolicyPipeline, tool: []const u8, ctx: *Context) !PolicyDecision {
        if (self.policies.items.len == 0) {
            // No policies = allow everything
            return .allow;
        }

        var final_decision = PolicyDecision.allow;

        for (self.policies.items) |policy| {
            const decision = try policy.check(tool, ctx);
            final_decision = final_decision.combine(decision);

            // Early exit on deny or hide (most restrictive)
            if (final_decision == .deny or final_decision == .hide) {
                return final_decision;
            }
        }

        return final_decision;
    }

    /// Filter a list of tools based on policy decisions.
    ///
    /// Returns a list of tools that should be visible to the LLM.
    pub fn filterTools(
        self: *ToolPolicyPipeline,
        allocator: Allocator,
        tools: []const []const u8,
        ctx: *Context,
    ) ![][]const u8 {
        var filtered: std.ArrayList([]const u8) = .{};

        for (tools) |tool| {
            const decision = try self.check(tool, ctx);
            if (decision != .hide) {
                const tool_copy = try allocator.dupe(u8, tool);
                try filtered.append(allocator, tool_copy);
            }
        }

        return filtered.toOwnedSlice(allocator);
    }
};

// Re-export sub-policies
pub const display_policy = @import("policies/display_policy.zig");
pub const sandbox_policy = @import("policies/sandbox_policy.zig");
pub const permission_policy = @import("policies/permission_policy.zig");

// Re-export policy types
pub const DisplayPolicy = display_policy.DisplayPolicy;
pub const SandboxPolicy = sandbox_policy.SandboxPolicy;
pub const PermissionPolicy = permission_policy.PermissionPolicy;

test "PolicyDecision.combine" {
    const testing = std.testing;

    try testing.expectEqual(PolicyDecision.hide, PolicyDecision.hide.combine(.allow));
    try testing.expectEqual(PolicyDecision.hide, PolicyDecision.allow.combine(.hide));
    try testing.expectEqual(PolicyDecision.deny, PolicyDecision.allow.combine(.deny));
    try testing.expectEqual(PolicyDecision.deny, PolicyDecision.modify.combine(.deny));
    try testing.expectEqual(PolicyDecision.modify, PolicyDecision.modify.combine(.allow));
    try testing.expectEqual(PolicyDecision.allow, PolicyDecision.allow.combine(.allow));
}

test "ToolPolicyPipeline - empty pipeline allows all" {
    const testing = std.testing;

    var pipeline = ToolPolicyPipeline.init(testing.allocator);
    defer pipeline.deinit(testing.allocator);

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();

    const decision = try pipeline.check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision);
}

test "ToolPolicyPipeline - combine policies" {
    const testing = std.testing;

    var pipeline = ToolPolicyPipeline.init(testing.allocator);
    defer pipeline.deinit(testing.allocator);

    // Add a policy that denies shell
    var perm = PermissionPolicy.init(testing.allocator);
    try perm.addDeny("*", "shell");

    try pipeline.addPolicy(perm.policy());

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();

    const decision = try pipeline.check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.deny, decision);
}

test "ToolPolicyPipeline - filter tools" {
    const testing = std.testing;

    var pipeline = ToolPolicyPipeline.init(testing.allocator);
    defer pipeline.deinit(testing.allocator);

    // Hide shell tool
    var perm = PermissionPolicy.init(testing.allocator);
    try perm.addHide("*", "shell");

    try pipeline.addPolicy(perm.policy());

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();

    const tools = &[_][]const u8{ "file_read", "shell", "file_write" };
    const filtered = try pipeline.filterTools(testing.allocator, tools, &ctx);
    defer {
        for (filtered) |t| testing.allocator.free(t);
        testing.allocator.free(filtered);
    }

    try testing.expectEqual(@as(usize, 2), filtered.len);
    try testing.expectEqualStrings("file_read", filtered[0]);
    try testing.expectEqualStrings("file_write", filtered[1]);
}
