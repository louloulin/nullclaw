//! Plugin Loader System
//!
//! This module provides plugin discovery and loading functionality.
//! It scans configured directories for plugin manifests and loads plugins
//! into the registry for runtime use.

const std = @import("std");
const manifest = @import("manifest.zig");
const PluginManifest = manifest.PluginManifest;

/// Plugin loader for discovering and loading plugins from filesystem.
pub const PluginLoader = struct {
    allocator: std.mem.Allocator,
    /// Directories to search for plugins
    search_paths: [][]const u8,
    /// Whether to log discovery progress
    verbose: bool = false,

    const Self = @This();

    /// Initialize a new plugin loader.
    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .search_paths = &[_][]const u8{},
        };
    }

    /// Initialize with custom search paths.
    pub fn initWithPaths(allocator: std.mem.Allocator, paths: []const []const u8) !Self {
        const copied = try allocator.alloc([]const u8, paths.len);
        for (paths, 0..) |path, i| {
            copied[i] = try allocator.dupe(u8, path);
        }
        return .{
            .allocator = allocator,
            .search_paths = copied,
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(loader: *Self) void {
        for (loader.search_paths) |path| {
            loader.allocator.free(path);
        }
        loader.allocator.free(loader.search_paths);
    }

    /// Add a search path for plugin discovery.
    pub fn addSearchPath(loader: *Self, path: []const u8) !void {
        const new_paths = try loader.allocator.realloc(loader.search_paths, loader.search_paths.len + 1);
        new_paths[new_paths.len - 1] = try loader.allocator.dupe(u8, path);
        loader.search_paths = new_paths;
    }

    /// Discover all plugins in configured search paths.
    /// Returns a list of manifests found (caller owns memory).
    pub fn discover(loader: *Self) ![]PluginManifest {
        var manifests = std.ArrayList(PluginManifest).init(loader.allocator);
        errdefer {
            for (manifests.items) |*m| {
                m.deinit();
            }
            manifests.deinit();
        }

        for (loader.search_paths) |path| {
            loader.searchDirectory(path, &manifests) catch |err| {
                if (loader.verbose) {
                    std.log.warn("Failed to search plugin directory {s}: {}", .{ path, err });
                }
                // Continue to next path on error
            };
        }

        return manifests.toOwnedSlice();
    }

    /// Search a single directory for plugins.
    fn searchDirectory(loader: *Self, dir_path: []const u8, manifests: *std.ArrayList(PluginManifest)) !void {
        var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch |err| {
            if (err == error.FileNotFound) return; // Directory doesn't exist, skip
            return err;
        };
        defer dir.close();

        var iter = dir.iterate();
        while (try iter.next()) |entry| {
            if (entry.kind != .directory) continue;

            // Look for manifest files in subdirectories
            const subdir_path = try std.fs.path.join(loader.allocator, &.{ dir_path, entry.name });
            defer loader.allocator.free(subdir_path);

            loader.loadPluginFromDir(subdir_path, manifests) catch |err| {
                if (loader.verbose) {
                    std.log.warn("Failed to load plugin from {s}: {}", .{ subdir_path, err });
                }
                // Continue to next directory
            };
        }
    }

    /// Try to load a plugin from a directory.
    fn loadPluginFromDir(loader: *Self, plugin_dir: []const u8, manifests: *std.ArrayList(PluginManifest)) !void {
        // Try common manifest file names
        const manifest_names = [_][]const u8{
            "plugin.json",
            "manifest.json",
            "plugin.manifest.json",
        };

        for (manifest_names) |name| {
            const manifest_path = try std.fs.path.join(loader.allocator, &.{ plugin_dir, name });
            defer loader.allocator.free(manifest_path);

            const loaded = PluginManifest.loadFromFile(loader.allocator, manifest_path) catch |err| {
                if (err != error.FileNotFound) {
                    if (loader.verbose) {
                        std.log.warn("Error loading manifest {s}: {}", .{ manifest_path, err });
                    }
                }
                continue;
            };

            // Validate the manifest
            loaded.validate() catch |err| {
                if (loader.verbose) {
                    std.log.warn("Invalid manifest {s}: {}", .{ manifest_path, err });
                }
                var m = loaded;
                m.deinit();
                continue;
            };

            try manifests.append(loaded);
            return; // Successfully loaded
        }

        return error.ManifestNotFound;
    }

    /// Load a single plugin manifest from a file path.
    pub fn loadManifest(loader: *Self, path: []const u8) !PluginManifest {
        _ = loader;
        var manifest = try PluginManifest.loadFromFile(loader.allocator, path);
        errdefer manifest.deinit();

        try manifest.validate();
        return manifest;
    }
};

/// Represents a loaded plugin with its manifest and state.
pub const LoadedPlugin = struct {
    manifest: PluginManifest,
    /// Path to the plugin directory
    path: []const u8,
    /// Whether the plugin is currently enabled
    enabled: bool = true,
    /// Load timestamp
    loaded_at: i64,

    const Self = @This();

    /// Initialize a loaded plugin.
    pub fn init(allocator: std.mem.Allocator, plugin_manifest: PluginManifest, plugin_path: []const u8) !Self {
        return .{
            .manifest = plugin_manifest,
            .path = try allocator.dupe(u8, plugin_path),
            .enabled = true,
            .loaded_at = std.time.timestamp(),
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(plugin: *Self, allocator: std.mem.Allocator) void {
        plugin.manifest.deinit();
        allocator.free(plugin.path);
    }

    /// Get the plugin ID.
    pub fn id(plugin: *const Self) []const u8 {
        return plugin.manifest.id;
    }

    /// Get the plugin name.
    pub fn name(plugin: *const Self) []const u8 {
        return plugin.manifest.name;
    }

    /// Check if this plugin provides a specific channel.
    pub fn providesChannel(plugin: *const Self, channel_name: []const u8) bool {
        for (plugin.manifest.channels) |ch| {
            if (std.mem.eql(u8, ch, channel_name)) return true;
        }
        return false;
    }

    /// Check if this plugin provides a specific tool.
    pub fn providesTool(plugin: *const Self, tool_name: []const u8) bool {
        for (plugin.manifest.tools) |t| {
            if (std.mem.eql(u8, t, tool_name)) return true;
        }
        return false;
    }

    /// Check if this plugin provides a specific provider.
    pub fn providesProvider(plugin: *const Self, provider_name: []const u8) bool {
        for (plugin.manifest.providers) |p| {
            if (std.mem.eql(u8, p, provider_name)) return true;
        }
        return false;
    }
};

/// Plugin loading statistics.
pub const LoadStats = struct {
    total_discovered: usize = 0,
    successfully_loaded: usize = 0,
    failed_to_load: usize = 0,
    load_errors: usize = 0,
};

// ── Tests ─────────────────────────────────────────────────────────────────────

test "PluginLoader init" {
    const allocator = std.testing.allocator;
    var loader = PluginLoader.init(allocator);
    defer loader.deinit();

    try std.testing.expectEqual(@as(usize, 0), loader.search_paths.len);
}

test "PluginLoader addSearchPath" {
    const allocator = std.testing.allocator;
    var loader = PluginLoader.init(allocator);
    defer loader.deinit();

    try loader.addSearchPath("/tmp/plugins");
    try std.testing.expectEqual(@as(usize, 1), loader.search_paths.len);
    try std.testing.expectEqualStrings("/tmp/plugins", loader.search_paths[0]);
}

test "PluginLoader initWithPaths" {
    const allocator = std.testing.allocator;
    const paths = [_][]const u8{ "/path1", "/path2" };

    var loader = try PluginLoader.initWithPaths(allocator, &paths);
    defer loader.deinit();

    try std.testing.expectEqual(@as(usize, 2), loader.search_paths.len);
}

test "LoadedPlugin providesChannel" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "id": "test-plugin",
        \\  "name": "Test Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A test plugin",
        \\  "kind": "channel",
        \\  "channels": ["telegram", "discord"],
        \\  "providers": [],
        \\  "tools": []
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    const plugin = try LoadedPlugin.init(allocator, m, "/plugins/test");
    defer {
        var p = plugin;
        p.deinit(allocator);
    }

    try std.testing.expect(plugin.providesChannel("telegram"));
    try std.testing.expect(plugin.providesChannel("discord"));
    try std.testing.expect(!plugin.providesChannel("slack"));
}

test "LoadedPlugin providesTool" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "id": "tool-plugin",
        \\  "name": "Tool Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A tool plugin",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["my_tool", "another_tool"]
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/tool");
    defer plugin.deinit(allocator);

    try std.testing.expect(plugin.providesTool("my_tool"));
    try std.testing.expect(plugin.providesTool("another_tool"));
    try std.testing.expect(!plugin.providesTool("unknown_tool"));
}

test "LoadedPlugin providesProvider" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "id": "provider-plugin",
        \\  "name": "Provider Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A provider plugin",
        \\  "kind": "provider",
        \\  "channels": [],
        \\  "providers": ["openai", "anthropic"],
        \\  "tools": []
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/provider");
    defer plugin.deinit(allocator);

    try std.testing.expect(plugin.providesProvider("openai"));
    try std.testing.expect(plugin.providesProvider("anthropic"));
    try std.testing.expect(!plugin.providesProvider("google"));
}
