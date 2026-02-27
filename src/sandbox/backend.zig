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

    /// Allowed filesystem write paths (null = no writes)
    fs_write_paths: ?[]const []const u8 = null,

    /// Allow outbound network access
    network_outbound: bool = false,

    /// Allow inbound network access (servers)
    network_inbound: bool = false,

    /// Allowed network ports (null = all ports)
    allowed_ports: ?[]const u16 = null,

    /// Block dangerous system calls (e.g., fork, exec)
    block_syscalls: bool = false,

    /// List of blocked syscalls (backend-specific)
    blocked_syscall_list: ?[]const []const u8 = null,

    /// Allow executing external processes
    allow_exec: bool = false,

    /// Environment variables to isolate (null = all)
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
    try testing.expectEqual(false, policy.fs_read_only);
    try testing.expectEqual(false, policy.network_outbound);
    try testing.expectEqual(false, policy.network_inbound);
    try testing.expectEqual(false, policy.block_syscalls);
    try testing.expectEqual(false, policy.allow_exec);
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
