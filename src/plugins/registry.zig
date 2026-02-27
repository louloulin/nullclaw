//! Plugin Registry System
//!
//! This module provides a central registry for loaded plugins, tracking
//! which plugins provide which channels, tools, and providers.

const std = @import("std");
const manifest = @import("manifest.zig");
const loader = @import("loader.zig");
const PluginManifest = manifest.PluginManifest;
const LoadedPlugin = loader.LoadedPlugin;
const PluginKind = manifest.PluginKind;

/// Factory function type for creating tools
pub const ToolFactory = struct {
    name: []const u8,
    createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque,

    pub fn init(name: []const u8, createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque) ToolFactory {
        return .{ .name = name, .createFn = createFn };
    }
};

/// Factory function type for creating channels
pub const ChannelFactory = struct {
    name: []const u8,
    createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque,

    pub fn init(name: []const u8, createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque) ChannelFactory {
        return .{ .name = name, .createFn = createFn };
    }
};

/// Factory function type for creating providers
pub const ProviderFactory = struct {
    name: []const u8,
    createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque,

    pub fn init(name: []const u8, createFn: *const fn (allocator: std.mem.Allocator, config: ?std.json.ObjectMap) anyerror!?*anyopaque) ProviderFactory {
        return .{ .name = name, .createFn = createFn };
    }
};

/// Central registry for loaded plugins.
pub const PluginRegistry = struct {
    allocator: std.mem.Allocator,
    /// Map of plugin ID -> LoadedPlugin
    plugins: std.StringHashMap(LoadedPlugin),
    /// Map of tool name -> plugin ID
    tool_to_plugin: std.StringHashMap([]const u8),
    /// Map of channel name -> plugin ID
    channel_to_plugin: std.StringHashMap([]const u8),
    /// Map of provider name -> plugin ID
    provider_to_plugin: std.StringHashMap([]const u8),
    /// Registered tool factories
    tool_factories: std.StringHashMap(ToolFactory),
    /// Registered channel factories
    channel_factories: std.StringHashMap(ChannelFactory),
    /// Registered provider factories
    provider_factories: std.StringHashMap(ProviderFactory),

    const Self = @This();

    /// Initialize a new plugin registry.
    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .plugins = std.StringHashMap(LoadedPlugin).init(allocator),
            .tool_to_plugin = std.StringHashMap([]const u8).init(allocator),
            .channel_to_plugin = std.StringHashMap([]const u8).init(allocator),
            .provider_to_plugin = std.StringHashMap([]const u8).init(allocator),
            .tool_factories = std.StringHashMap(ToolFactory).init(allocator),
            .channel_factories = std.StringHashMap(ChannelFactory).init(allocator),
            .provider_factories = std.StringHashMap(ProviderFactory).init(allocator),
        };
    }

    /// Deinitialize and free all resources.
    pub fn deinit(registry: *Self) void {
        // Free all loaded plugins
        var plugin_iter = registry.plugins.iterator();
        while (plugin_iter.next()) |entry| {
            var plugin = entry.value_ptr.*;
            plugin.deinit(registry.allocator);
            registry.allocator.free(entry.key_ptr.*);
        }
        registry.plugins.deinit();

        // Free index maps
        var tool_iter = registry.tool_to_plugin.iterator();
        while (tool_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
            registry.allocator.free(entry.value_ptr.*);
        }
        registry.tool_to_plugin.deinit();

        var channel_iter = registry.channel_to_plugin.iterator();
        while (channel_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
            registry.allocator.free(entry.value_ptr.*);
        }
        registry.channel_to_plugin.deinit();

        var provider_iter = registry.provider_to_plugin.iterator();
        while (provider_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
            registry.allocator.free(entry.value_ptr.*);
        }
        registry.provider_to_plugin.deinit();

        // Free factory maps
        var tf_iter = registry.tool_factories.iterator();
        while (tf_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
        }
        registry.tool_factories.deinit();

        var cf_iter = registry.channel_factories.iterator();
        while (cf_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
        }
        registry.channel_factories.deinit();

        var pf_iter = registry.provider_factories.iterator();
        while (pf_iter.next()) |entry| {
            registry.allocator.free(entry.key_ptr.*);
        }
        registry.provider_factories.deinit();
    }

    /// Register a loaded plugin.
    pub fn register(registry: *Self, plugin: LoadedPlugin) !void {
        const id = plugin.manifest.id;
        const id_copy = try registry.allocator.dupe(u8, id);
        errdefer registry.allocator.free(id_copy);

        // Index tools
        for (plugin.manifest.tools) |tool_name| {
            const tool_copy = try registry.allocator.dupe(u8, tool_name);
            errdefer registry.allocator.free(tool_copy);

            const plugin_ref = try registry.allocator.dupe(u8, id);
            try registry.tool_to_plugin.put(tool_copy, plugin_ref);
        }

        // Index channels
        for (plugin.manifest.channels) |channel_name| {
            const channel_copy = try registry.allocator.dupe(u8, channel_name);
            errdefer registry.allocator.free(channel_copy);

            const plugin_ref = try registry.allocator.dupe(u8, id);
            try registry.channel_to_plugin.put(channel_copy, plugin_ref);
        }

        // Index providers
        for (plugin.manifest.providers) |provider_name| {
            const provider_copy = try registry.allocator.dupe(u8, provider_name);
            errdefer registry.allocator.free(provider_copy);

            const plugin_ref = try registry.allocator.dupe(u8, id);
            try registry.provider_to_plugin.put(provider_copy, plugin_ref);
        }

        // Store plugin
        try registry.plugins.put(id_copy, plugin);
    }

    /// Unregister a plugin by ID.
    pub fn unregister(registry: *Self, plugin_id: []const u8) !void {
        if (registry.plugins.fetchRemove(plugin_id)) |kv| {
            // Free the key
            registry.allocator.free(kv.key);

            var plugin = kv.value;
            const id = plugin.manifest.id;

            // Remove from index maps
            registry.removeFromIndex(&registry.tool_to_plugin, id);
            registry.removeFromIndex(&registry.channel_to_plugin, id);
            registry.removeFromIndex(&registry.provider_to_plugin, id);

            // Deinit plugin
            plugin.deinit(registry.allocator);
        }
    }

    /// Remove entries from an index map that reference a plugin ID.
    fn removeFromIndex(registry: *Self, map: *std.StringHashMap([]const u8), plugin_id: []const u8) void {
        var to_remove = std.ArrayList([]const u8).init(registry.allocator);
        defer {
            for (to_remove.items) |key| {
                registry.allocator.free(key);
            }
            to_remove.deinit();
        }

        var iter = map.iterator();
        while (iter.next()) |entry| {
            if (std.mem.eql(u8, entry.value_ptr.*, plugin_id)) {
                to_remove.append(entry.key_ptr.*) catch {};
            }
        }

        for (to_remove.items) |key| {
            if (map.fetchRemove(key)) |kv| {
                registry.allocator.free(kv.key);
                registry.allocator.free(kv.value);
            }
        }
    }

    /// Get a plugin by ID.
    pub fn getPlugin(registry: *const Self, plugin_id: []const u8) ?LoadedPlugin {
        return registry.plugins.get(plugin_id);
    }

    /// Check if a plugin is registered.
    pub fn hasPlugin(registry: *const Self, plugin_id: []const u8) bool {
        return registry.plugins.contains(plugin_id);
    }

    /// Get the plugin that provides a specific tool.
    pub fn getPluginForTool(registry: *const Self, tool_name: []const u8) ?LoadedPlugin {
        const plugin_id = registry.tool_to_plugin.get(tool_name) orelse return null;
        return registry.plugins.get(plugin_id);
    }

    /// Get the plugin that provides a specific channel.
    pub fn getPluginForChannel(registry: *const Self, channel_name: []const u8) ?LoadedPlugin {
        const plugin_id = registry.channel_to_plugin.get(channel_name) orelse return null;
        return registry.plugins.get(plugin_id);
    }

    /// Get the plugin that provides a specific provider.
    pub fn getPluginForProvider(registry: *const Self, provider_name: []const u8) ?LoadedPlugin {
        const plugin_id = registry.provider_to_plugin.get(provider_name) orelse return null;
        return registry.plugins.get(plugin_id);
    }

    /// Register a tool factory.
    pub fn registerToolFactory(registry: *Self, factory: ToolFactory) !void {
        const name_copy = try registry.allocator.dupe(u8, factory.name);
        try registry.tool_factories.put(name_copy, factory);
    }

    /// Register a channel factory.
    pub fn registerChannelFactory(registry: *Self, factory: ChannelFactory) !void {
        const name_copy = try registry.allocator.dupe(u8, factory.name);
        try registry.channel_factories.put(name_copy, factory);
    }

    /// Register a provider factory.
    pub fn registerProviderFactory(registry: *Self, factory: ProviderFactory) !void {
        const name_copy = try registry.allocator.dupe(u8, factory.name);
        try registry.provider_factories.put(name_copy, factory);
    }

    /// Get a tool factory by name.
    pub fn getToolFactory(registry: *const Self, name: []const u8) ?ToolFactory {
        return registry.tool_factories.get(name);
    }

    /// Get a channel factory by name.
    pub fn getChannelFactory(registry: *const Self, name: []const u8) ?ChannelFactory {
        return registry.channel_factories.get(name);
    }

    /// Get a provider factory by name.
    pub fn getProviderFactory(registry: *const Self, name: []const u8) ?ProviderFactory {
        return registry.provider_factories.get(name);
    }

    /// Get list of all registered plugin IDs.
    pub fn getPluginIds(registry: *const Self, allocator: std.mem.Allocator) ![][]const u8 {
        var ids = std.ArrayList([]const u8).init(allocator);
        errdefer ids.deinit();

        var iter = registry.plugins.iterator();
        while (iter.next()) |entry| {
            try ids.append(try allocator.dupe(u8, entry.key_ptr.*));
        }

        return ids.toOwnedSlice();
    }

    /// Get list of all registered tool names.
    pub fn getToolNames(registry: *const Self, allocator: std.mem.Allocator) ![][]const u8 {
        var names = std.ArrayList([]const u8).init(allocator);
        errdefer names.deinit();

        var iter = registry.tool_to_plugin.iterator();
        while (iter.next()) |entry| {
            try names.append(try allocator.dupe(u8, entry.key_ptr.*));
        }

        return names.toOwnedSlice();
    }

    /// Get list of all registered channel names.
    pub fn getChannelNames(registry: *const Self, allocator: std.mem.Allocator) ![][]const u8 {
        var names = std.ArrayList([]const u8).init(allocator);
        errdefer names.deinit();

        var iter = registry.channel_to_plugin.iterator();
        while (iter.next()) |entry| {
            try names.append(try allocator.dupe(u8, entry.key_ptr.*));
        }

        return names.toOwnedSlice();
    }

    /// Get list of all registered provider names.
    pub fn getProviderNames(registry: *const Self, allocator: std.mem.Allocator) ![][]const u8 {
        var names = std.ArrayList([]const u8).init(allocator);
        errdefer names.deinit();

        var iter = registry.provider_to_plugin.iterator();
        while (iter.next()) |entry| {
            try names.append(try allocator.dupe(u8, entry.key_ptr.*));
        }

        return names.toOwnedSlice();
    }

    /// Get count of registered plugins.
    pub fn pluginCount(registry: *const Self) usize {
        return registry.plugins.count();
    }

    /// Get count of registered tools.
    pub fn toolCount(registry: *const Self) usize {
        return registry.tool_to_plugin.count();
    }

    /// Get count of registered channels.
    pub fn channelCount(registry: *const Self) usize {
        return registry.channel_to_plugin.count();
    }

    /// Get count of registered providers.
    pub fn providerCount(registry: *const Self) usize {
        return registry.provider_to_plugin.count();
    }

    /// Enable a plugin by ID.
    pub fn enablePlugin(registry: *Self, plugin_id: []const u8) bool {
        if (registry.plugins.getPtr(plugin_id)) |plugin| {
            plugin.enabled = true;
            return true;
        }
        return false;
    }

    /// Disable a plugin by ID.
    pub fn disablePlugin(registry: *Self, plugin_id: []const u8) bool {
        if (registry.plugins.getPtr(plugin_id)) |plugin| {
            plugin.enabled = false;
            return true;
        }
        return false;
    }

    /// Check if a plugin is enabled.
    pub fn isPluginEnabled(registry: *const Self, plugin_id: []const u8) bool {
        if (registry.plugins.get(plugin_id)) |plugin| {
            return plugin.enabled;
        }
        return false;
    }

    /// Get registry statistics.
    pub fn getStats(registry: *const Self) RegistryStats {
        var enabled_count: usize = 0;
        var disabled_count: usize = 0;

        var iter = registry.plugins.iterator();
        while (iter.next()) |entry| {
            if (entry.value_ptr.enabled) {
                enabled_count += 1;
            } else {
                disabled_count += 1;
            }
        }

        return .{
            .total_plugins = registry.plugins.count(),
            .enabled_plugins = enabled_count,
            .disabled_plugins = disabled_count,
            .total_tools = registry.tool_to_plugin.count(),
            .total_channels = registry.channel_to_plugin.count(),
            .total_providers = registry.provider_to_plugin.count(),
            .tool_factories = registry.tool_factories.count(),
            .channel_factories = registry.channel_factories.count(),
            .provider_factories = registry.provider_factories.count(),
        };
    }
};

/// Registry statistics.
pub const RegistryStats = struct {
    total_plugins: usize,
    enabled_plugins: usize,
    disabled_plugins: usize,
    total_tools: usize,
    total_channels: usize,
    total_providers: usize,
    tool_factories: usize,
    channel_factories: usize,
    provider_factories: usize,
};

// ── Tests ─────────────────────────────────────────────────────────────────────

test "PluginRegistry init" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    try std.testing.expectEqual(@as(usize, 0), registry.pluginCount());
}

test "PluginRegistry register and get plugin" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    const json =
        \\{
        \\  "id": "test-plugin",
        \\  "name": "Test Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A test plugin",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["test_tool"]
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/test");
    try registry.register(plugin);

    try std.testing.expectEqual(@as(usize, 1), registry.pluginCount());
    try std.testing.expect(registry.hasPlugin("test-plugin"));

    const retrieved = registry.getPlugin("test-plugin").?;
    try std.testing.expectEqualStrings("test-plugin", retrieved.manifest.id);
}

test "PluginRegistry tool indexing" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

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
    try registry.register(plugin);

    try std.testing.expectEqual(@as(usize, 2), registry.toolCount());
    try std.testing.expect(registry.getPluginForTool("my_tool") != null);
    try std.testing.expect(registry.getPluginForTool("another_tool") != null);
    try std.testing.expect(registry.getPluginForTool("unknown") == null);
}

test "PluginRegistry channel indexing" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    const json =
        \\{
        \\  "id": "channel-plugin",
        \\  "name": "Channel Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A channel plugin",
        \\  "kind": "channel",
        \\  "channels": ["telegram", "discord"],
        \\  "providers": [],
        \\  "tools": []
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/channel");
    try registry.register(plugin);

    try std.testing.expectEqual(@as(usize, 2), registry.channelCount());
    try std.testing.expect(registry.getPluginForChannel("telegram") != null);
    try std.testing.expect(registry.getPluginForChannel("discord") != null);
    try std.testing.expect(registry.getPluginForChannel("slack") == null);
}

test "PluginRegistry unregister" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    const json =
        \\{
        \\  "id": "temp-plugin",
        \\  "name": "Temp Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A temporary plugin",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["temp_tool"]
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/temp");
    try registry.register(plugin);

    try std.testing.expectEqual(@as(usize, 1), registry.pluginCount());
    try std.testing.expectEqual(@as(usize, 1), registry.toolCount());

    try registry.unregister("temp-plugin");

    try std.testing.expectEqual(@as(usize, 0), registry.pluginCount());
    try std.testing.expectEqual(@as(usize, 0), registry.toolCount());
}

test "PluginRegistry enable/disable" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    const json =
        \\{
        \\  "id": "toggle-plugin",
        \\  "name": "Toggle Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A toggleable plugin",
        \\  "kind": "extension",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": []
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/toggle");
    try registry.register(plugin);

    try std.testing.expect(registry.isPluginEnabled("toggle-plugin"));

    _ = registry.disablePlugin("toggle-plugin");
    try std.testing.expect(!registry.isPluginEnabled("toggle-plugin"));

    _ = registry.enablePlugin("toggle-plugin");
    try std.testing.expect(registry.isPluginEnabled("toggle-plugin"));
}

test "PluginRegistry getStats" {
    const allocator = std.testing.allocator;
    var registry = PluginRegistry.init(allocator);
    defer registry.deinit();

    const json =
        \\{
        \\  "id": "stats-plugin",
        \\  "name": "Stats Plugin",
        \\  "version": "1.0.0",
        \\  "description": "A stats plugin",
        \\  "kind": "tool",
        \\  "channels": [],
        \\  "providers": [],
        \\  "tools": ["stat_tool"]
        \\}
    ;

    var m = try PluginManifest.parse(allocator, json);
    defer m.deinit();

    var plugin = try LoadedPlugin.init(allocator, m, "/plugins/stats");
    try registry.register(plugin);

    const stats = registry.getStats();
    try std.testing.expectEqual(@as(usize, 1), stats.total_plugins);
    try std.testing.expectEqual(@as(usize, 1), stats.enabled_plugins);
    try std.testing.expectEqual(@as(usize, 0), stats.disabled_plugins);
    try std.testing.expectEqual(@as(usize, 1), stats.total_tools);
}
