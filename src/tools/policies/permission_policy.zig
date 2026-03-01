//! Permission Policy — fine-grained allowlist/denylist control.
//!
//! This policy provides user-based access control with allowlist and denylist
//! capabilities, supporting wildcard user matching ("*" for all users).
//!
//! ## Example
//!
//! ```zig
//! var policy = PermissionPolicy.init(allocator);
//! defer policy.deinit(allocator);
//!
//! // Allow all users to use safe tools
//! try policy.addAllow("*", "file_read");
//! try policy.addAllow("*", "web_search");
//!
//! // Deny untrusted users from dangerous tools
//! try policy.addDeny("untrusted", "shell");
//! try policy.addDeny("untrusted", "spawn");
//!
//! // Hide admin tools from regular users
//! try policy.addHide("regular", "admin_panel");
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const PolicyDecision = @import("../policy.zig").PolicyDecision;
const Context = @import("../policy.zig").Context;

/// Permission entry type.
pub const EntryType = enum {
    allow,
    deny,
    hide,
};

/// Permission rule.
pub const Rule = struct {
    user: []const u8,
    tool: []const u8,
    entry_type: EntryType,
};

/// Permission policy implementation.
pub const PermissionPolicy = struct {
    rules: std.ArrayList(Rule),
    owned_strings: std.ArrayList([]const u8),
    allocator: Allocator,

    /// Initialize a new permission policy.
    pub fn init(allocator: Allocator) PermissionPolicy {
        return .{
            .rules = .{},
            .owned_strings = .{},
            .allocator = allocator,
        };
    }

    /// Clean up policy resources.
    pub fn deinit(self: *PermissionPolicy, allocator: Allocator) void {
        for (self.owned_strings.items) |s| {
            allocator.free(s);
        }
        self.owned_strings.deinit(allocator);
        self.rules.deinit(allocator);
    }

    /// Add an allow rule.
    pub fn addAllow(self: *PermissionPolicy, user: []const u8, tool: []const u8) !void {
        try self.addRule(user, tool, .allow);
    }

    /// Add a deny rule.
    pub fn addDeny(self: *PermissionPolicy, user: []const u8, tool: []const u8) !void {
        try self.addRule(user, tool, .deny);
    }

    /// Add a hide rule.
    pub fn addHide(self: *PermissionPolicy, user: []const u8, tool: []const u8) !void {
        try self.addRule(user, tool, .hide);
    }

    /// Add a permission rule.
    fn addRule(self: *PermissionPolicy, user: []const u8, tool: []const u8, entry_type: EntryType) !void {
        const user_copy = try self.allocator.dupe(u8, user);
        errdefer self.allocator.free(user_copy);
        try self.owned_strings.append(self.allocator, user_copy);

        const tool_copy = try self.allocator.dupe(u8, tool);
        errdefer self.allocator.free(tool_copy);
        try self.owned_strings.append(self.allocator, tool_copy);

        try self.rules.append(self.allocator, .{
            .user = user_copy,
            .tool = tool_copy,
            .entry_type = entry_type,
        });
    }

    /// Create a ToolPolicy wrapper.
    pub fn policy(self: *PermissionPolicy) @import("../policy.zig").ToolPolicy {
        return .{
            .ptr = self,
            .vtable = &.{
                .check = &struct {
                    fn check(ptr: *anyopaque, tool: []const u8, ctx: *Context) anyerror!PolicyDecision {
                        const policy_ptr: *PermissionPolicy = @ptrCast(@alignCast(ptr));
                        return policy_ptr.checkImpl(tool, ctx);
                    }
                }.check,
                .name = &struct {
                    fn name(_: *anyopaque) []const u8 {
                        return "permission_policy";
                    }
                }.name,
                .deinit = &struct {
                    fn deinit(ptr: *anyopaque, allocator: Allocator) void {
                        const policy_ptr: *PermissionPolicy = @ptrCast(@alignCast(ptr));
                        policy_ptr.deinit(allocator);
                    }
                }.deinit,
            },
        };
    }

    /// Check if a tool should be allowed/denied/hidden.
    fn checkImpl(self: *const PermissionPolicy, tool: []const u8, ctx: *const Context) !PolicyDecision {
        const user = ctx.user_id orelse "anonymous";

        var decision = PolicyDecision.allow;

        for (self.rules.items) |rule| {
            // Check if rule matches user and tool
            const user_match = std.mem.eql(u8, rule.user, user) or std.mem.eql(u8, rule.user, "*");
            const tool_match = std.mem.eql(u8, rule.tool, tool) or std.mem.eql(u8, rule.tool, "*");

            if (user_match and tool_match) {
                decision = decision.combine(switch (rule.entry_type) {
                    .allow => .allow,
                    .deny => .deny,
                    .hide => .hide,
                });
            }
        }

        return decision;
    }
};

test "PermissionPolicy - allow all users" {
    const testing = std.testing;

    var policy = PermissionPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addAllow("*", "file_read");

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();

    const decision = try policy.policy().check("file_read", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision);
}

test "PermissionPolicy - deny specific user" {
    const testing = std.testing;

    var policy = PermissionPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addDeny("untrusted", "shell");

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    const user = try testing.allocator.dupe(u8, "untrusted");
    ctx.user_id = user;

    const decision = try policy.policy().check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.deny, decision);
}

test "PermissionPolicy - wildcard tool" {
    const testing = std.testing;

    var policy = PermissionPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addDeny("guest", "*");

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    const user = try testing.allocator.dupe(u8, "guest");
    ctx.user_id = user;

    const decision1 = try policy.policy().check("shell", &ctx);
    const decision2 = try policy.policy().check("file_read", &ctx);

    try testing.expectEqual(PolicyDecision.deny, decision1);
    try testing.expectEqual(PolicyDecision.deny, decision2);
}

test "PermissionPolicy - hide tool" {
    const testing = std.testing;

    var policy = PermissionPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addHide("regular", "admin_panel");

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    const user = try testing.allocator.dupe(u8, "regular");
    ctx.user_id = user;

    const decision = try policy.policy().check("admin_panel", &ctx);
    try testing.expectEqual(PolicyDecision.hide, decision);
}

test "PermissionPolicy - combine rules" {
    const testing = std.testing;

    var policy = PermissionPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    // Allow all users to use file_read
    try policy.addAllow("*", "file_read");

    // But hide it from guest users
    try policy.addHide("guest", "file_read");

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    const user = try testing.allocator.dupe(u8, "guest");
    // Note: user will be freed by ctx.deinit()
    ctx.user_id = user;

    // Hide is more restrictive than allow
    const decision = try policy.policy().check("file_read", &ctx);
    try testing.expectEqual(PolicyDecision.hide, decision);
}
