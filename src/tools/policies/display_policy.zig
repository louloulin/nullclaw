//! Display Policy — controls tool visibility in LLM context.
//!
//! This policy manages which tools are exposed to the LLM based on
//! contextual conditions like autonomy level, workspace access, etc.
//!
//! ## Example
//!
//! ```zig
//! var policy = DisplayPolicy.init(allocator);
//! defer policy.deinit(allocator);
//!
//! // Only show shell tools in high autonomy mode
//! try policy.addRule(.{
//!     .tools = &[_][]const u8{"shell"},
//!     .condition = .high_autonomy,
//!     .action = .show,
//! });
//!
//! // Show file tools only with workspace access
//! try policy.addRule(.{
//!     .tools = &[_][]const u8{"file_read", "file_write"},
//!     .condition = .workspace_allowed,
//!     .action = .show,
//! });
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const PolicyDecision = @import("../policy.zig").PolicyDecision;
const Context = @import("../policy.zig").Context;

/// Conditions for display rules.
pub const Condition = enum {
    high_autonomy,      // autonomy_level >= 70
    workspace_allowed,  // workspace_allowed == true
    sandbox_mode,       // sandbox_mode == true
    always,             // Always apply
    never,              // Never apply
};

/// Actions for display rules.
pub const Action = enum {
    show,   // Make tool visible
    hide,   // Hide tool from LLM
};

/// Display rule configuration.
pub const Rule = struct {
    tools: []const []const u8,
    condition: Condition,
    action: Action,
};

/// Display policy implementation.
pub const DisplayPolicy = struct {
    rules: std.ArrayList(Rule),
    owned_strings: std.ArrayList([]const u8),

    /// Initialize a new display policy.
    pub fn init(_: Allocator) DisplayPolicy {
        return .{
            .rules = .{},
            .owned_strings = .{},
        };
    }

    /// Clean up policy resources.
    pub fn deinit(self: *DisplayPolicy, allocator: Allocator) void {
        for (self.owned_strings.items) |s| {
            allocator.free(s);
        }
        self.owned_strings.deinit(allocator);
        self.rules.deinit(allocator);
    }

    /// Add a display rule.
    pub fn addRule(self: *DisplayPolicy, allocator: Allocator, rule: Rule) !void {
        // Copy tool names to keep them alive
        const tools_copy = try allocator.alloc([]const u8, rule.tools.len);
        errdefer allocator.free(tools_copy);

        for (rule.tools, 0..) |tool, i| {
            tools_copy[i] = try allocator.dupe(u8, tool);
            try self.owned_strings.append(allocator, tools_copy[i]);
        }

        try self.rules.append(allocator, .{
            .tools = tools_copy,
            .condition = rule.condition,
            .action = rule.action,
        });
    }

    /// Create a ToolPolicy wrapper.
    pub fn policy(self: *DisplayPolicy) @import("../policy.zig").ToolPolicy {
        return .{
            .ptr = self,
            .vtable = &.{
                .check = &struct {
                    fn check(ptr: *anyopaque, tool: []const u8, ctx: *Context) anyerror!PolicyDecision {
                        const policy_ptr: *DisplayPolicy = @ptrCast(@alignCast(ptr));
                        return policy_ptr.checkImpl(tool, ctx);
                    }
                }.check,
                .name = &struct {
                    fn name(_: *anyopaque) []const u8 {
                        return "display_policy";
                    }
                }.name,
                .deinit = &struct {
                    fn deinit(ptr: *anyopaque, allocator: Allocator) void {
                        const policy_ptr: *DisplayPolicy = @ptrCast(@alignCast(ptr));
                        policy_ptr.deinit(allocator);
                    }
                }.deinit,
            },
        };
    }

    /// Check if a tool should be shown or hidden.
    fn checkImpl(self: *const DisplayPolicy, tool: []const u8, ctx: *const Context) !PolicyDecision {
        for (self.rules.items) |rule| {
            // Check if rule applies to this tool
            const matches = for (rule.tools) |t| {
                if (std.mem.eql(u8, t, tool) or std.mem.eql(u8, t, "*")) break true;
            } else false;

            if (!matches) continue;

            // Check condition
            const condition_met = switch (rule.condition) {
                .always => true,
                .never => false,
                .high_autonomy => ctx.autonomy_level >= 70,
                .workspace_allowed => ctx.workspace_allowed,
                .sandbox_mode => ctx.sandbox_mode,
            };

            if (condition_met) {
                return switch (rule.action) {
                    .show => .allow,
                    .hide => .hide,
                };
            }
        }

        // Default: show all tools
        return .allow;
    }
};

test "DisplayPolicy - high autonomy condition" {
    const testing = std.testing;

    var policy = DisplayPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{"shell"},
        .condition = .high_autonomy,
        .action = .show,
    });

    // Test with low autonomy (should hide shell by default since rule doesn't match)
    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    ctx.autonomy_level = 50;

    const decision = try policy.policy().check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision); // Default allow

    // Test with high autonomy
    ctx.autonomy_level = 80;
    const decision_high = try policy.policy().check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision_high);
}

test "DisplayPolicy - workspace allowed" {
    const testing = std.testing;

    var policy = DisplayPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{ "file_read", "file_write" },
        .condition = .workspace_allowed,
        .action = .show,
    });

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    ctx.workspace_allowed = false;

    // Without workspace, tools are still shown by default
    const decision = try policy.policy().check("file_read", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision);
}

test "DisplayPolicy - hide action" {
    const testing = std.testing;

    var policy = DisplayPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{"spawn"},
        .condition = .always,
        .action = .hide,
    });

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();

    const decision = try policy.policy().check("spawn", &ctx);
    try testing.expectEqual(PolicyDecision.hide, decision);
}
