# Configuration

NullClaw uses a JSON configuration file with sensible defaults and environment variable overrides. This document provides a complete reference for all configuration options.

## Configuration File Location

The configuration file is located at:

```
~/.nullclaw/config.json
```

You can view your current configuration:

```bash
nullclaw status
```

## Configuration Methods

### Quick Setup

The fastest way to configure NullClaw:

```bash
nullclaw onboard --api-key sk-or-v1-xxx --provider openrouter
```

### Interactive Setup

For guided configuration:

```bash
nullclaw onboard --interactive
```

### Environment Variables

API keys and settings can be set via environment variables:

```bash
# Provider API keys (auto-detected)
export OPENROUTER_API_KEY="sk-or-v1-xxx"
export ANTHROPIC_API_KEY="sk-ant-xxx"
export OPENAI_API_KEY="sk-xxx"
export GEMINI_API_KEY="xxx"
export GROQ_API_KEY="gsk_xxx"
export DEEPSEEK_API_KEY="sk-xxx"

# Runtime overrides
export NULLCLAW_PROVIDER="anthropic"
export NULLCLAW_MODEL="claude-opus-4"
export NULLCLAW_TEMPERATURE="0.5"
export NULLCLAW_GATEWAY_PORT="8080"
export NULLCLAW_GATEWAY_HOST="127.0.0.1"
export NULLCLAW_WORKSPACE="/custom/workspace"
```

## Configuration Structure

The configuration file is organized into logical sections:

```json
{
  "default_provider": "openrouter",
  "default_model": "anthropic/claude-sonnet-4",
  "default_temperature": 0.7,
  "reasoning_effort": null,
  "models": { ... },
  "agents": { ... },
  "memory": { ... },
  "gateway": { ... },
  "channels": { ... },
  "security": { ... },
  "tools": { ... },
  "autonomy": { ... },
  "runtime": { ... },
  "reliability": { ... },
  "cost": { ... },
  "mcp_servers": { ... }
}
```

## Core Settings

### Provider Configuration

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `default_provider` | string | `"openrouter"` | Primary AI provider |
| `default_model` | string | `"anthropic/claude-sonnet-4"` | Default model ID |
| `default_temperature` | float | `0.7` | Response randomness (0.0-2.0) |
| `reasoning_effort` | string | `null` | Reasoning depth: `"low"`, `"medium"`, `"high"` |

### Provider Credentials

Provider API keys and custom endpoints are configured in `models.providers`:

```json
{
  "models": {
    "providers": {
      "openrouter": {
        "api_key": "sk-or-v1-xxx"
      },
      "anthropic": {
        "api_key": "sk-ant-xxx"
      },
      "custom-provider": {
        "api_key": "custom-key",
        "base_url": "https://api.custom.com/v1"
      }
    }
  }
}
```

| Field | Type | Description |
|-------|------|-------------|
| `api_key` | string | API key for authentication |
| `base_url` | string | Custom API endpoint (optional) |

### Supported Providers

| Provider | Key | API Key Prefix |
|----------|-----|----------------|
| OpenRouter | `openrouter` | `sk-or-` |
| Anthropic | `anthropic` | `sk-ant-` |
| OpenAI | `openai` | `sk-` |
| Google Gemini | `gemini` | — |
| Groq | `groq` | `gsk_` |
| DeepSeek | `deepseek` | `sk-` |
| xAI | `xai` | — |
| Mistral | `mistral` | — |
| Ollama | `ollama` | No key needed |
| Custom | `custom:https://...` | — |

## Agent Configuration

Agent behavior is configured in the `agents` section:

```json
{
  "agents": {
    "defaults": {
      "model": {
        "primary": "anthropic/claude-sonnet-4"
      },
      "heartbeat": {
        "every": "30m",
        "enabled": true
      }
    },
    "list": [
      {
        "name": "researcher",
        "provider": "anthropic",
        "model": "claude-opus-4",
        "system_prompt": "You are a research assistant.",
        "temperature": 0.3,
        "max_depth": 5
      }
    ]
  }
}
```

### Default Agent Settings

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `model.primary` | string | — | Default model for agents |
| `heartbeat.every` | string | `"30m"` | Heartbeat interval (`"15m"`, `"1h"`, etc.) |
| `heartbeat.enabled` | bool | `false` | Enable scheduled tasks |

### Named Agents

Define specialized agents with unique configurations:

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | Yes | Agent identifier |
| `provider` | string | Yes | Provider key |
| `model` | string | Yes | Model ID |
| `system_prompt` | string | No | Custom system prompt |
| `api_key` | string | No | Override provider API key |
| `temperature` | float | No | Override temperature |
| `max_depth` | u32 | `3` | Maximum delegation depth |

### Agent Runtime Settings

Advanced agent behavior in the `agent` section:

```json
{
  "agent": {
    "compact_context": false,
    "max_tool_iterations": 25,
    "max_history_messages": 50,
    "parallel_tools": false,
    "tool_dispatcher": "auto",
    "token_limit": 128000,
    "session_idle_timeout_secs": 1800,
    "compaction_keep_recent": 20,
    "compaction_max_summary_chars": 2000,
    "compaction_max_source_chars": 12000,
    "message_timeout_secs": 300
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `compact_context` | bool | `false` | Enable automatic context compaction |
| `max_tool_iterations` | u32 | `25` | Maximum tool calls per turn |
| `max_history_messages` | u32 | `50` | Maximum messages in history |
| `parallel_tools` | bool | `false` | Execute tools in parallel |
| `tool_dispatcher` | string | `"auto"` | Tool format: `"auto"`, `"xml"`, `"json"` |
| `token_limit` | u64 | `128000` | Context window limit |
| `session_idle_timeout_secs` | u64 | `1800` | Session timeout (30 min) |
| `message_timeout_secs` | u64 | `300` | LLM response timeout (5 min) |

## Memory Configuration

Memory storage settings in the `memory` section:

```json
{
  "memory": {
    "backend": "sqlite",
    "auto_save": true,
    "hygiene_enabled": true,
    "archive_after_days": 7,
    "purge_after_days": 30,
    "conversation_retention_days": 30,
    "embedding_provider": "none",
    "embedding_model": "text-embedding-3-small",
    "embedding_dimensions": 1536,
    "vector_weight": 0.7,
    "keyword_weight": 0.3,
    "embedding_cache_size": 10000,
    "chunk_max_tokens": 512,
    "response_cache_enabled": false,
    "response_cache_ttl_minutes": 60,
    "response_cache_max_entries": 5000,
    "snapshot_enabled": false,
    "auto_hydrate": true
  }
}
```

### Storage Backend

| Backend | Description | Use Case |
|---------|-------------|----------|
| `sqlite` | SQLite with FTS5 | Recommended for most users |
| `markdown` | File-based MEMORY.md | Human-readable, git-friendly |
| `none` | No persistent storage | Stateless operation |
| `lucid` | In-memory with optional persistence | Fast, temporary storage |

### Memory Hygiene

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `hygiene_enabled` | bool | `true` | Enable automatic cleanup |
| `archive_after_days` | u32 | `7` | Days before archiving |
| `purge_after_days` | u32 | `30` | Days before deletion |
| `conversation_retention_days` | u32 | `30` | Conversation history retention |

### Vector Search (Optional)

Enable semantic search with embeddings:

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `embedding_provider` | string | `"none"` | Provider: `"openai"`, `"none"` |
| `embedding_model` | string | `"text-embedding-3-small"` | Embedding model |
| `embedding_dimensions` | u32 | `1536` | Vector dimensions |
| `vector_weight` | f64 | `0.7` | Semantic search weight |
| `keyword_weight` | f64 | `0.3` | Keyword search weight |
| `embedding_cache_size` | u32 | `10000` | Cache size for embeddings |

## Gateway Configuration

HTTP gateway settings in the `gateway` section:

```json
{
  "gateway": {
    "port": 3000,
    "host": "127.0.0.1",
    "require_pairing": true,
    "allow_public_bind": false,
    "pair_rate_limit_per_minute": 10,
    "webhook_rate_limit_per_minute": 60,
    "idempotency_ttl_secs": 300,
    "paired_tokens": []
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `port` | u16 | `3000` | Gateway port |
| `host` | string | `"127.0.0.1"` | Bind address |
| `require_pairing` | bool | `true` | Require pairing for auth |
| `allow_public_bind` | bool | `false` | Allow binding to 0.0.0.0 |
| `paired_tokens` | []string | `[]` | Pre-authorized bearer tokens |

### Security Defaults

- Gateway binds to `127.0.0.1` only (local access)
- Public binding requires explicit opt-in
- 10-digit pairing code for initial authentication
- Bearer tokens for subsequent requests

## Channel Configuration

Messaging platform integrations in the `channels` section:

```json
{
  "channels": {
    "cli": true,
    "telegram": {
      "bot_token": "123456:ABC-DEF"
    },
    "discord": {
      "token": "bot-token",
      "guild_id": "123456789"
    },
    "slack": {
      "bot_token": "xoxb-xxx",
      "app_token": "xapp-xxx"
    },
    "matrix": {
      "homeserver": "https://matrix.org",
      "access_token": "syt_xxx",
      "room_id": "!room:matrix.org"
    },
    "irc": {
      "host": "irc.libera.chat",
      "port": 6697,
      "nick": "nullclaw",
      "channels": ["#channel"]
    },
    "whatsapp": {
      "access_token": "xxx",
      "phone_number_id": "12345",
      "verify_token": "xxx"
    },
    "lark": {
      "app_id": "cli_xxx",
      "app_secret": "xxx"
    },
    "dingtalk": {
      "client_id": "xxx",
      "client_secret": "xxx"
    }
  }
}
```

### Telegram

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `bot_token` | string | Yes | Bot token from @BotFather |
| `allow_from` | []string | No | Allowed user IDs |
| `reply_in_private` | bool | `true` | Use reply-to in private chats |
| `proxy` | string | No | SOCKS5/HTTP proxy URL |

### Discord

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `token` | string | Yes | Bot token |
| `guild_id` | string | No | Restrict to specific server |
| `allow_bots` | bool | `false` | Allow bot messages |
| `mention_only` | bool | `false` | Only respond to mentions |

### Slack

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `bot_token` | string | Yes | Bot User OAuth Token |
| `app_token` | string | No | App-Level Token |
| `channel_id` | string | No | Default channel |
| `dm_policy` | string | `"allow"` | DM policy |
| `group_policy` | string | `"mention_only"` | Group policy |

### IRC

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `host` | string | Yes | IRC server hostname |
| `port` | u16 | `6697` | Server port |
| `nick` | string | Yes | Bot nickname |
| `channels` | []string | Yes | Channels to join |
| `tls` | bool | `true` | Use TLS |
| `server_password` | string | No | Server password |
| `nickserv_password` | string | No | NickServ password |

## Security Configuration

Security settings in the `security` section:

```json
{
  "security": {
    "sandbox": {
      "enabled": null,
      "backend": "auto",
      "firejail_args": []
    },
    "resources": {
      "max_memory_mb": 512,
      "max_cpu_percent": 80,
      "max_disk_mb": 1024,
      "max_cpu_time_seconds": 60,
      "max_subprocesses": 10,
      "memory_monitoring": true
    },
    "audit": {
      "enabled": true,
      "log_path": "audit.log",
      "retention_days": 90,
      "max_size_mb": 100,
      "sign_events": false
    }
  }
}
```

### Sandbox Backends

| Backend | Platform | Description |
|---------|----------|-------------|
| `auto` | All | Auto-detect best available |
| `landlock` | Linux | Kernel-level LSM |
| `firejail` | Linux | Namespace-based isolation |
| `bubblewrap` | Linux | Bubblewrap containers |
| `docker` | All | Docker containers |
| `none` | All | No sandboxing |

### Resource Limits

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `max_memory_mb` | u32 | `512` | Maximum memory (MB) |
| `max_cpu_percent` | u32 | `80` | Maximum CPU usage |
| `max_disk_mb` | u32 | `1024` | Maximum disk usage (MB) |
| `max_cpu_time_seconds` | u64 | `60` | Maximum CPU time |
| `max_subprocesses` | u32 | `10` | Maximum child processes |

### Audit Logging

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | bool | `true` | Enable audit logging |
| `log_path` | string | `"audit.log"` | Log file path |
| `retention_days` | u32 | `90` | Log retention period |
| `max_size_mb` | u32 | `100` | Maximum log size |

## Autonomy Configuration

Agent autonomy level in the `autonomy` section:

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "max_actions_per_hour": 20,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true,
    "allowed_commands": ["ls", "cat", "git status"],
    "allowed_paths": []
  }
}
```

### Autonomy Levels

| Level | Description |
|-------|-------------|
| `supervised` | Requires approval for all actions |
| `autonomous` | Auto-approves low-risk actions |
| `full` | No restrictions (use with caution) |

### Autonomy Settings

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `level` | string | `"supervised"` | Autonomy level |
| `workspace_only` | bool | `true` | Restrict to workspace |
| `max_actions_per_hour` | u32 | `20` | Action rate limit |
| `allowed_commands` | []string | `[]` | Whitelisted commands |
| `allowed_paths` | []string | `[]` | Additional accessible paths |

## Tools Configuration

Tool behavior settings in the `tools` section:

```json
{
  "tools": {
    "shell_timeout_secs": 60,
    "shell_max_output_bytes": 1048576,
    "max_file_size_bytes": 10485760,
    "web_fetch_max_chars": 50000,
    "media": {
      "audio": {
        "enabled": true,
        "provider": "groq",
        "model": "whisper-large-v3",
        "language": null
      }
    }
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `shell_timeout_secs` | u64 | `60` | Shell command timeout |
| `shell_max_output_bytes` | u32 | `1048576` | Max shell output (1 MB) |
| `max_file_size_bytes` | u32 | `10485760` | Max file size (10 MB) |
| `web_fetch_max_chars` | u32 | `50000` | Max web fetch size |

### Audio Transcription

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | bool | `true` | Enable audio transcription |
| `provider` | string | `"groq"` | Transcription provider |
| `model` | string | `"whisper-large-v3"` | Whisper model |
| `language` | string | `null` | Language hint (e.g., `"en"`) |

## Runtime Configuration

Execution environment in the `runtime` section:

```json
{
  "runtime": {
    "kind": "native",
    "docker": {
      "image": "alpine:3.20",
      "network": "none",
      "memory_limit_mb": 512,
      "cpu_limit": 1.0,
      "read_only_rootfs": true,
      "mount_workspace": true
    }
  }
}
```

| Runtime | Description |
|---------|-------------|
| `native` | Direct execution on host |
| `docker` | Isolated container execution |

### Docker Settings

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `image` | string | `"alpine:3.20"` | Docker image |
| `network` | string | `"none"` | Network mode |
| `memory_limit_mb` | u64 | `512` | Memory limit |
| `cpu_limit` | f64 | `1.0` | CPU limit (cores) |
| `read_only_rootfs` | bool | `true` | Read-only filesystem |
| `mount_workspace` | bool | `true` | Mount workspace |

## Reliability Configuration

Retry and fallback settings in the `reliability` section:

```json
{
  "reliability": {
    "provider_retries": 2,
    "provider_backoff_ms": 500,
    "channel_initial_backoff_secs": 2,
    "channel_max_backoff_secs": 60,
    "scheduler_poll_secs": 15,
    "fallback_providers": [],
    "model_fallbacks": [
      {
        "model": "anthropic/claude-opus-4",
        "fallbacks": ["anthropic/claude-sonnet-4"]
      }
    ]
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `provider_retries` | u32 | `2` | API retry count |
| `provider_backoff_ms` | u64 | `500` | Retry backoff (ms) |
| `fallback_providers` | []string | `[]` | Fallback provider list |
| `model_fallbacks` | []object | `[]` | Per-model fallbacks |

## Cost Configuration

Cost tracking and limits in the `cost` section:

```json
{
  "cost": {
    "enabled": false,
    "daily_limit_usd": 10.0,
    "monthly_limit_usd": 100.0,
    "warn_at_percent": 80,
    "allow_override": false
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | bool | `false` | Enable cost tracking |
| `daily_limit_usd` | f64 | `10.0` | Daily spend limit |
| `monthly_limit_usd` | f64 | `100.0` | Monthly spend limit |
| `warn_at_percent` | u8 | `80` | Warning threshold |
| `allow_override` | bool | `false` | Allow limit override |

## MCP Server Configuration

Model Context Protocol servers in the `mcp_servers` section:

```json
{
  "mcp_servers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
      "env": {}
    },
    "git": {
      "command": "mcp-server-git",
      "args": [],
      "env": {
        "DEBUG": "true"
      }
    }
  }
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `command` | string | Yes | Executable command |
| `args` | []string | No | Command arguments |
| `env` | object | No | Environment variables |

## Model Routes

Route specific tasks to different models:

```json
{
  "model_routes": [
    {
      "hint": "reasoning",
      "provider": "openrouter",
      "model": "anthropic/claude-opus-4"
    },
    {
      "hint": "fast",
      "provider": "groq",
      "model": "llama-3.3-70b"
    }
  ]
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `hint` | string | Yes | Route hint/identifier |
| `provider` | string | Yes | Provider key |
| `model` | string | Yes | Model ID |
| `api_key` | string | No | Override API key |

## Diagnostics Configuration

Observability settings in the `diagnostics` section:

```json
{
  "diagnostics": {
    "backend": "none",
    "otel": {
      "endpoint": "http://localhost:4318",
      "service_name": "nullclaw"
    }
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `backend` | string | `"none"` | Diagnostics backend |
| `otel.endpoint` | string | — | OpenTelemetry endpoint |
| `otel.service_name` | string | — | Service name |

## Scheduler Configuration

Task scheduler settings in the `scheduler` section:

```json
{
  "scheduler": {
    "enabled": true,
    "max_tasks": 64,
    "max_concurrent": 4
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | bool | `true` | Enable scheduler |
| `max_tasks` | u32 | `64` | Maximum scheduled tasks |
| `max_concurrent` | u32 | `4` | Maximum concurrent tasks |

## Complete Example

```json
{
  "default_provider": "openrouter",
  "default_temperature": 0.7,
  "reasoning_effort": null,

  "models": {
    "providers": {
      "openrouter": { "api_key": "sk-or-v1-xxx" },
      "anthropic": { "api_key": "sk-ant-xxx" }
    }
  },

  "agents": {
    "defaults": {
      "model": { "primary": "anthropic/claude-sonnet-4" },
      "heartbeat": { "every": "30m" }
    }
  },

  "memory": {
    "backend": "sqlite",
    "auto_save": true,
    "hygiene_enabled": true
  },

  "gateway": {
    "port": 3000,
    "host": "127.0.0.1",
    "require_pairing": true
  },

  "autonomy": {
    "level": "supervised",
    "workspace_only": true
  },

  "security": {
    "sandbox": { "backend": "auto" },
    "audit": { "enabled": true }
  },

  "cost": {
    "enabled": true,
    "daily_limit_usd": 25.0
  }
}
```

## Validation

NullClaw validates configuration on startup:

| Check | Valid Range |
|-------|-------------|
| `default_temperature` | 0.0 - 2.0 |
| `gateway.port` | 1 - 65535 |
| `reliability.provider_retries` | 0 - 100 |
| `reliability.provider_backoff_ms` | 0 - 600000 |

Invalid configurations will produce an error on startup.

## See Also

- [Getting Started](./getting-started.md) — Installation and quick setup
- [Providers](./providers.md) — Provider-specific documentation
- [Channels](./channels.md) — Channel configuration guides
- [Security](./security.md) — Security best practices
