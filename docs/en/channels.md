# Channels

Channels are messaging platform integrations that allow NullClaw to interact with users through various communication platforms. Each channel implements a unified interface, enabling the same AI agent to operate across Telegram, Discord, Slack, and more.

## Overview

NullClaw supports 15+ channels through a vtable-based polymorphic interface. All channels share the same core capabilities:

- **Send/Receive Messages** - Bidirectional communication with users
- **Allowlists** - Control who can interact with the bot
- **Permission Policies** - Fine-grained access control for DMs and groups
- **Message Splitting** - Automatic handling of platform character limits
- **Health Monitoring** - Built-in health checks for daemon supervision

## Supported Channels

| Channel | Key | Protocol | Use Case |
|---------|-----|----------|----------|
| **CLI** | `cli` | stdin/stdout | Local terminal interaction |
| **Telegram** | `telegram` | Long-polling Bot API | Personal and group messaging |
| **Discord** | `discord` | WebSocket Gateway | Gaming and community servers |
| **Slack** | `slack` | REST API polling | Workplace communication |
| **Matrix** | `matrix` | Client-Server API | Decentralized messaging |
| **WhatsApp** | `whatsapp` | Webhook Business API | Mobile messaging |
| **IRC** | `irc` | TLS socket | Legacy chat networks |
| **iMessage** | `imessage` | AppleScript + SQLite | macOS-only messaging |
| **Email** | `email` | IMAP/SMTP | Traditional email |
| **Lark/Feishu** | `lark` | HTTP callback | Enterprise collaboration |
| **DingTalk** | `dingtalk` | WebSocket stream | Enterprise messaging |
| **LINE** | `line` | Webhook Messaging API | Popular in Asia |
| **OneBot** | `onebot` | HTTP/WebSocket | QQ bot protocol |
| **QQ** | `qq` | HTTP API | Chinese messaging |
| **MaixCam** | `maixcam` | HTTP callback | IoT device integration |
| **WebChat** | `webchat` | WebSocket | Browser-based web interface |
| **Signal** | `signal` | REST API polling | Privacy-first messaging |

## Configuration

### Basic Structure

Channels are configured in the `channels` section of `~/.nullclaw/config.json`:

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

### CLI Channel

The CLI channel is enabled by default for local terminal interaction:

```json
{
  "channels": {
    "cli": true
  }
}
```

Set `"cli": false` to disable when running as a daemon with other channels.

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `bot_token` | string | required | Telegram bot token from @BotFather |
| `allow_from` | []string | `[]` | Allowed user IDs; `["*"]` for all |
| `reply_in_private` | bool | `true` | Use reply-to in 1:1 chats |
| `proxy` | string | null | SOCKS5/HTTP proxy URL |

**Voice Message Support:**

Telegram supports voice message transcription when audio media is configured:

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `token` | string | required | Discord bot token (prefix with `Bot `) |
| `guild_id` | string | null | Restrict to specific server |
| `allow_bots` | bool | `false` | Allow other bots to trigger responses |
| `allow_from` | []string | `[]` | Allowed user IDs |
| `mention_only` | bool | `false` | Only respond when mentioned |
| `intents` | u32 | `37377` | Gateway intent flags |

**Discord Intents:**

The default value (37377) includes:
- `GUILDS` (1) - Server information
- `GUILD_MESSAGES` (512) - Server messages
- `MESSAGE_CONTENT` (32768) - Message content
- `DIRECT_MESSAGES` (4096) - Direct messages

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `bot_token` | string | required | Slack bot OAuth token |
| `app_token` | string | null | App-level token for Socket Mode |
| `channel_id` | string | null | Default channel to monitor |
| `allow_from` | []string | `[]` | Allowed user IDs |
| `dm_policy` | string | `"allow"` | DM handling policy |
| `group_policy` | string | `"mention_only"` | Group message policy |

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `homeserver` | string | required | Matrix homeserver URL |
| `access_token` | string | required | User access token |
| `room_id` | string | required | Room ID to join |
| `allow_from` | []string | `[]` | Allowed Matrix IDs |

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `access_token` | string | required | WhatsApp Business API token |
| `phone_number_id` | string | required | Business phone number ID |
| `verify_token` | string | required | Webhook verification token |
| `app_secret` | string | null | For webhook signature validation |
| `allow_from` | []string | `[]` | Allowed phone numbers |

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `host` | string | required | IRC server hostname |
| `port` | u16 | `6697` | Server port |
| `nick` | string | required | Bot nickname |
| `username` | string | null | Username (defaults to nick) |
| `channels` | []string | `[]` | Channels to join |
| `allow_from` | []string | `[]` | Allowed nicks |
| `server_password` | string | null | Server connection password |
| `nickserv_password` | string | null | NickServ identification |
| `sasl_password` | string | null | SASL authentication |
| `tls` | bool | `true` | Use TLS encryption |

### iMessage (macOS only)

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | bool | `false` | Enable iMessage channel |
| `allow_from` | []string | `[]` | Allowed phone numbers/emails |

**Requirements:**

- macOS operating system
- Logged in to iCloud
- Messages.app configured

### Lark / Feishu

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `app_id` | string | required | Lark app ID |
| `app_secret` | string | required | Lark app secret |
| `encrypt_key` | string | null | Event encryption key |
| `verification_token` | string | null | Webhook verification |
| `use_feishu` | bool | `false` | Use Feishu (China) vs Lark (Global) |
| `allow_from` | []string | `[]` | Allowed user IDs |
| `receive_mode` | string | `"websocket"` | `websocket` or `webhook` |
| `port` | u16 | null | Webhook port (if webhook mode) |

### DingTalk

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

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `client_id` | string | required | DingTalk app client ID |
| `client_secret` | string | required | DingTalk app secret |
| `allow_from` | []string | `[]` | Allowed user IDs |

### WebChat

WebChat provides a browser-based interface for interacting with NullClaw through WebSocket.

```json
{
  "channels": {
    "webchat": {
      "port": 8080,
      "host": "127.0.0.1",
      "allowed": ["*"]
    }
  }
}
```

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `port` | u16 | `8080` | WebSocket server port |
| `host` | string | `"127.0.0.1"` | Bind address |
| `allowed` | []string | `[]` | Allowed session IDs |

**Features:**

- Real-time WebSocket communication
- Session-based conversation management
- Streaming token output
- Markdown rendering with GFM support
- Dark theme UI

### Signal

Signal channel provides privacy-first messaging through the `signal-cli-rest-api` Docker container.

```json
{
  "channels": {
    "signal": {
      "phone_number": "+15551234567",
      "api_url": "http://localhost:8080",
      "allowed": ["*"],
      "poll_interval_secs": 5,
      "max_messages_per_poll": 10
    }
  }
}
```

**Configuration Options:**

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `phone_number` | string | required | Signal phone number (international format) |
| `api_url` | string | `"http://localhost:8080"` | signal-cli-rest-api base URL |
| `allowed` | []string | `[]` | Allowed sender phone numbers |
| `poll_interval_secs` | u64 | `5` | Polling interval in seconds |
| `max_messages_per_poll` | usize | `10` | Max messages per poll |

**Prerequisites:**

1. Run the signal-cli-rest-api Docker container:
   ```bash
   docker run -d --name signal-api \
     -p 8080:8080 \
     -v $HOME/.signal-cli:/home/node/.local/share/signal-cli \
     bbernhard/signal-cli-rest-api
   ```

2. Register or link your Signal number:
   ```bash
   # Link an existing device
   curl -X POST http://localhost:8080/v1/qrcodelink?number=+15551234567

   # Or register a new number
   curl -X POST http://localhost:8080/v1/register/+15551234567
   ```

**API Endpoints Used:**

| Endpoint | Method | Purpose |
|----------|--------|---------|
| `/v2/send` | POST | Send message to recipient |
| `/v1/receive/{number}` | GET | Poll for incoming messages |
| `/v1/about` | GET | Health check |

## Permission System

### Allowlists

Control who can interact with the bot using allowlists:

```json
{
  "allow_from": ["user_id_1", "user_id_2"]
}
```

- Use `["*"]` to allow all users
- Empty array `[]` denies everyone except default policies
- Case-insensitive matching for most platforms

### Permission Policies

Fine-grained control over DM and group message handling:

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

**DM Policy Options:**

| Value | Description |
|-------|-------------|
| `allow` | Accept all DMs (default) |
| `deny` | Block all DMs |
| `allowlist` | Only allow DMs from allowlist |

**Group Policy Options:**

| Value | Description |
|-------|-------------|
| `open` | Respond to all messages |
| `mention_only` | Only respond when mentioned |
| `allowlist` | Only respond to allowlist members |

## Channel Interface

All channels implement the same vtable-based interface:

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

**Methods:**

- `start()` - Initialize and begin listening for messages
- `stop()` - Gracefully shutdown the channel
- `send(target, message)` - Send a message to a target
- `name()` - Return channel identifier (e.g., "telegram")
- `healthCheck()` - Return operational status

## Message Structure

All channels use a unified message format:

```zig
pub const ChannelMessage = struct {
    id: []const u8,          // Unique message ID
    sender: []const u8,      // Sender identifier
    content: []const u8,     // Message text
    channel: []const u8,     // Channel name
    timestamp: u64,          // Unix epoch seconds
    reply_target: ?[]const u8 = null,  // Where to send reply
    message_id: ?i64 = null,           // Platform message ID
    first_name: ?[]const u8 = null,    // Sender's first name
    is_group: bool = false,            // Group chat flag
};
```

## Daemon Mode

When running as a daemon, channels are supervised and automatically restarted:

```bash
nullclaw --daemon
```

The daemon:
1. Spawns dedicated threads for each enabled channel
2. Monitors channel health via periodic checks
3. Restarts failed channels with exponential backoff
4. Tracks activity timestamps for idle detection
5. Gracefully shuts down all channels on SIGTERM

**Backoff Configuration:**

```json
{
  "reliability": {
    "channel_initial_backoff_secs": 2,
    "channel_max_backoff_secs": 60
  }
}
```

## MCP Server Integration

Channels can use MCP (Model Context Protocol) servers to extend tool capabilities:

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

MCP tools are available across all channels and follow the allowlist rules defined in each channel's configuration.

## Best Practices

### Security

1. **Use allowlists** - Restrict access to known users in production
2. **Separate tokens** - Use different bot tokens per environment
3. **Proxy support** - Use SOCKS5 proxies for Telegram in restricted networks
4. **Rate limiting** - Configure appropriate backoff settings

### Reliability

1. **Health checks** - Monitor channel status via daemon health endpoint
2. **Exponential backoff** - Configure appropriate retry intervals
3. **Session management** - Set appropriate idle timeouts

```json
{
  "agent": {
    "session_idle_timeout_secs": 1800
  }
}
```

### Performance

1. **Message splitting** - Long messages are automatically split per platform limits
2. **Parallel processing** - Each channel runs in its own thread
3. **Connection pooling** - HTTP connections are reused where possible

## Troubleshooting

### Common Issues

**Channel not receiving messages:**
1. Verify credentials are correct
2. Check allowlist configuration
3. Ensure bot has required permissions
4. Review daemon logs for errors

**Discord not connecting:**
1. Verify bot token includes `Bot ` prefix
2. Check intents are enabled in Discord Developer Portal
3. Ensure bot is invited to guild with correct permissions

**Telegram timeout errors:**
1. Check network connectivity
2. Consider using a proxy if in restricted region
3. Verify bot token hasn't been revoked

**IRC connection failures:**
1. Verify TLS is enabled for modern networks
2. Check if SASL authentication is required
3. Ensure nickname isn't already taken

### Debug Logging

Enable debug logging for channels:

```bash
NULLCLAW_LOG=debug nullclaw
```

This shows detailed channel activity including:
- Connection events
- Message receive/send operations
- Error conditions with stack traces
- Health check results

## Related Documentation

- [Configuration](./configuration.md) - Full configuration reference
- [Security](./security.md) - Security policies and sandboxing
- [Architecture](./architecture.md) - System design overview
- [Providers](./providers.md) - AI provider configuration
