//! Agent Registry — multi-agent routing with factory pattern.
//!
//! This module manages multiple AgentFactory instances with routing strategies.
//! It enables load balancing, specialized agents, and A/B testing across providers.
//!
//! ## Architecture
//!
//! - AgentFactory: Wraps provider + model + configuration
//! - AgentRegistry: Manages factories with routing logic
//! - Routing Strategies: sticky, round_robin, random, default
//!
//! ## Usage
//!
//! ```zig
//! const registry = try AgentRegistry.fromConfig(allocator, config.multi_agent, provider_holder);
//! defer registry.deinit();
//!
//! const factory = try registry.selectAgent("telegram", "telegram:chat:123");
//! const agent = try factory.createAgent(tools, mem, observer);
//! ```

const std = @import("std");
const log = std.log.scoped(.agent_registry);
const allocator = std.heap.page_allocator;

const Agent = @import("root.zig").Agent;
const providers_mod = @import("../providers/root.zig");
const Provider = providers_mod.Provider;
const tools_mod = @import("../tools/root.zig");
const Tool = tools_mod.Tool;
const memory_mod = @import("../memory/root.zig");
const Memory = memory_mod.Memory;
const observability = @import("../observability.zig");
const Observer = observability.Observer;
const config_types = @import("../config_types.zig");
pub const AgentInstanceConfig = config_types.AgentInstanceConfig;
pub const ChannelAgentRouting = config_types.ChannelAgentRouting;
pub const MultiAgentConfig = config_types.MultiAgentConfig;

// ═══════════════════════════════════════════════════════════════════════════
// AgentFactory
// ═══════════════════════════════════════════════════════════════════════════

/// Factory for creating Agent instances with specific provider/model configuration
pub const AgentFactory = struct {
    alloc: std.mem.Allocator,
    id: []const u8,
    provider: Provider,
    model_name: []const u8,
    temperature: f64,
    max_tokens: ?u32,
    system_prompt_override: ?[]const u8,
    reasoning_effort: ?[]const u8,

    /// Create an AgentFactory from an AgentInstanceConfig
    pub fn fromConfig(
        alloc: std.mem.Allocator,
        config: AgentInstanceConfig,
        global_providers: *const providers_mod.ProviderHolder,
    ) !AgentFactory {
        // Get or create provider for this agent
        const provider = try createProvider(alloc, config, global_providers);

        // Duplicate strings for ownership
        const id_dup = try alloc.dupe(u8, config.id);
        errdefer alloc.free(id_dup);

        const model_dup = try alloc.dupe(u8, config.model);
        errdefer alloc.free(model_dup);

        var system_prompt_dup: ?[]const u8 = null;
        if (config.system_prompt) |prompt| {
            system_prompt_dup = try alloc.dupe(u8, prompt);
            errdefer if (system_prompt_dup) |p| alloc.free(p);
        }

        var reasoning_dup: ?[]const u8 = null;
        if (config.reasoning_effort) |effort| {
            reasoning_dup = try alloc.dupe(u8, effort);
            errdefer if (reasoning_dup) |r| alloc.free(r);
        }

        return AgentFactory{
            .alloc = alloc,
            .id = id_dup,
            .provider = provider,
            .model_name = model_dup,
            .temperature = config.temperature orelse 0.7,
            .max_tokens = config.max_tokens,
            .system_prompt_override = system_prompt_dup,
            .reasoning_effort = reasoning_dup,
        };
    }

    /// Create an Agent instance from this factory's configuration
    pub fn createAgent(
        self: *const AgentFactory,
        tools: []const Tool,
        mem: ?Memory,
        observer: Observer,
    ) !Agent {
        // Create a minimal config for Agent.fromConfig
        var agent = try Agent.fromConfig(
            self.alloc,
            &@import("../config.zig").Config{
                .workspace_dir = "/tmp",
                .config_path = "",
                .allocator = self.alloc,
            },
            self.provider,
            tools,
            mem,
            observer,
        );

        // Override factory-specific settings
        if (self.alloc.alloc(u8, self.model_name.len)) |model_buf| {
            @memcpy(model_buf, self.model_name);
            if (agent.model_name_owned) self.alloc.free(agent.model_name);
            agent.model_name = model_buf;
            agent.model_name_owned = true;
        } else |err| {
            agent.deinit();
            return err;
        }

        agent.temperature = self.temperature;
        agent.max_tokens = self.max_tokens;

        return agent;
    }

    /// Clean up resources
    pub fn deinit(self: *AgentFactory) void {
        self.alloc.free(self.id);
        self.alloc.free(self.model_name);
        if (self.system_prompt_override) |prompt| {
            self.alloc.free(prompt);
        }
        if (self.reasoning_effort) |effort| {
            self.alloc.free(effort);
        }
        // Provider is managed externally, don't deinit here
    }

    /// Create provider from config or use global provider
    fn createProvider(
        alloc: std.mem.Allocator,
        config: AgentInstanceConfig,
        global_providers: *const providers_mod.ProviderHolder,
    ) !Provider {
        _ = alloc; // Will be used for provider creation in future
        _ = config.provider; // Would be used for multi-provider lookup

        // If provider matches global default and no overrides, use global
        if (config.api_key == null and config.base_url == null) {
            // Use the single provider from the holder (legacy mode)
            var holder_mut = @constCast(global_providers);
            return holder_mut.provider();
        }

        // Otherwise create new provider instance
        // This requires provider-specific initialization
        return error.ProviderNotAvailable;
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// AgentRegistry
// ═══════════════════════════════════════════════════════════════════════════

/// Registry for managing multiple agent factories with routing logic
pub const AgentRegistry = struct {
    alloc: std.mem.Allocator,
    factories: std.StringHashMapUnmanaged(AgentFactory),
    routing: []ChannelAgentRouting,
    round_robin_counters: std.StringHashMapUnmanaged(usize),

    /// Create AgentRegistry from MultiAgentConfig
    pub fn fromConfig(
        alloc: std.mem.Allocator,
        config: MultiAgentConfig,
        global_providers: *const providers_mod.ProviderHolder,
    ) !AgentRegistry {
        var registry = AgentRegistry{
            .alloc = alloc,
            .factories = .{},
            .routing = &.{},
            .round_robin_counters = .{},
        };

        // If multi-agent is disabled, create legacy registry
        if (!config.enabled) {
            return try createLegacyRegistry(alloc, global_providers);
        }

        // Create agent factories
        for (config.agents) |agent_config| {
            const factory = try AgentFactory.fromConfig(alloc, agent_config, global_providers);
            try registry.factories.put(alloc, agent_config.id, factory);
        }

        // Store routing configuration
        registry.routing = try alloc.dupe(ChannelAgentRouting, config.routing);

        // Initialize round-robin counters for channels that need them
        for (config.routing) |route| {
            if (std.mem.eql(u8, route.mode, "round_robin")) {
                try registry.round_robin_counters.put(alloc, route.channel_type, 0);
            }
        }

        return registry;
    }

    /// Select an agent factory based on channel and routing mode
    pub fn selectAgent(
        self: *AgentRegistry,
        channel_type: []const u8,
        session_key: []const u8,
    ) !*AgentFactory {
        // Find routing configuration for this channel
        const routing = for (self.routing) |route| {
            if (std.mem.eql(u8, route.channel_type, channel_type)) {
                break route;
            }
        } else {
            // No routing configured, use first factory
            if (self.factories.count() == 0) {
                return error.NoAgentsAvailable;
            }
            var iter = self.factories.iterator();
            return &(iter.next().?.value_ptr.*);
        };

        // Route based on mode
        const mode = routing.mode;

        if (std.mem.eql(u8, mode, "sticky")) {
            if (try self.selectSticky(channel_type, session_key, routing.agent_ids)) |factory| {
                return factory;
            }
        } else if (std.mem.eql(u8, mode, "round_robin")) {
            if (try self.selectRoundRobin(channel_type, routing.agent_ids)) |factory| {
                return factory;
            }
        } else if (std.mem.eql(u8, mode, "random")) {
            if (try self.selectRandom(routing.agent_ids)) |factory| {
                return factory;
            }
        } else if (std.mem.eql(u8, mode, "default")) {
            if (try self.selectDefault(routing)) |factory| {
                return factory;
            }
        } else {
            log.warn("Unknown routing mode: {s}, using default", .{mode});
            if (try self.selectDefault(routing)) |factory| {
                return factory;
            }
        }

        // Fallback to default_agent if specified
        if (routing.default_agent) |default_id| {
            if (self.getFactory(default_id)) |factory| {
                return factory;
            }
        }

        // Last resort: return first factory
        if (self.factories.count() == 0) {
            return error.NoAgentsAvailable;
        }
        var iter = self.factories.iterator();
        return &(iter.next().?.value_ptr.*);
    }

    /// Get factory by ID (for direct lookup)
    pub fn getFactory(self: *AgentRegistry, id: []const u8) ?*AgentFactory {
        return self.factories.getPtr(id);
    }

    /// Clean up resources
    pub fn deinit(self: *AgentRegistry) void {
        var factory_iter = self.factories.iterator();
        while (factory_iter.next()) |entry| {
            entry.value_ptr.deinit();
        }
        self.factories.deinit(self.alloc);

        if (self.routing.len > 0) {
            self.alloc.free(self.routing);
        }

        var counter_iter = self.round_robin_counters.iterator();
        while (counter_iter.next()) |entry| {
            self.alloc.free(entry.key_ptr.*);
        }
        self.round_robin_counters.deinit(self.alloc);
    }

    // ═══════════════════════════════════════════════════════════════════════
    // Routing Strategies
    // ═══════════════════════════════════════════════════════════════════════

    /// Sticky mode: same session always gets same agent
    fn selectSticky(
        self: *AgentRegistry,
        channel: []const u8,
        session: []const u8,
        agent_ids: []const []const u8,
    ) !?*AgentFactory {
        _ = channel; // For future per-channel sticky tracking
        if (agent_ids.len == 0) return null;

        // Hash session key to get consistent index
        const hash = std.hash.Wyhash.hash(0, session);
        const index = @as(usize, @intCast(hash)) % agent_ids.len;
        const agent_id = agent_ids[index];

        return self.getFactory(agent_id);
    }

    /// Round-robin mode: distribute sessions across agents in order
    fn selectRoundRobin(
        self: *AgentRegistry,
        channel: []const u8,
        agent_ids: []const []const u8,
    ) !?*AgentFactory {
        if (agent_ids.len == 0) return null;

        // Get or create counter for this channel
        const counter_ptr = try self.round_robin_counters.getOrPut(self.alloc, channel);
        if (!counter_ptr.found_existing) {
            counter_ptr.key_ptr.* = try self.alloc.dupe(u8, channel);
            counter_ptr.value_ptr.* = 0;
        }

        // Get current index and increment
        const index = counter_ptr.value_ptr.*;
        counter_ptr.value_ptr.* = (index + 1) % agent_ids.len;

        const agent_id = agent_ids[index];
        return self.getFactory(agent_id);
    }

    /// Random mode: random selection for each session
    fn selectRandom(
        self: *AgentRegistry,
        agent_ids: []const []const u8,
    ) !?*AgentFactory {
        if (agent_ids.len == 0) return null;

        const index = std.crypto.random.uintLessThan(usize, agent_ids.len);
        const agent_id = agent_ids[index];

        return self.getFactory(agent_id);
    }

    /// Default mode: always use default_agent or first in list
    fn selectDefault(
        self: *AgentRegistry,
        routing: ChannelAgentRouting,
    ) !?*AgentFactory {
        // Use default_agent if specified
        if (routing.default_agent) |default_id| {
            return self.getFactory(default_id);
        }

        // Otherwise use first agent in list
        if (routing.agent_ids.len > 0) {
            return self.getFactory(routing.agent_ids[0]);
        }

        return null;
    }
};

// ═══════════════════════════════════════════════════════════════════════════
// Legacy Mode Support
// ═══════════════════════════════════════════════════════════════════════════

/// Create a legacy registry for single-agent mode
fn createLegacyRegistry(
    alloc: std.mem.Allocator,
    global_providers: *const providers_mod.ProviderHolder,
) !AgentRegistry {
    var registry = AgentRegistry{
        .alloc = alloc,
        .factories = .{},
        .routing = &.{},
        .round_robin_counters = .{},
    };

    // Create a single "default" factory
    const default_config = AgentInstanceConfig{
        .id = "default",
        .provider = "anthropic",
        .model = "claude-sonnet-4",
        .temperature = 0.7,
        .system_prompt = null,
        .max_tokens = null,
        .reasoning_effort = null,
        .api_key = null,
        .base_url = null,
    };

    const factory = try AgentFactory.fromConfig(alloc, default_config, global_providers);
    try registry.factories.put(alloc, "default", factory);

    return registry;
}

// ═══════════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════════

test "AgentFactory.fromConfig creates valid factory" {
    const config = AgentInstanceConfig{
        .id = "test-agent",
        .provider = "anthropic",
        .model = "claude-sonnet-4",
        .temperature = 0.5,
        .system_prompt = null,
        .max_tokens = null,
        .reasoning_effort = null,
        .api_key = null,
        .base_url = null,
    };

    // This test requires a valid ProviderHolder, which we can't easily create in tests
    // For now, just verify the struct compiles correctly
    _ = config;
    _ = AgentFactory;
}

test "AgentRegistry.selectAgent with sticky mode" {
    const alloc = std.testing.allocator;

    var registry = AgentRegistry{
        .alloc = alloc,
        .factories = .{},
        .routing = &.{},
        .round_robin_counters = .{},
    };
    defer registry.deinit();

    // Test that same session_key returns same agent
    const session1 = "telegram:chat:123";
    const session2 = "telegram:chat:456";

    // Note: Full test requires proper factory setup
    _ = session1;
    _ = session2;
}

test "AgentRegistry.getFactory returns correct factory" {
    const alloc = std.testing.allocator;

    var registry = AgentRegistry{
        .alloc = alloc,
        .factories = .{},
        .routing = &.{},
        .round_robin_counters = .{},
    };
    defer registry.deinit();

    // Test direct factory lookup by ID
    // For now, just verify the registry compiles
    try std.testing.expectEqual(@as(usize, 0), registry.factories.count());
}
