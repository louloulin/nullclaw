//! Sandbox Manager — coordinates sandbox backends and policies.
//!
//! This module provides a unified interface for managing sandbox instances
//! across different platforms.
//!
//! ## Usage
//!
//! ```zig
//! const manager = try SandboxManager.init(allocator);
//! defer manager.deinit();
//!
//! // Detect and create appropriate backend
//! try manager.detectBackend();
//!
//! // Create and apply policy
//! var policy = try manager.createDefaultPolicy();
//! try manager.applyPolicy(policy);
//!
//! // Check operations
//! if (try manager.checkOperation(.{ .file_read = "/path/to/file" })) {
//!     // Operation allowed
//! }
//! ```

const std = @import("std");
const backend_mod = @import("backend.zig");
const policy_mod = @import("policy.zig");

const SandboxBackend = backend_mod.SandboxBackend;
const SandboxPolicy = backend_mod.SandboxPolicy;
const SandboxStatus = backend_mod.SandboxStatus;
const SandboxCapability = backend_mod.SandboxCapability;
const NoopBackend = backend_mod.NoopBackend;
const SandboxInitBackend = backend_mod.SandboxInitBackend;
const LandlockBackend = backend_mod.LandlockBackend;
const Allocator = std.mem.Allocator;

/// Supported sandbox backend types
pub const BackendType = enum {
    none,
    noop,
    landlock,
    sandbox_init,
};

/// Sandbox Manager configuration
pub const SandboxManagerConfig = struct {
    /// Preferred backend type (auto-detect if null)
    preferred_backend: ?BackendType = null,

    /// Enable permissive mode (for development)
    permissive: bool = false,

    /// Log sandbox decisions
    verbose: bool = false,
};

/// Backend storage - holds the actual backend instance
const BackendInstance = union(BackendType) {
    none,
    noop: NoopBackend,
    landlock: LandlockBackend,
    sandbox_init: SandboxInitBackend,

    fn deinit(self: *BackendInstance, allocator: Allocator) void {
        switch (self.*) {
            .none => {},
            .noop => |*b| b.deinit(allocator),
            .landlock => |*b| b.deinit(allocator),
            .sandbox_init => |*b| b.deinit(allocator),
        }
    }

    fn backend(self: *BackendInstance) SandboxBackend {
        switch (self.*) {
            .none => unreachable, // Should never be called when type is none
            .noop => |*b| return b.backend(),
            .landlock => |*b| return b.backend(),
            .sandbox_init => |*b| return b.backend(),
        }
    }
};

/// Sandbox Manager
///
/// Coordinates sandbox backends and provides a unified interface
/// for sandbox management across different platforms.
pub const SandboxManager = struct {
    const Self = @This();

    allocator: Allocator,
    backend_instance: BackendInstance = .none,
    backend_type: BackendType = .none,
    config: SandboxManagerConfig,
    policy: ?SandboxPolicy = null,

    /// Initialize the sandbox manager
    pub fn init(allocator: Allocator, config: SandboxManagerConfig) !Self {
        return .{
            .allocator = allocator,
            .config = config,
        };
    }

    /// Clean up resources
    pub fn deinit(self: *Self) void {
        self.backend_instance.deinit(self.allocator);
        if (self.policy) |p| {
            // Policy doesn't own any heap-allocated memory
            // but we keep the pointer for reference
            _ = p;
        }
    }

    /// Detect and create the appropriate backend for the current platform
    pub fn detectBackend(self: *Self) !void {
        // If preferred backend specified, use it
        if (self.config.preferred_backend) |backend_type| {
            switch (backend_type) {
                .noop => {
                    const noop = try NoopBackend.init(self.allocator);
                    self.backend_instance = .{ .noop = noop };
                    self.backend_type = .noop;
                    return;
                },
                .landlock => {
                    if (LandlockBackend.isSupported()) {
                        const landlock = try LandlockBackend.init(self.allocator);
                        self.backend_instance = .{ .landlock = landlock };
                        self.backend_type = .landlock;
                        return;
                    }
                },
                .sandbox_init => {
                    const sandbox_init = try SandboxInitBackend.init(self.allocator);
                    self.backend_instance = .{ .sandbox_init = sandbox_init };
                    self.backend_type = .sandbox_init;
                    return;
                },
                .none => {},
            }
        }

        // Auto-detect based on platform
        if (comptime @import("builtin").os.tag == .macos) {
            // Try macOS sandbox_init first
            const sandbox_init = try SandboxInitBackend.init(self.allocator);
            self.backend_instance = .{ .sandbox_init = sandbox_init };
            self.backend_type = .sandbox_init;
            return;
        } else if (comptime @import("builtin").os.tag == .linux) {
            // Try Linux Landlock
            if (LandlockBackend.isSupported()) {
                const landlock = try LandlockBackend.init(self.allocator);
                self.backend_instance = .{ .landlock = landlock };
                self.backend_type = .landlock;
                return;
            }
        }

        // Fall back to no-op backend
        const noop = try NoopBackend.init(self.allocator);
        self.backend_instance = .{ .noop = noop };
        self.backend_type = .noop;
    }

    /// Get the current backend type
    pub fn getBackendType(self: *Self) BackendType {
        return self.backend_type;
    }

    /// Get backend capabilities
    pub fn getCapabilities(self: *Self) ?SandboxCapability {
        if (self.backend_type != .none) {
            return self.backend_instance.backend().capabilities();
        }
        return null;
    }

    /// Create a default policy based on current backend
    pub fn createDefaultPolicy(self: *Self) !SandboxPolicy {
        // If permissive mode, return an empty permissive policy
        if (self.config.permissive) {
            return SandboxPolicy{};
        }

        // Default restrictive policy
        return SandboxPolicy{
            .fs_read_only = false,
            .fs_write_paths = &[_][]const u8{},
            .network_outbound = false,
            .allow_exec = false,
        };
    }

    /// Apply a sandbox policy
    pub fn applyPolicy(self: *Self, sandbox_policy: SandboxPolicy) !void {
        if (self.backend_type != .none) {
            try self.backend_instance.backend().apply(sandbox_policy);
            self.policy = sandbox_policy;
        } else {
            return error.NoBackend;
        }
    }

    /// Get current sandbox status
    pub fn getStatus(self: *Self) ?SandboxStatus {
        if (self.backend_type != .none) {
            return self.backend_instance.backend().status();
        }
        return null;
    }

    /// Check if a specific operation is allowed
    pub fn checkOperation(self: *Self, op: backend_mod.Operation) !bool {
        if (self.backend_type != .none) {
            return self.backend_instance.backend().checkOperation(op);
        }
        return true; // Allow if no backend
    }

    /// Check if sandbox is active
    pub fn isActive(self: *Self) bool {
        if (self.getStatus()) |status| {
            return status == .active;
        }
        return false;
    }

    /// Get backend name
    pub fn getBackendName(self: *Self) ?[]const u8 {
        if (self.backend_type != .none) {
            return self.backend_instance.backend().name();
        }
        return null;
    }
};

// ============================================================================
// Tests
//

test "SandboxManager - init and deinit" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var manager = try SandboxManager.init(allocator, .{});
    defer manager.deinit();

    // Check initial state
    try testing.expectEqual(BackendType.none, manager.getBackendType());
    try testing.expectEqual(null, manager.getStatus());
}

test "SandboxManager - detect backend" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var manager = try SandboxManager.init(allocator, .{});
    defer manager.deinit();

    // Detect backend
    try manager.detectBackend();

    // Should have a backend now
    try testing.expect(manager.getBackendType() != .none);
    try testing.expect(manager.getBackendName() != null);

    // Should have capabilities
    if (manager.getCapabilities()) |caps| {
        // Just verify we got some capability info
        try testing.expect(caps.fs_read or caps.fs_write or caps.network_outbound);
    }
}

test "SandboxManager - apply policy" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var manager = try SandboxManager.init(allocator, .{});
    defer manager.deinit();

    // Detect and apply policy
    try manager.detectBackend();

    const sandbox_policy = SandboxPolicy{
        .fs_read_only = true,
        .network_outbound = false,
        .allow_exec = false,
    };
    try manager.applyPolicy(sandbox_policy);

    // Status should not be inactive
    const status = manager.getStatus();
    try testing.expect(status != null);
    if (status) |s| {
        try testing.expect(s != .inactive);
    }
}

test "SandboxManager - check operation" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var manager = try SandboxManager.init(allocator, .{});
    defer manager.deinit();

    // Detect backend
    try manager.detectBackend();

    // Create test directory for testing
    const test_dir = "test_manager_dir";
    std.fs.cwd().deleteTree(test_dir) catch {};
    try std.fs.cwd().makeDir(test_dir);
    defer std.fs.cwd().deleteTree(test_dir) catch {};

    // Apply a restrictive policy
    const sandbox_policy = SandboxPolicy{
        .fs_write_paths = &[_][]const u8{test_dir},
    };
    try manager.applyPolicy(sandbox_policy);

    // Check operations
    const allowed_path = try std.fs.path.join(allocator, &.{ test_dir, "file.txt" });
    defer allocator.free(allowed_path);
    const allowed = try manager.checkOperation(.{ .file_write = allowed_path });
    const denied = try manager.checkOperation(.{ .file_write = "/etc/passwd" });

    try testing.expect(allowed);
    try testing.expect(!denied);
}

test "SandboxManager - permissive mode" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var manager = try SandboxManager.init(allocator, .{
        .permissive = true,
    });
    defer manager.deinit();

    // Detect backend
    try manager.detectBackend();

    // Create default policy (should be permissive)
    const sandbox_policy = try manager.createDefaultPolicy();

    // Apply policy
    try manager.applyPolicy(sandbox_policy);

    // In permissive mode, operations should be allowed
    if (manager.getStatus()) |status| {
        try testing.expect(status == .permissive);
    }
}
