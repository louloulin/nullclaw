# API Reference

This document provides a comprehensive reference for NullClaw's HTTP Gateway API, WebSocket protocol, and MCP (Model Context Protocol) integration.

## Overview

```
┌──────────────────────────────────────────────────────────────────────┐
│                          NullClaw Gateway                             │
│                        (HTTP/WebSocket Server)                        │
└──────────────────────────────────────────────────────────────────────┘
         │                    │                    │
         ▼                    ▼                    ▼
   ┌───────────┐       ┌───────────┐       ┌───────────┐
   │  HTTP API │       │ WebSocket │       │  Channel  │
   │  :3000    │       │  /ws      │       │ Webhooks  │
   └───────────┘       └───────────┘       └───────────┘
         │                    │                    │
         └────────────────────┴────────────────────┘
                              │
                    ┌─────────┴─────────┐
                    │   Session Manager │
                    │   + Tool System   │
                    └───────────────────┘
```

## HTTP Gateway

The HTTP Gateway provides a lightweight REST API for programmatic access to NullClaw's agent capabilities.

### Server Configuration

| Option | Default | Description |
|--------|---------|-------------|
| `gateway.port` | `3000` | HTTP server port |
| `gateway.host` | `127.0.0.1` | Bind address |
| `gateway.require_pairing` | `true` | Require authentication |
| `gateway.pair_rate_limit_per_minute` | `10` | Pairing endpoint rate limit |
| `gateway.webhook_rate_limit_per_minute` | `60` | Webhook endpoint rate limit |
| `gateway.idempotency_ttl_secs` | `300` | Idempotency key TTL |

### Security Features

- **Rate Limiting**: Sliding-window rate limiting per IP address
- **Idempotency**: Request deduplication with configurable TTL
- **Body Size Limit**: 64KB maximum request body
- **Request Timeout**: 30-second timeout for all requests
- **Bearer Token Auth**: Pairing-based authentication flow

## HTTP Endpoints

### Health Check

```http
GET /health
```

Returns the current health status of the gateway.

**Response:**
```json
{
  "status": "ok"
}
```

**Status Values:**
| Status | Meaning |
|--------|---------|
| `ok` | All components healthy |
| `degraded` | Some components unhealthy |

---

### Readiness Check

```http
GET /ready
```

Returns detailed readiness status with component health checks.

**Response (Healthy):**
```json
{
  "status": "ready",
  "checks": [
    {"name": "gateway", "healthy": true},
    {"name": "database", "healthy": true}
  ]
}
```

**Response (Unhealthy):**
```json
{
  "status": "not_ready",
  "checks": [
    {"name": "gateway", "healthy": true},
    {"name": "database", "healthy": false, "message": "connection refused"}
  ]
}
```

**HTTP Status Codes:**
| Code | Condition |
|------|-----------|
| 200 | All components ready |
| 503 | One or more components unhealthy |

---

### Pairing

```http
POST /pair
Headers:
  X-Pairing-Code: <10-digit-code>
```

Authenticate a new client using the pairing code displayed on gateway startup.

**Request:**
```bash
curl -X POST http://localhost:3000/pair \
  -H "X-Pairing-Code: 123456"
```

**Success Response (200):**
```json
{
  "status": "paired",
  "token": "zc_abc123..."
}
```

**Error Responses:**

| Status | Error | Cause |
|--------|-------|-------|
| 400 | `missing X-Pairing-Code` | No pairing code header |
| 401 | `invalid pairing code` | Wrong pairing code |
| 409 | `already paired` | Device already authenticated |
| 403 | `pairing disabled` | Pairing not required |
| 429 | `pairing locked out` | Too many failed attempts |

---

### Webhook

```http
POST /webhook
Headers:
  Authorization: Bearer <token>
  Content-Type: application/json

Body:
  {"message": "Your message here"}
```

Send a message to the agent and receive a response.

**Request:**
```bash
curl -X POST http://localhost:3000/webhook \
  -H "Authorization: Bearer zc_abc123..." \
  -H "Content-Type: application/json" \
  -d '{"message": "What is the weather today?"}'
```

**Success Response (200):**
```json
{
  "status": "ok",
  "response": "I don't have access to real-time weather data..."
}
```

**Error Responses:**

| Status | Error | Cause |
|--------|-------|-------|
| 401 | `unauthorized` | Missing or invalid bearer token |
| 405 | `method not allowed` | Non-POST request |
| 429 | `rate limited` | Too many requests |

---

### Telegram Webhook

```http
POST /telegram
Content-Type: application/json

Body:
  {"text": "Hello", "chat_id": 123456789}
```

Handle incoming Telegram bot messages.

**Request Body Fields:**

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `text` | string | Yes | Message text |
| `chat_id` | integer | Yes | Telegram chat ID |

**Response:**
```json
{
  "status": "ok"
}
```

The agent's response is sent back to the Telegram chat automatically.

---

### WhatsApp Webhook

```http
GET /whatsapp?hub.mode=subscribe&hub.verify_token=<token>&hub.challenge=<challenge>
```

**Webhook Verification (GET):**

Meta (WhatsApp) verifies the webhook during setup.

**Query Parameters:**

| Parameter | Description |
|-----------|-------------|
| `hub.mode` | Must be `subscribe` |
| `hub.verify_token` | Your verify token from config |
| `hub.challenge` | Challenge string to echo back |

**Success Response:** Returns the `hub.challenge` value as plain text.

**Error Response (403):** `{"error": "verification failed"}`

---

```http
POST /whatsapp
Headers:
  X-Hub-Signature-256: sha256=<hmac-signature>
Content-Type: application/json
```

**Incoming Messages (POST):**

Meta sends signed webhook payloads for incoming messages.

**Signature Verification:**

When `whatsapp.app_secret` is configured, the gateway verifies the HMAC-SHA256 signature:

1. Extract signature from `X-Hub-Signature-256` header
2. Compute HMAC-SHA256 of request body with `app_secret`
3. Compare in constant-time to prevent timing attacks

**Error Responses:**

| Status | Error | Cause |
|--------|-------|-------|
| 403 | `missing signature` | No signature header |
| 403 | `invalid signature` | Signature mismatch |
| 405 | `method not allowed` | Non-GET/POST request |

## WebSocket Protocol

NullClaw provides an RFC 6455 compliant WebSocket client for real-time communication with Discord, Slack, Lark, and other gateway-based channels.

### Connection

```javascript
// Connect to wss://gateway.example.com:3000/ws
const ws = new WebSocket('wss://gateway.example.com:3000/ws');
```

### Frame Format

All WebSocket frames follow RFC 6455:

```
  0                   1                   2                   3
  0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
 +-+-+-+-+-------+-+-------------+-------------------------------+
 |F|R|R|R| opcode|M| Payload len |    Extended payload length    |
 |I|S|S|S|  (4)  |A|     (7)     |             (16/64)           |
 |N|V|V|V|       |S|             |   (if payload len==126/127)   |
 | |1|2|3|       |K|             |                               |
 +-+-+-+-+-------+-+-------------+ - - - - - - - - - - - - - - - +
 |     Extended payload length continued, if payload len == 127  |
 + - - - - - - - - - - - - - - - +-------------------------------+
 |                               |Masking-key, if MASK set to 1  |
 +-------------------------------+-------------------------------+
 | Masking-key (continued)       |          Payload Data         |
 +-------------------------------- - - - - - - - - - - - - - - - +
```

### Opcodes

| Opcode | Name | Description |
|--------|------|-------------|
| 0x0 | Continuation | Continuation frame |
| 0x1 | Text | Text frame (UTF-8) |
| 0x2 | Binary | Binary frame |
| 0x8 | Close | Connection close |
| 0x9 | Ping | Heartbeat ping |
| 0xA | Pong | Heartbeat pong |

### Handshake

```http
GET /ws HTTP/1.1
Host: gateway.example.com
Upgrade: websocket
Connection: Upgrade
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Sec-WebSocket-Version: 13

```

**Server Response:**
```http
HTTP/1.1 101 Switching Protocols
Upgrade: websocket
Connection: Upgrade
Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=

```

The `Sec-WebSocket-Accept` is computed as:
```
base64(sha1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
```

### Client Masking

Client-to-server frames MUST be masked:

```javascript
// Masking example
const maskKey = crypto.randomBytes(4);
const maskedPayload = payload.map((byte, i) => byte ^ maskKey[i % 4]);
```

### Message Limits

| Limit | Value | Description |
|-------|-------|-------------|
| Frame size | 4 MB | Maximum single frame payload |
| Message size | 4 MB | Maximum aggregated message |
| Buffer size | 65 KB | TLS buffer size |

## MCP Integration

Model Context Protocol (MCP) enables NullClaw to discover and use external tools from third-party servers.

### Architecture

```
┌─────────────────┐     JSON-RPC 2.0      ┌─────────────────┐
│   NullClaw      │◄─────────────────────►│   MCP Server    │
│   (Client)      │     stdio transport   │   (Tool Host)   │
└─────────────────┘                       └─────────────────┘
        │
        │ Tool VTable
        ▼
┌─────────────────┐
│   Agent Loop    │
│   (Tool Caller) │
└─────────────────┘
```

### Server Configuration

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

**Configuration Fields:**

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `command` | string | Yes | Executable command |
| `args` | []string | No | Command arguments |
| `env` | object | No | Environment variables |

### JSON-RPC Protocol

MCP uses JSON-RPC 2.0 over newline-delimited stdio:

**Initialize Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "initialize",
  "params": {
    "protocolVersion": "2024-11-05",
    "capabilities": {},
    "clientInfo": {
      "name": "nullclaw",
      "version": "0.1.0"
    }
  }
}
```

**Initialize Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "result": {
    "protocolVersion": "2024-11-05",
    "capabilities": {
      "tools": {}
    },
    "serverInfo": {
      "name": "filesystem-server",
      "version": "1.0.0"
    }
  }
}
```

### Tool Discovery

**List Tools Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "method": "tools/list",
  "params": {}
}
```

**List Tools Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "result": {
    "tools": [
      {
        "name": "read_file",
        "description": "Read a file from the filesystem",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": {
              "type": "string",
              "description": "File path to read"
            }
          },
          "required": ["path"]
        }
      }
    ]
  }
}
```

### Tool Execution

**Call Tool Request:**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/call",
  "params": {
    "name": "read_file",
    "arguments": {
      "path": "/tmp/example.txt"
    }
  }
}
```

**Call Tool Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "result": {
    "content": [
      {
        "type": "text",
        "text": "Hello, World!"
      }
    ]
  }
}
```

### Error Handling

**JSON-RPC Error Response:**
```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "error": {
    "code": -32602,
    "message": "Invalid params",
    "data": {
      "details": "Missing required parameter: path"
    }
  }
}
```

**Standard Error Codes:**

| Code | Meaning |
|------|---------|
| -32700 | Parse error |
| -32600 | Invalid request |
| -32601 | Method not found |
| -32602 | Invalid params |
| -32603 | Internal error |

### Tool Name Prefixing

MCP tools are prefixed with the server name to avoid collisions:

```
Original: read_file
Prefixed: filesystem__read_file
```

## Built-in Tools

NullClaw includes comprehensive built-in tools for agent operations.

### File Operations

| Tool | Description |
|------|-------------|
| `file_read` | Read file contents |
| `file_write` | Write/create files |
| `file_edit` | Line-based file editing |
| `file_append` | Append to files |

### Shell Execution

| Tool | Description |
|------|-------------|
| `shell` | Execute shell commands |
| `spawn` | Spawn background processes |

### Network Operations

| Tool | Description |
|------|-------------|
| `http_request` | HTTP client requests |
| `web_fetch` | Fetch web content |
| `web_search` | Web search integration |

### Memory Operations

| Tool | Description |
|------|-------------|
| `memory_store` | Store memory entries |
| `memory_recall` | Recall memories |
| `memory_forget` | Delete memories |

### Scheduling

| Tool | Description |
|------|-------------|
| `cron_add` | Add scheduled task |
| `cron_list` | List scheduled tasks |
| `cron_remove` | Remove scheduled task |
| `cron_runs` | View task history |
| `cron_run` | Execute task immediately |
| `cron_update` | Update task settings |

### Communication

| Tool | Description |
|------|-------------|
| `message` | Send messages to channels |
| `pushover` | Push notifications |

### Hardware

| Tool | Description |
|------|-------------|
| `hardware_info` | Device information |
| `hardware_memory` | Hardware memory operations |
| `i2c` | I2C bus communication |
| `spi` | SPI bus communication |

### System

| Tool | Description |
|------|-------------|
| `git` | Git operations |
| `delegate` | Delegate to sub-agents |
| `browser` | Browser automation |
| `screenshot` | Capture screenshots |
| `camera` | Capture photos from device camera |
| `image` | Image processing |
| `schema` | JSON schema validation |

#### Camera Tool

The `camera` tool captures photos from the device camera using platform-native commands.

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `filename` | string | No | Output filename (default: `camera.png`) |
| `device` | string | No | Device path (Linux: `/dev/video0`) |
| `quality` | string | No | Image quality: `low`, `medium`, `high` |

**Returns:** `[IMAGE:path]` marker for inclusion in responses.

**Platform Support:**

| Platform | Command | Installation |
|----------|---------|--------------|
| macOS | `imagesnap` | `brew install imagesnap` |
| Linux | `fswebcam` | `apt install fswebcam` |
| Linux (fallback) | `ffmpeg` | `apt install ffmpeg` |

**Example Usage:**

```json
{
  "name": "camera",
  "arguments": {
    "filename": "photo.png",
    "quality": "high"
  }
}
```

**Response:**
```
[IMAGE:/workspace/photo.png]
```

## Tool VTable Interface

All tools implement the standard VTable interface:

```zig
pub const Tool = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        execute: *const fn (
            ptr: *anyopaque,
            allocator: Allocator,
            args: JsonObjectMap
        ) anyerror!ToolResult,
        name: *const fn (ptr: *anyopaque) []const u8,
        description: *const fn (ptr: *anyopaque) []const u8,
        parameters_json: *const fn (ptr: *anyopaque) []const u8,
    };
};
```

### ToolResult

```zig
pub const ToolResult = struct {
    success: bool,
    output: []const u8,
    error_msg: ?[]const u8 = null,
};
```

### ToolSpec (LLM Schema)

```zig
pub const ToolSpec = struct {
    name: []const u8,
    description: []const u8,
    parameters_json: []const u8,
};
```

## Rate Limiting

### Sliding Window Algorithm

The gateway uses a sliding-window rate limiter:

```
Window: 60 seconds
Limit: Configurable per endpoint

Timeline:
  [----- 60s window -----]
  |  |  |  |  |  X  X  X  <- Request timestamps
  └──────────────────────┘
       Allowed (under limit)

After limit reached:
  [----- 60s window -----]
  |  |  |  |  |  X  X  X  X <- New request REJECTED
  └──────────────────────┘
```

### Rate Limit Headers

Responses include rate limit information:

| Header | Description |
|--------|-------------|
| `X-RateLimit-Limit` | Maximum requests per window |
| `X-RateLimit-Remaining` | Remaining requests in window |
| `X-RateLimit-Reset` | Window reset timestamp |

## Idempotency

### Request Deduplication

The idempotency store prevents duplicate processing:

```http
POST /webhook
Idempotency-Key: req_abc123
```

**Behavior:**
1. First request: Processed normally, key stored
2. Duplicate request: Returns cached response (within TTL)
3. After TTL: Key expired, request reprocessed

**Configuration:**
```json
{
  "gateway": {
    "idempotency_ttl_secs": 300
  }
}
```

## Authentication Flow

### Pairing Sequence

```
┌─────────┐                              ┌─────────┐
│  Client │                              │ Gateway │
└────┬────┘                              └────┬────┘
     │                                        │
     │  1. Display pairing code (123456)      │
     │◄───────────────────────────────────────┤
     │                                        │
     │  2. POST /pair with X-Pairing-Code     │
     ├───────────────────────────────────────►│
     │                                        │
     │  3. Return bearer token                │
     │◄───────────────────────────────────────┤
     │                                        │
     │  4. API calls with Authorization       │
     ├───────────────────────────────────────►│
     │                                        │
```

### Bearer Token Usage

```http
POST /webhook HTTP/1.1
Host: localhost:3000
Authorization: Bearer zc_abc123def456...
Content-Type: application/json

{"message": "Hello"}
```

### Token Validation

Tokens are validated against `gateway.paired_tokens`:

```json
{
  "gateway": {
    "require_pairing": true,
    "paired_tokens": [
      "zc_abc123def456...",
      "zc_xyz789..."
    ]
  }
}
```

## Error Responses

### Standard Error Format

```json
{
  "error": "error_code",
  "message": "Human-readable description"
}
```

### HTTP Status Codes

| Code | Meaning | Gateway Usage |
|------|---------|---------------|
| 200 | OK | Successful request |
| 400 | Bad Request | Invalid request format |
| 401 | Unauthorized | Authentication required |
| 403 | Forbidden | Access denied |
| 404 | Not Found | Unknown endpoint |
| 405 | Method Not Allowed | Wrong HTTP method |
| 409 | Conflict | Resource state conflict |
| 429 | Too Many Requests | Rate limit exceeded |
| 500 | Internal Error | Server error |
| 503 | Service Unavailable | Component not ready |

## See Also

- [Configuration](./configuration.md) — Gateway configuration options
- [Channels](./channels.md) — Messaging channel setup
- [Security](./security.md) — Authentication and security practices
- [Tools](./tools.md) — CLI command reference
