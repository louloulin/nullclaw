# Multi-Agent Routing

> **Status: ✅ Implemented**
>
> Multi-agent routing is fully implemented and available in NullClaw.
> Implementation: `src/agent/registry.zig` (~470 lines)
> Configuration: `src/config_types.zig` - `MultiAgentConfig`, `AgentInstanceConfig`, `ChannelAgentRouting`

## Overview

Multi-Agent Routing enables channel-to-agent mapping with intelligent routing strategies. This feature allows different messaging channels (Telegram, Discord, Slack, etc.) to route sessions to specialized agents with distinct provider, model, and system prompt configurations.

### Key Features

- **Multiple Routing Strategies**: sticky, round_robin, random, default
- **Provider Flexibility**: Each agent can use a different provider (Anthropic, OpenAI, OpenRouter, etc.)
- **Model Selection**: Per-agent model configuration with custom temperature and settings
- **System Prompt Overrides**: Agent-specific personas and behaviors
- **Session Persistence**: Sticky mode maintains agent continuity across session lifetime

### Use Cases

- **Dedicated Support Agents**: Route customer inquiries to agents with support-specific system prompts
- **Domain Specialization**: Route technical queries to agents with GPT-4, sales queries to agents with Claude
- **Load Balancing**: Distribute sessions across multiple providers or models
- **A/B Testing**: Test different models or prompts with random or round_robin routing
- **Priority Routing**: Route VIP channels to premium models (Claude Opus vs Sonnet)

## Architecture

### Core Components

1. **AgentFactory** (`src/agent/registry.zig`) - Factory for creating Agent instances with specific provider/model configuration
2. **AgentRegistry** (`src/agent/registry.zig`) - Manages multiple factories with routing logic and strategy selection
3. **Session** (`src/session.zig`) - Extended to track `agent_id` for multi-agent sessions
4. **SessionManager** (`src/session.zig`) - Uses `AgentRegistry` for agent selection instead of single provider
5. **ChannelRuntime** (`src/channel_loop.zig`) - Creates `AgentRegistry` from config and passes channel_type for routing

### Component Relationships

```
Config (MultiAgentConfig)
    ↓
AgentRegistry
    ├── AgentFactory[] (indexed by agent_id)
    └── selectAgent(channel_type, session_key) → AgentFactory
        ↓
    AgentFactory.createAgent() → Agent
        ↓
Session (tracks agent_id)
```

## Configuration

Enable multi-agent routing in your `config.json`:

```json
{
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "claude-default",
        "provider": "anthropic",
        "model": "claude-sonnet-4-20250514",
        "temperature": 0.7,
        "system_prompt": "You are a helpful AI assistant."
      },
      {
        "id": "gpt4-coder",
        "provider": "openai",
        "model": "gpt-4o",
        "temperature": 0.2,
        "system_prompt": "You are an expert coding assistant. Focus on technical accuracy and best practices.",
        "max_tokens": 4096
      },
      {
        "id": "claude-opus-premium",
        "provider": "anthropic",
        "model": "claude-opus-4",
        "temperature": 0.8,
        "system_prompt": "You are a premium research assistant with broad knowledge and analytical capabilities."
      }
    ],
    "routing": [
      {
        "channel_type": "telegram",
        "mode": "round_robin",
        "agent_ids": ["claude-default", "gpt4-coder"],
        "default_agent": "claude-default"
      },
      {
        "channel_type": "discord",
        "mode": "sticky",
        "agent_ids": ["claude-default"],
        "default_agent": "claude-default"
      },
      {
        "channel_type": "slack",
        "mode": "random",
        "agent_ids": ["gpt4-coder", "claude-opus-premium"],
        "default_agent": "claude-opus-premium"
      }
    ]
  }
}
```

### Configuration Schema

```zig
/// Individual agent instance configuration
pub const AgentInstanceConfig = struct {
    /// Unique identifier for this agent (e.g., "claude-default", "gpt4-coder")
    id: []const u8,

    /// Provider name (anthropic, openai, openrouter, ollama, etc.)
    provider: []const u8,

    /// Model name (claude-sonnet-4, gpt-4o, etc.)
    model: []const u8,

    /// Optional: Temperature (0.0-1.0)
    temperature: ?f64 = null,

    /// Optional: Max tokens per response
    max_tokens: ?u32 = null,

    /// Optional: System prompt override
    system_prompt: ?[]const u8 = null,

    /// Optional: Reasoning effort (for Claude models)
    reasoning_effort: ?[]const u8 = null,

    /// Optional: Base URL override (for compatible endpoints)
    base_url: ?[]const u8 = null,
};

/// Routing configuration for a channel
pub const ChannelAgentRouting = struct {
    /// Channel type this routing applies to (telegram, discord, slack, etc.)
    channel_type: []const u8,

    /// Routing strategy: sticky, round_robin, random, default
    mode: []const u8 = "sticky",

    /// List of agent IDs to route to (must match AgentInstanceConfig.id)
    agent_ids: []const []const u8,

    /// Optional: default agent if list is empty or selection fails
    default_agent: ?[]const u8 = null,
};

/// Multi-agent configuration
pub const MultiAgentConfig = struct {
    /// Enable multi-agent routing (false = use legacy single-provider mode)
    enabled: bool = false,

    /// Agent instance definitions
    agents: []AgentInstanceConfig = &.{},

    /// Per-channel routing rules
    routing: []ChannelAgentRouting = &.{},
};
```

## Routing Strategies

### Sticky Mode (Default)

Same session always gets the same agent using hash-based selection. This maintains conversation continuity and context.

**Best for**: Long-running conversations, chatbots, support agents

```json
{
  "channel_type": "telegram",
  "mode": "sticky",
  "agent_ids": ["agent-1", "agent-2"],
  "default_agent": "agent-1"
}
```

**How it works**:
- Session key is hashed to select an agent
- Same session key always gets same agent
- Different sessions are distributed across available agents

### Round Robin Mode

Distribute sessions across agents in sequential order. Each new session gets the next agent in the list.

**Best for**: Load balancing, fair distribution, A/B testing

```json
{
  "channel_type": "discord",
  "mode": "round_robin",
  "agent_ids": ["agent-1", "agent-2", "agent-3"]
}
```

**How it works**:
- First session → agent-1
- Second session → agent-2
- Third session → agent-3
- Fourth session → agent-1 (cycles back)

### Random Mode

Random selection for each new session. Sessions are distributed randomly across available agents.

**Best for**: A/B testing, randomized experiments, avoiding bias

```json
{
  "channel_type": "slack",
  "mode": "random",
  "agent_ids": ["claude-sonnet", "claude-opus", "gpt-4o"]
}
```

**How it works**:
- Each new session picks a random agent from the list
- Distribution is roughly uniform over many sessions
- No guarantee of equal distribution in small samples

### Default Mode

Always use the first agent in the list or the `default_agent` if specified.

**Best for**: Simple routing, testing, single-agent scenarios

```json
{
  "channel_type": "webchat",
  "mode": "default",
  "agent_ids": ["claude-default"],
  "default_agent": "claude-default"
}
```

**How it works**:
- Always returns `default_agent` if specified
- Otherwise returns first agent in `agent_ids`
- No actual routing logic

## Implementation Details

### AgentFactory API

```zig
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
        global_providers: *const ProviderHolder,
    ) !AgentFactory;

    /// Create an Agent instance from this factory's configuration
    pub fn createAgent(
        self: *const AgentFactory,
        tools: []const Tool,
        mem: ?Memory,
        observer: Observer,
    ) !Agent;

    /// Clean up resources
    pub fn deinit(self: *AgentFactory) void;
};
```

### AgentRegistry API

```zig
/// Registry for managing multiple AgentFactory instances with routing strategies
pub const AgentRegistry = struct {
    alloc: std.mem.Allocator,
    factories: std.StringHashMap(AgentFactory),
    routing_configs: []ChannelAgentRouting,
    round_robin_counters: std.StringHashMap(usize),

    /// Create AgentRegistry from MultiAgentConfig
    pub fn fromConfig(
        alloc: std.mem.Allocator,
        config: MultiAgentConfig,
        provider_holder: *const ProviderHolder,
    ) !AgentRegistry;

    /// Select an agent factory based on channel_type and session_key
    pub fn selectAgent(
        self: *AgentRegistry,
        channel_type: []const u8,
        session_key: []const u8,
    ) !*AgentFactory;

    /// Get an agent factory by ID
    pub fn getFactory(self: *AgentRegistry, agent_id: []const u8) ?*AgentFactory;

    /// Check if multi-agent mode is enabled
    pub fn isEnabled(self: *AgentRegistry) bool;

    /// Clean up resources
    pub fn deinit(self: *AgentRegistry) void;
};
```

### Session Integration

The `Session` struct tracks the assigned `agent_id` for multi-agent sessions:

```zig
pub const Session = struct {
    // ... existing fields ...
    agent_id: ?[]const u8 = null,  // NEW: tracks which agent this session uses
    // ...
};
```

The `SessionManager` uses `AgentRegistry` for agent selection:

```zig
pub fn getOrCreate(
    self: *SessionManager,
    session_key: []const u8,
    channel_type: []const u8,  // NEW: passed for routing
    tools: []const Tool,
    observer: Observer,
) !*Session {
    // If multi-agent enabled, select agent via registry
    if (self.agent_registry) |registry| {
        const factory = try registry.selectAgent(channel_type, session_key);
        const agent = try factory.createAgent(tools, self.memory, observer);
        session.agent_id = factory.id;  // Track agent assignment
    }
    // ...
}
```

### ChannelRuntime Integration

```zig
// In src/channel_loop.zig
const agent_registry = if (config.multi_agent.enabled)
    try AgentRegistry.fromConfig(allocator, config.multi_agent, &provider_holder)
else
    null;

// SessionManager uses registry for agent selection
const session_mgr = try SessionManager.init(
    allocator,
    &memory,
    tools,
    .{ .agent_registry = agent_registry },  // Pass registry
);

// Telegram loop passes channel_type
_ = try session_mgr.getOrCreate(
    session_key,
    "telegram",  // Channel type for routing
    tools,
    observer,
);
```

## Usage Examples

### Example 1: Channel-Specific Agents

```json
{
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "telegram-bot",
        "provider": "anthropic",
        "model": "claude-sonnet-4",
        "system_prompt": "You are a helpful Telegram bot assistant."
      },
      {
        "id": "discord-bot",
        "provider": "openai",
        "model": "gpt-4o",
        "system_prompt": "You are a knowledgeable Discord community moderator."
      }
    ],
    "routing": [
      {
        "channel_type": "telegram",
        "mode": "default",
        "agent_ids": ["telegram-bot"]
      },
      {
        "channel_type": "discord",
        "mode": "default",
        "agent_ids": ["discord-bot"]
      }
    ]
  }
}
```

### Example 2: Load Balancing Across Providers

```json
{
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "claude-1",
        "provider": "anthropic",
        "model": "claude-sonnet-4"
      },
      {
        "id": "claude-2",
        "provider": "anthropic",
        "model": "claude-sonnet-4"
      },
      {
        "id": "gpt4",
        "provider": "openai",
        "model": "gpt-4o"
      }
    ],
    "routing": [
      {
        "channel_type": "slack",
        "mode": "round_robin",
        "agent_ids": ["claude-1", "claude-2", "gpt4"]
      }
    ]
  }
}
```

### Example 3: A/B Testing Models

```json
{
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "test-a",
        "provider": "anthropic",
        "model": "claude-sonnet-4",
        "system_prompt": "You are Test Assistant A. Be concise and direct."
      },
      {
        "id": "test-b",
        "provider": "anthropic",
        "model": "claude-sonnet-4",
        "system_prompt": "You are Test Assistant B. Be detailed and explanatory."
      }
    ],
    "routing": [
      {
        "channel_type": "telegram",
        "mode": "random",
        "agent_ids": ["test-a", "test-b"]
      }
    ]
  }
}
```

### Example 4: Specialized Domain Agents

```json
{
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "coding-agent",
        "provider": "openai",
        "model": "gpt-4o",
        "temperature": 0.2,
        "system_prompt": "You are an expert software engineer. Focus on clean, efficient code with proper error handling."
      },
      {
        "id": "writing-agent",
        "provider": "anthropic",
        "model": "claude-opus-4",
        "temperature": 0.8,
        "system_prompt": "You are a creative writing assistant. Help with storytelling, articles, and content creation."
      },
      {
        "id": "research-agent",
        "provider": "anthropic",
        "model": "claude-opus-4",
        "temperature": 0.5,
        "system_prompt": "You are a research assistant. Provide accurate, well-sourced information with citations."
      }
    ],
    "routing": [
      {
        "channel_type": "discord",
        "mode": "sticky",
        "agent_ids": ["coding-agent", "writing-agent", "research-agent"]
      }
    ]
  }
}
```

## Migration from Single-Agent Mode

### Before (Legacy Single-Provider)

```json
{
  "provider": "anthropic",
  "model": "claude-sonnet-4",
  "api_key": "sk-ant-..."
}
```

### After (Multi-Agent)

```json
{
  "providers": [
    {
      "name": "anthropic",
      "api_key": "sk-ant-..."
    }
  ],
  "multi_agent": {
    "enabled": true,
    "agents": [
      {
        "id": "default",
        "provider": "anthropic",
        "model": "claude-sonnet-4"
      }
    ],
    "routing": [
      {
        "channel_type": "telegram",
        "mode": "default",
        "agent_ids": ["default"]
      }
    ]
  }
}
```

**Key changes**:
1. Move API keys to `providers` array with named providers
2. Set `multi_agent.enabled = true`
3. Define agents with `id`, `provider`, `model`
4. Add routing rules per channel type

## Performance Considerations

- **Memory**: Each `AgentFactory` holds a Provider instance. Memory usage scales with number of unique providers.
- **Routing Selection**: O(1) lookup for all modes. Sticky mode uses hashing, round_robin uses counter.
- **Session Creation**: Agent instances are created on-demand per session (not pre-created).
- **Provider Pooling**: Multiple agents using the same provider share the underlying Provider instance.

## Error Handling

- **Missing Agent ID**: Falls back to `default_agent` or first agent in list
- **Unknown Provider**: Returns error during initialization. Check provider names in `providers` config.
- **Empty Agent List**: Returns error. At least one agent must be configured.
- **Invalid Mode**: Defaults to "sticky" mode. Valid modes: sticky, round_robin, random, default.

## Testing

Run multi-agent routing tests:

```bash
# Test all registry tests
zig build test --agent-registry

# Test specific routing strategy
zig build test --AgentRegistry.selectAgent

# Test session integration
zig build test --SessionManager.multi_agent
```

## Related Documentation

- **Configuration**: `src/config_types.zig` - `MultiAgentConfig`, `AgentInstanceConfig`, `ChannelAgentRouting`
- **Implementation**: `src/agent/registry.zig` - `AgentRegistry`, `AgentFactory`
- **Sessions**: `src/session.zig` - Multi-agent session management
- **Channels**: `src/channel_loop.zig` - ChannelRuntime integration
- **Providers**: `src/providers/root.zig` - Provider configuration and initialization
