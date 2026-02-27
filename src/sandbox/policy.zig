//! Sandbox Policy System
//!
//! This module provides a comprehensive policy system for sandbox access control.
//! It supports path-based filesystem permissions, network access rules, and
//! syscall filtering.
//!
//! ## Key Components
//!
//! - **PathPermission**: Access control levels for filesystem paths
//! - **PathRule**: Filesystem access rules with permission levels
//! - **NetworkPermission**: Network access control (allow/deny)
//! - **NetworkRule**: Network access rules for ports/addresses
//! - **SyscallFilter**: System call restriction filters
//! - **PolicyBuilder**: Fluent API for constructing sandbox policies
//!
//! ## Example
//!
//! ```zig
//! var policy = PolicyBuilder.init(allocator)
//!     .allowRead("/etc/hosts")
//!     .allowWrite("/tmp")
//!     .allowNetworkPort(80)
//!     .denyNetworkPort(22)
//!     .build();
//! defer policy.deinit(allocator);
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Permission levels for filesystem path access
pub const PathPermission = enum(u8) {
    /// Deny all access to path
    deny = 0,
    /// Allow read-only access
    read = 1,
    /// Allow read and write access
    write = 2,
    /// Allow read, write, and execute access
    execute = 3,

    /// Check if this permission level implies the given access
    pub fn implies(self: PathPermission, access: PathPermission) bool {
        return @intFromEnum(self) >= @intFromEnum(access);
    }
};

/// Filesystem path access rule
pub const PathRule = struct {
    /// Path to apply rule to
    path: []const u8,
    /// Permission level for this path
    permission: PathPermission,
    /// Whether this is a recursive rule (applies to subpaths)
    recursive: bool = true,

    /// Check if this rule applies to the given path
    pub fn appliesTo(self: PathRule, target_path: []const u8) bool {
        // Exact match
        if (std.mem.eql(u8, self.path, target_path)) {
            return true;
        }

        // Recursive match: check if target_path starts with self.path
        if (self.recursive) {
            const separator = std.fs.path.sep;
            if (std.mem.startsWith(u8, target_path, self.path)) {
                // Ensure we match at path boundaries
                if (target_path.len > self.path.len) {
                    return target_path[self.path.len] == separator;
                }
                return true;
            }
        }

        return false;
    }

    /// Check if this rule grants the required permission
    pub fn grants(self: PathRule, required: PathPermission) bool {
        return self.permission.implies(required);
    }
};

/// Permission levels for network access
pub const NetworkPermission = enum {
    /// Deny network access
    deny,
    /// Allow network access
    allow,
};

/// Network access rule
pub const NetworkRule = struct {
    /// Port number (0 = all ports)
    port: u16,
    /// Permission for this port
    permission: NetworkPermission,
    /// Optional IP address filter (null = all addresses)
    address: ?[]const u8 = null,

    /// Create a new network rule
    pub fn init(port: u16, permission: NetworkPermission) NetworkRule {
        return .{
            .port = port,
            .permission = permission,
            .address = null,
        };
    }

    /// Create a network rule with address filter
    pub fn withAddress(port: u16, permission: NetworkPermission, address: []const u8) NetworkRule {
        return .{
            .port = port,
            .permission = permission,
            .address = address,
        };
    }

    /// Check if this rule applies to the given port/address
    pub fn appliesTo(self: NetworkRule, port: u16, address: ?[]const u8) bool {
        if (self.port != 0 and self.port != port) {
            return false;
        }

        if (self.address) |addr| {
            if (address == null or !std.mem.eql(u8, addr, address.?)) {
                return false;
            }
        }

        return true;
    }

    /// Check if this rule grants the required permission
    pub fn grants(self: NetworkRule, required: NetworkPermission) bool {
        return self.permission == required;
    }
};

/// System call filter rule
pub const SyscallFilter = struct {
    /// Syscall name or number
    syscall: union(enum) {
        name: []const u8,
        number: usize,
    },
    /// Whether to allow or deny this syscall
    permission: NetworkPermission, // reuse allow/deny

    /// Create a syscall filter by name
    pub fn byName(name: []const u8, permission: NetworkPermission) SyscallFilter {
        return .{
            .syscall = .{ .name = name },
            .permission = permission,
        };
    }

    /// Create a syscall filter by number
    pub fn byNumber(number: usize, permission: NetworkPermission) SyscallFilter {
        return .{
            .syscall = .{ .number = number },
            .permission = permission,
        };
    }
};

/// Complete sandbox policy
pub const SandboxPolicy = struct {
    /// Filesystem path rules
    path_rules: []PathRule,
    /// Network access rules
    network_rules: []NetworkRule,
    /// Syscall filters
    syscall_filters: []SyscallFilter,
    /// Allocator for owned memory
    allocator: Allocator,

    /// Initialize a new sandbox policy
    pub fn init(
        allocator: Allocator,
        path_rules: []PathRule,
        network_rules: []NetworkRule,
        syscall_filters: []SyscallFilter,
    ) !SandboxPolicy {
        // Deep copy path rules
        const owned_path_rules = try allocator.alloc(PathRule, path_rules.len);
        errdefer allocator.free(owned_path_rules);
        for (path_rules, 0..) |rule, i| {
            const owned_path = try allocator.dupe(u8, rule.path);
            owned_path_rules[i] = .{
                .path = owned_path,
                .permission = rule.permission,
                .recursive = rule.recursive,
            };
        }

        // Deep copy network rules
        const owned_network_rules = try allocator.alloc(NetworkRule, network_rules.len);
        errdefer {
            for (owned_path_rules) |rule| {
                allocator.free(rule.path);
            }
            allocator.free(owned_path_rules);
        }
        for (network_rules, 0..) |rule, i| {
            if (rule.address) |addr| {
                const owned_addr = try allocator.dupe(u8, addr);
                owned_network_rules[i] = .{
                    .port = rule.port,
                    .permission = rule.permission,
                    .address = owned_addr,
                };
            } else {
                owned_network_rules[i] = rule;
            }
        }

        // Deep copy syscall filters
        const owned_syscall_filters = try allocator.alloc(SyscallFilter, syscall_filters.len);
        errdefer {
            for (owned_path_rules) |rule| {
                allocator.free(rule.path);
            }
            allocator.free(owned_path_rules);
            for (owned_network_rules) |rule| {
                if (rule.address) |addr| {
                    allocator.free(addr);
                }
            }
            allocator.free(owned_network_rules);
        }
        for (syscall_filters, 0..) |filter, i| {
            switch (filter.syscall) {
                .name => |name| {
                    const owned_name = try allocator.dupe(u8, name);
                    owned_syscall_filters[i] = .{
                        .syscall = .{ .name = owned_name },
                        .permission = filter.permission,
                    };
                },
                .number => |num| {
                    owned_syscall_filters[i] = .{
                        .syscall = .{ .number = num },
                        .permission = filter.permission,
                    };
                },
            }
        }

        return .{
            .path_rules = owned_path_rules,
            .network_rules = owned_network_rules,
            .syscall_filters = owned_syscall_filters,
            .allocator = allocator,
        };
    }

    /// Free policy resources
    pub fn deinit(self: *SandboxPolicy) void {
        for (self.path_rules) |rule| {
            self.allocator.free(rule.path);
        }
        self.allocator.free(self.path_rules);

        for (self.network_rules) |rule| {
            if (rule.address) |addr| {
                self.allocator.free(addr);
            }
        }
        self.allocator.free(self.network_rules);

        for (self.syscall_filters) |filter| {
            switch (filter.syscall) {
                .name => |name| {
                    self.allocator.free(name);
                },
                .number => {},
            }
        }
        self.allocator.free(self.syscall_filters);
    }

    /// Check if a path access is allowed
    pub fn checkPathAccess(self: *const SandboxPolicy, path: []const u8, required: PathPermission) bool {
        // Find the most specific matching rule
        var best_rule: ?PathRule = null;
        var best_specificity: usize = 0;

        for (self.path_rules) |rule| {
            if (rule.appliesTo(path)) {
                const specificity = if (std.mem.eql(u8, rule.path, path))
                    path.len + 1 // Exact match is most specific
                else
                    rule.path.len;

                if (specificity > best_specificity) {
                    best_rule = rule;
                    best_specificity = specificity;
                }
            }
        }

        if (best_rule) |rule| {
            return rule.grants(required);
        }

        // Default deny
        return false;
    }

    /// Check if network access is allowed
    pub fn checkNetworkAccess(self: *const SandboxPolicy, port: u16, address: ?[]const u8) bool {
        for (self.network_rules) |rule| {
            if (rule.appliesTo(port, address)) {
                return rule.grants(.allow);
            }
        }

        // Default deny
        return false;
    }

    /// Check if a syscall is allowed
    pub fn checkSyscall(self: *const SandboxPolicy, syscall_name: []const u8) bool {
        for (self.syscall_filters) |filter| {
            switch (filter.syscall) {
                .name => |name| {
                    if (std.mem.eql(u8, name, syscall_name)) {
                        return filter.permission == .allow;
                    }
                },
                .number => {
                    // TODO: Implement syscall number to name mapping
                    // This would require platform-specific tables
                },
            }
        }

        // Default deny for explicit filters
        // If no filters are defined, allow all
        return self.syscall_filters.len == 0;
    }
};

/// Fluent builder for constructing sandbox policies
pub const PolicyBuilder = struct {
    allocator: Allocator,
    path_rules: std.ArrayListUnmanaged(PathRule) = .{},
    network_rules: std.ArrayListUnmanaged(NetworkRule) = .{},
    syscall_filters: std.ArrayListUnmanaged(SyscallFilter) = .{},

    /// Initialize a new policy builder
    pub fn init(allocator: Allocator) PolicyBuilder {
        return .{
            .allocator = allocator,
        };
    }

    /// Clean up builder resources (call before discarding if not calling build)
    pub fn deinit(self: *PolicyBuilder) void {
        self.path_rules.deinit(self.allocator);
        self.network_rules.deinit(self.allocator);
        self.syscall_filters.deinit(self.allocator);
    }

    /// Add a read permission for a path
    pub fn allowRead(self: *PolicyBuilder, path: []const u8) !*PolicyBuilder {
        try self.path_rules.append(self.allocator, .{
            .path = path,
            .permission = .read,
            .recursive = true,
        });
        return self;
    }

    /// Add a write permission for a path
    pub fn allowWrite(self: *PolicyBuilder, path: []const u8) !*PolicyBuilder {
        try self.path_rules.append(self.allocator, .{
            .path = path,
            .permission = .write,
            .recursive = true,
        });
        return self;
    }

    /// Add an execute permission for a path
    pub fn allowExecute(self: *PolicyBuilder, path: []const u8) !*PolicyBuilder {
        try self.path_rules.append(self.allocator, .{
            .path = path,
            .permission = .execute,
            .recursive = true,
        });
        return self;
    }

    /// Add a deny rule for a path
    pub fn denyPath(self: *PolicyBuilder, path: []const u8) !*PolicyBuilder {
        try self.path_rules.append(self.allocator, .{
            .path = path,
            .permission = .deny,
            .recursive = true,
        });
        return self;
    }

    /// Add a network allow rule for a port
    pub fn allowNetworkPort(self: *PolicyBuilder, port: u16) !*PolicyBuilder {
        try self.network_rules.append(self.allocator, NetworkRule.init(port, .allow));
        return self;
    }

    /// Add a network deny rule for a port
    pub fn denyNetworkPort(self: *PolicyBuilder, port: u16) !*PolicyBuilder {
        try self.network_rules.append(self.allocator, NetworkRule.init(port, .deny));
        return self;
    }

    /// Add a network allow rule for a port and address
    pub fn allowNetworkAddress(self: *PolicyBuilder, port: u16, address: []const u8) !*PolicyBuilder {
        try self.network_rules.append(self.allocator, NetworkRule.withAddress(port, .allow, address));
        return self;
    }

    /// Add a syscall allow filter
    pub fn allowSyscall(self: *PolicyBuilder, name: []const u8) !*PolicyBuilder {
        try self.syscall_filters.append(self.allocator, SyscallFilter.byName(name, .allow));
        return self;
    }

    /// Add a syscall deny filter
    pub fn denySyscall(self: *PolicyBuilder, name: []const u8) !*PolicyBuilder {
        try self.syscall_filters.append(self.allocator, SyscallFilter.byName(name, .deny));
        return self;
    }

    /// Build the final policy
    pub fn build(self: *PolicyBuilder) !SandboxPolicy {
        return SandboxPolicy.init(
            self.allocator,
            self.path_rules.items,
            self.network_rules.items,
            self.syscall_filters.items,
        );
    }
};

// Tests
const testing = std.testing;

test "PathPermission - implies" {
    try testing.expect(PathPermission.deny.implies(.deny));
    try testing.expect(!PathPermission.deny.implies(.read));

    try testing.expect(PathPermission.read.implies(.read));
    try testing.expect(PathPermission.read.implies(.deny));
    try testing.expect(!PathPermission.read.implies(.write));

    try testing.expect(PathPermission.write.implies(.write));
    try testing.expect(PathPermission.write.implies(.read));
    try testing.expect(!PathPermission.write.implies(.execute));

    try testing.expect(PathPermission.execute.implies(.execute));
    try testing.expect(PathPermission.execute.implies(.write));
    try testing.expect(PathPermission.execute.implies(.read));
}

test "PathRule - appliesTo" {
    const rule = PathRule{
        .path = "/tmp",
        .permission = .read,
        .recursive = true,
    };

    try testing.expect(rule.appliesTo("/tmp"));
    try testing.expect(rule.appliesTo("/tmp/file.txt"));
    try testing.expect(rule.appliesTo("/tmp/subdir/file.txt"));
    try testing.expect(!rule.appliesTo("/var/tmp"));

    const non_recursive = PathRule{
        .path = "/tmp",
        .permission = .read,
        .recursive = false,
    };

    try testing.expect(non_recursive.appliesTo("/tmp"));
    try testing.expect(!non_recursive.appliesTo("/tmp/file.txt"));
}

test "NetworkRule - appliesTo" {
    const rule = NetworkRule.init(80, .allow);
    try testing.expect(rule.appliesTo(80, null));
    try testing.expect(!rule.appliesTo(443, null));

    const addr_rule = NetworkRule.withAddress(80, .allow, "127.0.0.1");
    try testing.expect(addr_rule.appliesTo(80, "127.0.0.1"));
    try testing.expect(!addr_rule.appliesTo(80, "192.168.1.1"));
    try testing.expect(!addr_rule.appliesTo(443, "127.0.0.1"));
}

test "PolicyBuilder - build policy" {
    var builder = PolicyBuilder.init(testing.allocator);
    defer builder.deinit();

    _ = try builder.allowRead("/etc/hosts");
    _ = try builder.allowWrite("/tmp");
    _ = try builder.allowNetworkPort(80);
    _ = try builder.denyNetworkPort(22);

    var policy = try builder.build();
    defer policy.deinit();

    try testing.expectEqual(@as(usize, 2), policy.path_rules.len);
    try testing.expectEqual(@as(usize, 2), policy.network_rules.len);
}

test "SandboxPolicy - checkPathAccess" {
    var builder = PolicyBuilder.init(testing.allocator);
    defer builder.deinit();

    _ = try builder.allowRead("/etc");
    _ = try builder.allowWrite("/tmp");
    _ = try builder.denyPath("/etc/shadow");

    var policy = try builder.build();
    defer policy.deinit();

    try testing.expect(policy.checkPathAccess("/etc/hosts", .read));
    try testing.expect(!policy.checkPathAccess("/etc/hosts", .write));

    try testing.expect(policy.checkPathAccess("/tmp/file.txt", .write));
    try testing.expect(!policy.checkPathAccess("/tmp/file.txt", .execute));

    try testing.expect(!policy.checkPathAccess("/etc/shadow", .read));

    try testing.expect(!policy.checkPathAccess("/var/log", .read));
}

test "SandboxPolicy - checkNetworkAccess" {
    var builder = PolicyBuilder.init(testing.allocator);
    defer builder.deinit();

    _ = try builder.allowNetworkPort(80);
    _ = try builder.allowNetworkPort(443);
    _ = try builder.denyNetworkPort(22);

    var policy = try builder.build();
    defer policy.deinit();

    try testing.expect(policy.checkNetworkAccess(80, null));
    try testing.expect(policy.checkNetworkAccess(443, null));
    try testing.expect(!policy.checkNetworkAccess(22, null));
    try testing.expect(!policy.checkNetworkAccess(8080, null));
}
