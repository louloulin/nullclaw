# 频道

频道是消息平台集成，允许 NullClaw 通过各种通信平台与用户交互。每个频道实现统一的接口，使同一个 AI 代理能够在 Telegram、Discord、Slack 等平台上运行。

## 概述

NullClaw 通过基于 vtable 的多态接口支持 15+ 个频道。所有频道共享相同的核心功能：

- **发送/接收消息** — 与用户的双向通信
- **允许列表** — 控制谁可以与机器人交互
- **权限策略** — 细粒度的私聊和群组访问控制
- **消息分割** — 自动处理平台字符限制
- **健康监控** — 内置健康检查用于守护进程监督

## 支持的频道

| 频道 | 标识键 | 协议 | 使用场景 |
|------|--------|------|----------|
| **CLI** | `cli` | stdin/stdout | 本地终端交互 |
| **Telegram** | `telegram` | 长轮询 Bot API | 个人和群组消息 |
| **Discord** | `discord` | WebSocket Gateway | 游戏和社区服务器 |
| **Slack** | `slack` | REST API 轮询 | 工作场所通信 |
| **Matrix** | `matrix` | Client-Server API | 去中心化消息 |
| **WhatsApp** | `whatsapp` | Webhook Business API | 移动消息 |
| **IRC** | `irc` | TLS socket | 传统聊天网络 |
| **iMessage** | `imessage` | AppleScript + SQLite | macOS 专属消息 |
| **Email** | `email` | IMAP/SMTP | 传统邮件 |
| **Lark/飞书** | `lark` | HTTP 回调 | 企业协作 |
| **钉钉** | `dingtalk` | WebSocket 流 | 企业消息 |
| **LINE** | `line` | Webhook Messaging API | 亚洲流行消息 |
| **OneBot** | `onebot` | HTTP/WebSocket | QQ 机器人协议 |
| **QQ** | `qq` | HTTP API | 中国消息平台 |
| **MaixCam** | `maixcam` | HTTP 回调 | IoT 设备集成 |

## 配置

### 基本结构

频道在 `~/.nullclaw/config.json` 的 `channels` 部分配置：

```json
{
  "channels": {
    "cli": true,
    "telegram": {
      "bot_token": "YOUR_BOT_TOKEN",
      "allow_from": ["*"]
    },
    "discord": {
      "token": "YOUR_DISCORD_TOKEN",
      "guild_id": "123456789",
      "allow_from": ["user_id_1", "user_id_2"]
    }
  }
}
```

### CLI 频道

CLI 频道默认启用用于本地终端交互：

```json
{
  "channels": {
    "cli": true
  }
}
```

设置 `"cli": false` 可在作为守护进程运行其他频道时禁用 CLI。

### Telegram

```json
{
  "channels": {
    "telegram": {
      "bot_token": "123456789:ABCdefGHIjklMNOpqrsTUVwxyz",
      "allow_from": ["*"],
      "reply_in_private": true,
      "proxy": "socks5://host:port"
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `bot_token` | string | 必填 | 来自 @BotFather 的 Telegram 机器人令牌 |
| `allow_from` | []string | `[]` | 允许的用户 ID；`["*"]` 表示所有人 |
| `reply_in_private` | bool | `true` | 在私聊中使用回复功能 |
| `proxy` | string | null | SOCKS5/HTTP 代理 URL |

**语音消息支持：**

当配置音频媒体时，Telegram 支持语音消息转录：

```json
{
  "audio_media": {
    "enabled": true,
    "provider": "groq",
    "model": "whisper-large-v3"
  },
  "models": {
    "providers": {
      "groq": {
        "api_key": "gsk_xxx"
      }
    }
  }
}
```

### Discord

```json
{
  "channels": {
    "discord": {
      "token": "Bot YOUR_DISCORD_BOT_TOKEN",
      "guild_id": "123456789012345678",
      "allow_bots": false,
      "allow_from": ["*"],
      "mention_only": false,
      "intents": 37377
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `token` | string | 必填 | Discord 机器人令牌（需加 `Bot ` 前缀） |
| `guild_id` | string | null | 限制到特定服务器 |
| `allow_bots` | bool | `false` | 允许其他机器人触发响应 |
| `allow_from` | []string | `[]` | 允许的用户 ID |
| `mention_only` | bool | `false` | 仅在被提及时响应 |
| `intents` | u32 | `37377` | Gateway 意图标志 |

**Discord Intents：**

默认值 (37377) 包括：
- `GUILDS` (1) — 服务器信息
- `GUILD_MESSAGES` (512) — 服务器消息
- `MESSAGE_CONTENT` (32768) — 消息内容
- `DIRECT_MESSAGES` (4096) — 私信

### Slack

```json
{
  "channels": {
    "slack": {
      "bot_token": "xoxb-xxxxxxxxxxxx-xxxxxxxxxxxx-xxxxxxxxxxxxxxxxxxxxxxxx",
      "app_token": "xapp-xxx",
      "channel_id": "C12345678",
      "allow_from": ["U12345678"],
      "dm_policy": "allow",
      "group_policy": "mention_only"
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `bot_token` | string | 必填 | Slack 机器人 OAuth 令牌 |
| `app_token` | string | null | Socket Mode 的应用级令牌 |
| `channel_id` | string | null | 要监控的默认频道 |
| `allow_from` | []string | `[]` | 允许的用户 ID |
| `dm_policy` | string | `"allow"` | 私聊处理策略 |
| `group_policy` | string | `"mention_only"` | 群组消息策略 |

### Matrix

```json
{
  "channels": {
    "matrix": {
      "homeserver": "https://matrix.example.com",
      "access_token": "syt_xxxxxxxxxxxxx",
      "room_id": "!abc123:example.com",
      "allow_from": ["@user:example.com"]
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `homeserver` | string | 必填 | Matrix 服务器 URL |
| `access_token` | string | 必填 | 用户访问令牌 |
| `room_id` | string | 必填 | 要加入的房间 ID |
| `allow_from` | []string | `[]` | 允许的 Matrix ID |

### WhatsApp Business API

```json
{
  "channels": {
    "whatsapp": {
      "access_token": "EAAxxxxxxxxxx",
      "phone_number_id": "123456789012345",
      "verify_token": "your_verify_token",
      "app_secret": "optional_app_secret",
      "allow_from": ["*"]
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `access_token` | string | 必填 | WhatsApp Business API 令牌 |
| `phone_number_id` | string | 必填 | 商家电话号码 ID |
| `verify_token` | string | 必填 | Webhook 验证令牌 |
| `app_secret` | string | null | 用于 webhook 签名验证 |
| `allow_from` | []string | `[]` | 允许的电话号码 |

### IRC

```json
{
  "channels": {
    "irc": {
      "host": "irc.libera.chat",
      "port": 6697,
      "nick": "NullClawBot",
      "username": "nullclaw",
      "channels": ["#nullclaw", "#bots"],
      "allow_from": ["*"],
      "server_password": null,
      "nickserv_password": null,
      "sasl_password": null,
      "tls": true
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `host` | string | 必填 | IRC 服务器主机名 |
| `port` | u16 | `6697` | 服务器端口 |
| `nick` | string | 必填 | 机器人昵称 |
| `username` | string | null | 用户名（默认与昵称相同） |
| `channels` | []string | `[]` | 要加入的频道 |
| `allow_from` | []string | `[]` | 允许的昵称 |
| `server_password` | string | null | 服务器连接密码 |
| `nickserv_password` | string | null | NickServ 身份验证 |
| `sasl_password` | string | null | SASL 认证 |
| `tls` | bool | `true` | 使用 TLS 加密 |

### iMessage（仅 macOS）

```json
{
  "channels": {
    "imessage": {
      "enabled": true,
      "allow_from": ["+1234567890", "user@icloud.com"]
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `false` | 启用 iMessage 频道 |
| `allow_from` | []string | `[]` | 允许的电话号码/邮箱 |

**系统要求：**

- macOS 操作系统
- 已登录 iCloud
- Messages.app 已配置

### Lark / 飞书

```json
{
  "channels": {
    "lark": {
      "app_id": "cli_xxxxxxxxxxxx",
      "app_secret": "xxxxxxxxxxxxxxxx",
      "encrypt_key": null,
      "verification_token": null,
      "use_feishu": false,
      "allow_from": ["*"],
      "receive_mode": "websocket",
      "port": null
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `app_id` | string | 必填 | Lark 应用 ID |
| `app_secret` | string | 必填 | Lark 应用密钥 |
| `encrypt_key` | string | null | 事件加密密钥 |
| `verification_token` | string | null | Webhook 验证 |
| `use_feishu` | bool | `false` | 使用飞书（中国）还是 Lark（国际） |
| `allow_from` | []string | `[]` | 允许的用户 ID |
| `receive_mode` | string | `"websocket"` | `websocket` 或 `webhook` |
| `port` | u16 | null | Webhook 端口（webhook 模式时） |

### 钉钉

```json
{
  "channels": {
    "dingtalk": {
      "client_id": "dingxxxxxxxxxx",
      "client_secret": "xxxxxxxxxxxxxxxx",
      "allow_from": ["*"]
    }
  }
}
```

**配置选项：**

| 字段 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `client_id` | string | 必填 | 钉钉应用客户端 ID |
| `client_secret` | string | 必填 | 钉钉应用密钥 |
| `allow_from` | []string | `[]` | 允许的用户 ID |

## 权限系统

### 允许列表

使用允许列表控制谁可以与机器人交互：

```json
{
  "allow_from": ["user_id_1", "user_id_2"]
}
```

- 使用 `["*"]` 允许所有用户
- 空数组 `[]` 拒绝所有人（除默认策略外）
- 大多数平台支持不区分大小写的匹配

### 权限策略

细粒度控制私聊和群组消息处理：

```json
{
  "slack": {
    "bot_token": "xoxb-xxx",
    "dm_policy": "allow",
    "group_policy": "mention_only",
    "allow_from": ["U12345"]
  }
}
```

**私聊策略选项：**

| 值 | 描述 |
|----|------|
| `allow` | 接受所有私聊（默认） |
| `deny` | 拒绝所有私聊 |
| `allowlist` | 仅接受允许列表中的私聊 |

**群组策略选项：**

| 值 | 描述 |
|----|------|
| `open` | 响应所有消息 |
| `mention_only` | 仅在被提及时响应 |
| `allowlist` | 仅响应允许列表成员 |

## 频道接口

所有频道实现相同的基于 vtable 的接口：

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

**方法：**

- `start()` — 初始化并开始监听消息
- `stop()` — 优雅关闭频道
- `send(target, message)` — 向目标发送消息
- `name()` — 返回频道标识符（如 "telegram"）
- `healthCheck()` — 返回运行状态

## 消息结构

所有频道使用统一的消息格式：

```zig
pub const ChannelMessage = struct {
    id: []const u8,          // 唯一消息 ID
    sender: []const u8,      // 发送者标识符
    content: []const u8,     // 消息文本
    channel: []const u8,     // 频道名称
    timestamp: u64,          // Unix 时间戳（秒）
    reply_target: ?[]const u8 = null,  // 回复目标
    message_id: ?i64 = null,           // 平台消息 ID
    first_name: ?[]const u8 = null,    // 发送者名字
    is_group: bool = false,            // 群聊标志
};
```

## 守护进程模式

作为守护进程运行时，频道被监督并自动重启：

```bash
nullclaw --daemon
```

守护进程：
1. 为每个启用的频道生成专用线程
2. 通过定期检查监控频道健康状态
3. 使用指数退避重启失败的频道
4. 跟踪活动时间戳用于空闲检测
5. 在 SIGTERM 时优雅关闭所有频道

**退避配置：**

```json
{
  "reliability": {
    "channel_initial_backoff_secs": 2,
    "channel_max_backoff_secs": 60
  }
}
```

## MCP 服务器集成

频道可以使用 MCP（模型上下文协议）服务器扩展工具功能：

```json
{
  "mcp_servers": [
    {
      "name": "filesystem",
      "command": "mcp-filesystem",
      "args": ["/path/to/allowed/dir"],
      "env": [
        {"key": "LOG_LEVEL", "value": "debug"}
      ]
    }
  ]
}
```

MCP 工具在所有频道中可用，并遵循每个频道配置中定义的允许列表规则。

## 最佳实践

### 安全

1. **使用允许列表** — 在生产环境中限制已知用户的访问
2. **分离令牌** — 每个环境使用不同的机器人令牌
3. **代理支持** — 在受限网络中对 Telegram 使用 SOCKS5 代理
4. **速率限制** — 配置适当的退避设置

### 可靠性

1. **健康检查** — 通过守护进程健康端点监控频道状态
2. **指数退避** — 配置适当的重试间隔
3. **会话管理** — 设置适当的空闲超时

```json
{
  "agent": {
    "session_idle_timeout_secs": 1800
  }
}
```

### 性能

1. **消息分割** — 长消息根据平台限制自动分割
2. **并行处理** — 每个频道在自己的线程中运行
3. **连接池** — HTTP 连接在可能的情况下被复用

## 故障排除

### 常见问题

**频道未接收消息：**
1. 验证凭据是否正确
2. 检查允许列表配置
3. 确保机器人具有所需权限
4. 查看守护进程日志中的错误

**Discord 无法连接：**
1. 验证机器人令牌包含 `Bot ` 前缀
2. 检查 Discord 开发者门户中是否启用了 intents
3. 确保机器人已以正确权限被邀请到服务器

**Telegram 超时错误：**
1. 检查网络连接
2. 如果在受限地区，考虑使用代理
3. 验证机器人令牌未被撤销

**IRC 连接失败：**
1. 验证现代网络是否启用了 TLS
2. 检查是否需要 SASL 认证
3. 确保昵称未被占用

### 调试日志

为频道启用调试日志：

```bash
NULLCLAW_LOG=debug nullclaw
```

这将显示详细的频道活动，包括：
- 连接事件
- 消息接收/发送操作
- 带有堆栈跟踪的错误情况
- 健康检查结果

## 相关文档

- [配置](./configuration.md) — 完整配置参考
- [安全](./security.md) — 安全策略和沙箱
- [架构](./architecture.md) — 系统设计概述
- [提供商](./providers.md) — AI 提供商配置
