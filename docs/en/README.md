# NullClaw Documentation

[中文文档](../zh/README.md)

## What is NullClaw?

NullClaw is the smallest fully autonomous AI assistant infrastructure — a static Zig binary that fits on any $5 board, boots in milliseconds, and requires nothing but libc.

**Key Highlights:**
- **678 KB** static binary
- **~1 MB** peak RSS
- **<2 ms** startup on Apple Silicon
- **22+** AI providers supported
- **13** messaging channels
- **18+** built-in tools

## Quick Start

New to NullClaw? Start here:

1. [**Introduction**](./introduction.md) — What is NullClaw and why use it
2. [**Getting Started**](./getting-started.md) — Installation and first steps

## Documentation Index

### Core Concepts

| Document | Description |
|----------|-------------|
| [Introduction](./introduction.md) | Project overview, key features, and design philosophy |
| [Getting Started](./getting-started.md) | Installation, quick start, and basic configuration |
| [Architecture](./architecture.md) | System architecture, components, and data flow |

### Configuration & Security

| Document | Description |
|----------|-------------|
| [Configuration](./configuration.md) | Complete configuration reference with examples |
| [Security](./security.md) | Security model, sandboxing, and best practices |

### Integrations

| Document | Description |
|----------|-------------|
| [Providers](./providers.md) | AI provider configuration (OpenAI, Anthropic, Ollama, etc.) |
| [Channels](./channels.md) | Messaging channel setup (Telegram, Discord, Slack, etc.) |

### Advanced Features

| Document | Description |
|----------|-------------|
| [Memory](./memory.md) | Persistent memory system with FTS5 and vector search |
| [Tools](./tools.md) | Built-in tools and CLI commands reference |

### Technical Reference

| Document | Description |
|----------|-------------|
| [API Reference](./api.md) | HTTP/WebSocket API, MCP integration, and error handling |
| [Development](./development.md) | Building, testing, and contributing to NullClaw |

## Reading Paths

### For Users

```
Introduction → Getting Started → Configuration → Providers → Channels
```

### For Developers

```
Architecture → API Reference → Development → Tools
```

### For Security Reviewers

```
Security → Architecture → API Reference
```

## Language Switch

- **English** (current)
- [中文](../zh/README.md)

## Contributing

See [Development](./development.md) for information on building, testing, and contributing to NullClaw.
