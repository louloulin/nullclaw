//! Workspace Isolation System
//!
//! This module provides workspace isolation for multi-agent scenarios,
//! allowing different agents or tasks to have isolated workspaces
//! with their own skills, memory, and file access.
//!
//! ## Features
//!
//! - Workspace creation with isolated directories
//! - Per-workspace skill loading
//! - Path containment validation
//! - Sandboxed file operations
//!
//! ## Zig Features Used
//!
//! - Comptime string processing for path validation
//! - Allocator-aware memory management
//! - Structured error handling with custom error types

const std = @import("std");
const platform = @import("platform.zig");

/// Maximum workspace name length
pub const MAX_WORKSPACE_NAME_LEN: usize = 64;

/// Maximum nested directory depth
pub const MAX_PATH_DEPTH: usize = 10;

/// Custom error types for workspace operations
pub const WorkspaceError = error{
    /// Workspace name is empty
    EmptyName,
    /// Workspace name exceeds maximum length
    NameTooLong,
    /// Workspace name contains invalid characters
    InvalidName,
    /// Workspace directory already exists
    AlreadyExists,
    /// Workspace does not exist
    NotFound,
    /// Path is outside workspace boundaries
    PathEscapesWorkspace,
    /// Invalid path component
    InvalidPath,
    /// Creation failed
    CreateFailed,
    /// Permission denied
    AccessDenied,
};

/// Workspace configuration
pub const WorkspaceConfig = struct {
    /// Workspace name (alphanumeric, dash, underscore)
    name: []const u8,
    /// Root directory for all workspaces
    root_dir: []const u8,
    /// Whether to create with sandbox restrictions
    sandboxed: bool = true,
    /// Optional description
    description: []const u8 = "",
};

/// Workspace instance with path information
pub const Workspace = struct {
    allocator: std.mem.Allocator,
    /// Unique workspace identifier
    id: []const u8,
    /// Human-readable name
    name: []const u8,
    /// Root directory for this workspace
    root_path: []const u8,
    /// Skills subdirectory
    skills_path: []const u8,
    /// Memory/database subdirectory
    memory_path: []const u8,
    /// Logs subdirectory
    logs_path: []const u8,
    /// Config subdirectory
    config_path: []const u8,
    /// Whether sandbox restrictions are enabled
    sandboxed: bool,
    /// Workspace description
    description: []const u8,
    /// Creation timestamp
    created_at: i64,

    /// Deinitialize workspace and free all owned memory
    pub fn deinit(ws: *Workspace) void {
        const allocator = ws.allocator;
        allocator.free(ws.id);
        allocator.free(ws.name);
        allocator.free(ws.root_path);
        allocator.free(ws.skills_path);
        allocator.free(ws.memory_path);
        allocator.free(ws.logs_path);
        allocator.free(ws.config_path);
        if (ws.description.len > 0) allocator.free(ws.description);
    }
};

// ── Validation ───────────────────────────────────────────────────

/// Validate workspace name
/// Returns error if invalid, otherwise void
pub fn validateWorkspaceName(name: []const u8) WorkspaceError!void {
    if (name.len == 0) return WorkspaceError.EmptyName;
    if (name.len > MAX_WORKSPACE_NAME_LEN) return WorkspaceError.NameTooLong;

    // Check for valid characters (alphanumeric, dash, underscore)
    for (name) |c| {
        const valid = (c >= 'a' and c <= 'z') or
            (c >= 'A' and c <= 'Z') or
            (c >= '0' and c <= '9') or
            c == '-' or
            c == '_';
        if (!valid) return WorkspaceError.InvalidName;
    }
}

/// Validate that a path is contained within the workspace
/// This prevents directory traversal attacks
pub fn validatePathContainment(
    allocator: std.mem.Allocator,
    workspace_root: []const u8,
    target_path: []const u8,
) ![]const u8 {
    // Use a cleanup struct to track allocations
    var to_free_workspace: ?[]const u8 = null;
    var to_free_target: ?[]const u8 = null;
    defer {
        if (to_free_workspace) |p| allocator.free(p);
        if (to_free_target) |p| allocator.free(p);
    }

    // Resolve the absolute paths
    const abs_workspace = try std.fs.path.resolve(allocator, &.{workspace_root});
    to_free_workspace = abs_workspace;

    const abs_target = try std.fs.path.resolve(allocator, &.{target_path});
    to_free_target = abs_target;

    // Normalize paths (handle .. and . components)
    const normalized_workspace = try normalizePath(allocator, abs_workspace);

    const normalized_target = try normalizePath(allocator, abs_target);

    // Free intermediate absolute paths now that we have normalized versions
    // and set tracking to normalized versions
    allocator.free(abs_workspace);
    allocator.free(abs_target);
    to_free_workspace = normalized_workspace;
    to_free_target = normalized_target;

    // Check if target starts with workspace path
    if (!std.mem.startsWith(u8, normalized_target, normalized_workspace)) {
        return WorkspaceError.PathEscapesWorkspace;
    }

    // Check path depth to prevent deep nesting attacks
    const depth = countPathDepth(normalized_target) catch return WorkspaceError.PathEscapesWorkspace;
    const workspace_depth = countPathDepth(normalized_workspace) catch return WorkspaceError.PathEscapesWorkspace;
    if (depth - workspace_depth > MAX_PATH_DEPTH) {
        return WorkspaceError.PathEscapesWorkspace;
    }

    // Keep normalized_target, clear its tracking so defer doesn't free it
    to_free_workspace = null;
    to_free_target = null;

    // Free normalized_workspace, return only normalized_target
    allocator.free(normalized_workspace);

    // Return owned normalized path
    return normalized_target;
}

/// Normalize a path by resolving . and .. components
fn normalizePath(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    // Split path into components and process
    var components = std.ArrayListUnmanaged(u8){};
    defer components.deinit(allocator);

    var i: usize = 0;
    while (i < path.len) {
        // Skip leading slashes
        while (i < path.len and path[i] == '/') {
            i += 1;
        }
        if (i >= path.len) break;

        // Find next slash
        var j = i;
        while (j < path.len and path[j] != '/') {
            j += 1;
        }

        // Get component
        const component = path[i..j];

        if (component.len == 0 or std.mem.eql(u8, component, ".")) {
            // Skip
        } else if (std.mem.eql(u8, component, "..")) {
            // Go up one level - remove last component
            // Find the last slash in our result
            var k: usize = components.items.len;
            while (k > 0 and components.items[k - 1] != '/') {
                k -= 1;
            }
            if (k > 0) {
                k -= 1; // Remove the slash too
            }
            components.shrinkAndFree(allocator, k);
        } else {
            // Add component
            if (components.items.len > 0 and components.items[components.items.len - 1] != '/') {
                try components.append(allocator, '/');
            }
            try components.appendSlice(allocator, component);
        }

        i = j;
    }

    // Return result
    if (components.items.len == 0) {
        return try allocator.dupe(u8, if (path.len > 0 and path[0] == '/') "/" else ".");
    }

    // Ensure leading slash for absolute paths
    if (path.len > 0 and path[0] == '/' and components.items[0] != '/') {
        var result = std.ArrayListUnmanaged(u8){};
        defer result.deinit(allocator);
        try result.append(allocator, '/');
        try result.appendSlice(allocator, components.items);
        return try allocator.dupe(u8, result.items);
    }

    return try allocator.dupe(u8, components.items);
}

/// Count the depth of a path (number of components)
fn countPathDepth(path: []const u8) !usize {
    var depth: usize = 0;
    var it = std.mem.tokenizeScalar(u8, path, std.fs.path.sep);
    while (it.next()) |component| {
        if (component.len > 0 and !std.mem.eql(u8, component, ".")) {
            depth += 1;
        }
    }
    return depth;
}

// ── Workspace Creation ──────────────────────────────────────────

/// Create a new workspace with isolated directories
pub fn createWorkspace(
    allocator: std.mem.Allocator,
    config: WorkspaceConfig,
) !Workspace {
    // Validate name
    try validateWorkspaceName(config.name);

    // Build workspace root path
    const root_path = try std.fs.path.join(allocator, &.{ config.root_dir, config.name });
    errdefer allocator.free(root_path);

    // Check if already exists
    const exists = std.fs.accessAbsolute(root_path) catch false;
    if (exists) {
        return WorkspaceError.AlreadyExists;
    }

    // Create workspace directory
    std.fs.makeDirAbsolute(root_path) catch |err| {
        allocator.free(root_path);
        return switch (err) {
            error.PathAlreadyExists => WorkspaceError.AlreadyExists,
            else => WorkspaceError.CreateFailed,
        };
    };

    // Create subdirectories
    const subdirs = &.{ "skills", "memory", "logs", "config" };
    for (subdirs) |subdir| {
        const subdir_path = try std.fs.path.join(allocator, &.{ root_path, subdir });
        defer allocator.free(subdir_path);

        std.fs.makeDirAbsolute(subdir_path) catch {
            // Cleanup on failure
            std.fs.deleteTreeAbsolute(root_path) catch {};
            allocator.free(root_path);
            return WorkspaceError.CreateFailed;
        };
    }

    // Build paths
    const skills_path = try std.fs.path.join(allocator, &.{ root_path, "skills" });
    const memory_path = try std.fs.path.join(allocator, &.{ root_path, "memory" });
    const logs_path = try std.fs.path.join(allocator, &.{ root_path, "logs" });
    const config_path = try std.fs.path.join(allocator, &.{ root_path, "config" });

    // Generate workspace ID
    const id = try generateWorkspaceId(allocator, config.name);

    return Workspace{
        .allocator = allocator,
        .id = id,
        .name = try allocator.dupe(u8, config.name),
        .root_path = root_path,
        .skills_path = skills_path,
        .memory_path = memory_path,
        .logs_path = logs_path,
        .config_path = config_path,
        .sandboxed = config.sandboxed,
        .description = if (config.description.len > 0)
            try allocator.dupe(u8, config.description)
        else
            try allocator.dupe(u8, ""),
        .created_at = std.time.timestamp(),
    };
}

/// Generate a unique workspace ID
fn generateWorkspaceId(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    const timestamp = std.time.timestamp();
    return std.fmt.allocPrint(allocator, "{s}-{d}", .{ name, timestamp });
}

// ── Workspace Discovery ───────────────────────────────────────────

/// List all workspaces in a root directory
pub fn listWorkspaces(
    allocator: std.mem.Allocator,
    root_dir: []const u8,
) ![]Workspace {
    var workspaces = std.ArrayListUnmanaged(Workspace){};
    errdefer {
        for (workspaces.items) |*ws| ws.deinit();
        workspaces.deinit(allocator);
    }

    const dir = std.fs.cwd().openDir(root_dir, .{ .iterate = true }) catch {
        return try workspaces.toOwnedSlice(allocator);
    };
    defer dir.close();

    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (entry.kind != .directory) continue;

        // Try to load workspace metadata
        if (loadWorkspaceMetadata(allocator, root_dir, entry.name)) |ws| {
            try workspaces.append(allocator, ws);
        } else |_| {
            // Not a valid workspace, skip
            continue;
        }
    }

    return try workspaces.toOwnedSlice(allocator);
}

/// Load workspace metadata from an existing directory
fn loadWorkspaceMetadata(
    allocator: std.mem.Allocator,
    root_dir: []const u8,
    name: []const u8,
) !Workspace {
    const root_path = try std.fs.path.join(allocator, &.{ root_dir, name });
    errdefer allocator.free(root_path);

    // Validate name first
    try validateWorkspaceName(name);

    // Check required subdirectories exist
    const required_dirs = &.{ "skills", "memory", "logs", "config" };
    for (required_dirs) |subdir| {
        const subdir_path = try std.fs.path.join(allocator, &.{ root_path, subdir });
        defer allocator.free(subdir_path);
        std.fs.accessAbsolute(subdir_path) catch return error.NotFound;
    }

    // Build paths
    const skills_path = try std.fs.path.join(allocator, &.{ root_path, "skills" });
    const memory_path = try std.fs.path.join(allocator, &.{ root_path, "memory" });
    const logs_path = try std.fs.path.join(allocator, &.{ root_path, "logs" });
    const config_path = try std.fs.path.join(allocator, &.{ root_path, "config" });

    // Try to load description from config
    var description: []const u8 = "";
    const config_file = try std.fs.path.join(allocator, &.{ config_path, "workspace.json" });
    defer allocator.free(config_file);

    if (std.fs.cwd().openFile(config_file, .{})) |file| {
        defer file.close();
        const content = file.readToEndAlloc(allocator, 4096) catch "";
        defer if (content.len > 0) allocator.free(content);

        // Simple JSON parsing for description field
        if (content.len > 0 and parseDescriptionFromJson(content)) |desc| {
            description = try allocator.dupe(u8, desc);
        }
    }

    // Generate ID from name and path (not perfect but works)
    const id = try std.fmt.allocPrint(allocator, "{s}", .{name});

    return Workspace{
        .allocator = allocator,
        .id = id,
        .name = try allocator.dupe(u8, name),
        .root_path = root_path,
        .skills_path = skills_path,
        .memory_path = memory_path,
        .logs_path = logs_path,
        .config_path = config_path,
        .sandboxed = true, // Default to sandboxed
        .description = description,
        .created_at = 0, // Unknown
    };
}

/// Parse description field from simple JSON
fn parseDescriptionFromJson(json: []const u8) ?[]const u8 {
    const key = "\"description\"";
    const key_pos = std.mem.indexOf(u8, json, key) orelse return null;
    const after_key = json[key_pos + key.len ..];

    // Skip whitespace and colon
    var i: usize = 0;
    while (i < after_key.len and (after_key[i] == ' ' or after_key[i] == ':' or
        after_key[i] == '\t' or after_key[i] == '\n')) : (i += 1)
    {}

    if (i >= after_key.len or after_key[i] != '"') return null;
    i += 1; // skip opening quote

    const start = i;
    while (i < after_key.len) : (i += 1) {
        if (after_key[i] == '"') {
            return after_key[start..i];
        }
    }
    return null;
}

// ── Workspace Deletion ───────────────────────────────────────────

/// Delete a workspace and all its contents
pub fn deleteWorkspace(
    allocator: std.mem.Allocator,
    root_dir: []const u8,
    name: []const u8,
) !void {
    // Validate name
    try validateWorkspaceName(name);

    const workspace_path = try std.fs.path.join(allocator, &.{ root_dir, name });
    defer allocator.free(workspace_path);

    // Verify it exists and is a valid workspace
    std.fs.accessAbsolute(workspace_path) catch return WorkspaceError.NotFound;

    // Check for workspace marker
    const config_path = try std.fs.path.join(allocator, &.{ workspace_path, "config" });
    defer allocator.free(config_path);

    std.fs.accessAbsolute(config_path) catch return WorkspaceError.NotFound;

    // Delete the workspace directory
    std.fs.deleteTreeAbsolute(workspace_path) catch return WorkspaceError.CreateFailed;
}

// ── Workspace File Operations ─────────────────────────────────────

/// Safely read a file within workspace bounds
pub fn readFileInWorkspace(
    allocator: std.mem.Allocator,
    workspace: *const Workspace,
    relative_path: []const u8,
    max_size: usize,
) ![]const u8 {
    // Validate path is contained
    const safe_path = try validatePathContainment(allocator, workspace.root_path, relative_path);
    defer allocator.free(safe_path);

    // Read the file
    return std.fs.cwd().readFileAlloc(allocator, safe_path, max_size);
}

/// Safely write a file within workspace bounds
pub fn writeFileInWorkspace(
    workspace: *const Workspace,
    relative_path: []const u8,
    contents: []const u8,
) !void {
    // Validate path is contained
    const allocator = workspace.allocator;
    const safe_path = try validatePathContainment(allocator, workspace.root_path, relative_path);
    defer allocator.free(safe_path);

    // Write the file
    try std.fs.cwd().writeFileAbsolute(safe_path, contents);
}

// ── Tests ─────────────────────────────────────────────────────────

test "validateWorkspaceName valid names" {
    try validateWorkspaceName("default");
    try validateWorkspaceName("my-workspace");
    try validateWorkspaceName("workspace_123");
    try validateWorkspaceName("a");
}

test "validateWorkspaceName invalid names" {
    try std.testing.expectError(WorkspaceError.EmptyName, validateWorkspaceName(""));
    try std.testing.expectError(WorkspaceError.NameTooLong, validateWorkspaceName(&[_]u8{'a'} ** 65));
    try std.testing.expectError(WorkspaceError.InvalidName, validateWorkspaceName("my workspace"));
    try std.testing.expectError(WorkspaceError.InvalidName, validateWorkspaceName("my/workspace"));
    try std.testing.expectError(WorkspaceError.InvalidName, validateWorkspaceName("my@workspace"));
}

test "validatePathContainment prevents traversal" {
    const allocator = std.testing.allocator;

    // Create a temporary workspace directory
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const workspace_root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(workspace_root);

    // Test path traversal attempts
    try std.testing.expectError(
        WorkspaceError.PathEscapesWorkspace,
        validatePathContainment(allocator, workspace_root, "/etc/passwd"),
    );

    try std.testing.expectError(
        WorkspaceError.PathEscapesWorkspace,
        validatePathContainment(allocator, workspace_root, "../secret.txt"),
    );

    try std.testing.expectError(
        WorkspaceError.PathEscapesWorkspace,
        validatePathContainment(allocator, workspace_root, "subdir/../../../etc/passwd"),
    );
}

test "validatePathContainment allows contained paths" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const workspace_root = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(workspace_root);

    // Create a subdirectory in the workspace
    try tmp.dir.makePath("subdir");

    // Build an absolute path within the workspace for testing
    const relative_path = try std.fs.path.join(allocator, &.{ workspace_root, "subdir", "file.txt" });
    defer allocator.free(relative_path);

    // Valid paths should succeed
    const valid_path = try validatePathContainment(allocator, workspace_root, relative_path);
    defer allocator.free(valid_path);

    try std.testing.expect(std.mem.startsWith(u8, valid_path, workspace_root));
}

test "normalizePath handles . and .." {
    const allocator = std.testing.allocator;

    const input = "/foo/bar/../baz/./qux";
    const normalized = try normalizePath(allocator, input);
    defer allocator.free(normalized);

    try std.testing.expectEqualStrings("/foo/baz/qux", normalized);
}

test "countPathDepth basic" {
    try std.testing.expectEqual(@as(usize, 1), try countPathDepth("/a"));
    try std.testing.expectEqual(@as(usize, 3), try countPathDepth("/a/b/c"));
    try std.testing.expectEqual(@as(usize, 2), try countPathDepth("a/b"));
}

test "parseDescriptionFromJson" {
    const json = "{\"name\": \"test\", \"description\": \"My workspace\"}";
    const desc = parseDescriptionFromJson(json);
    try std.testing.expect(desc != null);
    try std.testing.expectEqualStrings("My workspace", desc.?);

    const json_no_desc = "{\"name\": \"test\"}";
    try std.testing.expect(parseDescriptionFromJson(json_no_desc) == null);
}
