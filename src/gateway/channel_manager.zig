//! Channel Manager — manages channel lifecycle.
//!
//! Handles:
//!   - Channel registration
//!   - Channel startup/shutdown
//!   - Message routing between channels

const std = @import("std");

pub const ChannelManager = struct {
    allocator: std.mem.Allocator,
    /// Active channels indexed by name.
    channels: std.StringHashMap(Channel),
    /// Channel configuration.
    configs: std.StringHashMap(ChannelConfig),

    pub const Channel = struct {
        name: []const u8,
        enabled: bool,
        message_count: u64,
        last_activity: i64,

        pub fn init(name: []const u8) Channel {
            return .{
                .name = name,
                .enabled = true,
                .message_count = 0,
                .last_activity = std.time.timestamp(),
            };
        }
    };

    pub const ChannelConfig = struct {
        name: []const u8,
        @"type": []const u8,
        enabled: bool = true,
        rate_limit: u32 = 30,
    };

    /// Initialize a new channel manager.
    pub fn init(allocator: std.mem.Allocator) !ChannelManager {
        return .{
            .allocator = allocator,
            .channels = std.StringHashMap(Channel).init(allocator),
            .configs = std.StringHashMap(ChannelConfig).init(allocator),
        };
    }

    /// Deinitialize and free resources.
    pub fn deinit(cm: *ChannelManager) void {
        cm.channels.deinit();
        cm.configs.deinit();
    }

    /// Register a new channel.
    pub fn registerChannel(cm: *ChannelManager, config: ChannelConfig) !void {
        // Store config
        const name_dup = try cm.allocator.dupe(u8, config.name);
        errdefer cm.allocator.free(name_dup);

        try cm.configs.put(name_dup, config);

        // Initialize channel state
        const channel = Channel.init(config.name);
        try cm.channels.put(name_dup, channel);
    }

    /// Unregister a channel.
    pub fn unregisterChannel(cm: *ChannelManager, name: []const u8) void {
        _ = cm.channels.remove(name);
        _ = cm.configs.remove(name);
    }

    /// Enable a channel.
    pub fn enableChannel(cm: *ChannelManager, name: []const u8) void {
        if (cm.channels.getPtr(name)) |ch| {
            ch.enabled = true;
        }
    }

    /// Disable a channel.
    pub fn disableChannel(cm: *ChannelManager, name: []const u8) void {
        if (cm.channels.getPtr(name)) |ch| {
            ch.enabled = false;
        }
    }

    /// Record a message for a channel.
    pub fn recordMessage(cm: *ChannelManager, channel_name: []const u8) void {
        if (cm.channels.getPtr(channel_name)) |ch| {
            ch.message_count += 1;
            ch.last_activity = std.time.timestamp();
        }
    }

    /// Get channel status.
    pub fn getChannelStatus(cm: *const ChannelManager, name: []const u8) ?Channel {
        return cm.channels.get(name);
    }

    /// List all channel names.
    pub fn listChannels(cm: *const ChannelManager) []const []const u8 {
        const names = cm.allocator.alloc([]const u8, cm.channels.count()) catch return &.{};
        var i: usize = 0;
        var iter = cm.channels.keyIterator();
        while (iter.next()) |name| {
            names[i] = name.*;
            i += 1;
        }
        return names;
    }

    /// Get JSON representation of all channels.
    pub fn listChannelsJson(cm: *const ChannelManager, allocator: std.mem.Allocator) ![]u8 {
        var buf = std.ArrayList(u8).init(allocator);
        try buf.writer().writeAll("{\"channels\":[");

        var iter = cm.channels.valueIterator();
        var first = true;
        while (iter.next()) |ch| {
            if (!first) try buf.writer().writeAll(",");
            first = false;

            try buf.writer().print(
                "{\"name\":\"{s}\",\"enabled\":{},\"messages\":{d},\"last_activity\":{d}}",
                .{ ch.name, ch.enabled, ch.message_count, ch.last_activity }
            );
        }

        try buf.writer().writeAll("]}");
        return buf.toOwnedSlice();
    }

    /// Get the number of active channels.
    pub fn channelCount(cm: *const ChannelManager) usize {
        var count: usize = 0;
        var iter = cm.channels.valueIterator();
        while (iter.next()) |ch| {
            if (ch.enabled) count += 1;
        }
        return count;
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "ChannelManager init and deinit" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    try std.testing.expectEqual(@as(usize, 0), cm.channels.count());
}

test "ChannelManager register and unregister" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    const config = ChannelManager.ChannelConfig{
        .name = "telegram",
        .@"type" = "messaging",
        .enabled = true,
    };

    try cm.registerChannel(config);
    try std.testing.expectEqual(@as(usize, 1), cm.channels.count());

    cm.unregisterChannel("telegram");
    try std.testing.expectEqual(@as(usize, 0), cm.channels.count());
}

test "ChannelManager enable and disable" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    const config = ChannelManager.ChannelConfig{
        .name = "whatsapp",
        .@"type" = "messaging",
        .enabled = true,
    };

    try cm.registerChannel(config);

    cm.disableChannel("whatsapp");
    const status = cm.getChannelStatus("whatsapp");
    try std.testing.expect(status != null);
    try std.testing.expect(status.?.enabled == false);

    cm.enableChannel("whatsapp");
    try std.testing.expect(cm.getChannelStatus("whatsapp").?.enabled == true);
}

test "ChannelManager record message" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    const config = ChannelManager.ChannelConfig{
        .name = "webchat",
        .@"type" = "messaging",
        .enabled = true,
    };

    try cm.registerChannel(config);

    cm.recordMessage("webchat");
    cm.recordMessage("webchat");
    cm.recordMessage("webchat");

    const status = cm.getChannelStatus("webchat");
    try std.testing.expect(status != null);
    try std.testing.expectEqual(@as(u64, 3), status.?.message_count);
}

test "ChannelManager channel count" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    try cm.registerChannel(ChannelManager.ChannelConfig{ .name = "ch1", .@"type" = "test", .enabled = true });
    try cm.registerChannel(ChannelManager.ChannelConfig{ .name = "ch2", .@"type" = "test", .enabled = true });
    try cm.registerChannel(ChannelManager.ChannelConfig{ .name = "ch3", .@"type" = "test", .enabled = false });

    try std.testing.expectEqual(@as(usize, 2), cm.channelCount());
}

test "ChannelManager list channels" {
    const allocator = std.testing.allocator;
    var cm = try ChannelManager.init(allocator);
    defer cm.deinit();

    try cm.registerChannel(ChannelManager.ChannelConfig{ .name = "telegram", .@"type" = "messaging" });
    try cm.registerChannel(ChannelManager.ChannelConfig{ .name = "whatsapp", .@"type" = "messaging" });

    const names = cm.listChannels();
    defer allocator.free(names);

    try std.testing.expectEqual(@as(usize, 2), names.len);
}
