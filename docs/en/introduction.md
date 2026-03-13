# Introduction

## What is NullClaw?

NullClaw is the smallest fully autonomous AI assistant infrastructure — a static Zig binary that fits on any $5 board, boots in milliseconds, and requires nothing but libc.

**Key Metrics:**
- **678 KB** static binary — no runtime, no VM, no framework overhead
- **~1 MB** peak RSS — runs comfortably on the cheapest ARM SBCs and microcontrollers
- **<2 ms** startup on Apple Silicon, **<8 ms** on a 0.8 GHz edge core
- **2,843** tests with comprehensive coverage
- **22+** AI providers supported
- **13** messaging channels
- **18+** built-in tools
- **Zero dependencies** (besides libc + optional SQLite)

## Why NullClaw?

### Impossibly Small

NullClaw compiles to a tiny static binary. No allocator overhead, no garbage collector, no runtime. This makes it ideal for:

- **Edge devices**: Run on Raspberry Pi Zero, ESP32, or any $5 microcontroller
- **Resource-constrained environments**: Containers, embedded systems, IoT devices
- **Fast deployment**: Single binary, no dependencies to install

### Secure by Design

Security is enforced at every layer:

| Layer | Implementation |
|-------|---------------|
| **Gateway** | Binds `127.0.0.1` by default, refuses public bind without tunnel |
| **Pairing** | 10-digit one-time code required for API access |
| **Filesystem** | Workspace-scoped, null byte injection blocked, symlink escape detection |
| **Sandbox** | Auto-detects best backend: Landlock, Firejail, Bubblewrap, or Docker |
| **Secrets** | API keys encrypted with ChaCha20-Poly1305 |
| **Audit** | Signed event trail with configurable retention |

### Fully Swappable

Every core system uses vtable interfaces — swap implementations with a config change, zero code changes:

| Subsystem | Ships With |
|-----------|------------|
| **Providers** | OpenRouter, Anthropic, OpenAI, Ollama, Groq, Mistral, xAI, DeepSeek, and 14+ more |
| **Channels** | CLI, Telegram, Discord, Slack, iMessage, Matrix, WhatsApp, IRC, and more |
| **Memory** | SQLite with hybrid FTS5 + vector search |
| **Tools** | Shell, file operations, browser, HTTP, hardware, and more |
| **Sandbox** | Landlock, Firejail, Bubblewrap, Docker |
| **Tunnels** | Cloudflare, Tailscale, ngrok, custom |

### No Lock-In

- OpenAI-compatible provider support
- Pluggable custom endpoints
- OpenClaw-compatible configuration format
- Standard SQLite for memory storage

## Benchmark Comparison

| Metric | OpenClaw | NanoBot | PicoClaw | ZeroClaw | **NullClaw** |
|--------|----------|---------|----------|----------|--------------|
| **Language** | TypeScript | Python | Go | Rust | **Zig** |
| **RAM** | > 1 GB | > 100 MB | < 10 MB | < 5 MB | **~1 MB** |
| **Startup (0.8 GHz)** | > 500 s | > 30 s | < 1 s | < 10 ms | **< 8 ms** |
| **Binary Size** | ~28 MB | N/A | ~8 MB | 3.4 MB | **678 KB** |
| **Tests** | — | — | — | 1,017 | **2,843** |
| **Hardware Cost** | $599 | ~$50 | ~$10 | ~$10 | **~$5** |

## Philosophy

NullClaw embodies three core principles:

1. **Null Overhead**: No runtime bloat, no unnecessary abstractions
2. **Null Compromise**: Full feature set despite minimal footprint
3. **100% Agnostic**: Swap any component, deploy anywhere

## Use Cases

- **Personal AI Assistant**: Run your own private AI on cheap hardware
- **Edge AI Processing**: Deploy AI capabilities at the edge with minimal resources
- **Embedded Systems**: Integrate AI into IoT devices and microcontrollers
- **Development & Testing**: Quick local AI agent for development workflows
- **Secure Environments**: Air-gapped systems with strict security requirements

## Quick Example

```bash
# Build (678 KB binary)
zig build -Doptimize=ReleaseSmall

# Quick setup
nullclaw onboard --api-key sk-... --provider openrouter

# Start chatting
nullclaw agent -m "Hello, NullClaw!"

# Or interactive mode
nullclaw agent
```

## Next Steps

- [Getting Started](./getting-started.md) — Installation and basic usage
- [Architecture](./architecture.md) — Understanding the vtable interfaces
- [Configuration](./configuration.md) — Full configuration reference
- [Providers](./providers.md) — Supported AI providers and custom endpoints
