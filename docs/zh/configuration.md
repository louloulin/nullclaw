# 配置指南

NullClaw 使用 JSON 配置文件，提供合理的默认值和环境变量覆盖。本文档提供所有配置选项的完整参考。

## 配置文件位置

配置文件位于：

```
~/.nullclaw/config.json
```

您可以查看当前配置：

```bash
nullclaw status
```

## 配置方法

### 快速设置

配置 NullClaw 最快的方式：

```bash
nullclaw onboard --api-key sk-or-v1-xxx --provider openrouter
```

### 交互式设置

通过引导进行配置：

```bash
nullclaw onboard --interactive
```

### 环境变量

API 密钥和设置可以通过环境变量设置：

```bash
# 提供商 API 密钥（自动检测）
export OPENROUTER_API_KEY="sk-or-v1-xxx"
export ANTHROPIC_API_KEY="sk-ant-xxx"
export OPENAI_API_KEY="sk-xxx"
export GEMINI_API_KEY="xxx"
export GROQ_API_KEY="gsk_xxx"
export DEEPSEEK_API_KEY="sk-xxx"

# 运行时覆盖
export NULLCLAW_PROVIDER="anthropic"
export NULLCLAW_MODEL="claude-opus-4"
export NULLCLAW_TEMPERATURE="0.5"
export NULLCLAW_GATEWAY_PORT="8080"
export NULLCLAW_GATEWAY_HOST="127.0.0.1"
export NULLCLAW_WORKSPACE="/custom/workspace"
```

## 配置结构

配置文件按逻辑部分组织：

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

## 核心设置

### 提供商配置

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `default_provider` | string | `"openrouter"` | 主 AI 提供商 |
| `default_model` | string | `"anthropic/claude-sonnet-4"` | 默认模型 ID |
| `default_temperature` | float | `0.7` | 响应随机性（0.0-2.0） |
| `reasoning_effort` | string | `null` | 推理深度：`"low"`、`"medium"`、`"high"` |

### 提供商凭证

提供商 API 密钥和自定义端点在 `models.providers` 中配置：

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

| 字段 | 类型 | 描述 |
|------|------|------|
| `api_key` | string | 用于认证的 API 密钥 |
| `base_url` | string | 自定义 API 端点（可选） |

### 支持的提供商

| 提供商 | 键名 | API 密钥前缀 |
|--------|------|--------------|
| OpenRouter | `openrouter` | `sk-or-` |
| Anthropic | `anthropic` | `sk-ant-` |
| OpenAI | `openai` | `sk-` |
| Google Gemini | `gemini` | — |
| Groq | `groq` | `gsk_` |
| DeepSeek | `deepseek` | `sk-` |
| xAI | `xai` | — |
| Mistral | `mistral` | — |
| Ollama | `ollama` | 无需密钥 |
| 自定义 | `custom:https://...` | — |

## 代理配置

代理行为在 `agents` 部分配置：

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

### 默认代理设置

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `model.primary` | string | — | 代理默认模型 |
| `heartbeat.every` | string | `"30m"` | 心跳间隔（`"15m"`、`"1h"` 等） |
| `heartbeat.enabled` | bool | `false` | 启用计划任务 |

### 命名代理

定义具有独特配置的专用代理：

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `name` | string | 是 | 代理标识符 |
| `provider` | string | 是 | 提供商键名 |
| `model` | string | 是 | 模型 ID |
| `system_prompt` | string | 否 | 自定义系统提示 |
| `api_key` | string | 否 | 覆盖提供商 API 密钥 |
| `temperature` | float | 否 | 覆盖温度参数 |
| `max_depth` | u32 | `3` | 最大委托深度 |

### 代理运行时设置

`agent` 部分的高级代理行为：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `compact_context` | bool | `false` | 启用自动上下文压缩 |
| `max_tool_iterations` | u32 | `25` | 每轮最大工具调用次数 |
| `max_history_messages` | u32 | `50` | 历史消息最大数量 |
| `parallel_tools` | bool | `false` | 并行执行工具 |
| `tool_dispatcher` | string | `"auto"` | 工具格式：`"auto"`、`"xml"`、`"json"` |
| `token_limit` | u64 | `128000` | 上下文窗口限制 |
| `session_idle_timeout_secs` | u64 | `1800` | 会话超时（30 分钟） |
| `message_timeout_secs` | u64 | `300` | LLM 响应超时（5 分钟） |

## 记忆配置

`memory` 部分的记忆存储设置：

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

### 存储后端

| 后端 | 描述 | 使用场景 |
|------|------|----------|
| `sqlite` | SQLite 混合 FTS5 | 推荐大多数用户使用 |
| `markdown` | 基于 MEMORY.md 文件 | 人类可读，git 友好 |
| `none` | 无持久存储 | 无状态操作 |
| `lucid` | 内存存储，可选持久化 | 快速，临时存储 |

### 记忆清理

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `hygiene_enabled` | bool | `true` | 启用自动清理 |
| `archive_after_days` | u32 | `7` | 归档前天数 |
| `purge_after_days` | u32 | `30` | 删除前天数 |
| `conversation_retention_days` | u32 | `30` | 对话历史保留天数 |

### 向量搜索（可选）

使用嵌入启用语义搜索：

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `embedding_provider` | string | `"none"` | 提供商：`"openai"`、`"none"` |
| `embedding_model` | string | `"text-embedding-3-small"` | 嵌入模型 |
| `embedding_dimensions` | u32 | `1536` | 向量维度 |
| `vector_weight` | f64 | `0.7` | 语义搜索权重 |
| `keyword_weight` | f64 | `0.3` | 关键词搜索权重 |
| `embedding_cache_size` | u32 | `10000` | 嵌入缓存大小 |

## 网关配置

`gateway` 部分的 HTTP 网关设置：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `port` | u16 | `3000` | 网关端口 |
| `host` | string | `"127.0.0.1"` | 绑定地址 |
| `require_pairing` | bool | `true` | 需要配对认证 |
| `allow_public_bind` | bool | `false` | 允许绑定到 0.0.0.0 |
| `paired_tokens` | []string | `[]` | 预授权的 bearer 令牌 |

### 安全默认值

- 网关仅绑定到 `127.0.0.1`（仅本地访问）
- 公共绑定需要明确选择启用
- 6 位配对码用于初始认证
- Bearer 令牌用于后续请求

## 通道配置

`channels` 部分的消息平台集成：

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

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `bot_token` | string | 是 | 来自 @BotFather 的机器人令牌 |
| `allow_from` | []string | 否 | 允许的用户 ID |
| `reply_in_private` | bool | `true` | 在私聊中使用回复 |
| `proxy` | string | 否 | SOCKS5/HTTP 代理 URL |

### Discord

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `token` | string | 是 | 机器人令牌 |
| `guild_id` | string | 否 | 限制到特定服务器 |
| `allow_bots` | bool | `false` | 允许机器人消息 |
| `mention_only` | bool | `false` | 仅响应提及 |

### Slack

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `bot_token` | string | 是 | Bot User OAuth Token |
| `app_token` | string | 否 | App-Level Token |
| `channel_id` | string | 否 | 默认频道 |
| `dm_policy` | string | `"allow"` | 私信策略 |
| `group_policy` | string | `"mention_only"` | 群组策略 |

### IRC

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `host` | string | 是 | IRC 服务器主机名 |
| `port` | u16 | `6697` | 服务器端口 |
| `nick` | string | 是 | 机器人昵称 |
| `channels` | []string | 是 | 要加入的频道 |
| `tls` | bool | `true` | 使用 TLS |
| `server_password` | string | 否 | 服务器密码 |
| `nickserv_password` | string | 否 | NickServ 密码 |

## 安全配置

`security` 部分的安全设置：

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

### 沙箱后端

| 后端 | 平台 | 描述 |
|------|------|------|
| `auto` | 全部 | 自动检测最佳可用选项 |
| `landlock` | Linux | 内核级 LSM |
| `firejail` | Linux | 基于命名空间的隔离 |
| `bubblewrap` | Linux | Bubblewrap 容器 |
| `docker` | 全部 | Docker 容器 |
| `none` | 全部 | 无沙箱 |

### 资源限制

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `max_memory_mb` | u32 | `512` | 最大内存（MB） |
| `max_cpu_percent` | u32 | `80` | 最大 CPU 使用率 |
| `max_disk_mb` | u32 | `1024` | 最大磁盘使用（MB） |
| `max_cpu_time_seconds` | u64 | `60` | 最大 CPU 时间 |
| `max_subprocesses` | u32 | `10` | 最大子进程数 |

### 审计日志

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `true` | 启用审计日志 |
| `log_path` | string | `"audit.log"` | 日志文件路径 |
| `retention_days` | u32 | `90` | 日志保留期 |
| `max_size_mb` | u32 | `100` | 最大日志大小 |

## 自主性配置

`autonomy` 部分的代理自主级别：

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

### 自主级别

| 级别 | 描述 |
|------|------|
| `supervised` | 所有操作都需要批准 |
| `autonomous` | 自动批准低风险操作 |
| `full` | 无限制（谨慎使用） |

### 自主性设置

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `level` | string | `"supervised"` | 自主级别 |
| `workspace_only` | bool | `true` | 限制在工作空间内 |
| `max_actions_per_hour` | u32 | `20` | 操作速率限制 |
| `allowed_commands` | []string | `[]` | 白名单命令 |
| `allowed_paths` | []string | `[]` | 额外可访问路径 |

## 工具配置

`tools` 部分的工具行为设置：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `shell_timeout_secs` | u64 | `60` | Shell 命令超时 |
| `shell_max_output_bytes` | u32 | `1048576` | 最大 Shell 输出（1 MB） |
| `max_file_size_bytes` | u32 | `10485760` | 最大文件大小（10 MB） |
| `web_fetch_max_chars` | u32 | `50000` | 最大网页获取大小 |

### 音频转录

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `true` | 启用音频转录 |
| `provider` | string | `"groq"` | 转录提供商 |
| `model` | string | `"whisper-large-v3"` | Whisper 模型 |
| `language` | string | `null` | 语言提示（如 `"en"`、`"zh"`） |

## 运行时配置

`runtime` 部分的执行环境：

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

| 运行时 | 描述 |
|--------|------|
| `native` | 在主机上直接执行 |
| `docker` | 隔离的容器执行 |

### Docker 设置

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `image` | string | `"alpine:3.20"` | Docker 镜像 |
| `network` | string | `"none"` | 网络模式 |
| `memory_limit_mb` | u64 | `512` | 内存限制 |
| `cpu_limit` | f64 | `1.0` | CPU 限制（核心数） |
| `read_only_rootfs` | bool | `true` | 只读文件系统 |
| `mount_workspace` | bool | `true` | 挂载工作空间 |

## 可靠性配置

`reliability` 部分的重试和回退设置：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `provider_retries` | u32 | `2` | API 重试次数 |
| `provider_backoff_ms` | u64 | `500` | 重试退避（毫秒） |
| `fallback_providers` | []string | `[]` | 回退提供商列表 |
| `model_fallbacks` | []object | `[]` | 按模型回退 |

## 成本配置

`cost` 部分的成本跟踪和限制：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `false` | 启用成本跟踪 |
| `daily_limit_usd` | f64 | `10.0` | 每日消费限制 |
| `monthly_limit_usd` | f64 | `100.0` | 每月消费限制 |
| `warn_at_percent` | u8 | `80` | 警告阈值百分比 |
| `allow_override` | bool | `false` | 允许覆盖限制 |

## MCP 服务器配置

`mcp_servers` 部分的模型上下文协议服务器：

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

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `command` | string | 是 | 可执行命令 |
| `args` | []string | 否 | 命令参数 |
| `env` | object | 否 | 环境变量 |

## 模型路由

将特定任务路由到不同模型：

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

| 字段 | 类型 | 必需 | 描述 |
|------|------|------|------|
| `hint` | string | 是 | 路由提示/标识符 |
| `provider` | string | 是 | 提供商键名 |
| `model` | string | 是 | 模型 ID |
| `api_key` | string | 否 | 覆盖 API 密钥 |

## 诊断配置

`diagnostics` 部分的可观测性设置：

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

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `backend` | string | `"none"` | 诊断后端 |
| `otel.endpoint` | string | — | OpenTelemetry 端点 |
| `otel.service_name` | string | — | 服务名称 |

## 调度器配置

`scheduler` 部分的任务调度器设置：

```json
{
  "scheduler": {
    "enabled": true,
    "max_tasks": 64,
    "max_concurrent": 4
  }
}
```

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `true` | 启用调度器 |
| `max_tasks` | u32 | `64` | 最大计划任务数 |
| `max_concurrent` | u32 | `4` | 最大并发任务数 |

## 完整示例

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

## 验证

NullClaw 在启动时验证配置：

| 检查项 | 有效范围 |
|--------|----------|
| `default_temperature` | 0.0 - 2.0 |
| `gateway.port` | 1 - 65535 |
| `reliability.provider_retries` | 0 - 100 |
| `reliability.provider_backoff_ms` | 0 - 600000 |

无效配置将在启动时产生错误。

## 另见

- [快速开始](./getting-started.md) —— 安装和基本设置
- [模型提供商](./providers.md) —— 提供商特定文档
- [通道配置](./channels.md) —— 通道配置指南
- [安全指南](./security.md) —— 安全最佳实践
