# Tools

This document covers all NullClaw CLI commands and their usage. NullClaw provides a comprehensive command-line interface for managing AI agents, channels, services, and system operations.

## Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                    nullclaw <command> [options]                 │
└─────────────────────────────────────────────────────────────────┘
                                │
    ┌───────────┬───────────┬───┴───┬───────────┬───────────────┐
    ▼           ▼           ▼       ▼           ▼               ▼
┌───────┐ ┌─────────┐ ┌─────────┐ ┌───────┐ ┌─────────┐ ┌───────────┐
│agent  │ │gateway  │ │ daemon  │ │service│ │ channel │ │   cron    │
│(REPL) │ │ (HTTP)  │ │(runtime)│ │(OS svc)│ │(msg app)│ │(scheduler)│
└───────┘ └─────────┘ └─────────┘ └───────┘ └─────────┘ └───────────┘
    │           │           │           │           │           │
    └───────────┴───────────┴───────────┴───────────┴───────────┘
                                │
    ┌───────────┬───────────┬───┴───┬───────────┬───────────────┐
    ▼           ▼           ▼       ▼           ▼               ▼
┌───────┐ ┌─────────┐ ┌─────────┐ ┌───────┐ ┌─────────┐ ┌───────────┐
│onboard│ │ doctor  │ │  status │ │skills │ │ hardware│ │   auth    │
│(setup)│ │(diag)   │ │(info)   │ │(ext)  │ │ (IoT)   │ │  (OAuth)  │
└───────┘ └─────────┘ └─────────┘ └───────┘ └─────────┘ └───────────┘
```

## Global Commands

### `nullclaw version`

Display the current NullClaw version.

```bash
nullclaw version
nullclaw --version
nullclaw -V
```

**Output:**
```
nullclaw 0.1.0
```

### `nullclaw help`

Display usage information and available commands.

```bash
nullclaw help
nullclaw --help
nullclaw -h
```

## Setup & Configuration

### `nullclaw onboard`

Initialize the NullClaw workspace and configuration. This is the first command to run after installation.

**Usage:**
```bash
# Quick setup with defaults (recommended)
nullclaw onboard

# Quick setup with specific options
nullclaw onboard --api-key YOUR_API_KEY --provider anthropic --memory sqlite

# Interactive wizard (guided setup)
nullclaw onboard --interactive

# Configure channels only
nullclaw onboard --channels-only
```

**Options:**
| Flag | Description |
|------|-------------|
| `--api-key <key>` | Set API key directly |
| `--provider <name>` | Set default provider (anthropic, openai, gemini, ollama, etc.) |
| `--memory <backend>` | Set memory backend (sqlite, markdown, lucid, none) |
| `--interactive` | Launch interactive configuration wizard |
| `--channels-only` | Configure messaging channels only |

**What it creates:**
- `~/.nullclaw/config.json` — Main configuration file
- `~/.nullclaw/workspace/` — Default workspace directory
- `~/.nullclaw/workspace/memory.db` — SQLite memory database (if sqlite backend)

### `nullclaw status`

Display current system status including configuration, provider, channels, and feature status.

```bash
nullclaw status
```

**Output example:**
```
nullclaw Status

Version:     0.1.0
Workspace:   /home/user/.nullclaw/workspace
Config:      /home/user/.nullclaw/config.json

Provider:    anthropic
Model:       claude-3.5-sonnet
Temperature: 0.7

Memory:      sqlite (auto-save: on)
Heartbeat:   enabled
Security:    workspace_only=yes, max_actions/hr=100

Channels:
  CLI:       always
  Telegram:  configured
  Discord:   not configured
```

### `nullclaw doctor`

Run comprehensive system diagnostics to identify configuration issues.

```bash
nullclaw doctor
```

**Diagnostic categories:**
- **Config Semantics**: Provider validity, temperature range, route configuration
- **Workspace**: Writable permissions, disk space, key files
- **Daemon State**: Runtime status, stale heartbeat detection
- **Environment**: git, curl, shell, home directory
- **Sandbox**: Security policy availability
- **Cron Status**: Scheduler health
- **Channels**: Connectivity status

**Output example:**
```
nullclaw Doctor (enhanced)

  [Config]
    [ok] Provider 'anthropic' is valid
    [ok] Temperature 0.7 in range [0.0, 2.0]
    [warn] No channels configured

  [Workspace]
    [ok] Directory writable
    [ok] Disk space: 127GB available

  [Environment]
    [ok] git found: /usr/bin/git
    [ok] curl found: /usr/bin/curl
```

## Agent Commands

### `nullclaw agent`

Start the AI agent in single-message or interactive REPL mode.

**Usage:**
```bash
# Interactive REPL mode
nullclaw agent

# Single message mode
nullclaw agent -m "Explain the architecture"
nullclaw agent --message "Hello, world!"

# With specific session
nullclaw agent -s my-session -m "Continue our discussion"
```

**Options:**
| Flag | Description |
|------|-------------|
| `-m, --message <text>` | Send a single message and exit |
| `-s, --session <id>` | Session identifier for conversation continuity |

**Interactive Mode:**
```
nullclaw Agent -- Interactive Mode
Provider: anthropic | Model: claude-3.5-sonnet
Streaming: enabled
Type your message (Ctrl+D or 'exit' to quit):

> Hello!
Hello! How can I help you today?

> What can you do?
I can help with...
```

**Quit commands:** `exit`, `quit`, `:q`, `/quit`, `/exit`, or Ctrl+D

## Server Commands

### `nullclaw gateway`

Start the HTTP/WebSocket gateway server for API access.

**Usage:**
```bash
# Start with config defaults
nullclaw gateway

# Custom port and host
nullclaw gateway --port 8080 --host 0.0.0.0
nullclaw gateway -p 8080
```

**Options:**
| Flag | Description |
|------|-------------|
| `--port, -p <port>` | Gateway port (default: from config) |
| `--host <host>` | Bind host (default: from config) |

**Endpoints:**
| Endpoint | Description |
|----------|-------------|
| `GET /health` | Health check |
| `POST /chat` | Send message to agent |
| `GET /ws` | WebSocket connection |

### `nullclaw daemon`

Start the long-running runtime daemon (gateway + channels + heartbeat).

**Usage:**
```bash
nullclaw daemon
nullclaw daemon --port 3000 --host 127.0.0.1
```

The daemon combines:
- HTTP/WebSocket gateway
- Channel listeners (Telegram, Discord, etc.)
- Heartbeat monitoring
- Cron scheduler

### `nullclaw service`

Manage NullClaw as an OS-level service (launchd on macOS, systemd on Linux).

**Usage:**
```bash
# Install as user service
nullclaw service install

# Start the service
nullclaw service start

# Check service status
nullclaw service status

# Stop the service
nullclaw service stop

# Remove the service
nullclaw service uninstall
```

**Service files created:**
- **macOS**: `~/Library/LaunchAgents/com.nullclaw.daemon.plist`
- **Linux**: `~/.config/systemd/user/nullclaw.service`

## Channel Commands

### `nullclaw channel`

Manage messaging channels (Telegram, Discord, Slack, etc.).

**Usage:**
```bash
# List configured channels
nullclaw channel list

# Start channel listeners
nullclaw channel start

# Run health checks
nullclaw channel doctor

# Add channel guidance
nullclaw channel add telegram
nullclaw channel add discord

# Remove channel guidance
nullclaw channel remove telegram
```

**Supported Channels:**
| Channel | Config Key | Features |
|---------|------------|----------|
| CLI | `cli` | Built-in, always available |
| Telegram | `telegram` | Bot API, voice transcription |
| Discord | `discord` | Bot gateway |
| Slack | `slack` | App/bot integration |
| Matrix | `matrix` | Homeserver client |
| WhatsApp | `whatsapp` | Web API |
| IRC | `irc` | IRC protocol |
| Lark | `lark` | Feishu/Lark bot |
| DingTalk | `dingtalk` | DingTalk bot |
| Webhook | `webhook` | HTTP callbacks |

## Scheduler Commands

### `nullclaw cron`

Manage scheduled tasks and cron jobs.

**Usage:**
```bash
# List all scheduled jobs
nullclaw cron list

# Add a recurring cron job
nullclaw cron add "0 9 * * *" "echo 'Good morning!'"

# Add a one-shot delayed task
nullclaw cron once 30m "backup.sh"
nullclaw cron once 2h "notify.sh"
nullclaw cron once 1d "report.sh"

# Manage jobs
nullclaw cron remove <job-id>
nullclaw cron pause <job-id>
nullclaw cron resume <job-id>
nullclaw cron run <job-id>

# Update job settings
nullclaw cron update <job-id> --expression "*/30 * * * *"
nullclaw cron update <job-id> --command "new_command.sh"
nullclaw cron update <job-id> --enable
nullclaw cron update <job-id> --disable

# View run history
nullclaw cron runs <job-id>
```

**Duration suffixes for `once`:**
| Suffix | Unit | Example |
|--------|------|---------|
| `s` | Seconds | `30s` |
| `m` | Minutes | `30m` |
| `h` | Hours | `2h` |
| `d` | Days | `1d` |
| `w` | Weeks | `1w` |

**Cron expression format:**
```
┌───────────── minute (0 - 59)
│ ┌───────────── hour (0 - 23)
│ │ ┌───────────── day of month (1 - 31)
│ │ │ ┌───────────── month (1 - 12)
│ │ │ │ ┌───────────── day of week (0 - 6) (Sunday = 0)
│ │ │ │ │
* * * * *
```

## Skills Commands

### `nullclaw skills`

Manage installed skills (extendable capabilities).

**Usage:**
```bash
# List installed skills
nullclaw skills list

# Install from path or GitHub URL
nullclaw skills install /path/to/skill
nullclaw skills install https://github.com/user/skill-name

# Remove a skill
nullclaw skills remove <name>

# Show skill details
nullclaw skills info <name>
```

**Skill structure:**
```
~/.nullclaw/workspace/skills/<skill-name>/
├── skill.json    # Manifest (name, version, description, author)
└── SKILL.md      # Instructions (optional)
```

**Skill manifest (skill.json):**
```json
{
  "name": "docker",
  "version": "1.0.0",
  "description": "Docker container management",
  "author": "nullclaw",
  "always": false,
  "requires_bins": ["docker"],
  "requires_env": []
}
```

## Hardware Commands

### `nullclaw hardware`

Discover and manage connected hardware devices.

**Usage:**
```bash
# Scan for hardware devices
nullclaw hardware scan

# Flash firmware (planned)
nullclaw hardware flash firmware.bin --target esp32

# Monitor devices (planned)
nullclaw hardware monitor
```

**Supported Boards:**
- ESP32, ESP8266
- Arduino (Uno, Mega, Nano)
- Raspberry Pi Pico
- STM32 series
- MaixCam

## Authentication Commands

### `nullclaw auth`

Manage OAuth authentication for providers requiring login flows.

**Usage:**
```bash
# Login via device code flow
nullclaw auth login openai-codex

# Import from Codex CLI
nullclaw auth login openai-codex --import-codex

# Check authentication status
nullclaw auth status openai-codex

# Remove stored credentials
nullclaw auth logout openai-codex
```

**OAuth Flow (openai-codex):**
1. Run `nullclaw auth login openai-codex`
2. Open the provided URL in browser
3. Enter the displayed code
4. Authorize the application
5. Credentials are stored securely

**Credential Storage:**
- **macOS**: Keychain
- **Linux**: Secret Service API (GNOME Keyring, KWallet)
- **Windows**: Credential Manager

## Migration Commands

### `nullclaw migrate`

Import data from other agent runtimes.

**Usage:**
```bash
# Migrate from OpenClaw
nullclaw migrate openclaw

# Preview without writing
nullclaw migrate openclaw --dry-run

# Specify source path
nullclaw migrate openclaw --source /path/to/openclaw/workspace
```

**Migration imports:**
- Memory entries
- Configuration settings
- Conversation history (where applicable)

## Models Commands

### `nullclaw models`

Manage provider model catalogs.

**Usage:**
```bash
# List available models
nullclaw models list

# Show model details
nullclaw models info claude-3.5-sonnet

# Run latency benchmark
nullclaw models benchmark

# Refresh model catalog
nullclaw models refresh
```

## Command Reference Table

| Command | Purpose | Prerequisites |
|---------|---------|---------------|
| `onboard` | Initial setup | None |
| `agent` | Interactive AI | Config exists |
| `gateway` | HTTP server | Config exists |
| `daemon` | Full runtime | Config exists |
| `service` | OS service | Config exists |
| `status` | System info | Config exists |
| `doctor` | Diagnostics | None |
| `version` | Show version | None |
| `help` | Show help | None |
| `channel` | Messaging apps | Config exists |
| `cron` | Task scheduler | None |
| `skills` | Skill management | Config exists |
| `hardware` | Device discovery | None |
| `migrate` | Data import | Config exists |
| `models` | Model catalog | None |
| `auth` | OAuth login | None |

## Environment Variables

| Variable | Description |
|----------|-------------|
| `ANTHROPIC_API_KEY` | Anthropic API key (fallback) |
| `OPENAI_API_KEY` | OpenAI API key (fallback) |
| `GEMINI_API_KEY` | Google Gemini API key (fallback) |
| `OLLAMA_HOST` | Ollama server URL (default: localhost) |
| `NULLCLAW_CONFIG` | Custom config path |

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | General error |
| 2 | Invalid arguments |
| 3 | Configuration error |
| 4 | Network error |
| 5 | Authentication error |

## See Also

- [Configuration](./configuration.md) — Configuration file reference
- [Providers](./providers.md) — AI provider setup
- [Channels](./channels.md) — Messaging channel configuration
- [Memory System](./memory.md) — Memory backend configuration
