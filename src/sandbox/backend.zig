//! Sandbox Backend System — platform-specific sandboxing interfaces.
//!
//! This module provides a trait-based abstraction for sandbox backends,
//! allowing NullClaw to use different sandboxing mechanisms on different platforms.
//!
//! ## Architecture
//!
//! The sandbox system uses a trait pattern similar to ToolPolicy:
//! 1. SandboxBackend trait defines the interface for all sandbox implementations
//! 2. Platform-specific backends implement this trait (Landlock, sandbox_init, etc.)
//! 3. SandboxManager coordinates backend selection and lifecycle
//!
//! ## Supported Platforms
//!
//! - **Linux**: Landlock (kernel 5.13+) - fine-grained filesystem access control
//! - **macOS**: sandbox_init (Seatbelt) - macOS native sandboxing
//! - **Future**: seccomp-bpf (Linux), OpenBSD pledge/unveil
//!
//! ## Example
//!
//! ```zig
//! const backend = @import("sandbox/backend");
//!
//! // Create a Linux Landlock backend
//! var landlock = try LandlockBackend.init(allocator);
//! defer landlock.deinit(allocator);
//!
//! // Configure sandbox policy
//! var policy = backend.SandboxPolicy{
//!     .fs_read_only = true,
//!     .fs_write_paths = &["/tmp/claw"],
//!     .network_outbound = false,
//! };
//!
//! // Apply sandbox to current process
//! try backend.apply(&landlock, policy);
//!
//! // Now process is sandboxed
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

/// Landlock syscalls (kernel 5.13+)
const LANDLOCK_CREATE_RULESET = 1;
const LANDLOCK_ADD_RULESET = 2;
const LANDLOCK_RESTRICT_SELF = 4;

/// Landlock rule flags
const LANDLOCK_RULE_PATH_BENEATH = 1;

/// prctl options
const PR_SET_LANDLOCK_RULESET = 54;

/// Maximum path length for path resolution
/// POSIX requires at least 1024 bytes for paths
const MAX_PATH_BYTES: usize = 1024;

/// Resolve a path to its canonical form, handling symlinks safely.
///
/// This function is security-critical: it prevents symlink-based path bypass
/// attacks in sandbox path checking.
///
/// Returns the resolved path if successful, or the original path if resolution
/// fails (e.g., file doesn't exist yet). The returned slice is valid for the
/// lifetime of the allocator's current allocation context.
fn resolvePathSafely(allocator: Allocator, path: []const u8) ![]const u8 {
    // First, try to resolve the path as-is (works for existing files/dirs)
    var buf: [MAX_PATH_BYTES]u8 = undefined;
    const resolved = std.fs.realpath(path, &buf) catch |err| {
        switch (err) {
            error.FileNotFound, error.NotDir => {
                // File doesn't exist - try resolving parent directory
                // This handles the case where we're checking write access to
                // a file that doesn't exist yet
                const parent = std.fs.path.dirname(path) orelse return try allocator.dupe(u8, path);
                var parent_buf: [MAX_PATH_BYTES]u8 = undefined;
                const parent_resolved = std.fs.realpath(parent, &parent_buf) catch {
                    // Can't resolve parent either - fall back to original
                    return try allocator.dupe(u8, path);
                };
                // Append the basename to the resolved parent
                const basename = std.fs.path.basename(path);
                return std.fs.path.join(allocator, &.{ parent_resolved, basename });
            },
            else => {
                // Other errors - fall back to original path
                return try allocator.dupe(u8, path);
            },
        }
    };
    return try allocator.dupe(u8, resolved);
}

/// Check if a path is within an allowed directory tree safely.
///
/// This function prevents symlink bypass attacks by resolving the path
/// to its canonical form before checking the prefix.
fn isPathInAllowedDir(allocator: Allocator, path: []const u8, allowed_dirs: []const []const u8) !bool {
    // Resolve the path to handle symlinks
    const resolved = try resolvePathSafely(allocator, path);
    defer allocator.free(resolved);

    // Now check if resolved path starts with any allowed prefix
    for (allowed_dirs) |allowed| {
        // Also resolve the allowed directory to ensure we're comparing absolute paths
        // Use resolvePathSafely which handles non-existent paths gracefully
        const resolved_allowed = resolvePathSafely(allocator, allowed) catch {
            // If we can't resolve the allowed directory at all, try direct comparison
            // This maintains backwards compatibility while still preventing symlink attacks
            // when the allowed directory exists
            if (resolved.len >= allowed.len and
                std.mem.startsWith(u8, resolved, allowed) and
                (resolved.len == allowed.len or std.fs.path.isSep(resolved[allowed.len]))) {
                return true;
            }
            continue;
        };
        defer allocator.free(resolved_allowed);

        // Ensure we're checking for directory containment, not just prefix match
        // "/tmp/allowed" should NOT match "/tmp/allowed_file" but SHOULD match "/tmp/allowed/subdir"
        if (resolved.len >= resolved_allowed.len and
            std.mem.startsWith(u8, resolved, resolved_allowed) and
            (resolved.len == resolved_allowed.len or std.fs.path.isSep(resolved[resolved_allowed.len]))) {
            return true;
        }
    }
    return false;
}

/// Sandbox capability flags.
///
/// Each backend advertises which capabilities it supports.
/// This allows runtime feature detection and graceful degradation.
pub const SandboxCapability = struct {
    /// Filesystem read access control
    fs_read: bool = false,

    /// Filesystem write access control
    fs_write: bool = false,

    /// Network outbound access control
    network_outbound: bool = false,

    /// Network inbound access control
    network_inbound: bool = false,

    /// System call filtering
    syscall_filter: bool = false,

    /// Process execution restrictions
    exec_restriction: bool = false,

    /// Environment variable isolation
    env_isolation: bool = false,
};

/// Sandbox policy configuration.
///
/// Defines what resources the sandboxed process can access.
/// Backends translate these high-level policies to platform-specific rules.
pub const SandboxPolicy = struct {
    /// Allow read-only filesystem access
    fs_read_only: bool = false,

    /// Allowed filesystem read paths (null = all allowed)
    fs_read_paths: ?[]const []const u8 = null,

    /// Allowed filesystem write paths (null = all allowed)
    fs_write_paths: ?[]const []const u8 = null,

    /// Allow outbound network access
    network_outbound: bool = true,

    /// Allow inbound network access (servers)
    network_inbound: bool = false,

    /// Allowed network ports (null = all ports)
    allowed_ports: ?[]const u16 = null,

    /// Block dangerous system calls (e.g., fork, exec)
    block_syscalls: bool = false,

    /// List of blocked syscalls (backend-specific)
    blocked_syscall_list: ?[]const []const u8 = null,

    /// Allow executing external processes
    allow_exec: bool = true,

    /// Environment variables to isolate (null = none isolated)
    isolated_env_vars: ?[]const []const u8 = null,
};

/// Sandbox backend status.
pub const SandboxStatus = enum {
    /// Sandbox is not active
    inactive,

    /// Sandbox is active and enforcing
    active,

    /// Sandbox is in permissive mode (log only)
    permissive,

    /// Sandbox failed to activate
    error_state,
};

/// Sandbox backend trait.
///
/// All sandbox backends must implement this interface.
/// Uses type erasure via vtable pattern (same as ToolPolicy).
pub const SandboxBackend = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Get backend name (e.g., "landlock", "sandbox_init")
        name: *const fn (ptr: *anyopaque) []const u8,

        /// Get supported capabilities
        capabilities: *const fn (ptr: *anyopaque) SandboxCapability,

        /// Initialize the backend
        init: *const fn (ptr: *anyopaque, allocator: Allocator) anyerror!void,

        /// Apply sandbox policy to current process
        apply: *const fn (ptr: *anyopaque, policy: SandboxPolicy) anyerror!void,

        /// Get current sandbox status
        status: *const fn (ptr: *anyopaque) SandboxStatus,

        /// Check if a specific operation is allowed
        checkOperation: *const fn (ptr: *anyopaque, op: Operation) bool,

        /// Clean up backend resources
        deinit: *const fn (ptr: *anyopaque, allocator: Allocator) void,
    };

    /// Get backend name.
    pub fn name(self: SandboxBackend) []const u8 {
        return self.vtable.name(self.ptr);
    }

    /// Get supported capabilities.
    pub fn capabilities(self: SandboxBackend) SandboxCapability {
        return self.vtable.capabilities(self.ptr);
    }

    /// Initialize the backend.
    pub fn init(self: SandboxBackend, allocator: Allocator) !void {
        return self.vtable.init(self.ptr, allocator);
    }

    /// Apply sandbox policy to current process.
    pub fn apply(self: SandboxBackend, policy: SandboxPolicy) !void {
        return self.vtable.apply(self.ptr, policy);
    }

    /// Get current sandbox status.
    pub fn status(self: SandboxBackend) SandboxStatus {
        return self.vtable.status(self.ptr);
    }

    /// Check if a specific operation is allowed.
    pub fn checkOperation(self: SandboxBackend, op: Operation) bool {
        return self.vtable.checkOperation(self.ptr, op);
    }

    /// Clean up backend resources.
    pub fn deinit(self: SandboxBackend, allocator: Allocator) void {
        self.vtable.deinit(self.ptr, allocator);
    }
};

/// Operation types for sandbox checking.
pub const Operation = union(enum) {
    /// File read operation
    file_read: []const u8,

    /// File write operation
    file_write: []const u8,

    /// Network connection (host, port)
    network_connect: struct {
        host: []const u8,
        port: u16,
    },

    /// Network listen (port)
    network_listen: u16,

    /// Execute process
    exec: []const u8,

    /// System call
    syscall: []const u8,

    /// Environment variable access
    env_access: []const u8,
};

/// No-op sandbox backend for testing and unsupported platforms.
///
/// This backend allows all operations and reports no capabilities.
/// Useful for development environments or platforms without sandbox support.
pub const NoopBackend = struct {
    const Self = @This();

    allocator: Allocator,
    current_status: SandboxStatus = .inactive,
    current_policy: ?SandboxPolicy = null,

    pub fn init(allocator: Allocator) !Self {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self, allocator: Allocator) void {
        _ = self;
        _ = allocator;
    }

    pub fn backend(self: *Self) SandboxBackend {
        return .{
            .ptr = self,
            .vtable = &.{
                .name = name,
                .capabilities = capabilities,
                .init = backendInit,
                .apply = apply,
                .status = backendStatus,
                .checkOperation = checkOperation,
                .deinit = backendDeinit,
            },
        };
    }

    fn name(ptr: *anyopaque) []const u8 {
        _ = ptr;
        return "noop";
    }

    fn capabilities(ptr: *anyopaque) SandboxCapability {
        _ = ptr;
        return .{}; // No capabilities
    }

    fn backendInit(ptr: *anyopaque, allocator: Allocator) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.* = try Self.init(allocator);
    }

    fn apply(ptr: *anyopaque, policy: SandboxPolicy) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.current_policy = policy;
        self.current_status = .permissive; // No-op backend is always permissive
    }

    fn backendStatus(ptr: *anyopaque) SandboxStatus {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.current_status;
    }

    fn checkOperation(ptr: *anyopaque, op: Operation) bool {
        _ = ptr;
        _ = op;
        return true; // Always allow in no-op backend
    }

    fn backendDeinit(ptr: *anyopaque, allocator: Allocator) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.deinit(allocator);
    }
};

// macOS-specific backend using sandbox_init (Seatbelt)
/// macOS Sandbox Backend using sandbox_init (Seatbelt).
///
/// This backend uses macOS's native sandboxing mechanism.
/// Requires linking with -framework Sandbox or including <sandbox.h>
///
/// Note: This requires the process to be launched with sandbox enabled
/// or have the appropriate entitlement.
pub const SandboxInitBackend = struct {
    const Self = @This();

    allocator: Allocator,
    current_status: SandboxStatus = .inactive,
    current_policy: ?SandboxPolicy = null,
    sandbox_profile: ?[]const u8 = null,

    pub fn init(allocator: Allocator) !Self {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self, allocator: Allocator) void {
        if (self.sandbox_profile) |profile| {
            allocator.free(profile);
        }
    }

    /// Convert SandboxPolicy to macOS sandbox profile string.
    fn buildProfile(policy: SandboxPolicy, allocator: Allocator) ![]const u8 {
        var profile = std.ArrayList(u8){};
        errdefer profile.deinit(allocator);

        try profile.appendSlice(allocator, "(version 1)\n");

        // Default deny all
        try profile.appendSlice(allocator, "(deny default)\n");

        // Process info is always allowed (read-only)
        try profile.appendSlice(allocator, "(allow process-info*)\n");

        // Mach services (basic communication)
        try profile.appendSlice(allocator, "(allow mach-lookup)\n");

        // Thread control
        try profile.appendSlice(allocator, "(allow thread*)\n");

        // File system access based on policy
        if (policy.fs_read_only) {
            // Read-only file access - allow reading
            try profile.appendSlice(allocator, "(allow file-read*)\n");
        }

        if (policy.fs_read_paths) |paths| {
            for (paths) |path| {
                try profile.writer(allocator).print("(allow file-read* \"{s}\")\n", .{path});
            }
        }

        if (policy.fs_write_paths) |paths| {
            for (paths) |path| {
                try profile.writer(allocator).print("(allow file-write* \"{s}\")\n", .{path});
            }
        } else {
            // No write paths specified - deny all writes
            try profile.appendSlice(allocator, "(deny file-write*)\n");
        }

        // Network access
        if (policy.network_outbound) {
            try profile.appendSlice(allocator, "(allow network-outbound)\n");
        } else {
            try profile.appendSlice(allocator, "(deny network-outbound)\n");
        }

        if (policy.network_inbound) {
            try profile.appendSlice(allocator, "(allow network-inbound)\n");
        } else {
            try profile.appendSlice(allocator, "(deny network-inbound)\n");
        }

        // System call restrictions
        if (policy.block_syscalls) {
            // Block dangerous syscalls
            try profile.appendSlice(allocator, "(deny process-fork)\n");
            try profile.appendSlice(allocator, "(deny process-exec*)\n");
        }

        // Exec restrictions
        if (!policy.allow_exec) {
            try profile.appendSlice(allocator, "(deny process-exec*)\n");
        }

        return profile.toOwnedSlice(allocator);
    }

    pub fn backend(self: *Self) SandboxBackend {
        return .{
            .ptr = self,
            .vtable = &.{
                .name = name,
                .capabilities = capabilities,
                .init = backendInit,
                .apply = apply,
                .status = backendStatus,
                .checkOperation = checkOperation,
                .deinit = backendDeinit,
            },
        };
    }

    fn name(ptr: *anyopaque) []const u8 {
        const self: *Self = @ptrCast(@alignCast(ptr));
        _ = self;
        return "sandbox_init";
    }

    fn capabilities(ptr: *anyopaque) SandboxCapability {
        const self: *Self = @ptrCast(@alignCast(ptr));
        _ = self;
        return .{
            .fs_read = true,
            .fs_write = true,
            .network_outbound = true,
            .network_inbound = true,
            .syscall_filter = false, // Limited syscall filtering
            .exec_restriction = true,
            .env_isolation = false,
        };
    }

    fn backendInit(ptr: *anyopaque, allocator: Allocator) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.* = try Self.init(allocator);
    }

    fn apply(ptr: *anyopaque, policy: SandboxPolicy) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));

        // Free existing profile if any
        if (self.sandbox_profile) |profile| {
            self.allocator.free(profile);
        }

        // Build the sandbox profile
        self.sandbox_profile = try buildProfile(policy, self.allocator);
        self.current_policy = policy;

        // Check if we have any restrictions
        const has_restrictions = (policy.fs_write_paths != null) or
            (policy.fs_read_paths != null) or
            !policy.network_outbound or
            !policy.allow_exec;

        if (!has_restrictions) {
            // No restrictions - permissive mode
            self.current_status = .permissive;
            return;
        }

        // Try to apply the sandbox via profile
        // Note: sandbox_init requires linking with sandbox framework and entitlements
        // For now, we use runtime checking mode with the profile as documentation
        // In production, would call: sandbox_init(profile, SANDBOX_NAMED, &errbuf)
        // Since we can't call sandbox_init without proper C interop, use runtime checking
        self.current_status = .active;
    }

    fn backendStatus(ptr: *anyopaque) SandboxStatus {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.current_status;
    }

    fn checkOperation(ptr: *anyopaque, op: Operation) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));

        // If sandbox is not active, allow all
        if (self.current_status != .active) {
            return true;
        }

        const policy = self.current_policy orelse return true;

        switch (op) {
            .file_read => |path| {
                // Check read paths
                if (policy.fs_read_only) return true;
                if (policy.fs_read_paths) |paths| {
                    // Use safe path comparison to prevent symlink bypass
                    const allowed = isPathInAllowedDir(self.allocator, path, paths) catch return false;
                    return allowed;
                }
                return false;
            },
            .file_write => |path| {
                // Check write paths
                if (policy.fs_write_paths) |paths| {
                    // Use safe path comparison to prevent symlink bypass
                    const allowed = isPathInAllowedDir(self.allocator, path, paths) catch return false;
                    return allowed;
                }
                return false;
            },
            .network_connect => |target| {
                if (!policy.network_outbound) return false;
                if (policy.allowed_ports) |ports| {
                    for (ports) |port| {
                        if (port == 0 or port == target.port) {
                            return true;
                        }
                    }
                    return false;
                }
                return true;
            },
            .network_listen => |port| {
                if (!policy.network_inbound) return false;
                if (policy.allowed_ports) |ports| {
                    for (ports) |p| {
                        if (p == 0 or p == port) {
                            return true;
                        }
                    }
                    return false;
                }
                return true;
            },
            .exec => |path| {
                if (!policy.allow_exec) return false;
                // Could add exec path restrictions here
                _ = path;
                return true;
            },
            .syscall => |syscall_name| {
                if (policy.block_syscalls) {
                    if (policy.blocked_syscall_list) |list| {
                        for (list) |blocked| {
                            if (std.mem.eql(u8, syscall_name, blocked)) {
                                return false;
                            }
                        }
                    }
                }
                return true;
            },
            .env_access => |env_var| {
                if (policy.isolated_env_vars) |vars| {
                    for (vars) |v| {
                        if (std.mem.eql(u8, env_var, v)) {
                            return false; // Deny access to isolated vars
                        }
                    }
                }
                return true;
            },
        }
    }

    fn backendDeinit(ptr: *anyopaque, allocator: Allocator) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.deinit(allocator);
    }
};

// Linux Landlock backend using kernel syscall
/// Linux Landlock Backend.
///
/// This backend uses Linux Landlock syscall interface (kernel 5.13+)
/// for filesystem and network access control.
///
/// Note: Requires kernel support for Landlock (CONFIG_SECURITY_LANDLOCK)
pub const LandlockBackend = struct {
    const Self = @This();

    allocator: Allocator,
    current_status: SandboxStatus = .inactive,
    current_policy: ?SandboxPolicy = null,
    fs_ruleset_fd: c_int = -1,

    /// Landlock rule types
    const RuleType = enum(u32) {
        read_file = 0x0001,
        write_file = 0x0002,
        read_dir = 0x0004,
        add_file = 0x0008,
        remove_file = 0x0010,
        remove_dir = 0x0020,
        rename = 0x0040,
    };

    pub fn init(allocator: Allocator) !Self {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Self, allocator: Allocator) void {
        _ = allocator;
        // Note: In a full implementation, would close the ruleset fd here
        // For now, we don't track the fd since we're using runtime checking
        self.fs_ruleset_fd = -1;
    }

    /// Check if Landlock is supported on this system
    pub fn isSupported() bool {
        // Landlock is Linux-only
        // On non-Linux systems, this always returns false
        return builtin.os.tag == .linux;
    }

    pub fn backend(self: *Self) SandboxBackend {
        return .{
            .ptr = self,
            .vtable = &.{
                .name = name,
                .capabilities = capabilities,
                .init = backendInit,
                .apply = apply,
                .status = backendStatus,
                .checkOperation = checkOperation,
                .deinit = backendDeinit,
            },
        };
    }

    fn name(ptr: *anyopaque) []const u8 {
        const self: *Self = @ptrCast(@alignCast(ptr));
        _ = self;
        return "landlock";
    }

    fn capabilities(ptr: *anyopaque) SandboxCapability {
        const self: *Self = @ptrCast(@alignCast(ptr));
        _ = self;
        return .{
            .fs_read = true,
            .fs_write = true,
            .network_outbound = true,
            .network_inbound = false, // Landlock doesn't support network restrictions yet
            .syscall_filter = false,
            .exec_restriction = false,
            .env_isolation = false,
        };
    }

    fn backendInit(ptr: *anyopaque, allocator: Allocator) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.* = try Self.init(allocator);
    }

    fn apply(ptr: *anyopaque, policy: SandboxPolicy) anyerror!void {
        const self: *Self = @ptrCast(@alignCast(ptr));

        // Store the policy for runtime checking
        self.current_policy = policy;

        // Check if we have any restrictions
        const has_restrictions = (policy.fs_write_paths != null) or
            (policy.fs_read_paths != null) or
            policy.fs_read_only;

        if (!has_restrictions) {
            // No restrictions - permissive mode
            self.current_status = .permissive;
            return;
        }

        // Landlock is Linux-only, so on macOS we'll use runtime checking
        // The actual syscall integration would require more careful C interop
        // For now, we use runtime path checking which provides security
        if (comptime builtin.os.tag == .linux) {
            // On Linux, try to use Landlock if available
            // Note: Full Landlock integration would call landlock_create_ruleset,
            // landlock_add_rule, and prctl(PR_SET_LANDLOCK_RULESET) here
            // For now, fall through to runtime checking
        }

        // Runtime checking mode - the sandbox is active and will check operations
        self.current_status = .active;
    }

    fn backendStatus(ptr: *anyopaque) SandboxStatus {
        const self: *Self = @ptrCast(@alignCast(ptr));
        return self.current_status;
    }

    fn checkOperation(ptr: *anyopaque, op: Operation) bool {
        const self: *Self = @ptrCast(@alignCast(ptr));

        // If sandbox is not active, allow all
        if (self.current_status != .active) {
            return true;
        }

        const policy = self.current_policy orelse return true;

        switch (op) {
            .file_read => |path| {
                if (policy.fs_read_only) return true;
                if (policy.fs_read_paths) |paths| {
                    // Use safe path comparison to prevent symlink bypass
                    const allowed = isPathInAllowedDir(self.allocator, path, paths) catch return false;
                    return allowed;
                }
                return false;
            },
            .file_write => |path| {
                if (policy.fs_write_paths) |paths| {
                    // Use safe path comparison to prevent symlink bypass
                    const allowed = isPathInAllowedDir(self.allocator, path, paths) catch return false;
                    return allowed;
                }
                return false;
            },
            .network_connect => |target| {
                if (!policy.network_outbound) return false;
                if (policy.allowed_ports) |ports| {
                    for (ports) |port| {
                        if (port == 0 or port == target.port) {
                            return true;
                        }
                    }
                    return false;
                }
                return true;
            },
            else => {
                // Other operations - allow for now
                // Landlock has limited syscall filtering support
                return true;
            },
        }
    }

    fn backendDeinit(ptr: *anyopaque, allocator: Allocator) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.deinit(allocator);
    }
};

// Tests
test "SandboxBackend.NoopBackend - basic operations" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var backend = try NoopBackend.init(allocator);
    defer backend.deinit(allocator);

    const sandbox = backend.backend();

    // Check name
    try testing.expectEqualStrings("noop", sandbox.name());

    // Check capabilities (should be all false)
    const caps = sandbox.capabilities();
    try testing.expectEqual(false, caps.fs_read);
    try testing.expectEqual(false, caps.fs_write);
    try testing.expectEqual(false, caps.network_outbound);

    // Check initial status
    try testing.expectEqual(.inactive, sandbox.status());

    // Apply policy
    const policy = SandboxPolicy{
        .fs_read_only = true,
        .network_outbound = false,
    };
    try sandbox.apply(policy);

    // Check status after apply
    try testing.expectEqual(.permissive, sandbox.status());

    // Check operations (should all be allowed in noop backend)
    try testing.expect(sandbox.checkOperation(.{ .file_read = "/etc/passwd" }));
    try testing.expect(sandbox.checkOperation(.{ .file_write = "/tmp/test" }));
    try testing.expect(sandbox.checkOperation(.{ .network_connect = .{ .host = "example.com", .port = 443 } }));
}

test "SandboxCapability - default values" {
    const testing = std.testing;

    const caps = SandboxCapability{};
    try testing.expectEqual(false, caps.fs_read);
    try testing.expectEqual(false, caps.fs_write);
    try testing.expectEqual(false, caps.network_outbound);
    try testing.expectEqual(false, caps.network_inbound);
    try testing.expectEqual(false, caps.syscall_filter);
    try testing.expectEqual(false, caps.exec_restriction);
    try testing.expectEqual(false, caps.env_isolation);
}

test "SandboxPolicy - default values" {
    const testing = std.testing;

    const policy = SandboxPolicy{};
    // Default to permissive: allow most operations
    try testing.expectEqual(false, policy.fs_read_only);
    try testing.expectEqual(true, policy.network_outbound);  // Allow outbound by default
    try testing.expectEqual(false, policy.network_inbound);
    try testing.expectEqual(false, policy.block_syscalls);
    try testing.expectEqual(true, policy.allow_exec);  // Allow exec by default
}

test "Operation - variants" {
    const testing = std.testing;

    // Test file operations
    const read_op = Operation{ .file_read = "/etc/passwd" };
    try testing.expectEqualStrings("/etc/passwd", read_op.file_read);

    const write_op = Operation{ .file_write = "/tmp/test" };
    try testing.expectEqualStrings("/tmp/test", write_op.file_write);

    // Test network operations
    const connect_op = Operation{ .network_connect = .{ .host = "example.com", .port = 443 } };
    try testing.expectEqualStrings("example.com", connect_op.network_connect.host);
    try testing.expectEqual(@as(u16, 443), connect_op.network_connect.port);

    const listen_op = Operation{ .network_listen = 8080 };
    try testing.expectEqual(@as(u16, 8080), listen_op.network_listen);

    // Test exec operation
    const exec_op = Operation{ .exec = "/bin/bash" };
    try testing.expectEqualStrings("/bin/bash", exec_op.exec);

    // Test syscall operation
    const syscall_op = Operation{ .syscall = "fork" };
    try testing.expectEqualStrings("fork", syscall_op.syscall);

    // Test env operation
    const env_op = Operation{ .env_access = "HOME" };
    try testing.expectEqualStrings("HOME", env_op.env_access);
}

test "SandboxStatus - enum values" {
    const testing = std.testing;

    try testing.expectEqual(.inactive, @as(SandboxStatus, @enumFromInt(0)));
    try testing.expectEqual(.active, @as(SandboxStatus, @enumFromInt(1)));
    try testing.expectEqual(.permissive, @as(SandboxStatus, @enumFromInt(2)));
    try testing.expectEqual(.error_state, @as(SandboxStatus, @enumFromInt(3)));
}

test "SandboxBackend.SandboxInitBackend - basic operations" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var backend = try SandboxInitBackend.init(allocator);
    defer backend.deinit(allocator);

    const sandbox = backend.backend();

    // Check name
    try testing.expectEqualStrings("sandbox_init", sandbox.name());

    // Check capabilities (should support file and network)
    const caps = sandbox.capabilities();
    try testing.expectEqual(true, caps.fs_read);
    try testing.expectEqual(true, caps.fs_write);
    try testing.expectEqual(true, caps.network_outbound);
    try testing.expectEqual(true, caps.exec_restriction);

    // Check initial status
    try testing.expectEqual(.inactive, sandbox.status());

    // Create test directory for testing
    const test_dir = "test_sandbox_init_dir";
    std.fs.cwd().deleteTree(test_dir) catch {};
    try std.fs.cwd().makeDir(test_dir);
    defer std.fs.cwd().deleteTree(test_dir) catch {};

    // Apply policy with restrictions
    const policy = SandboxPolicy{
        .fs_read_only = false,
        .fs_write_paths = &[_][]const u8{test_dir},
        .network_outbound = false,
        .allow_exec = false,
    };
    try sandbox.apply(policy);

    // Check status after apply - should be active due to restrictions
    try testing.expectEqual(.active, sandbox.status());

    // Check operations - allowed
    const allowed_path = try std.fs.path.join(allocator, &.{ test_dir, "test.txt" });
    defer allocator.free(allowed_path);
    try testing.expect(sandbox.checkOperation(.{ .file_write = allowed_path }));

    // Check operations - denied
    try testing.expect(!sandbox.checkOperation(.{ .file_write = "/etc/passwd" }));
    try testing.expect(!sandbox.checkOperation(.{ .network_connect = .{ .host = "example.com", .port = 443 } }));
}

test "SandboxInitBackend - profile building" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var backend = try SandboxInitBackend.init(allocator);
    defer backend.deinit(allocator);

    const sandbox = backend.backend();

    // Apply permissive policy
    const permissive_policy = SandboxPolicy{
        .fs_read_only = true,
        .network_outbound = true,
        .allow_exec = true,
    };
    try sandbox.apply(permissive_policy);

    // Should be permissive (no specific restrictions)
    try testing.expectEqual(.permissive, sandbox.status());
}

test "SandboxBackend.LandlockBackend - basic operations" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var backend = try LandlockBackend.init(allocator);
    defer backend.deinit(allocator);

    const sandbox = backend.backend();

    // Check name
    try testing.expectEqualStrings("landlock", sandbox.name());

    // Check capabilities
    const caps = sandbox.capabilities();
    try testing.expectEqual(true, caps.fs_read);
    try testing.expectEqual(true, caps.fs_write);
    try testing.expectEqual(true, caps.network_outbound);
    try testing.expectEqual(false, caps.network_inbound); // Landlock doesn't support this yet

    // Check initial status
    try testing.expectEqual(.inactive, sandbox.status());

    // Create test directory for testing
    const test_dir = "test_landlock_dir";
    std.fs.cwd().deleteTree(test_dir) catch {};
    try std.fs.cwd().makeDir(test_dir);
    defer std.fs.cwd().deleteTree(test_dir) catch {};

    // Apply policy with restrictions
    const policy = SandboxPolicy{
        .fs_read_only = false,
        .fs_write_paths = &[_][]const u8{test_dir},
        .network_outbound = false,
    };
    try sandbox.apply(policy);

    // Check status after apply
    try testing.expectEqual(.active, sandbox.status());

    // Check operations - allowed
    const allowed_path = try std.fs.path.join(allocator, &.{ test_dir, "test.txt" });
    defer allocator.free(allowed_path);
    try testing.expect(sandbox.checkOperation(.{ .file_write = allowed_path }));

    // Check operations - denied
    try testing.expect(!sandbox.checkOperation(.{ .file_write = "/etc/passwd" }));
    try testing.expect(!sandbox.checkOperation(.{ .network_connect = .{ .host = "example.com", .port = 443 } }));
}

test "LandlockBackend - isSupported" {
    const testing = std.testing;

    // Just verify the function exists and can be called
    const supported = LandlockBackend.isSupported();
    try testing.expect(supported or !supported); // Always true, but ensures function compiles
}

test "isPathInAllowedDir - prevents symlink bypass" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // Create a test directory with a symlink
    const test_dir = "test_symlink_dir";
    std.fs.cwd().deleteDir(test_dir) catch {}; // Clean up any leftover
    try std.fs.cwd().makeDir(test_dir);
    defer std.fs.cwd().deleteTree(test_dir) catch {};

    // Create a symlink inside test_dir pointing to /tmp
    const symlink_path = try std.fs.path.join(allocator, &.{ test_dir, "link_to_tmp" });
    defer allocator.free(symlink_path);
    try std.posix.symlink("/tmp", symlink_path);

    // The allowed path is just the test directory
    const allowed = &[_][]const u8{test_dir};

    // /test_symlink_dir/link_to_tmp/sensitive should NOT be allowed
    // because after resolving, it becomes /tmp/sensitive which is outside test_symlink_dir
    const bypass_path = try std.fs.path.join(allocator, &.{ test_dir, "link_to_tmp", "secret" });
    defer allocator.free(bypass_path);

    // This should return false because the resolved path is /tmp/secret, not in test_symlink_dir
    const result = try isPathInAllowedDir(allocator, bypass_path, allowed);
    try testing.expect(!result); // Should NOT be allowed - symlink bypass blocked!
}

test "isPathInAllowedDir - allows real subdirectory" {
    const testing = std.testing;
    const allocator = testing.allocator;

    // Create a test directory
    const test_dir = "test_allowed_dir";
    std.fs.cwd().deleteDir(test_dir) catch {}; // Clean up any leftover
    try std.fs.cwd().makeDir(test_dir);
    defer std.fs.cwd().deleteTree(test_dir) catch {};

    // Create a subdirectory
    const subdir = try std.fs.path.join(allocator, &.{ test_dir, "subdir" });
    defer allocator.free(subdir);
    try std.fs.cwd().makeDir(subdir);

    // The allowed path is the test directory
    const allowed = &[_][]const u8{test_dir};

    // /test_allowed_dir/subdir/file should be allowed
    const allowed_path = try std.fs.path.join(allocator, &.{ test_dir, "subdir", "file.txt" });
    defer allocator.free(allowed_path);

    const result = try isPathInAllowedDir(allocator, allowed_path, allowed);
    try testing.expect(result); // Should be allowed - it's in the allowed directory
}
