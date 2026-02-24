# Multi-Agent Routing

> **Status: Design Specification**
>
> This document describes planned architecture. The following components do NOT yet exist:
> - `src/agent/router.zig` - AgentRouter implementation
> - `AgentRoutingConfig` and `AgentRoute` structs in `src/config_types.zig`
> - Router integration in `SessionManager`
>
> Current state: `NamedAgentConfig` exists and is used by the `delegate` tool for subagent spawning.
> Multi-agent routing requires the additional components documented here.

## Overview

Multi-Agent Routing enables channel-to-agent mapping, allowing different messaging channels (Telegram, Discord, Slack, etc.) to be routed to specialized agents with distinct configurations. This feature supports scenarios like:

- **Dedicated support agents**: Route customer inquiries to agents with support-specific system prompts
- **Language-specific agents**: Route messages from different regions to agents trained in local languages
- **Domain-specialized agents**: Route technical queries to engineering agents, sales queries to sales agents
- **Priority-based routing**: Route VIP users to premium agents with faster models

## Architecture

### Core Components

1. **AgentRouter** (`src/agent/router.zig`) - Selects the appropriate agent based on channel, sender, and message context
2. **NamedAgentConfig** (`src/config_types.zig`) - Configuration for named agents with provider/model/prompt settings
3. **ChannelRuntime** (`src/channel_loop.zig`) - Uses the router to select agents for incoming messages
4. **SessionManager** (`src/session.zig`) - Manages per-session agent instances

### Configuration

Add named agents to your `config.json`:

```json
{
  "agents": [
    {
      "name": "support",
      "provider": "anthropic",
      "model": "claude-sonnet-4",
      "system_prompt": "You are a helpful customer support agent. Be concise and empathetic."
    },
    {
      "name": "engineering",
      "provider": "openai",
      "model": "gpt-4o",
      "system_prompt": "You are a senior software engineer. Focus on technical accuracy."
    },
    {
      "name": "sales",
      "provider": "anthropic",
      "model": "claude-sonnet-4",
      "system_prompt": "You are a sales assistant. Be friendly and focus on value propositions."
    }
  ],
  "agent_routing": {
    "default_agent": "support",
    "routes": [
      {
        "channels": ["telegram", "discord"],
        "agent": "support"
      },
      {
        "channels": ["slack"],
        "senders": ["engineering-*", "dev-*"],
        "agent": "engineering"
      },
      {
        "channels": ["slack"],
        "agent": "sales"
      },
      {
        "channels": ["*"],
        "senders": ["vip-*", "premium-*"],
        "agent": "premium"
      }
    ]
  }
}
```

### Configuration Schema

```zig
pub const AgentRoute = struct {
    /// Channels to match (supports "*" wildcard). Empty = match all.
    channels: []const []const u8 = &.{},
    /// Sender patterns to match (supports "*" wildcard). Empty = match all.
    senders: []const []const u8 = &.{},
    /// Target agent name (must exist in agents list)
    agent: []const u8,
    /// Optional priority (higher = checked first). Default: 0.
    priority: i32 = 0,
};

pub const AgentRoutingConfig = struct {
    /// Default agent when no route matches
    default_agent: []const u8 = "default",
    /// Ordered list of routing rules
    routes: []const AgentRoute = &.{},
};
```

## Routing Logic

The router evaluates routes in priority order (highest first), then by definition order:

1. **Channel Match**: Check if message channel matches route's `channels` list
   - `["telegram", "discord"]` - matches Telegram OR Discord
   - `["*"]` - matches any channel
   - `[]` - matches any channel

2. **Sender Match**: Check if sender ID matches route's `senders` list
   - `["user-123", "admin-*"]` - matches exact ID or pattern
   - `["*"]` - matches any sender
   - `[]` - matches any sender

3. **First Match Wins**: Return the first route where both channel AND sender match

4. **Fallback**: If no routes match, return `default_agent`

### Example Routing Flow

```
Incoming message from Slack, sender: "dev-alice"

1. Check route: channels=["telegram"], agent="support" → NO (channel mismatch)
2. Check route: channels=["slack"], senders=["engineering-*", "dev-*"], agent="engineering"
   → Channel matches (slack)
   → Sender matches (dev-* matches dev-alice)
   → Return "engineering"

Result: Message routed to "engineering" agent
```

## Implementation Details

### AgentRouter API

```zig
const AgentRouter = struct {
    /// Initialize from config
    pub fn init(allocator: Allocator, config: *const Config) !AgentRouter;

    /// Select agent for a given channel/sender combination
    pub fn selectAgent(self: *AgentRouter, channel: []const u8, sender: []const u8) []const u8;

    /// Get full agent config by name
    pub fn getAgentConfig(self: *AgentRouter, name: []const u8) ?NamedAgentConfig;

    /// Check if a named agent exists
    pub fn hasAgent(self: *AgentRouter, name: []const u8) bool;
};
```

### Pattern Matching

Sender patterns support glob-style wildcards:
- `*` - matches any characters
- `?` - matches single character
- `prefix-*` - matches prefix followed by anything
- `*-suffix` - matches anything ending with suffix

```zig
fn matchPattern(pattern: []const u8, value: []const u8) bool {
    // Simple glob implementation
    if (std.mem.eql(u8, pattern, "*")) return true;
    if (std.mem.endsWith(u8, pattern, "*")) {
        const prefix = pattern[0..pattern.len-1];
        return std.mem.startsWith(u8, value, prefix);
    }
    if (std.mem.startsWith(u8, pattern, "*")) {
        const suffix = pattern[1..];
        return std.mem.endsWith(u8, value, suffix);
    }
    return std.mem.eql(u8, pattern, value);
}
```

### Session Integration (Planned)

The `SessionManager` will create agent instances on-demand using the router:

```zig
// PLANNED API - Not yet implemented
pub fn processMessage(self: *SessionManager, session_key: []const u8, message: []const u8) ![]const u8 {
    // Parse channel from session_key (e.g., "telegram:user-123")
    const channel = extractChannel(session_key);
    const sender = extractSender(session_key);

    // Select agent via router
    const agent_name = self.router.selectAgent(channel, sender);
    const agent_cfg = self.router.getAgentConfig(agent_name);

    // Get or create session with the selected agent
    const session = try self.getOrCreateSession(session_key, agent_cfg);
    return session.agent.turn(message);
}
```

**Current SessionManager** (`src/session.zig`) uses a single provider and does not yet support multi-agent routing.

## Use Cases

### 1. Channel-Specific Agents

```json
{
  "agents": [
    {"name": "telegram-bot", "provider": "anthropic", "model": "claude-sonnet-4", "system_prompt": "..."},
    {"name": "discord-bot", "provider": "openai", "model": "gpt-4o", "system_prompt": "..."}
  ],
  "agent_routing": {
    "routes": [
      {"channels": ["telegram"], "agent": "telegram-bot"},
      {"channels": ["discord"], "agent": "discord-bot"}
    ]
  }
}
```

### 2. Sender-Based VIP Routing

```json
{
  "agents": [
    {"name": "premium", "provider": "anthropic", "model": "claude-opus-4", "system_prompt": "..."},
    {"name": "standard", "provider": "anthropic", "model": "claude-sonnet-4", "system_prompt": "..."}
  ],
  "agent_routing": {
    "default_agent": "standard",
    "routes": [
      {"senders": ["vip-*", "premium-*"], "agent": "premium"}
    ]
  }
}
```

### 3. Multi-Tenant Workspace Routing

```json
{
  "agents": [
    {"name": "acme-agent", "system_prompt": "You are the ACME Corp assistant..."},
    {"name": "globex-agent", "system_prompt": "You are the Globex Inc assistant..."}
  ],
  "agent_routing": {
    "routes": [
      {"channels": ["slack"], "senders": ["acme-*"], "agent": "acme-agent"},
      {"channels": ["slack"], "senders": ["globex-*"], "agent": "globex-agent"}
    ]
  }
}
```

## Performance Considerations

- Routes are evaluated in memory with O(n) complexity where n = number of routes
- Pattern matching is optimized for common wildcard patterns
- Agent configs are cached after first lookup
- Consider using `priority` field for frequently-matched routes

## Error Handling

- If a route references a non-existent agent, the router falls back to `default_agent`
- If `default_agent` doesn't exist, the router falls back to the first configured agent
- If no agents are configured, the router returns null (caller handles fallback to default agent)

## Testing (After Implementation)

```bash
# Run router tests (available after implementation)
zig build test -- router

# Test specific routing scenarios
zig build test -- "AgentRouter.*"
```

## Implementation Checklist

- [ ] Add `AgentRoute` struct to `src/config_types.zig`
- [ ] Add `AgentRoutingConfig` struct to `src/config_types.zig`
- [ ] Create `src/agent/router.zig` with `AgentRouter` implementation
- [ ] Add routing config parsing to config loader
- [ ] Integrate router into `SessionManager` or `ChannelRuntime`
- [ ] Add unit tests for pattern matching and route selection
- [ ] Update integrations documentation

## Related Documentation

- **Config Types**: `src/config_types.zig` - `NamedAgentConfig` struct (existing)
- **Delegate Tool**: `src/tools/delegate.zig` - Uses `NamedAgentConfig` for subagents (existing)
- **Session**: `src/session.zig` - Session management (existing, single-provider)
- **Channel Loop**: `src/channel_loop.zig` - Channel runtime (existing)

> Note: `named-agents.md`, `channels.md`, and `sessions.md` documentation pages do not yet exist.
