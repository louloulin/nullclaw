# Changelog

All notable changes to NullClaw will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Completed - 2026-02-27

#### Phase 1.5: Gateway Architecture
- **Gateway Server System** (`src/gateway/`)
  - `server.zig` - Main `GatewayServer` orchestration
    - HTTP/WebSocket server management
    - Client connection handling with authentication
    - Device registration and capability negotiation
    - Support for bind modes: loopback, LAN, tailnet, auto
  - `channel_manager.zig` - `ChannelManager` for channel lifecycle
    - Start/stop channels dynamically
    - Track channel status (running, uptime, message/error counts)
    - Health monitoring integration
  - `node_registry.zig` - `NodeRegistry` for remote node management
    - Node registration/unregistration
    - Heartbeat tracking with online/offline/degraded status
    - List active nodes with capabilities
  - `health_monitor.zig` - `HealthMonitor` for system health checks
    - Register health checks with custom intervals
    - Background monitoring thread
    - Health snapshot generation
  - `root.zig` - Gateway module exports

#### Phase 1.7: Context Management Enhancement
- **Context Window Guard** (`src/agent/context_guard.zig`)
  - `ContextWindowGuard` struct with configurable thresholds
  - Hard minimum tokens (4096) and warning threshold (8192)
  - Methods: `evaluate()`, `shouldForceCompact()`, `shouldWarn()`, `remainingTokens()`, `usagePercent()`
  - Status string generation for logging
  - 10 unit tests covering all scenarios

- **Token Counter** (`src/agent/token_counter.zig`)
  - `TokenCounter` with language detection heuristics
  - Different ratios for English (~4 chars/token), Chinese (~1.5 chars/token), Code (~2.5 chars/token)
  - Methods: `estimate()`, `estimateMessage()`, `estimateMessages()`, `getLanguageDistribution()`
  - More accurate than simple (len+3)/4 approximation
  - 10 unit tests for multilingual support

#### Phase 1.8: Tool Strategy System
- **Tool Policy Pipeline** (`src/agent/tool_strategy.zig`)
  - `ToolVisibilityPolicy` - controls tool visibility (show/hide)
  - `ToolPermissionPolicy` - controls execution permissions (none/read/restricted/full)
  - `ToolPolicyPipeline` - chains multiple policies together
  - `createStrictPolicy()` - minimal tools visible (for sandboxed environments)
  - `createPermissivePolicy()` - all tools allowed
  - 15 unit tests for policy enforcement

#### Plugin System (Complete)
- **Plugin Manifest** (`src/plugins/manifest.zig`)
  - `PluginManifest` struct with validation
  - Plugin kinds: channel, provider, tool, skill, extension
  - Config schema support with JSON validation
- **Plugin Loader** (`src/plugins/loader.zig`)
  - Directory-based plugin discovery
  - Dynamic plugin loading with dependency resolution
- **Plugin Registry** (`src/plugins/registry.zig`)
  - Central plugin storage with factory functions
  - Tool, channel, and provider factories
- **Plugin Root** (`src/plugins/root.zig`) - Module exports

#### Hooks System (Complete)
- **Hook Types** (`src/hooks/types.zig`)
  - 14 hook events: gateway, session, message, agent, tool, compaction, llm
  - `Hook` struct with priority and async support
  - `Context` for event data and metadata
- **Hook Registry** (`src/hooks/registry.zig`)
  - Register/unregister hooks by event name
  - Get hooks for specific events
- **Hook Executor** (`src/hooks/executor.zig`)
  - Priority-based execution
  - Sequential and async execution modes
  - Performance tracking (duration per hook)
- **Hook Root** (`src/hooks/root.zig`) - Module exports

### Already Implemented (Prior to Phase 1)
- **Security Policy**
  - `src/security/policy.zig` - Security policy with autonomy levels, command risk classification

- **Agent System**
  - `src/agent/root.zig` - Agent core
  - `src/agent/compaction.zig` - History compaction with token estimation
  - `src/agent/dispatcher.zig` - Tool dispatcher
  - `src/agent/prompt.zig` - Prompt management
  - `src/agent/registry.zig` - Agent registry
  - `src/agent/memory_loader.zig` - Memory loader

---

## [1.x.x] - YYYY-MM-DD

### Changed

### Deprecated

### Removed

### Fixed

### Security

---

## Previous Versions

For previous changelog entries, please refer to the git history.

---

## Migration Notes

### Upgrading to Phase 1 Complete

If you're upgrading from a pre-Phase 1 version, note the following changes:

1. **Gateway System**: The new `GatewayServer` provides unified WebSocket/HTTP server management. Use `ChannelManager` for dynamic channel lifecycle and `HealthMonitor` for system health tracking.

2. **Tool Strategy**: The new `ToolPolicyPipeline` provides fine-grained control over tool visibility and permissions. Consider using `createStrictPolicy()` for untrusted environments.

3. **Token Estimation**: The new `TokenCounter` provides more accurate token counts for multilingual content. Update any token estimation code to use `TokenCounter.estimate()` instead of simple approximation.

4. **Context Guard**: Use `ContextWindowGuard` to monitor token usage and trigger compaction proactively.

5. **Plugin System**: Plugins can now be loaded dynamically from directories. Use `PluginManifest` for metadata and `PluginRegistry` for factory functions.

6. **Hooks System**: Register hooks for lifecycle events (gateway, session, message, agent, tool, compaction, llm) using `HookRegistry` and execute via `HookExecutor`.
