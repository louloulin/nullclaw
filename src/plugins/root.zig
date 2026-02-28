//! Plugin System Module
//!
//! This module provides the plugin system for NullClaw, including:
//! - Plugin manifest parsing and validation
//! - Plugin discovery and loading
//! - Plugin registry and lifecycle management
//!
//! ## Usage
//!
//! ```zig
//! const plugins = @import("plugins");
//!
//! // Create a loader and discover plugins
//! var loader = plugins.PluginLoader.init(allocator);
//! defer loader.deinit();
//! try loader.addSearchPath("./plugins");
//!
//! const manifests = try loader.discover();
//! defer { ... free manifests ... }
//!
//! // Register plugins in the registry
//! var registry = plugins.PluginRegistry.init(allocator);
//! defer registry.deinit();
//!
//! for (manifests) |m| {
//!     const loaded = try plugins.LoadedPlugin.init(allocator, m, path);
//!     try registry.register(loaded);
//! }
//! ```

const std = @import("std");

pub const manifest = @import("manifest.zig");
pub const loader = @import("loader.zig");
pub const registry = @import("registry.zig");
pub const dynamic_loader = @import("dynamic_loader.zig");
pub const discovery = @import("discovery.zig");

// Re-export main types from discovery
pub const PluginDiscovery = discovery.PluginDiscovery;
pub const DiscoveryConfig = discovery.DiscoveryConfig;
pub const SearchPriority = discovery.SearchPriority;
pub const SearchPath = discovery.SearchPath;

// Re-export main types from manifest
pub const PluginManifest = manifest.PluginManifest;
pub const PluginKind = manifest.PluginKind;
pub const ConfigSchema = manifest.ConfigSchema;
pub const SchemaType = manifest.SchemaType;
pub const Property = manifest.Property;

// Re-export main types from loader
pub const PluginLoader = loader.PluginLoader;
pub const LoadedPlugin = loader.LoadedPlugin;
pub const LoadStats = loader.LoadStats;

// Re-export main types from registry
pub const PluginRegistry = registry.PluginRegistry;
pub const RegistryStats = registry.RegistryStats;
pub const ToolFactory = registry.ToolFactory;
pub const ChannelFactory = registry.ChannelFactory;
pub const ProviderFactory = registry.ProviderFactory;

// Re-export main types from dynamic_loader
pub const LoadState = dynamic_loader.LoadState;
pub const LifecycleEvent = dynamic_loader.LifecycleEvent;
pub const EventContext = dynamic_loader.EventContext;
pub const LifecycleCallback = dynamic_loader.LifecycleCallback;
pub const DependencyInfo = dynamic_loader.DependencyInfo;
pub const DynamicPlugin = dynamic_loader.DynamicPlugin;
pub const DynamicPluginLoader = dynamic_loader.DynamicPluginLoader;
pub const LoaderStats = dynamic_loader.LoaderStats;

/// Plugin system configuration
pub const PluginConfig = struct {
    /// Whether the plugin system is enabled
    enabled: bool = true,
    /// Directory to search for plugins
    plugin_dir: []const u8 = "plugins",
    /// Whether to automatically discover plugins on startup
    auto_discover: bool = true,
    /// List of plugin IDs to allow (empty = allow all)
    allowed_plugins: []const []const u8 = &.{},
    /// List of plugin IDs to block
    blocked_plugins: []const []const u8 = &.{},
    /// Whether to log plugin discovery progress
    verbose: bool = false,

    /// Default configuration
    pub const default: PluginConfig = .{};
};

/// Initialize the plugin system with configuration.
/// Returns a configured PluginLoader and PluginRegistry.
pub fn init(
    allocator: std.mem.Allocator,
    config: PluginConfig,
) !struct { loader: PluginLoader, registry: PluginRegistry } {
    if (!config.enabled) {
        return .{
            .loader = PluginLoader.init(allocator),
            .registry = PluginRegistry.init(allocator),
        };
    }

    var plugin_loader = PluginLoader.init(allocator);
    plugin_loader.verbose = config.verbose;

    if (config.plugin_dir.len > 0) {
        try plugin_loader.addSearchPath(config.plugin_dir);
    }

    return .{
        .loader = plugin_loader,
        .registry = PluginRegistry.init(allocator),
    };
}

/// Check if a plugin is in the allowed list (or if allowlist is empty).
pub fn isPluginAllowed(config: PluginConfig, plugin_id: []const u8) bool {
    // Check blocked list first
    for (config.blocked_plugins) |blocked| {
        if (std.mem.eql(u8, blocked, plugin_id)) {
            return false;
        }
    }

    // If allowlist is empty, allow all non-blocked
    if (config.allowed_plugins.len == 0) {
        return true;
    }

    // Check allowlist
    for (config.allowed_plugins) |allowed| {
        if (std.mem.eql(u8, allowed, plugin_id)) {
            return true;
        }
    }

    return false;
}

// ── Tests ─────────────────────────────────────────────────────────────────────

test "PluginConfig default" {
    const config = PluginConfig.default;
    try std.testing.expect(config.enabled);
    try std.testing.expect(config.auto_discover);
    try std.testing.expectEqual(@as(usize, 0), config.allowed_plugins.len);
    try std.testing.expectEqual(@as(usize, 0), config.blocked_plugins.len);
}

test "isPluginAllowed empty lists" {
    const config = PluginConfig.default;
    try std.testing.expect(isPluginAllowed(config, "any-plugin"));
}

test "isPluginAllowed blocked" {
    const blocked = [_][]const u8{"bad-plugin"};
    const config = PluginConfig{ .blocked_plugins = &blocked };
    try std.testing.expect(!isPluginAllowed(config, "bad-plugin"));
    try std.testing.expect(isPluginAllowed(config, "good-plugin"));
}

test "isPluginAllowed allowed" {
    const allowed = [_][]const u8{ "plugin-a", "plugin-b" };
    const config = PluginConfig{ .allowed_plugins = &allowed };
    try std.testing.expect(isPluginAllowed(config, "plugin-a"));
    try std.testing.expect(isPluginAllowed(config, "plugin-b"));
    try std.testing.expect(!isPluginAllowed(config, "plugin-c"));
}

test "isPluginAllowed blocked takes precedence" {
    const allowed = [_][]const u8{"plugin-x"};
    const blocked = [_][]const u8{"plugin-x"};
    const config = PluginConfig{ .allowed_plugins = &allowed, .blocked_plugins = &blocked };
    // Blocked should take precedence
    try std.testing.expect(!isPluginAllowed(config, "plugin-x"));
}

test "init creates loader and registry" {
    const allocator = std.testing.allocator;
    const result = try init(allocator, .default);
    defer result.loader.deinit();
    defer result.registry.deinit();
}

test "init with disabled config" {
    const allocator = std.testing.allocator;
    const result = try init(allocator, .{ .enabled = false });
    defer result.loader.deinit();
    defer result.registry.deinit();

    try std.testing.expectEqual(@as(usize, 0), result.loader.search_paths.len);
}

test "init with custom plugin dir" {
    const allocator = std.testing.allocator;
    const result = try init(allocator, .{ .plugin_dir = "/custom/plugins" });
    defer result.loader.deinit();
    defer result.registry.deinit();

    try std.testing.expectEqual(@as(usize, 1), result.loader.search_paths.len);
    try std.testing.expectEqualStrings("/custom/plugins", result.loader.search_paths[0]);
}

test {
    std.testing.refAllDecls(@This());
}
