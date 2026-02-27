//! Sandbox Policy — restricts tools in sandboxed environments.
//!
//! This policy enforces security boundaries when running in sandbox mode,
//! blocking dangerous tools like shell, spawn, and file write operations.
//!
//! ## Example
//!
//! ```zig
//! var policy = SandboxPolicy.init(allocator);
//! defer policy.deinit(allocator);
//!
//! // Block dangerous tools in strict sandbox mode
//! try policy.addRule(.{
//!     .tools = &[_][]const u8{"shell", "spawn", "file_write"},
//!     .sandbox_mode = .strict,
//!     .action = .block,
//! });
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const PolicyDecision = @import("../policy.zig").PolicyDecision;
const Context = @import("../policy.zig").Context;

/// Sandbox security levels.
pub const SandboxMode = enum {
    disabled,   // No sandboxing
    permissive, // Allow most tools
    strict,     // Block dangerous tools
};

/// Sandbox rule configuration.
pub const Rule = struct {
    tools: []const []const u8,
    sandbox_mode: SandboxMode,
    action: Action,
};

/// Actions for sandbox rules.
pub const Action = enum {
    block,  // Deny tool execution
    allow,  // Allow tool execution
};

/// Sandbox policy implementation.
pub const SandboxPolicy = struct {
    rules: std.ArrayList(Rule),
    owned_strings: std.ArrayList([]const u8),

    /// Initialize a new sandbox policy.
    pub fn init(_: Allocator) SandboxPolicy {
        return .{
            .rules = .{},
            .owned_strings = .{},
        };
    }

    /// Clean up policy resources.
    pub fn deinit(self: *SandboxPolicy, allocator: Allocator) void {
        for (self.owned_strings.items) |s| {
            allocator.free(s);
        }
        self.owned_strings.deinit(allocator);
        self.rules.deinit(allocator);
    }

    /// Add a sandbox rule.
    pub fn addRule(self: *SandboxPolicy, allocator: Allocator, rule: Rule) !void {
        // Copy tool names to keep them alive
        const tools_copy = try allocator.alloc([]const u8, rule.tools.len);
        errdefer allocator.free(tools_copy);

        for (rule.tools, 0..) |tool, i| {
            tools_copy[i] = try allocator.dupe(u8, tool);
            try self.owned_strings.append(allocator, tools_copy[i]);
        }

        try self.rules.append(allocator, .{
            .tools = tools_copy,
            .sandbox_mode = rule.sandbox_mode,
            .action = rule.action,
        });
    }

    /// Create a ToolPolicy wrapper.
    pub fn policy(self: *SandboxPolicy) @import("../policy.zig").ToolPolicy {
        return .{
            .ptr = self,
            .vtable = &.{
                .check = &struct {
                    fn check(ptr: *anyopaque, tool: []const u8, ctx: *Context) anyerror!PolicyDecision {
                        const policy_ptr: *SandboxPolicy = @ptrCast(@alignCast(ptr));
                        return policy_ptr.checkImpl(tool, ctx);
                    }
                }.check,
                .name = &struct {
                    fn name(_: *anyopaque) []const u8 {
                        return "sandbox_policy";
                    }
                }.name,
                .deinit = &struct {
                    fn deinit(ptr: *anyopaque, allocator: Allocator) void {
                        const policy_ptr: *SandboxPolicy = @ptrCast(@alignCast(ptr));
                        policy_ptr.deinit(allocator);
                    }
                }.deinit,
            },
        };
    }

    /// Check if a tool should be allowed or blocked based on sandbox mode.
    fn checkImpl(self: *const SandboxPolicy, tool: []const u8, ctx: *const Context) !PolicyDecision {
        // If not in sandbox mode, allow everything
        if (!ctx.sandbox_mode) {
            return .allow;
        }

        for (self.rules.items) |rule| {
            // Check if rule applies to this tool
            const matches = for (rule.tools) |t| {
                if (std.mem.eql(u8, t, tool) or std.mem.eql(u8, t, "*")) break true;
            } else false;

            if (!matches) continue;

            // In strict mode, block by default
            const should_block = switch (rule.sandbox_mode) {
                .strict => rule.action == .block,
                .permissive => rule.action == .block,
                .disabled => false,
            };

            if (should_block) {
                return .deny;
            }
        }

        // Default: allow in sandbox
        return .allow;
    }
};

test "SandboxPolicy - block in strict mode" {
    const testing = std.testing;

    var policy = SandboxPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{ "shell", "spawn", "file_write" },
        .sandbox_mode = .strict,
        .action = .block,
    });

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    ctx.sandbox_mode = true;

    const decision = try policy.policy().check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.deny, decision);
}

test "SandboxPolicy - allow when not in sandbox" {
    const testing = std.testing;

    var policy = SandboxPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{"shell"},
        .sandbox_mode = .strict,
        .action = .block,
    });

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    ctx.sandbox_mode = false;

    const decision = try policy.policy().check("shell", &ctx);
    try testing.expectEqual(PolicyDecision.allow, decision);
}

test "SandboxPolicy - wildcard matches all tools" {
    const testing = std.testing;

    var policy = SandboxPolicy.init(testing.allocator);
    defer policy.deinit(testing.allocator);

    try policy.addRule(testing.allocator, .{
        .tools = &[_][]const u8{"*"},
        .sandbox_mode = .strict,
        .action = .block,
    });

    var ctx = Context.init(testing.allocator);
    defer ctx.deinit();
    ctx.sandbox_mode = true;

    const decision1 = try policy.policy().check("shell", &ctx);
    const decision2 = try policy.policy().check("file_read", &ctx);

    try testing.expectEqual(PolicyDecision.deny, decision1);
    try testing.expectEqual(PolicyDecision.deny, decision2);
}
