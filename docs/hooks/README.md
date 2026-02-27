# Hook System Framework

A lifecycle event framework for plugins and extensions in NullClaw.

## Overview

The hook system provides a flexible, plugin-style event mechanism that allows different parts of the system to react to lifecycle events without tight coupling. It supports both synchronous and asynchronous handlers, priority-based execution, and rich context data.

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                     Hook System Architecture                 │
├─────────────────────────────────────────────────────────────┤
│                                                               │
│  ┌──────────────┐      ┌───────────────┐                    │
│  │  Application │─────>│ HookExecutor  │                    │
│  └──────────────┘      └───────┬───────┘                    │
│                                │                              │
│                                v                              │
│                        ┌───────────────┐                     │
│                        │ HookRegistry  │                     │
│                        └───────┬───────┘                     │
│                                │                              │
│                ┌───────────────┼───────────────┐            │
│                v               v               v            │
│         ┌──────────┐    ┌──────────┐    ┌──────────┐       │
│         │  Hook 1  │    │  Hook 2  │    │  Hook 3  │       │
│         │(priority)│    │(priority)│    │(async)   │       │
│         └──────────┘    └──────────┘    └──────────┘       │
│                                                               │
└─────────────────────────────────────────────────────────────┘
```

## Core Components

### 1. HookName (Event Types)

All available lifecycle events in the system:

| Event | When Fired | Common Use |
|-------|------------|------------|
| `gateway_start` | Gateway server starts | Initialize resources |
| `gateway_stop` | Gateway server stops | Cleanup resources |
| `session_start` | User session begins | Session tracking |
| `session_end` | User session ends | Session cleanup |
| `message_received` | Message arrives | Logging, validation |
| `message_sending` | Before sending message | Filtering, transformation |
| `message_sent` | After message sent | Notifications |
| `agent_start` | Agent execution begins | Metrics, logging |
| `agent_end` | Agent execution ends | Cleanup, reporting |
| `tool_before` | Before tool execution | Validation, logging |
| `tool_after` | After tool execution | Result processing |
| `tool_result_persist` | Tool result saved | Auditing |
| `compaction_before` | Before history compaction | Backup |
| `compaction_after` | After history compaction | Statistics |
| `llm_input` | Before LLM call | Prompt logging |
| `llm_output` | After LLM call | Response logging |

### 2. Hook (Handler Metadata)

```zig
pub const Hook = struct {
    name: HookName,           // Event to listen for
    priority: i32 = 0,        // Execution priority (higher = earlier)
    handler: HandlerFn,       // Function to call
    async: bool = false,      // Execute in background thread
    id: u64,                  // Unique identifier
};
```

### 3. Context (Event Data)

```zig
pub const Context = struct {
    event_data: std.json.Value,      // JSON event data
    metadata: std.StringHashMap([]const u8),  // Key-value metadata
};
```

### 4. HookRegistry

Manages hook registration and storage:

- `register(hook)` - Add a hook
- `unregister(handler)` - Remove hooks by handler function
- `unregisterEvent(event)` - Remove all hooks for an event
- `getHooks(event)` - Get all hooks for an event
- `hasHooks(event)` - Check if event has hooks
- `count()` - Total hook count
- `clear()` - Remove all hooks

### 5. HookExecutor

Executes hooks with priority ordering:

- `execute(event, context)` - Execute all hooks (sync + async)
- `executeAndWait(event, context)` - Execute and wait for sync hooks
- `executeSyncOnly(event, context)` - Execute only synchronous hooks

## Usage Examples

### Basic Setup

```zig
const std = @import("std");
const hooks = @import("hooks");

// Create registry and executor
var registry = hooks.HookRegistry.init(allocator);
defer registry.deinit();

var executor = hooks.HookExecutor.init(allocator, &registry);
```

### Register a Simple Hook

```zig
fn logStart(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
    std.log.info("Gateway started!", .{});
}

try registry.register(hooks.Hook.init(.gateway_start, logStart));
```

### Register with Priority

```zig
// High priority handler (executed first)
try registry.register(
    hooks.Hook.withPriority(.message_received, validateMessage, 100)
);

// Normal priority handler (executed after high)
try registry.register(
    hooks.Hook.withPriority(.message_received, logMessage, 0)
);

// Low priority handler (executed last)
try registry.register(
    hooks.Hook.withPriority(.message_received, archiveMessage, -50)
);
```

### Register Async Hook

```zig
fn collectMetrics(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
    // Long-running task in background thread
    std.time.sleep(100 * std.time.ns_per_ms);
    std.log.info("Metrics collected", .{});
}

// Will be executed in a background thread
try registry.register(hooks.Hook.asyncInit(.gateway_start, collectMetrics));
```

### Execute Hooks

```zig
// Create context with event data
var ctx = hooks.Context.init(allocator);
defer ctx.deinit();

// Set event data
var event_data = std.json.ObjectMap.init(allocator);
try event_data.put("host", std.json.Value{ .string = "localhost" });
try event_data.put("port", std.json.Value{ .integer = 8080 });
try ctx.setEventData(std.json.Value{ .object = event_data });

// Set metadata
try ctx.setMeta("version", "1.0.0");

// Execute all hooks
executor.execute(.gateway_start, &ctx);
```

### Access Context Data

```zig
fn myHandler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
    // Access JSON event data
    if (ctx.getObject()) |obj| {
        if (obj.get("host")) |host| {
            std.log.info("Host: {s}", .{host.string});
        }
    }

    // Access metadata
    if (ctx.getMeta("version")) |version| {
        std.log.info("Version: {s}", .{version});
    }
}
```

### Error Handling

Errors in hooks are logged but don't stop other hooks:

```zig
fn failingHandler(alloc: Allocator, event: HookName, ctx: *const Context) anyerror!void {
    return error.SomeError; // Will be logged, other hooks continue
}
```

### Unregister Hooks

```zig
// Remove all hooks with specific handler
registry.unregister(myHandler);

// Remove all hooks for an event
registry.unregisterEvent(.message_received);

// Clear all hooks
registry.clear();
```

## Priority System

Hooks are executed in **descending priority order** (highest first):

```
Priority 100 ──> First
Priority 50  ──> Second
Priority 0   ──> Third
Priority -50 ──> Last
```

**Recommended Priorities:**

- `100+` - Critical validation/security
- `50-99` - Important preprocessing
- `0-49` - Normal handlers (default)
- `-1 to -49` - Logging/monitoring
- `-50 to -100` - Cleanup/optional tasks

## Async Execution

Async hooks are executed in background threads:

1. Context is cloned before spawning thread
2. Thread is detached (fire-and-forget)
3. Errors are logged in thread
4. Main execution continues immediately

**When to use async:**
- Metrics collection
- Non-critical notifications
- External API calls
- Long-running tasks

**When NOT to use async:**
- Validation (must complete before proceeding)
- Data transformation (needed immediately)
- Security checks (must pass before continuing)

## Integration Points

### In daemon.zig

```zig
const hooks = @import("hooks/root.zig");

pub fn runDaemon(allocator: Allocator, config: Config) !void {
    // Initialize hook system
    var hook_registry = hooks.HookRegistry.init(allocator);
    defer hook_registry.deinit();
    var hook_executor = hooks.HookExecutor.init(allocator, &hook_registry);

    // Fire gateway:start hook
    var hook_ctx = hooks.Context.init(allocator);
    defer hook_ctx.deinit();
    // ... set event data ...
    hook_executor.execute(.gateway_start, &hook_ctx);

    // ... daemon logic ...

    // Fire gateway:stop hook
    hook_executor.execute(.gateway_stop, &hook_ctx);
}
```

### In Agent Code

```zig
// Before tool execution
var ctx = hooks.Context.init(allocator);
defer ctx.deinit();
try ctx.setMeta("tool_name", "file_read");
hook_executor.execute(.tool_before, &ctx);

// Execute tool
const result = try executeTool(tool_name, args);

// After tool execution
try ctx.setEventData(std.json.Value{ .string = result });
hook_executor.execute(.tool_after, &ctx);
```

### In Channel Code

```zig
// Message received
fn handleMessage(channel: *Channel, msg: Message) !void {
    var ctx = hooks.Context.init(allocator);
    defer ctx.deinit();
    try ctx.setMeta("channel", channel.name);
    try ctx.setMeta("user_id", msg.sender);

    var event_data = std.json.ObjectMap.init(allocator);
    try event_data.put("message", std.json.Value{ .string = msg.content });
    try ctx.setEventData(std.json.Value{ .object = event_data });

    hook_executor.execute(.message_received, &ctx);

    // ... process message ...
}
```

## Performance Considerations

1. **Hook Count**: Keep hook count reasonable (< 20 per event)
2. **Handler Speed**: Keep handlers fast (< 10ms for sync)
3. **Memory**: Context cloning for async hooks has overhead
4. **Threading**: Async hooks spawn threads (use sparingly)
5. **Priority Sorting**: O(n log n) per execution (cached by executor)

## Best Practices

1. **Use Appropriate Priorities**
   - Validation: 100+
   - Transformation: 50-99
   - Business logic: 0-49
   - Logging: < 0

2. **Keep Handlers Focused**
   - One responsibility per handler
   - Return early on errors
   - Don't modify context unexpectedly

3. **Use Async Wisely**
   - Only for non-critical tasks
   - Don't rely on execution order
   - Handle errors gracefully

4. **Context Management**
   - Always deinit contexts
   - Don't store context references
   - Use metadata for simple data

5. **Testing**
   - Test handlers in isolation
   - Test priority ordering
   - Test error handling

## Examples

See `examples/hooks_example.zig` for a complete working example.

## API Reference

Full API documentation is available in the source files:

- `src/hooks/types.zig` - Core types
- `src/hooks/registry.zig` - Registry API
- `src/hooks/executor.zig` - Executor API
- `src/hooks/root.zig` - Module exports
