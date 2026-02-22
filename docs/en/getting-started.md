# Getting Started

This guide walks you through installing, configuring, and running NullClaw for the first time.

## Prerequisites

- **Zig 0.15.2+** — Required for building from source
- **C compiler** — GCC or Clang (for SQLite compilation)
- **libc** — The only runtime dependency

### Installing Zig

**macOS (Homebrew):**
```bash
brew install zig
```

**Linux (using zigup):**
```bash
curl -L https://ziglang.org/deps/zigup/zigup | sh
```

**Windows (scoop):**
```powershell
scoop install zig
```

**Or download directly from [ziglang.org](https://ziglang.org/download/)**

## Installation

### Build from Source

```bash
# Clone the repository
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw

# Development build (faster compilation)
zig build

# Release build (678 KB binary)
zig build -Doptimize=ReleaseSmall
```

The binary is output to `zig-out/bin/nullclaw`.

### Install Globally (Optional)

```bash
# macOS / Linux
sudo cp zig-out/bin/nullclaw /usr/local/bin/

# Or add to your PATH in ~/.zshrc or ~/.bashrc
export PATH="$PATH:/path/to/nullclaw/zig-out/bin"
```

### Verify Installation

```bash
nullclaw --version
# Output: nullclaw 2026.2.21

nullclaw --help
```

## Quick Setup

The fastest way to get started is with the quick setup command:

```bash
nullclaw onboard --api-key sk-or-v1-xxx --provider openrouter
```

This creates a minimal configuration at `~/.nullclaw/config.json` with:
- Your API key configured for the specified provider
- Sensible defaults for all settings
- A ready-to-use workspace

### Supported Providers

| Provider | Key | Get API Key |
|----------|-----|-------------|
| OpenRouter | `openrouter` | [openrouter.ai](https://openrouter.ai) |
| Anthropic | `anthropic` | [console.anthropic.com](https://console.anthropic.com) |
| OpenAI | `openai` | [platform.openai.com](https://platform.openai.com) |
| Google Gemini | `gemini` | [aistudio.google.com](https://aistudio.google.com) |
| Groq | `groq` | [console.groq.com](https://console.groq.com) |
| DeepSeek | `deepseek` | [platform.deepseek.com](https://platform.deepseek.com) |
| Ollama (local) | `ollama` | No API key needed |

## Interactive Setup

For more control over configuration, use the interactive wizard:

```bash
nullclaw onboard --interactive
```

The wizard guides you through:

1. **Provider Selection** — Choose your AI provider from supported options
2. **API Key** — Enter your API key (or use environment variables)
3. **Model Selection** — Pick from available models or enter custom model ID
4. **Agent Configuration** — Set agent name and personality
5. **Memory Backend** — Choose SQLite (recommended) or Markdown
6. **Channel Setup** — Configure messaging channels (optional)
7. **Security Options** — Pairing, sandboxing, and workspace scoping
8. **Workspace Scaffolding** — Create MEMORY.md, PERSONA.md, RULES.md

### Environment Variables

You can pre-configure API keys via environment variables:

```bash
# Provider-specific environment variables
export OPENROUTER_API_KEY="sk-or-v1-xxx"
export ANTHROPIC_API_KEY="sk-ant-xxx"
export OPENAI_API_KEY="sk-xxx"
export GEMINI_API_KEY="xxx"
export GROQ_API_KEY="gsk_xxx"
export DEEPSEEK_API_KEY="sk-xxx"
```

NullClaw automatically detects these and uses them as defaults during setup.

## Basic Usage

### Single Message Mode

Send a single message and get a response:

```bash
nullclaw agent -m "Hello, NullClaw!"
```

### Interactive Mode

Start an interactive chat session:

```bash
nullclaw agent
```

Type your messages and press Enter. Use `Ctrl+C` or type `exit` to quit.

### Specify Model

Override the default model:

```bash
nullclaw agent -m "Explain quantum computing" --model anthropic/claude-opus-4
```

## Gateway Mode

Start the HTTP gateway for webhook integration:

```bash
# Default: 127.0.0.1:3000
nullclaw gateway

# Custom port
nullclaw gateway --port 8080

# Custom host (requires tunnel or explicit allow)
nullclaw gateway --host 0.0.0.0 --port 8080
```

### Pairing

On first gateway start, you'll see a pairing code:

```
Pairing code: 123456
```

Exchange it for a bearer token:

```bash
curl -X POST http://127.0.0.1:3000/pair \
  -H "X-Pairing-Code: 123456"
```

Use the token for authenticated requests:

```bash
curl -X POST http://127.0.0.1:3000/webhook \
  -H "Authorization: Bearer <token>" \
  -H "Content-Type: application/json" \
  -d '{"message": "Hello from webhook!"}'
```

## Daemon Mode

Run NullClaw as a long-running autonomous agent:

```bash
nullclaw daemon
```

The daemon:
- Listens on configured channels (Telegram, Discord, etc.)
- Executes scheduled tasks from HEARTBEAT.md
- Maintains persistent memory across sessions

### Background Service

Install as a system service:

```bash
# Install
nullclaw service install

# Start
nullclaw service start

# Check status
nullclaw service status

# Stop
nullclaw service stop

# Uninstall
nullclaw service uninstall
```

## System Diagnostics

Check system health:

```bash
# Full system status
nullclaw status

# Run diagnostics
nullclaw doctor

# Channel health checks
nullclaw channel doctor
```

## Configuration File

The configuration is stored at `~/.nullclaw/config.json`:

```json
{
  "default_provider": "openrouter",
  "default_temperature": 0.7,
  "models": {
    "providers": {
      "openrouter": { "api_key": "sk-or-..." }
    }
  },
  "agents": {
    "defaults": {
      "model": { "primary": "anthropic/claude-sonnet-4.5" }
    }
  },
  "memory": {
    "backend": "sqlite",
    "auto_save": true
  },
  "gateway": {
    "port": 3000,
    "require_pairing": true
  }
}
```

See [Configuration](./configuration.md) for the complete reference.

## Workspace Structure

NullClaw creates a workspace at `~/.nullclaw/workspace/`:

```
~/.nullclaw/
├── config.json        # Main configuration
├── workspace/
│   ├── MEMORY.md      # Agent memory (markdown format)
│   ├── PERSONA.md     # Agent personality
│   ├── RULES.md       # Behavioral rules
│   └── skills/        # Custom skills
├── data/
│   └── memory.db      # SQLite memory database
├── state/
│   └── models_cache.json
└── secrets/
    └── key            # Encryption key for secrets
```

## Running Tests

Verify your build:

```bash
zig build test --summary all
```

All 2,843 tests should pass.

## Troubleshooting

### Common Issues

**"zig: command not found"**
- Install Zig or add to PATH

**"error: unable to find sqlite3"**
- Install SQLite development headers:
  - Ubuntu/Debian: `sudo apt install libsqlite3-dev`
  - macOS: `brew install sqlite`
  - Fedora: `sudo dnf install sqlite-devel`

**"API key not configured"**
- Run `nullclaw onboard --api-key YOUR_KEY --provider PROVIDER`
- Or set the appropriate environment variable

**"Permission denied" on gateway**
- Gateway binds to 127.0.0.1 by default
- Use a tunnel (Tailscale, Cloudflare) for external access

### Getting Help

- Run `nullclaw doctor` for diagnostics
- Check `nullclaw status` for current configuration
- See [GitHub Issues](https://github.com/nullclaw/nullclaw/issues) for bug reports

## Next Steps

- [Architecture](./architecture.md) — Understand the vtable interface system
- [Configuration](./configuration.md) — Complete configuration reference
- [Providers](./providers.md) — Supported AI providers and custom endpoints
- [Channels](./channels.md) — Set up Telegram, Discord, Slack, and more
- [Tools](./tools.md) — Built-in tools and creating custom tools
