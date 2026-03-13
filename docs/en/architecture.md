# Architecture

This document describes the internal architecture of NullClaw, designed for developers who want to understand, extend, or contribute to the project.

## Design Philosophy

NullClaw is built on three core principles:

1. **Null Overhead**: No runtime bloat, no garbage collector, no virtual machine — just a static binary
2. **Null Compromise**: Full feature set despite minimal footprint — 2,843 tests prove it
3. **100% Agnostic**: Every component is swappable via vtable interfaces

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                         CLI Entry Point                         │
│                        (src/main.zig)                           │
└─────────────────────────────────────────────────────────────────┘
                                │
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                          Agent Core                             │
│                      (src/agent/root.zig)                       │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐ │
│  │ Turn Loop   │  │ Compaction  │  │ Tool Dispatcher         │ │
│  │ (iteration) │  │ (context)   │  │ (function calling)      │ │
│  └─────────────┘  └─────────────┘  └─────────────────────────┘ │
└─────────────────────────────────────────────────────────────────┘
                                │
        ┌───────────────────────┼───────────────────────┐
        ▼                       ▼                       ▼
┌───────────────┐     ┌─────────────────┐     ┌─────────────────┐
│   Providers   │     │     Memory      │     │     Tools       │
│   (22+ AI)    │     │  (SQLite/MD)    │     │   (18+ tools)   │
└───────────────┘     └─────────────────┘     └─────────────────┘
        │                       │                       │
        └───────────────────────┼───────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                        Infrastructure                            │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐           │
│  │ Channels │ │ Gateway  │ │ Security │ │ Runtime  │           │
│  │ (13+)    │ │ (HTTP)   │ │ (Sandbox)│ │ (Native) │           │
│  └──────────┘ └──────────┘ └──────────┘ └──────────┘           │
└─────────────────────────────────────────────────────────────────┘
```

## VTable Interface System

Every major subsystem uses Zig's vtable pattern for runtime polymorphism. This enables:

- **Zero-code swaps**: Change behavior via configuration
- **Easy extension**: Implement the interface, plug it in
- **Testing**: Mock implementations for unit tests
- **No generics bloat**: Type-erased interfaces keep binary small

### VTable Pattern Example

```zig
pub const Memory = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        store: *const fn (ptr: *anyopaque, key: []const u8, content: []const u8, ...) anyerror!void,
        recall: *const fn (ptr: *anyopaque, allocator: Allocator, query: []const u8, ...) anyerror![]MemoryEntry,
        get: *const fn (ptr: *anyopaque, allocator: Allocator, key: []const u8) anyerror!?MemoryEntry,
        forget: *const fn (ptr: *anyopaque, key: []const u8) anyerror!bool,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn store(self: Memory, key: []const u8, content: []const u8, ...) !void {
        return self.vtable.store(self.ptr, key, content, ...);
    }
};
```

## Core Subsystems

### 1. Agent (src/agent/)

The agent is the heart of NullClaw — it manages conversation history, executes tool calls, and coordinates between providers, memory, and tools.

**Components:**
| File | Purpose |
|------|---------|
| `root.zig` | Agent struct, turn loop, message handling |
| `dispatcher.zig` | Tool call parsing, execution routing |
| `compaction.zig` | Context window management, history summarization |
| `prompt.zig` | System prompt construction |
| `memory_loader.zig` | Memory enrichment into context |
| `cli.zig` | REPL and CLI interface |

**Turn Loop:**
1. User message → add to history
2. Build context (system prompt + memory + history)
3. Call provider (streaming or batch)
4. Parse tool calls from response
5. Execute tools, append results
6. Repeat until no tool calls or max iterations

### 2. Providers (src/providers/)

AI provider implementations following a common interface.

**Shipped Providers:**
| Provider | Key | Notes |
|----------|-----|-------|
| OpenRouter | `openrouter` | Multi-model aggregator |
| Anthropic | `anthropic` | Direct Claude API |
| OpenAI | `openai` | GPT models |
| Google Gemini | `gemini` | Google's LLM |
| Groq | `groq` | Fast inference |
| Ollama | `ollama` | Local models |
| DeepSeek | `deepseek` | Chinese AI lab |
| xAI | `xai` | Grok models |
| Mistral | `mistral` | European AI |
| Custom | `custom:https://...` | Any OpenAI-compatible |

**Architecture:**
```
Provider Interface (vtable)
├── openai.zig      (base OpenAI-compatible)
├── anthropic.zig   (Claude-specific)
├── ollama.zig      (local inference)
├── gemini.zig      (Google-specific)
├── openrouter.zig  (router/aggregator)
├── compatible.zig  (generic OpenAI-compatible)
└── reliable.zig    (retry wrapper)
```

### 3. Memory (src/memory/)

Persistent knowledge storage with hybrid search capabilities.

**Backends:**
| Backend | Description |
|---------|-------------|
| SQLite | FTS5 full-text search + vector embeddings |
| Markdown | File-based MEMORY.md |
| None | No-op (stateless) |
| Lucid | In-memory with optional persistence |

**Components:**
| File | Purpose |
|------|---------|
| `sqlite.zig` | SQLite backend with FTS5 + vector search |
| `markdown.zig` | File-based memory storage |
| `embeddings.zig` | Embedding provider interface |
| `vector.zig` | Cosine similarity, hybrid merge |
| `hygiene.zig` | Memory cleanup, archival |
| `snapshot.zig` | Export/import for migration |
| `chunker.zig` | Large document splitting |

**Hybrid Search:**
```
Query → ┬→ FTS5 (BM25 keyword scoring)
        └→ Vector (cosine similarity)
              ↓
         Weighted merge (configurable)
              ↓
         Ranked results
```

### 4. Channels (src/channels/)

Messaging platform integrations for multi-channel access.

**Supported Channels:**
| Channel | Protocol | Notes |
|---------|----------|-------|
| CLI | stdin/stdout | Built-in REPL |
| Telegram | Bot API (polling) | Groups, threads |
| Discord | WebSocket Gateway | Guilds, DMs |
| Slack | RTM/Events API | Workspaces |
| WhatsApp | Webhook | Meta Business API |
| Matrix | Client-Server API | Federation |
| IRC | TLS socket | Traditional IRC |
| iMessage | AppleScript | macOS only |
| Email | IMAP/SMTP | Standard email |
| Lark/Feishu | HTTP callback | ByteDance |
| DingTalk | WebSocket | Alibaba |
| QQ | OneBot protocol | Tencent |
| LINE | Webhook | Japan/Thailand |
| MaixCam | HTTP | Sipeed hardware |

**Channel Interface:**
```zig
pub const Channel = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        start: *const fn (ptr: *anyopaque) anyerror!void,
        stop: *const fn (ptr: *anyopaque) void,
        send: *const fn (ptr: *anyopaque, target: []const u8, message: []const u8) anyerror!void,
        name: *const fn (ptr: *anyopaque) []const u8,
        healthCheck: *const fn (ptr: *anyopaque) bool,
    };
};
```

### 5. Tools (src/tools/)

Agent capabilities exposed as function calls.

**Built-in Tools:**
| Category | Tools |
|----------|-------|
| File I/O | `file_read`, `file_write`, `file_edit`, `file_append` |
| Shell | `shell` (sandboxed command execution) |
| Memory | `memory_store`, `memory_recall`, `memory_forget` |
| Scheduling | `cron_add`, `cron_list`, `cron_remove`, `cron_run` |
| Web | `http_request`, `web_search`, `web_fetch` |
| Browser | `browser`, `browser_open`, `screenshot` |
| Hardware | `hardware_info`, `hardware_memory`, `i2c`, `spi` |
| Messaging | `message`, `pushover` |
| Delegation | `delegate`, `spawn` |
| Integration | `composio`, `git`, `image` |

**Tool Interface:**
```zig
pub const Tool = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        description: *const fn (ptr: *anyopaque) []const u8,
        parametersJson: *const fn (ptr: *anyopaque) []const u8,
        execute: *const fn (ptr: *anyopaque, allocator: Allocator, args: JsonObjectMap) ToolResult,
    };
};
```

### 6. Security (src/security/)

Multi-layer security infrastructure.

**Components:**
| Layer | Implementation |
|-------|---------------|
| **Gateway** | 127.0.0.1 bind, tunnel requirement |
| **Pairing** | 10-digit OTP → bearer token |
| **Filesystem** | Workspace scoping, null byte blocking |
| **Sandbox** | Landlock, Firejail, Bubblewrap, Docker |
| **Secrets** | ChaCha20-Poly1305 encryption |
| **Audit** | Signed event logging |
| **Rate Limiting** | Sliding window tracker |

**Sandbox Backends:**
```
Sandbox Interface
├── landlock.zig    (Linux kernel LSM)
├── firejail.zig    (namespace-based)
├── bubblewrap.zig  (bubblewrap container)
├── docker.zig      (Docker container)
└── detect.zig      (auto-detect best available)
```

### 7. Gateway (src/gateway.zig)

HTTP server for webhook integration and remote access.

**Endpoints:**
| Endpoint | Method | Auth | Purpose |
|----------|--------|------|---------|
| `/health` | GET | None | Health check |
| `/pair` | POST | OTP | Token exchange |
| `/webhook` | POST | Bearer | Message endpoint |
| `/whatsapp` | GET/POST | Meta | WhatsApp webhook |

**Security:**
- Binds 127.0.0.1 by default
- Requires active tunnel for public access
- 10-digit pairing code for initial auth
- Bearer token for subsequent requests

### 8. Runtime (src/runtime.zig)

Execution environment abstraction.

**Implementations:**
| Runtime | Shell | Filesystem | Use Case |
|---------|-------|------------|----------|
| Native | Yes | Yes | Local development |
| Docker | Yes | Mounted | Isolated execution |
| WASM | No | Virtual | Sandboxed plugins |

### 9. Tunnel (src/tunnel.zig)

External access via tunnel providers.

**Providers:**
| Provider | Protocol | Notes |
|----------|----------|-------|
| None | — | Local only |
| Cloudflare | cloudflared | Zero Trust |
| Tailscale | Funnel | Mesh VPN |
| ngrok | ngrok agent | Classic tunnel |
| Custom | Shell command | Any tunnel binary |

### 10. Peripherals (src/peripherals.zig)

Hardware device integration.

**Supported Devices:**
| Type | Examples |
|------|----------|
| Serial | STM32 Nucleo, Arduino |
| GPIO | Raspberry Pi |
| I2C/SPI | Sensors, displays |

**Peripheral Interface:**
```zig
pub const Peripheral = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        boardType: *const fn (ptr: *anyopaque) []const u8,
        healthCheck: *const fn (ptr: *anyopaque) bool,
        initPeripheral: *const fn (ptr: *anyopaque) PeripheralError!void,
        read: *const fn (ptr: *anyopaque, addr: u32) PeripheralError!u8,
        write: *const fn (ptr: *anyopaque, addr: u32, data: u8) PeripheralError!void,
        flash: *const fn (ptr: *anyopaque, firmware_path: []const u8) PeripheralError!void,
        capabilities: *const fn (ptr: *anyopaque) PeripheralCapabilities,
    };
};
```

## Supporting Modules

### Configuration (src/config.zig)

JSON configuration with 30+ sub-structs. OpenClaw-compatible snake_case format.

**Key Config Sections:**
- `default_provider` — Primary AI provider
- `models.providers` — API keys and endpoints
- `agents` — Agent definitions and defaults
- `channels` — Messaging platform configs
- `memory` — Storage backend settings
- `security` — Sandbox and audit options
- `gateway` — HTTP server config
- `tunnel` — External access setup

### Observability (src/observability.zig)

Event logging and metrics.

**Observer Interface:**
```zig
pub const Observer = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        record: *const fn (ptr: *anyopaque, event: ObserverEvent) void,
    };
};
```

**Built-in Observers:**
- Noop (silent)
- Log (stdout)
- File (JSON lines)
- Multi (composite)

### Cron Scheduler (src/cron.zig)

Scheduled task execution.

**Features:**
- Standard cron expressions
- One-shot timers
- JSON persistence
- Timezone support

### Health Registry (src/health.zig)

Component health tracking.

**Health Check Pattern:**
```zig
pub fn healthCheck(self: Component) bool {
    // Return true if operational
}
```

### MCP Integration (src/mcp.zig)

Model Context Protocol support for external tool servers.

**Capabilities:**
- Stdio transport
- Tool discovery
- Resource access
- Prompt templates

## Data Flow

### Message Processing Flow

```
User Message
     │
     ▼
┌─────────────┐
│   Channel   │ ← Telegram/Discord/CLI/...
└─────────────┘
     │
     ▼
┌─────────────┐     ┌─────────────┐
│    Agent    │ ←→  │   Memory    │
└─────────────┘     └─────────────┘
     │
     ▼
┌─────────────┐
│  Provider   │ ← OpenAI/Anthropic/...
└─────────────┘
     │
     ▼
┌─────────────┐
│ Tool Calls  │ ← shell/file/http/...
└─────────────┘
     │
     ▼
┌─────────────┐
│   Response  │
└─────────────┘
     │
     ▼
┌─────────────┐
│   Channel   │ → Reply to user
└─────────────┘
```

### Context Building

```
System Prompt
     │
     ├── Agent identity (PERSONA.md)
     ├── Behavioral rules (RULES.md)
     └── Tool descriptions
     │
     ▼
Memory Context
     │
     ├── Core memories
     ├── Recent conversations
     └── Relevant recalls (hybrid search)
     │
     ▼
Conversation History
     │
     ├── User messages
     ├── Assistant responses
     └── Tool results
     │
     ▼
   Context
```

## Memory Management

### Allocator Strategy

NullClaw uses Zig's explicit allocator pattern:

- **Arena allocators**: For bounded operations (request handling)
- **General Purpose Allocator (GPA)**: For long-lived data
- **Fixed buffers**: For embedded/low-memory environments

### Resource Limits

Configurable limits prevent resource exhaustion:

```json
{
  "agent": {
    "max_tool_iterations": 25,
    "max_history_messages": 50,
    "token_limit": 128000
  },
  "security": {
    "resources": {
      "max_memory_mb": 512,
      "max_cpu_percent": 80
    }
  }
}
```

## Build Configuration

### Build Modes

| Mode | Size | Speed | Use Case |
|------|------|-------|----------|
| Debug | ~2 MB | Slow | Development |
| ReleaseSafe | ~1 MB | Fast | Production |
| ReleaseSmall | 678 KB | Fast | Embedded |
| ReleaseFast | ~1.5 MB | Fastest | Benchmarking |

### Build Commands

```bash
# Development
zig build

# Production (smallest)
zig build -Doptimize=ReleaseSmall

# Production (fastest)
zig build -Doptimize=ReleaseFast

# Run tests
zig build test --summary all
```

## Extension Points

### Adding a New Provider

1. Create `src/providers/myprovider.zig`
2. Implement the `Provider` vtable
3. Register in `src/providers/factory.zig`
4. Add config parsing in `src/config_types.zig`

### Adding a New Channel

1. Create `src/channels/mychannel.zig`
2. Implement the `Channel` vtable
3. Register in `src/channels/dispatch.zig`
4. Add config types in `src/config_types.zig`

### Adding a New Tool

1. Create `src/tools/my_tool.zig`
2. Implement the `Tool` vtable
3. Register in `src/tools/root.zig`
4. Add to agent initialization

### Adding a New Memory Backend

1. Create `src/memory/mybackend.zig`
2. Implement the `Memory` vtable
3. Register in `src/memory/root.zig`
4. Add config option

## Testing

NullClaw has 2,843 tests covering:

- Unit tests (per-module)
- Integration tests (subsystem interaction)
- Edge cases (error handling, limits)
- Fuzzing (input validation)

### Test Categories

| Category | Coverage |
|----------|----------|
| Providers | API format, streaming, errors |
| Memory | Store, recall, search, hygiene |
| Tools | Argument parsing, execution |
| Security | Encryption, sandbox, audit |
| Agent | Turn loop, compaction |
| Channels | Message format, send/receive |

### Running Tests

```bash
# All tests
zig build test --summary all

# Specific module
zig build test --filter "memory"

# With verbose output
zig build test --verbose
```

## Performance Characteristics

### Binary Size Breakdown

| Component | Approximate Size |
|-----------|------------------|
| Core (agent, config) | ~150 KB |
| Providers | ~100 KB |
| Memory | ~80 KB |
| Channels | ~120 KB |
| Tools | ~100 KB |
| Security | ~60 KB |
| Dependencies (libc) | ~68 KB external |

### Memory Usage

| Scenario | Peak RSS |
|----------|----------|
| Idle | ~500 KB |
| Single message | ~1 MB |
| Long conversation | ~2 MB |
| With embeddings | ~5 MB |

### Startup Time

| Platform | Startup |
|----------|---------|
| Apple Silicon (M1) | <2 ms |
| x86-64 (modern) | <5 ms |
| ARM (0.8 GHz) | <8 ms |
| Raspberry Pi Zero | <50 ms |

## See Also

- [Configuration](./configuration.md) — Full configuration reference
- [Providers](./providers.md) — Provider-specific documentation
- [Channels](./channels.md) — Channel setup guides
- [Tools](./tools.md) — Tool documentation
- [Development](./development.md) — Contributing guide
