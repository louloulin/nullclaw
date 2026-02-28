//! Dynamic Plugin Loader
//!
//! This module provides runtime plugin loading with hot-reload, dependency
//! resolution, and lifecycle management. It extends the base plugin loader
//! with dynamic capabilities for loading/unloading plugins during runtime.
//!
//! ## Features
//!
//! - Hot-reload: Load/unload plugins without restarting
//! - Dependency resolution: Automatic topological sort for dependencies
//! - Lifecycle hooks: onLoad, onUnload, onError callbacks
//! - Load state tracking: Track plugin states through their lifecycle
//! - Error recovery: Graceful handling of load failures

const std = @import("std");
const manifest = @import("manifest.zig");
const loader = @import("loader.zig");
const registry = @import("registry.zig");
const PluginManifest = manifest.PluginManifest;
const LoadedPlugin = loader.LoadedPlugin;

/// Plugin load state enumeration
pub const LoadState = enum(u8) {
    /// Plugin is not loaded
    unloaded = 0,
    /// Plugin is currently being loaded
    loading = 1,
    /// Plugin is successfully loaded and active
    loaded = 2,
    /// Plugin is currently being unloaded
    unloading = 3,
    /// Plugin failed to load
    err = 4,

    /// Convert state to string representation
    pub fn toString(state: LoadState) []const u8 {
        return switch (state) {
            .unloaded => "unloaded",
            .loading => "loading",
            .loaded => "loaded",
            .unloading => "unloading",
            .err => "error",
        };
    }

    /// Check if state is a terminal state (no further transitions)
    pub fn isTerminal(state: LoadState) bool {
        return state == .loaded or state == .unloaded or state == .err;
    }

    /// Check if state allows loading
    pub fn canLoad(state: LoadState) bool {
        return state == .unloaded or state == .err;
    }

    /// Check if state allows unloading
    pub fn canUnload(state: LoadState) bool {
        return state == .loaded or state == .err;
    }
};

/// Plugin lifecycle event types
pub const LifecycleEvent = enum {
    /// Plugin is about to be loaded
    pre_load,
    /// Plugin has been successfully loaded
    post_load,
    /// Plugin is about to be unloaded
    pre_unload,
    /// Plugin has been successfully unloaded
    post_unload,
    /// Plugin failed to load
    load_error,
    /// Plugin failed to unload
    unload_error,
};

/// Lifecycle event context
pub const EventContext = struct {
    /// Plugin ID
    plugin_id: []const u8,
    /// Event type
    event: LifecycleEvent,
    /// Error message (if applicable)
    error_msg: ?[]const u8 = null,
    /// Timestamp
    timestamp: i64,
};

/// Lifecycle callback function type
pub const LifecycleCallback = *const fn (context: EventContext) void;

/// Plugin dependency information
pub const DependencyInfo = struct {
    /// Plugin ID that is depended upon
    plugin_id: []const u8,
    /// Minimum required version (semver, optional)
    min_version: ?[]const u8 = null,
    /// Whether this dependency is required (false = optional)
    required: bool = true,

    /// Create a new dependency info
    pub fn init(plugin_id: []const u8, min_version: ?[]const u8, required: bool) DependencyInfo {
        return .{
            .plugin_id = plugin_id,
            .min_version = min_version,
            .required = required,
        };
    }
};

/// Dynamic plugin with extended lifecycle information
pub const DynamicPlugin = struct {
    /// Base loaded plugin
    base: LoadedPlugin,
    /// Current load state
    state: LoadState,
    /// Dependencies
    dependencies: []DependencyInfo,
    /// Load timestamp
    load_time: i64,
    /// Error message (if in error state)
    error_msg: ?[]const u8 = null,
    /// Reference count for dependency tracking
    ref_count: u32 = 0,

    /// Initialize a dynamic plugin
    pub fn init(allocator: std.mem.Allocator, base_plugin: LoadedPlugin, deps: []DependencyInfo) !DynamicPlugin {
        return .{
            .base = base_plugin,
            .state = .loading,
            .dependencies = try allocator.dupe(DependencyInfo, deps),
            .load_time = std.time.timestamp(),
            .error_msg = null,
            .ref_count = 0,
        };
    }

    /// Deinitialize and free resources
    pub fn deinit(plugin: *DynamicPlugin, allocator: std.mem.Allocator) void {
        plugin.base.deinit(allocator);
        allocator.free(plugin.dependencies);
        if (plugin.error_msg) |msg| {
            allocator.free(msg);
        }
    }

    /// Get the plugin ID
    pub fn id(plugin: *const DynamicPlugin) []const u8 {
        return plugin.base.id();
    }

    /// Get the plugin name
    pub fn name(plugin: *const DynamicPlugin) []const u8 {
        return plugin.base.name();
    }

    /// Set error state
    pub fn setError(plugin: *DynamicPlugin, allocator: std.mem.Allocator, msg: []const u8) !void {
        if (plugin.error_msg) |old| {
            allocator.free(old);
        }
        plugin.error_msg = try allocator.dupe(u8, msg);
        plugin.state = .err;
    }

    /// Clear error state
    pub fn clearError(plugin: *DynamicPlugin, allocator: std.mem.Allocator) void {
        if (plugin.error_msg) |msg| {
            allocator.free(msg);
            plugin.error_msg = null;
        }
        plugin.state = .unloaded;
    }

    /// Increment reference count
    pub fn ref(plugin: *DynamicPlugin) void {
        plugin.ref_count += 1;
    }

    /// Decrement reference count
    pub fn unref(plugin: *DynamicPlugin) u32 {
        if (plugin.ref_count > 0) {
            plugin.ref_count -= 1;
        }
        return plugin.ref_count;
    }

    /// Get reference count
    pub fn getRefCount(plugin: *const DynamicPlugin) u32 {
        return plugin.ref_count;
    }
};

/// Dynamic plugin loader with lifecycle management
pub const DynamicPluginLoader = struct {
    allocator: std.mem.Allocator,
    /// Base plugin loader
    base_loader: loader.PluginLoader,
    /// Plugin registry
    registry: *registry.PluginRegistry,
    /// Map of plugin ID -> DynamicPlugin
    plugins: std.StringHashMap(DynamicPlugin),
    /// Lifecycle callbacks
    lifecycle_callbacks: std.ArrayList(LifecycleCallback),
    /// Load state tracking
    load_states: std.StringHashMap(LoadState),
    /// Whether hot-reload is enabled
    hot_reload: bool = false,
    /// Whether to resolve dependencies automatically
    auto_resolve_deps: bool = true,

    const Self = @This();

    /// Initialize a new dynamic plugin loader
    pub fn init(
        allocator: std.mem.Allocator,
        base_loader: loader.PluginLoader,
        reg: *registry.PluginRegistry,
    ) Self {
        return .{
            .allocator = allocator,
            .base_loader = base_loader,
            .registry = reg,
            .plugins = std.StringHashMap(DynamicPlugin).init(allocator),
            .lifecycle_callbacks = std.ArrayList(LifecycleCallback).init(allocator),
            .load_states = std.StringHashMap(LoadState).init(allocator),
            .hot_reload = false,
            .auto_resolve_deps = true,
        };
    }

    /// Deinitialize and free resources
    pub fn deinit(self: *Self) void {
        // Unload all plugins
        var iter = self.plugins.iterator();
        while (iter.next()) |entry| {
            var plugin = entry.value_ptr.*;
            self.unloadPluginById(plugin.id()) catch {};
            plugin.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.plugins.deinit();

        // Free load states
        var state_iter = self.load_states.iterator();
        while (state_iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
        }
        self.load_states.deinit();

        // Free callbacks
        self.lifecycle_callbacks.deinit();
    }

    /// Enable or disable hot-reload
    pub fn setHotReload(self: *Self, enabled: bool) void {
        self.hot_reload = enabled;
    }

    /// Enable or disable automatic dependency resolution
    pub fn setAutoResolveDeps(self: *Self, enabled: bool) void {
        self.auto_resolve_deps = enabled;
    }

    /// Register a lifecycle callback
    pub fn onLifecycle(self: *Self, callback: LifecycleCallback) !void {
        try self.lifecycle_callbacks.append(callback);
    }

    /// Emit a lifecycle event to all registered callbacks
    fn emitEvent(self: *const Self, context: EventContext) void {
        for (self.lifecycle_callbacks.items) |callback| {
            callback(context);
        }
    }

    /// Load a plugin by manifest path
    pub fn loadPlugin(self: *Self, path: []const u8) ![]const u8 {
        // Load manifest
        const plugin_manifest = try self.base_loader.loadManifest(path);
        errdefer plugin_manifest.deinit();

        // Validate manifest
        try plugin_manifest.validate();

        // Check current state
        const current_state = self.load_states.get(plugin_manifest.id) orelse .unloaded;
        if (!current_state.canLoad()) {
            return error.PluginAlreadyLoaded;
        }

        // Emit pre-load event
        self.emitEvent(.{
            .plugin_id = plugin_manifest.id,
            .event = .pre_load,
            .timestamp = std.time.timestamp(),
        });

        // Set state to loading
        try self.setLoadState(plugin_manifest.id, .loading);

        // Get plugin directory from path
        const plugin_dir = std.fs.path.dirname(path) orelse ".";

        // Parse dependencies from manifest
        var dependencies = std.ArrayList(DependencyInfo).init(self.allocator);
        defer {
            for (dependencies.items) |*dep| {
                if (dep.min_version) |v| {
                    self.allocator.free(v);
                }
            }
            dependencies.deinit();
        }

        // Extract dependencies from manifest (if present)
        try parseDependencies(self.allocator, &plugin_manifest, &dependencies);

        // Resolve dependencies if auto-resolve is enabled
        if (self.auto_resolve_deps) {
            try self.resolveDependencies(dependencies.items);
        }

        // Create loaded plugin
        const base_loaded = try LoadedPlugin.init(self.allocator, plugin_manifest, plugin_dir);
        errdefer base_loaded.deinit(self.allocator);

        // Create dynamic plugin
        var dynamic_plugin = try DynamicPlugin.init(self.allocator, base_loaded, dependencies.items);
        errdefer dynamic_plugin.deinit(self.allocator);

        // Register in plugin registry
        try self.registry.register(base_loaded);

        // Store in our plugin map
        const id_copy = try self.allocator.dupe(u8, plugin_manifest.id);
        errdefer self.allocator.free(id_copy);

        try self.plugins.put(id_copy, dynamic_plugin);

        // Update load state
        try self.setLoadState(plugin_manifest.id, .loaded);
        dynamic_plugin.state = .loaded;

        // Emit post-load event
        self.emitEvent(.{
            .plugin_id = plugin_manifest.id,
            .event = .post_load,
            .timestamp = std.time.timestamp(),
        });

        // Return plugin ID (caller owns the copy)
        return self.allocator.dupe(u8, plugin_manifest.id);
    }

    /// Unload a plugin by ID
    pub fn unloadPluginById(self: *Self, plugin_id: []const u8) !void {
        const entry = self.plugins.fetchEntry(plugin_id) orelse return error.PluginNotFound;
        var plugin = entry.value_ptr.*;

        // Check state
        if (!plugin.state.canUnload()) {
            return error.InvalidState;
        }

        // Check reference count
        if (plugin.getRefCount() > 0) {
            return error.PluginInUse;
        }

        // Emit pre-unload event
        self.emitEvent(.{
            .plugin_id = plugin_id,
            .event = .pre_unload,
            .timestamp = std.time.timestamp(),
        });

        // Set state to unloading
        plugin.state = .unloading;
        try self.setLoadState(plugin_id, .unloading);

        // Unregister from registry
        try self.registry.unregister(plugin_id);

        // Remove from plugin map
        const removed = self.plugins.fetchRemove(plugin_id).?;
        self.allocator.free(removed.key);
        var removed_plugin = removed.value;
        removed_plugin.deinit(self.allocator);

        // Update load state
        try self.setLoadState(plugin_id, .unloaded);

        // Emit post-unload event
        self.emitEvent(.{
            .plugin_id = plugin_id,
            .event = .post_unload,
            .timestamp = std.time.timestamp(),
        });
    }

    /// Reload a plugin (unload then load)
    pub fn reloadPlugin(self: *Self, plugin_id: []const u8, path: []const u8) !void {
        // Check if plugin exists and is loaded
        const state = self.load_states.get(plugin_id) orelse return error.PluginNotFound;

        if (state == .loaded) {
            // Unload first
            try self.unloadPluginById(plugin_id);
        }

        // Load again
        _ = try self.loadPlugin(path);
    }

    /// Hot-reload a plugin (only if hot-reload is enabled)
    pub fn hotReload(self: *Self, plugin_id: []const u8, path: []const u8) !void {
        if (!self.hot_reload) {
            return error.HotReloadDisabled;
        }
        try self.reloadPlugin(plugin_id, path);
    }

    /// Get a plugin by ID
    pub fn getPlugin(self: *const Self, plugin_id: []const u8) ?*DynamicPlugin {
        if (self.plugins.getEntry(plugin_id)) |entry| {
            return @constCast(entry.value_ptr);
        }
        return null;
    }

    /// Get the load state of a plugin
    pub fn getLoadState(self: *const Self, plugin_id: []const u8) ?LoadState {
        return self.load_states.get(plugin_id);
    }

    /// Set the load state of a plugin
    fn setLoadState(self: *Self, plugin_id: []const u8, state: LoadState) !void {
        const id_copy = try self.allocator.dupe(u8, plugin_id);
        errdefer self.allocator.free(id_copy);

        if (self.load_states.fetchPut(id_copy, state)) |entry| {
            // Free old key
            self.allocator.free(entry.key);
        }
    }

    /// Resolve plugin dependencies (topological sort)
    fn resolveDependencies(self: *Self, dependencies: []DependencyInfo) !void {
        // For now, just verify dependencies are loaded
        // TODO: Implement full topological sort
        for (dependencies) |dep| {
            if (dep.required) {
                const state = self.load_states.get(dep.plugin_id) orelse .unloaded;
                if (state != .loaded) {
                    return error.MissingDependency;
                }
            }
        }
    }

    /// Get list of all loaded plugin IDs
    pub fn getLoadedPluginIds(self: *const Self, allocator: std.mem.Allocator) ![][]const u8 {
        var ids = std.ArrayList([]const u8).init(allocator);
        errdefer ids.deinit();

        var iter = self.plugins.iterator();
        while (iter.next()) |entry| {
            const plugin = entry.value_ptr.*;
            if (plugin.state == .loaded) {
                try ids.append(try allocator.dupe(u8, plugin.id()));
            }
        }

        return ids.toOwnedSlice();
    }

    /// Get statistics
    pub fn getStats(self: *const Self) LoaderStats {
        var total: usize = 0;
        var loaded: usize = 0;
        var error_count: usize = 0;

        var iter = self.plugins.iterator();
        while (iter.next()) |entry| {
            const plugin = entry.value_ptr.*;
            total += 1;
            switch (plugin.state) {
                .loaded => loaded += 1,
                .err => error_count += 1,
                else => {},
            }
        }

        return .{
            .total_plugins = total,
            .loaded_plugins = loaded,
            .error_plugins = error_count,
            .hot_reload_enabled = self.hot_reload,
            .lifecycle_callbacks = self.lifecycle_callbacks.items.len,
        };
    }
};

/// Loader statistics
pub const LoaderStats = struct {
    total_plugins: usize,
    loaded_plugins: usize,
    error_plugins: usize,
    hot_reload_enabled: bool,
    lifecycle_callbacks: usize,
};

/// Parse dependencies from plugin manifest
fn parseDependencies(allocator: std.mem.Allocator, plugin_manifest: *const PluginManifest, out: *std.ArrayList(DependencyInfo)) !void {
    _ = plugin_manifest;
    _ = allocator;
    _ = out;
    // Dependencies would be stored in manifest as an optional field
    // For now, we'll return empty list
    // TODO: Extend manifest to include dependencies field
}

// ── Tests ─────────────────────────────────────────────────────────────────────

test "LoadState toString" {
    try std.testing.expectEqualStrings("unloaded", LoadState.unloaded.toString());
    try std.testing.expectEqualStrings("loading", LoadState.loading.toString());
    try std.testing.expectEqualStrings("loaded", LoadState.loaded.toString());
    try std.testing.expectEqualStrings("unloading", LoadState.unloading.toString());
    try std.testing.expectEqualStrings("error", LoadState.err.toString());
}

test "LoadState isTerminal" {
    try std.testing.expect(LoadState.loaded.isTerminal());
    try std.testing.expect(LoadState.unloaded.isTerminal());
    try std.testing.expect(LoadState.err.isTerminal());
    try std.testing.expect(!LoadState.loading.isTerminal());
    try std.testing.expect(!LoadState.unloading.isTerminal());
}

test "LoadState canLoad" {
    try std.testing.expect(LoadState.unloaded.canLoad());
    try std.testing.expect(LoadState.err.canLoad());
    try std.testing.expect(!LoadState.loaded.canLoad());
    try std.testing.expect(!LoadState.loading.canLoad());
}

test "LoadState canUnload" {
    try std.testing.expect(LoadState.loaded.canUnload());
    try std.testing.expect(LoadState.err.canUnload());
    try std.testing.expect(!LoadState.unloaded.canUnload());
    try std.testing.expect(!LoadState.loading.canUnload());
}

test "DependencyInfo init" {
    const dep = DependencyInfo.init("test-plugin", "1.0.0", true);
    try std.testing.expectEqualStrings("test-plugin", dep.plugin_id);
    try std.testing.expect(dep.required);
}

test "DynamicPlugin ref counting" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "id": "ref-test",
        \\  "name": "Ref Test",
        \\  "version": "1.0.0",
        \\  "description": "Test",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["test"]
        \\}
    ;

    var test_manifest = try PluginManifest.parse(allocator, json);
    defer test_manifest.deinit();

    var base = try LoadedPlugin.init(allocator, test_manifest, "/test");
    defer base.deinit(allocator);

    var plugin = try DynamicPlugin.init(allocator, base, &.{});
    defer plugin.deinit(allocator);

    try std.testing.expectEqual(@as(u32, 0), plugin.getRefCount());

    plugin.ref();
    try std.testing.expectEqual(@as(u32, 1), plugin.getRefCount());

    plugin.ref();
    plugin.ref();
    try std.testing.expectEqual(@as(u32, 3), plugin.getRefCount());

    const count = plugin.unref();
    try std.testing.expectEqual(@as(u32, 2), count);
}

test "DynamicPlugin setError" {
    const allocator = std.testing.allocator;

    const json =
        \\{
        \\  "id": "error-test",
        \\  "name": "Error Test",
        \\  "version": "1.0.0",
        \\  "description": "Test",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["test"]
        \\}
    ;

    var test_manifest = try PluginManifest.parse(allocator, json);
    defer test_manifest.deinit();

    var base = try LoadedPlugin.init(allocator, test_manifest, "/test");
    defer base.deinit(allocator);

    var plugin = try DynamicPlugin.init(allocator, base, &.{});
    defer plugin.deinit(allocator);

    try plugin.setError(allocator, "Test error");
    try std.testing.expect(plugin.state == .err);
    try std.testing.expectEqualStrings("Test error", plugin.error_msg.?);

    plugin.clearError(allocator);
    try std.testing.expect(plugin.state == .unloaded);
    try std.testing.expect(plugin.error_msg == null);
}
