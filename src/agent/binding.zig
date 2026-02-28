//! Agent Binding System — flexible routing based on peer/channel/account/role criteria.
//!
//! This module provides advanced binding capabilities for routing messages to specific
//! agents based on various criteria like user identity, channel, account, or role.
//!
//! ## Binding Types
//!
//! - Peer Binding: Specific user → Specific Agent
//! - Channel Binding: Entire channel → Agent
//! - Account Binding: Service account → Agent
//! - Role Binding: Discord/Slack role → Agent
//!
//! ## Usage
//!
//! ```zig
//! var binding_system = try BindingSystem.init(allocator);
//! defer binding_system.deinit();
//!
//! // Add bindings
//! try binding_system.addBinding(.{
//!     .kind = .peer,
//!     .agent_id = "claude-default",
//!     .channel = "telegram",
//!     .criteria = .{ .peer_id = "user123" },
//!     .priority = 100,
//! });
//!
//! // Resolve route
//! const route = try binding_system.resolveRoute("telegram", "user123", null, null);
//! ```

const std = @import("std");
const log = std.log.scoped(.binding);

// ============================================================================
// Types
// ============================================================================

/// Binding kind - determines how the binding matches incoming requests
pub const BindingKind = enum(u8) {
    /// Specific user/peer → Agent binding
    peer = 0,
    /// Entire channel → Agent binding
    channel = 1,
    /// Service account → Agent binding
    account = 2,
    /// Role-based binding (Discord/Slack role)
    role = 3,
};

/// Criteria for matching a binding
pub const BindingCriteria = union(BindingKind) {
    /// Match by peer/user ID
    peer: struct {
        /// User/peer identifier
        peer_id: []const u8,
    },
    /// Match by channel ID
    channel: struct {
        /// Channel identifier
        channel_id: []const u8,
    },
    /// Match by service account
    account: struct {
        /// Account identifier
        account_id: []const u8,
    },
    /// Match by role ID
    role: struct {
        /// Role identifier
        role_id: []const u8,
        /// Optional: channel/guild where the role applies
        guild_id: ?[]const u8 = null,
    },
};

/// A single binding rule
pub const Binding = struct {
    /// Unique identifier for this binding
    id: []const u8,

    /// Type of binding
    kind: BindingKind,

    /// Agent ID to route to
    agent_id: []const u8,

    /// Channel this binding applies to
    channel: []const u8,

    /// Matching criteria
    criteria: BindingCriteria,

    /// Priority (higher = more specific, evaluated first)
    priority: u32 = 0,

    /// Whether this binding is active
    enabled: bool = true,

    /// Optional description
    description: ?[]const u8 = null,

    /// Created timestamp
    created_at: i64 = 0,

    /// Last matched timestamp
    last_matched: i64 = 0,
};

/// Resolved route result
pub const ResolvedRoute = struct {
    /// Agent ID to use
    agent_id: []const u8,

    /// Channel the route applies to
    channel: []const u8,

    /// Session key for this route
    session_key: []const u8,

    /// Main session key (for sub-sessions)
    main_session_key: []const u8,

    /// How this route was matched
    matched_by: MatchedBy,

    /// Binding ID that matched
    binding_id: []const u8,

    /// Confidence score (0.0 - 1.0)
    confidence: f64 = 1.0,
};

/// How a route was matched
pub const MatchedBy = enum(u8) {
    /// Matched by peer binding
    peer_binding = 0,
    /// Matched by channel binding
    channel_binding = 1,
    /// Matched by account binding
    account_binding = 2,
    /// Matched by role binding
    role_binding = 3,
    /// Used default agent (no binding matched)
    default = 4,
    /// Fallback to round-robin
    round_robin = 5,
};

/// Match context for resolving routes
pub const MatchContext = struct {
    /// Channel type (telegram, discord, slack, etc.)
    channel: []const u8,

    /// Peer/user ID (for peer binding)
    peer_id: ?[]const u8 = null,

    /// Channel ID (for channel binding)
    channel_id: ?[]const u8 = null,

    /// Account ID (for account binding)
    account_id: ?[]const u8 = null,

    /// Role IDs (for role binding)
    role_ids: ?[][]const u8 = null,

    /// Guild/server ID (for role binding context)
    guild_id: ?[]const u8 = null,

    /// Default agent to use if no binding matches
    default_agent: ?[]const u8 = null,
};

// ============================================================================
// BindingSystem
// ============================================================================

/// Main binding system for managing and resolving routes
pub const BindingSystem = struct {
    allocator: std.mem.Allocator,

    /// All bindings
    bindings: std.ArrayList(Binding),

    /// Quick lookup by binding ID
    by_id: std.StringHashMap(usize),

    /// Quick lookup by channel type
    by_channel: std.StringHashMap(std.ArrayList(usize)),

    /// Quick lookup by peer ID
    by_peer: std.StringHashMap(std.ArrayList(usize)),

    /// Default agent for channels without specific bindings
    default_agents: std.StringHashMap([]const u8),

    /// Round-robin index per channel
    round_robin_indices: std.StringHashMap(u32),

    /// Statistics
    stats: BindingStats,

    /// Create a new binding system
    pub fn init(allocator: std.mem.Allocator) !BindingSystem {
        return BindingSystem{
            .allocator = allocator,
            .bindings = try std.ArrayList(Binding).initCapacity(allocator, 0),
            .by_id = std.StringHashMap(usize).init(allocator),
            .by_channel = std.StringHashMap(std.ArrayList(usize)).init(allocator),
            .by_peer = std.StringHashMap(std.ArrayList(usize)).init(allocator),
            .default_agents = std.StringHashMap([]const u8).init(allocator),
            .round_robin_indices = std.StringHashMap(u32).init(allocator),
            .stats = .{},
        };
    }

    /// Clean up resources
    pub fn deinit(system: *BindingSystem) void {
        // Free all bindings
        for (system.bindings.items) |binding| {
            system.allocator.free(binding.id);
            system.allocator.free(binding.agent_id);
            system.allocator.free(binding.channel);
            if (binding.description) |desc| {
                system.allocator.free(desc);
            }
            // Free criteria strings
            switch (binding.criteria) {
                .peer => |c| system.allocator.free(c.peer_id),
                .channel => |c| system.allocator.free(c.channel_id),
                .account => |c| system.allocator.free(c.account_id),
                .role => |c| {
                    system.allocator.free(c.role_id);
                    if (c.guild_id) |gid| system.allocator.free(gid);
                },
            }
        }
        system.bindings.deinit(system.allocator);

        // Free hash map keys and values
        var id_iter = system.by_id.iterator();
        while (id_iter.next()) |entry| {
            system.allocator.free(entry.key_ptr.*);
        }
        system.by_id.deinit();

        var channel_iter = system.by_channel.iterator();
        while (channel_iter.next()) |entry| {
            system.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(system.allocator);
        }
        system.by_channel.deinit();

        var peer_iter = system.by_peer.iterator();
        while (peer_iter.next()) |entry| {
            system.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(system.allocator);
        }
        system.by_peer.deinit();

        // Free default agents
        var default_iter = system.default_agents.iterator();
        while (default_iter.next()) |entry| {
            system.allocator.free(entry.key_ptr.*);
            system.allocator.free(entry.value_ptr.*);
        }
        system.default_agents.deinit();

        system.round_robin_indices.deinit();
    }

    /// Add a new binding
    pub fn addBinding(system: *BindingSystem, binding: Binding) !void {
        // Validate binding
        if (binding.agent_id.len == 0) return error.InvalidAgentId;
        if (binding.channel.len == 0) return error.InvalidChannel;

        // Make copies of strings for ownership
        const id_copy = try system.allocator.dupe(u8, binding.id);
        errdefer system.allocator.free(id_copy);

        const agent_id_copy = try system.allocator.dupe(u8, binding.agent_id);
        errdefer system.allocator.free(agent_id_copy);

        const channel_copy = try system.allocator.dupe(u8, binding.channel);
        errdefer system.allocator.free(channel_copy);

        var desc_copy: ?[]const u8 = null;
        if (binding.description) |desc| {
            desc_copy = try system.allocator.dupe(u8, desc);
            errdefer if (desc_copy) |d| system.allocator.free(d);
        }

        // Copy criteria
        const criteria_copy = try copyCriteria(system.allocator, binding.criteria);
        errdefer freeCriteria(system.allocator, criteria_copy);

        const owned_binding = Binding{
            .id = id_copy,
            .kind = binding.kind,
            .agent_id = agent_id_copy,
            .channel = channel_copy,
            .criteria = criteria_copy,
            .priority = binding.priority,
            .enabled = binding.enabled,
            .description = desc_copy,
            .created_at = binding.created_at,
            .last_matched = binding.last_matched,
        };

        try system.bindings.append(system.allocator, owned_binding);
        const index = system.bindings.items.len - 1;

        // Add to lookups
        try system.by_id.put(try system.allocator.dupe(u8, binding.id), index);

        // Channel lookup
        const channel_key = try system.allocator.dupe(u8, binding.channel);
        const channel_gop = try system.by_channel.getOrPut(channel_key);
        if (channel_gop.found_existing) {
            // Key already existed, our duplicate is unused - free it
            system.allocator.free(channel_key);
        } else {
            channel_gop.value_ptr.* = try std.ArrayList(usize).initCapacity(system.allocator, 0);
        }
        try channel_gop.value_ptr.append(system.allocator, index);

        // Peer lookup (for peer bindings)
        if (binding.kind == .peer) {
            const peer_id = switch (binding.criteria) {
                .peer => |c| c.peer_id,
                else => "",
            };
            if (peer_id.len > 0) {
                const peer_key = try std.fmt.allocPrint(
                    system.allocator,
                    "{s}:{s}",
                    .{ binding.channel, peer_id },
                );

                const peer_gop = try system.by_peer.getOrPut(peer_key);
                if (peer_gop.found_existing) {
                    // Key already existed, our key is unused - free it
                    system.allocator.free(peer_key);
                } else {
                    peer_gop.value_ptr.* = try std.ArrayList(usize).initCapacity(system.allocator, 0);
                }
                try peer_gop.value_ptr.append(system.allocator, index);
            }
        }

        system.stats.total_bindings += 1;
        log.info("Added binding: {s} -> {s} (kind: {s}, priority: {})", .{
            binding.id, binding.agent_id, @tagName(binding.kind), binding.priority,
        });
    }

    /// Remove a binding by ID
    pub fn removeBinding(system: *BindingSystem, binding_id: []const u8) !void {
        const index = system.by_id.get(binding_id) orelse return error.BindingNotFound;

        const binding = system.bindings.items[index];

        // Remove from lookups
        _ = system.by_id.remove(binding_id);

        // Update channel lookup
        if (system.by_channel.get(binding.channel)) |list| {
            for (list.items, 0..) |idx, i| {
                if (idx == index) {
                    _ = list.orderedRemove(i);
                    break;
                }
            }
        }

        // Update peer lookup
        if (binding.kind == .peer) {
            const peer_id = switch (binding.criteria) {
                .peer => |c| c.peer_id,
                else => "",
            };
            if (peer_id.len > 0) {
                const peer_key = std.fmt.allocPrint(
                    system.allocator,
                    "{s}:{s}",
                    .{ binding.channel, peer_id },
                ) catch "";
                if (peer_key.len > 0) {
                    if (system.by_peer.get(peer_key)) |list| {
                        for (list.items, 0..) |idx, i| {
                            if (idx == index) {
                                _ = list.orderedRemove(i);
                                break;
                            }
                        }
                    }
                }
            }
        }

        // Free binding resources
        system.allocator.free(binding.id);
        system.allocator.free(binding.agent_id);
        system.allocator.free(binding.channel);
        if (binding.description) |desc| system.allocator.free(desc);
        freeCriteria(system.allocator, binding.criteria);

        // Mark as removed (swap with last)
        system.bindings.items[index] = undefined;
        system.stats.total_bindings -= 1;
    }

    /// Resolve a route based on context
    pub fn resolveRoute(
        system: *BindingSystem,
        ctx: MatchContext,
        allocator: std.mem.Allocator,
    ) !ResolvedRoute {
        var best_match: ?struct { binding: *Binding, score: u32 } = null;

        // Get bindings for this channel
        const channel_bindings: []const usize = if (system.by_channel.get(ctx.channel)) |list|
            list.items
        else
            &[_]usize{};

        for (channel_bindings) |idx| {
            const binding = &system.bindings.items[idx];

            // Skip disabled bindings
            if (!binding.enabled) continue;

            // Skip wrong channel
            if (!std.mem.eql(u8, binding.channel, ctx.channel)) continue;

            // Score this binding
            const score = try system.scoreBinding(binding, ctx);

            // Skip bindings with zero score (no match)
            if (score == 0) continue;

            // Higher score = better match
            if (best_match == null or score > best_match.?.score) {
                best_match = .{ .binding = binding, .score = score };
            }
        }

        // If we found a match
        if (best_match) |match| {
            const binding_ptr = match.binding;
            binding_ptr.last_matched = std.time.timestamp();

            // Build session key
            const session_key = try buildSessionKey(allocator, ctx, binding_ptr.kind);
            errdefer allocator.free(session_key);

            system.stats.total_matches += 1;
            log.debug("Matched binding: {s} -> {s} (score: {})", .{
                binding_ptr.id, binding_ptr.agent_id, match.score,
            });

            return ResolvedRoute{
                .agent_id = binding_ptr.agent_id,
                .channel = ctx.channel,
                .session_key = session_key,
                .main_session_key = session_key,
                .matched_by = switch (binding_ptr.kind) {
                    .peer => .peer_binding,
                    .channel => .channel_binding,
                    .account => .account_binding,
                    .role => .role_binding,
                },
                .binding_id = binding_ptr.id,
                .confidence = @as(f64, @floatFromInt(match.score)) / 100.0,
            };
        }

        // No binding matched - use default or round-robin
        if (ctx.default_agent) |agent| {
            system.stats.default_matches += 1;
            const session_key = try buildDefaultSessionKey(allocator, ctx);
            errdefer allocator.free(session_key);

            return ResolvedRoute{
                .agent_id = agent,
                .channel = ctx.channel,
                .session_key = session_key,
                .main_session_key = session_key,
                .matched_by = .default,
                .binding_id = "",
                .confidence = 0.5,
            };
        }

        return error.NoMatchingBinding;
    }

    /// Score a binding against context (higher = better match)
    fn scoreBinding(_: *BindingSystem, binding: *const Binding, ctx: MatchContext) !u32 {
        var score: u32 = 0;

        switch (binding.kind) {
            .peer => {
                // Peer binding - check if peer_id matches
                if (ctx.peer_id) |peer_id| {
                    const binding_peer = switch (binding.criteria) {
                        .peer => |c| c.peer_id,
                        else => "",
                    };
                    if (std.mem.eql(u8, binding_peer, peer_id)) {
                        // Exact match = 100 points
                        score = 100;
                    }
                }
            },
            .channel => {
                // Channel binding - this is a default for the channel
                if (ctx.channel_id != null) {
                    const binding_channel = switch (binding.criteria) {
                        .channel => |c| c.channel_id,
                        else => "",
                    };
                    const ctx_channel = ctx.channel_id.?;
                    if (std.mem.eql(u8, binding_channel, ctx_channel)) {
                        score = 80;
                    }
                } else {
                    // No specific channel ID, treat as default for channel type
                    score = 50;
                }
            },
            .account => {
                // Account binding
                if (ctx.account_id) |account_id| {
                    const binding_account = switch (binding.criteria) {
                        .account => |c| c.account_id,
                        else => "",
                    };
                    if (std.mem.eql(u8, binding_account, account_id)) {
                        score = 90;
                    }
                }
            },
            .role => {
                // Role binding - check if any role matches
                if (ctx.role_ids) |role_ids| {
                    const binding_role = switch (binding.criteria) {
                        .role => |c| c.role_id,
                        else => "",
                    };
                    for (role_ids) |role_id| {
                        if (std.mem.eql(u8, binding_role, role_id)) {
                            // Check guild if specified
                            const binding_guild = switch (binding.criteria) {
                                .role => |c| c.guild_id,
                                else => null,
                            };
                            if (binding_guild == null or
                                (ctx.guild_id != null and
                                    std.mem.eql(u8, binding_guild.?, ctx.guild_id.?)))
                            {
                                score = 70;
                                break;
                            }
                        }
                    }
                }
            },
        }

        // Only add priority bonus if there's a base match
        if (score > 0) {
            score +%= @min(binding.priority / 10, 20);
        }

        return score;
    }

    /// Set default agent for a channel
    pub fn setDefaultAgent(system: *BindingSystem, channel: []const u8, agent_id: []const u8) !void {
        const channel_copy = try system.allocator.dupe(u8, channel);
        errdefer system.allocator.free(channel_copy);

        // Free old value if exists
        if (system.default_agents.get(channel)) |old| {
            system.allocator.free(old.*);
        }

        const agent_copy = try system.allocator.dupe(u8, agent_id);
        errdefer system.allocator.free(agent_copy);

        try system.default_agents.put(channel_copy, agent_copy);
    }

    /// Get all bindings
    pub fn listBindings(system: *const BindingSystem) []const Binding {
        return system.bindings.items;
    }

    /// Get bindings for a specific channel
    pub fn getBindingsForChannel(system: *const BindingSystem, channel: []const u8) []const Binding {
        _ = channel;
        // Return all bindings for now (could be filtered by channel in future)
        return system.bindings.items;
    }

    /// Get statistics
    pub fn getStats(system: *const BindingSystem) BindingStats {
        return system.stats;
    }

    /// Enable/disable a binding
    pub fn setEnabled(system: *BindingSystem, binding_id: []const u8, enabled: bool) !void {
        const index = system.by_id.get(binding_id) orelse return error.BindingNotFound;
        system.bindings.items[index].enabled = enabled;
    }
};

// ============================================================================
// Statistics
// ============================================================================

/// Binding system statistics
pub const BindingStats = struct {
    /// Total number of bindings
    total_bindings: u32 = 0,

    /// Total number of successful matches
    total_matches: u32 = 0,

    /// Number of default route matches
    default_matches: u32 = 0,

    /// Number of failed match attempts
    failed_matches: u32 = 0,
};

// ============================================================================
// Helper Functions
// ============================================================================

/// Copy criteria to owned memory
fn copyCriteria(allocator: std.mem.Allocator, criteria: BindingCriteria) !BindingCriteria {
    switch (criteria) {
        .peer => |c| {
            const peer_id_copy = try allocator.dupe(u8, c.peer_id);
            return BindingCriteria{ .peer = .{ .peer_id = peer_id_copy } };
        },
        .channel => |c| {
            const channel_id_copy = try allocator.dupe(u8, c.channel_id);
            return BindingCriteria{ .channel = .{ .channel_id = channel_id_copy } };
        },
        .account => |c| {
            const account_id_copy = try allocator.dupe(u8, c.account_id);
            return BindingCriteria{ .account = .{ .account_id = account_id_copy } };
        },
        .role => |c| {
            const role_id_copy = try allocator.dupe(u8, c.role_id);
            var guild_id_copy: ?[]const u8 = null;
            if (c.guild_id) |g| {
                guild_id_copy = try allocator.dupe(u8, g);
            }
            return BindingCriteria{ .role = .{ .role_id = role_id_copy, .guild_id = guild_id_copy } };
        },
    }
}

/// Free criteria memory
fn freeCriteria(allocator: std.mem.Allocator, criteria: BindingCriteria) void {
    switch (criteria) {
        .peer => |c| allocator.free(c.peer_id),
        .channel => |c| allocator.free(c.channel_id),
        .account => |c| allocator.free(c.account_id),
        .role => |c| {
            allocator.free(c.role_id);
            if (c.guild_id) |g| allocator.free(g);
        },
    }
}

/// Build session key from context
fn buildSessionKey(allocator: std.mem.Allocator, ctx: MatchContext, kind: BindingKind) ![]const u8 {
    const timestamp = std.time.timestamp();
    const random = std.crypto.random.int(u32);

    return switch (kind) {
        .peer => if (ctx.peer_id) |peer|
            try std.fmt.allocPrint(allocator, "peer_{s}_{d}_{x}", .{ peer, timestamp, random })
        else
            try std.fmt.allocPrint(allocator, "channel_{s}_{d}_{x}", .{ ctx.channel, timestamp, random }),
        .channel => try std.fmt.allocPrint(
            allocator,
            "channel_{s}_{d}_{x}",
            .{ ctx.channel_id orelse ctx.channel, timestamp, random },
        ),
        .account => if (ctx.account_id) |account|
            try std.fmt.allocPrint(allocator, "account_{s}_{d}_{x}", .{ account, timestamp, random })
        else
            try std.fmt.allocPrint(allocator, "channel_{s}_{d}_{x}", .{ ctx.channel, timestamp, random }),
        .role => if (ctx.guild_id) |guild|
            try std.fmt.allocPrint(allocator, "role_{s}_{d}_{x}", .{ guild, timestamp, random })
        else
            try std.fmt.allocPrint(allocator, "channel_{s}_{d}_{x}", .{ ctx.channel, timestamp, random }),
    };
}

/// Build default session key
fn buildDefaultSessionKey(allocator: std.mem.Allocator, ctx: MatchContext) ![]const u8 {
    const timestamp = std.time.timestamp();
    const random = std.crypto.random.int(u32);
    return try std.fmt.allocPrint(allocator, "default_{s}_{d}_{x}", .{
        ctx.channel, timestamp, random,
    });
}

// ============================================================================
// Tests
// ============================================================================

test "BindingSystem: init and deinit" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    try std.testing.expectEqual(@as(u32, 0), system.stats.total_bindings);
}

test "BindingSystem: add and resolve peer binding" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    // Add a peer binding
    try system.addBinding(.{
        .id = "binding-1",
        .kind = .peer,
        .agent_id = "claude-default",
        .channel = "telegram",
        .criteria = .{ .peer = .{ .peer_id = "user123" } },
        .priority = 100,
    });

    // Resolve route
    const route = try system.resolveRoute(.{
        .channel = "telegram",
        .peer_id = "user123",
        .default_agent = "fallback-agent",
    }, allocator);

    try std.testing.expectEqualStrings("claude-default", route.agent_id);
    try std.testing.expectEqual(MatchedBy.peer_binding, route.matched_by);

    // Free the allocated session_key
    allocator.free(route.session_key);
}

test "BindingSystem: resolve with no match uses default" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    // Add a peer binding for different user
    try system.addBinding(.{
        .id = "binding-1",
        .kind = .peer,
        .agent_id = "claude-default",
        .channel = "telegram",
        .criteria = .{ .peer = .{ .peer_id = "user999" } },
        .priority = 100,
    });

    // Resolve with different user (should use default)
    const route = try system.resolveRoute(.{
        .channel = "telegram",
        .peer_id = "user123",
        .default_agent = "fallback-agent",
    }, allocator);

    try std.testing.expectEqualStrings("fallback-agent", route.agent_id);
    try std.testing.expectEqual(MatchedBy.default, route.matched_by);

    // Free the allocated session_key
    allocator.free(route.session_key);
}

test "BindingSystem: priority ordering" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    // Add low priority binding
    try system.addBinding(.{
        .id = "binding-low",
        .kind = .peer,
        .agent_id = "low-priority-agent",
        .channel = "telegram",
        .criteria = .{ .peer = .{ .peer_id = "user123" } },
        .priority = 10,
    });

    // Add high priority binding
    try system.addBinding(.{
        .id = "binding-high",
        .kind = .peer,
        .agent_id = "high-priority-agent",
        .channel = "telegram",
        .criteria = .{ .peer = .{ .peer_id = "user123" } },
        .priority = 100,
    });

    // Should match high priority
    const route = try system.resolveRoute(.{
        .channel = "telegram",
        .peer_id = "user123",
        .default_agent = "default",
    }, allocator);

    try std.testing.expectEqualStrings("high-priority-agent", route.agent_id);

    // Free the allocated session_key
    allocator.free(route.session_key);
}

test "BindingSystem: channel binding" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    // Add channel binding
    try system.addBinding(.{
        .id = "channel-binding",
        .kind = .channel,
        .agent_id = "channel-agent",
        .channel = "discord",
        .criteria = .{ .channel = .{ .channel_id = "channel-456" } },
        .priority = 50,
    });

    // Resolve with channel ID
    const route = try system.resolveRoute(.{
        .channel = "discord",
        .channel_id = "channel-456",
        .default_agent = "default",
    }, allocator);

    try std.testing.expectEqualStrings("channel-agent", route.agent_id);
    try std.testing.expectEqual(MatchedBy.channel_binding, route.matched_by);

    // Free the allocated session_key
    allocator.free(route.session_key);
}

test "BindingSystem: role binding" {
    const allocator = std.testing.allocator;
    var system = try BindingSystem.init(allocator);
    defer system.deinit();

    // Add role binding
    try system.addBinding(.{
        .id = "role-binding",
        .kind = .role,
        .agent_id = "admin-agent",
        .channel = "discord",
        .criteria = .{ .role = .{ .role_id = "admin-role", .guild_id = "guild-123" } },
        .priority = 50,
    });

    // Resolve with role
    var role_ids: [2][]const u8 = .{ "admin-role", "user-role" };
    const route = try system.resolveRoute(.{
        .channel = "discord",
        .role_ids = &role_ids,
        .guild_id = "guild-123",
        .default_agent = "default",
    }, allocator);

    try std.testing.expectEqualStrings("admin-agent", route.agent_id);
    try std.testing.expectEqual(MatchedBy.role_binding, route.matched_by);

    // Free the allocated session_key
    allocator.free(route.session_key);
}

test "BindingCriteria: union equality" {
    const criteria1: BindingCriteria = .{ .peer = .{ .peer_id = "user1" } };
    const criteria2: BindingCriteria = .{ .peer = .{ .peer_id = "user1" } };
    const criteria3: BindingCriteria = .{ .peer = .{ .peer_id = "user2" } };

    // Test that same criteria are equal
    try std.testing.expect(std.mem.eql(u8, criteria1.peer.peer_id, criteria2.peer.peer_id));
    try std.testing.expect(!std.mem.eql(u8, criteria1.peer.peer_id, criteria3.peer.peer_id));
}
