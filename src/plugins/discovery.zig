//! Plugin Discovery System
//!
//! This module provides advanced plugin discovery with priority-based search paths.
//! It follows OpenClaw's plugin discovery design:
//! - Config paths: `plugins.load.paths` (highest priority)
//! - Workspace extensions: `<workspace>/.openclaw/extensions/`
//! - Global extensions: `~/.openclaw/extensions/`
//! - Built-in extensions: `extensions/` (lowest priority, requires explicit enable)

const std = @import("std");
const loader = @import("loader.zig");
const PluginLoader = loader.PluginLoader;
const PluginManifest = loader.PluginManifest;

/// Priority levels for plugin discovery paths
pub const SearchPriority = enum(u8) {
    config = 0,     // plugins.load.paths (highest)
    workspace = 1,  // <workspace>/.openclaw/extensions/
    global = 2,     // ~/.openclaw/extensions/
    builtin = 3,    // extensions/ (lowest)
};

/// A search path with its priority
pub const SearchPath = struct {
    path: []const u8,
    priority: SearchPriority,

    pub fn lessThan(context: void, a: SearchPath, b: SearchPath) bool {
        _ = context;
        return @intFromEnum(a.priority) < @intFromEnum(b.priority);
    }
};

/// Discovery configuration
pub const DiscoveryConfig = struct {
    /// Explicit search paths from config (highest priority)
    config_paths: []const []const u8 = &.{},
    /// Workspace directory for workspace extensions
    workspace_dir: ?[]const u8 = null,
    /// Home directory for global extensions
    home_dir: ?[]const u8 = null,
    /// Built-in extensions directory
    builtin_dir: ?[]const u8 = null,
    /// Whether to enable built-in extensions (disabled by default)
    builtin_enabled: bool = false,
    /// Whether to log discovery progress
    verbose: bool = false,

    /// Resolve the default search paths based on environment.
    pub fn resolveDefaultPaths(
        allocator: std.mem.Allocator,
        workspace_cwd: ?[]const u8,
    ) !DiscoveryConfig {
        var config = DiscoveryConfig{};

        // Get home directory
        if (std.posix.getenv("HOME")) |home| {
            config.home_dir = try allocator.dupe(u8, home);
        }

        // Get current working directory as workspace
        if (workspace_cwd) |cwd| {
            config.workspace_dir = try allocator.dupe(u8, cwd);
        } else {
            config.workspace_dir = try std.fs.cwd().realpathAlloc(allocator, ".");
        }

        return config;
    }
};

/// Plugin discovery system with priority-based search
pub const PluginDiscovery = struct {
    allocator: std.mem.Allocator,
    /// The underlying plugin loader
    loader: PluginLoader,
    /// All search paths with priorities
    search_paths: []SearchPath,
    /// Discovery configuration
    config: DiscoveryConfig,

    const Self = @This();

    /// Initialize plugin discovery with configuration.
    pub fn init(allocator: std.mem.Allocator, config: DiscoveryConfig) !Self {
        var ldr = PluginLoader.init(allocator);
        errdefer ldr.deinit();

        var discovery = Self{
            .allocator = allocator,
            .loader = ldr,
            .search_paths = &.{},
            .config = config,
        };

        discovery.loader.verbose = config.verbose;

        // Build search paths based on configuration
        try discovery.buildSearchPaths();

        return discovery;
    }

    /// Deinitialize and free resources.
    pub fn deinit(discovery: *Self) void {
        for (discovery.search_paths) |sp| {
            discovery.allocator.free(sp.path);
        }
        discovery.allocator.free(discovery.search_paths);
        discovery.loader.deinit();
    }

    /// Build search paths based on configuration and priorities.
    fn buildSearchPaths(discovery: *Self) !void {
        var paths = try std.ArrayList(SearchPath).initCapacity(discovery.allocator, 4);
        errdefer paths.deinit(discovery.allocator);

        // 1. Config paths (highest priority)
        for (discovery.config.config_paths) |p| {
            try paths.append(discovery.allocator, .{
                .path = try discovery.allocator.dupe(u8, p),
                .priority = .config,
            });
        }

        // 2. Workspace extensions
        if (discovery.config.workspace_dir) |dir| {
            const workspace_path = try std.fs.path.join(discovery.allocator, &.{ dir, ".openclaw", "extensions" });
            errdefer discovery.allocator.free(workspace_path);
            try paths.append(discovery.allocator, .{
                .path = workspace_path,
                .priority = .workspace,
            });
        }

        // 3. Global extensions (~/.openclaw/extensions/)
        if (discovery.config.home_dir) |home| {
            const global_path = try std.fs.path.join(discovery.allocator, &.{ home, ".openclaw", "extensions" });
            errdefer discovery.allocator.free(global_path);
            try paths.append(discovery.allocator, .{
                .path = global_path,
                .priority = .global,
            });
        }

        // 4. Built-in extensions (lowest priority, only if enabled)
        if (discovery.config.builtin_enabled and discovery.config.builtin_dir != null) {
            try paths.append(discovery.allocator, .{
                .path = try discovery.allocator.dupe(u8, discovery.config.builtin_dir.?),
                .priority = .builtin,
            });
        }

        // Sort by priority (lowest enum value = highest priority)
        std.mem.sort(SearchPath, paths.items, {}, SearchPath.lessThan);

        discovery.search_paths = try paths.toOwnedSlice(discovery.allocator);

        // Add paths to the underlying loader (in priority order)
        for (discovery.search_paths) |sp| {
            try discovery.loader.addSearchPath(sp.path);
        }
    }

    /// Discover all plugins across all search paths.
    /// Returns manifests sorted by priority (config first, then workspace, global, builtin).
    pub fn discover(discovery: *Self) ![]PluginManifest {
        return discovery.loader.discover();
    }

    /// Discover plugins from a specific priority level only.
    pub fn discoverFromPriority(discovery: *Self, priority: SearchPriority) ![]PluginManifest {
        var manifests = std.ArrayList(PluginManifest).init(discovery.allocator);
        errdefer {
            for (manifests.items) |*m| {
                m.deinit();
            }
            manifests.deinit();
        }

        for (discovery.search_paths) |sp| {
            if (sp.priority == priority) {
                discovery.loader.searchDirectory(sp.path, &manifests) catch |err| {
                    if (discovery.config.verbose) {
                        std.log.warn("Failed to search {s}: {}", .{ sp.path, err });
                    }
                };
            }
        }

        return manifests.toOwnedSlice(discovery.allocator);
    }

    /// Get search paths at a specific priority level.
    pub fn getPathsForPriority(discovery: *const Self, priority: SearchPriority) []const []const u8 {
        var result = std.ArrayList([]const u8).init(discovery.allocator);
        defer result.deinit(discovery.allocator);

        for (discovery.search_paths) |sp| {
            if (sp.priority == priority) {
                result.append(discovery.allocator, sp.path) catch continue;
            }
        }

        return result.toOwnedSlice(discovery.allocator) catch &.{};
    }

    /// Check if a plugin ID is already discovered from a higher priority source.
    /// Returns the priority of the existing plugin, or null if not found.
    pub fn findExistingPlugin(discovery: *const Self, plugin_id: []const u8, manifests: []const PluginManifest) ?SearchPriority {
        for (discovery.search_paths) |sp| {
            for (manifests) |m| {
                if (std.mem.eql(u8, m.id, plugin_id)) {
                    return sp.priority;
                }
            }
        }
        return null;
    }
};

/// Create a discovery system with default paths for the current environment.
pub fn createWithDefaults(allocator: std.mem.Allocator, verbose: bool) !PluginDiscovery {
    var config = try DiscoveryConfig.resolveDefaultPaths(allocator, null);
    config.verbose = verbose;

    // Set default built-in directory (relative to current working directory)
    config.builtin_dir = try allocator.dupe(u8, "extensions");
    config.builtin_enabled = false; // Disabled by default

    return PluginDiscovery.init(allocator, config);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

test "DiscoveryConfig default" {
    const config = DiscoveryConfig{};
    try std.testing.expectEqual(@as(usize, 0), config.config_paths.len);
    try std.testing.expect(!config.builtin_enabled);
    try std.testing.expect(!config.verbose);
}

test "SearchPath priority ordering" {
    const paths = [_]SearchPath{
        .{ .path = "builtin", .priority = .builtin },
        .{ .path = "config", .priority = .config },
        .{ .path = "global", .priority = .global },
        .{ .path = "workspace", .priority = .workspace },
    };

    var sorted = paths;
    std.mem.sort(SearchPath, &sorted, {}, SearchPath.lessThan);

    // Should be sorted: config (0) -> workspace (1) -> global (2) -> builtin (3)
    try std.testing.expectEqualStrings("config", sorted[0].path);
    try std.testing.expectEqualStrings("workspace", sorted[1].path);
    try std.testing.expectEqualStrings("global", sorted[2].path);
    try std.testing.expectEqualStrings("builtin", sorted[3].path);
}

test "PluginDiscovery init with paths" {
    const alloc = std.testing.allocator;

    const config = DiscoveryConfig{
        .config_paths = &.{ "/custom/plugins" },
        .verbose = true,
    };

    var discovery = try PluginDiscovery.init(alloc, config);
    defer discovery.deinit();

    try std.testing.expect(discovery.loader.verbose);
    try std.testing.expectEqual(@as(usize, 1), discovery.search_paths.len);
    try std.testing.expectEqualStrings("/custom/plugins", discovery.search_paths[0].path);
}

test "PluginDiscovery init with all priorities" {
    const alloc = std.testing.allocator;

    const config = DiscoveryConfig{
        .config_paths = &.{ "/config/plugins" },
        .workspace_dir = "/workspace",
        .home_dir = "/home/user",
        .builtin_dir = "/app/extensions",
        .builtin_enabled = true,
    };

    var discovery = try PluginDiscovery.init(alloc, config);
    defer discovery.deinit();

    try std.testing.expectEqual(@as(usize, 4), discovery.search_paths.len);

    // Check priority order
    try std.testing.expectEqualStrings("/config/plugins", discovery.search_paths[0].path);
    try std.testing.expectEqualStrings("/workspace/.openclaw/extensions", discovery.search_paths[1].path);
    try std.testing.expectEqualStrings("/home/user/.openclaw/extensions", discovery.search_paths[2].path);
    try std.testing.expectEqualStrings("/app/extensions", discovery.search_paths[3].path);
}

test "PluginDiscovery builtin disabled" {
    const alloc = std.testing.allocator;

    const config = DiscoveryConfig{
        .workspace_dir = "/workspace",
        .builtin_dir = "/builtin",
        .builtin_enabled = false, // Disabled
    };

    var discovery = try PluginDiscovery.init(alloc, config);
    defer discovery.deinit();

    // Should only have workspace path, not builtin
    try std.testing.expectEqual(@as(usize, 1), discovery.search_paths.len);
}

test "resolveDefaultPaths" {
    const alloc = std.testing.allocator;

    const config = try DiscoveryConfig.resolveDefaultPaths(alloc, "/my/workspace");
    defer {
        if (config.home_dir) |d| alloc.free(d);
        if (config.workspace_dir) |d| alloc.free(d);
    }

    try std.testing.expect(config.home_dir != null);
    try std.testing.expect(config.workspace_dir != null);
}

test {
    std.testing.refAllDecls(@This());
}
