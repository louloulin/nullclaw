# API 参考

本文档提供 NullClaw 的 HTTP Gateway API、WebSocket 协议和 MCP（Model Context Protocol）集成的完整参考。

## 概述

```
┌──────────────────────────────────────────────────────────────────────┐
│                          NullClaw Gateway                             │
│                        (HTTP/WebSocket 服务器)                        │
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

HTTP Gateway 提供轻量级 REST API，用于以编程方式访问 NullClaw 的代理能力。

### 服务器配置

| 选项 | 默认值 | 描述 |
|------|--------|------|
| `gateway.port` | `3000` | HTTP 服务器端口 |
| `gateway.host` | `127.0.0.1` | 绑定地址 |
| `gateway.require_pairing` | `true` | 是否要求认证 |
| `gateway.pair_rate_limit_per_minute` | `10` | 配对端点速率限制 |
| `gateway.webhook_rate_limit_per_minute` | `60` | Webhook 端点速率限制 |
| `gateway.idempotency_ttl_secs` | `300` | 幂等键 TTL |

### 安全特性

- **速率限制**：基于 IP 地址的滑动窗口速率限制
- **幂等性**：可配置 TTL 的请求去重
- **请求体大小限制**：最大 64KB 请求体
- **请求超时**：所有请求 30 秒超时
- **Bearer Token 认证**：基于配对的认证流程

## HTTP 端点

### 健康检查

```http
GET /health
```

返回网关当前健康状态。

**响应：**
```json
{
  "status": "ok"
}
```

**状态值：**
| 状态 | 含义 |
|------|------|
| `ok` | 所有组件健康 |
| `degraded` | 部分组件不健康 |

---

### 就绪检查

```http
GET /ready
```

返回包含组件健康检查的详细就绪状态。

**响应（健康）：**
```json
{
  "status": "ready",
  "checks": [
    {"name": "gateway", "healthy": true},
    {"name": "database", "healthy": true}
  ]
}
```

**响应（不健康）：**
```json
{
  "status": "not_ready",
  "checks": [
    {"name": "gateway", "healthy": true},
    {"name": "database", "healthy": false, "message": "connection refused"}
  ]
}
```

**HTTP 状态码：**
| 状态码 | 条件 |
|--------|------|
| 200 | 所有组件就绪 |
| 503 | 一个或多个组件不健康 |

---

### 配对

```http
POST /pair
Headers:
  X-Pairing-Code: <10位数字码>
```

使用网关启动时显示的配对码认证新客户端。

**请求：**
```bash
curl -X POST http://localhost:3000/pair \
  -H "X-Pairing-Code: 123456"
```

**成功响应 (200)：**
```json
{
  "status": "paired",
  "token": "zc_abc123..."
}
```

**错误响应：**

| 状态码 | 错误 | 原因 |
|--------|------|------|
| 400 | `missing X-Pairing-Code` | 缺少配对码头 |
| 401 | `invalid pairing code` | 配对码错误 |
| 409 | `already paired` | 设备已认证 |
| 403 | `pairing disabled` | 不需要配对 |
| 429 | `pairing locked out` | 尝试次数过多 |

---

### Webhook

```http
POST /webhook
Headers:
  Authorization: Bearer <token>
  Content-Type: application/json

Body:
  {"message": "您的消息内容"}
```

向代理发送消息并接收响应。

**请求：**
```bash
curl -X POST http://localhost:3000/webhook \
  -H "Authorization: Bearer zc_abc123..." \
  -H "Content-Type: application/json" \
  -d '{"message": "今天天气怎么样？"}'
```

**成功响应 (200)：**
```json
{
  "status": "ok",
  "response": "我无法访问实时天气数据..."
}
```

**错误响应：**

| 状态码 | 错误 | 原因 |
|--------|------|------|
| 401 | `unauthorized` | 缺少或无效的 bearer token |
| 405 | `method not allowed` | 非 POST 请求 |
| 429 | `rate limited` | 请求过多 |

---

### Telegram Webhook

```http
POST /telegram
Content-Type: application/json

Body:
  {"text": "你好", "chat_id": 123456789}
```

处理传入的 Telegram 机器人消息。

**请求体字段：**

| 字段 | 类型 | 必填 | 描述 |
|------|------|------|------|
| `text` | 字符串 | 是 | 消息文本 |
| `chat_id` | 整数 | 是 | Telegram 聊天 ID |

**响应：**
```json
{
  "status": "ok"
}
```

代理的响应会自动发送回 Telegram 聊天。

---

### WhatsApp Webhook

```http
GET /whatsapp?hub.mode=subscribe&hub.verify_token=<token>&hub.challenge=<challenge>
```

**Webhook 验证 (GET)：**

Meta (WhatsApp) 在设置期间验证 webhook。

**查询参数：**

| 参数 | 描述 |
|------|------|
| `hub.mode` | 必须为 `subscribe` |
| `hub.verify_token` | 配置中的验证令牌 |
| `hub.challenge` | 要回显的质询字符串 |

**成功响应：** 以纯文本返回 `hub.challenge` 值。

**错误响应 (403)：** `{"error": "verification failed"}`

---

```http
POST /whatsapp
Headers:
  X-Hub-Signature-256: sha256=<hmac签名>
Content-Type: application/json
```

**传入消息 (POST)：**

Meta 发送签名的 webhook 负载用于传入消息。

**签名验证：**

当配置了 `whatsapp.app_secret` 时，网关会验证 HMAC-SHA256 签名：

1. 从 `X-Hub-Signature-256` 头提取签名
2. 使用 `app_secret` 计算请求体的 HMAC-SHA256
3. 常量时间比较以防止时序攻击

**错误响应：**

| 状态码 | 错误 | 原因 |
|--------|------|------|
| 403 | `missing signature` | 缺少签名头 |
| 403 | `invalid signature` | 签名不匹配 |
| 405 | `method not allowed` | 非 GET/POST 请求 |

## WebSocket 协议

NullClaw 提供符合 RFC 6455 标准的 WebSocket 客户端，用于与 Discord、Slack、Lark 等基于网关的频道进行实时通信。

### 连接

```javascript
// 连接到 wss://gateway.example.com:3000/ws
const ws = new WebSocket('wss://gateway.example.com:3000/ws');
```

### 帧格式

所有 WebSocket 帧遵循 RFC 6455 标准：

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

### 操作码

| 操作码 | 名称 | 描述 |
|--------|------|------|
| 0x0 | Continuation | 连续帧 |
| 0x1 | Text | 文本帧 (UTF-8) |
| 0x2 | Binary | 二进制帧 |
| 0x8 | Close | 关闭连接 |
| 0x9 | Ping | 心跳 ping |
| 0xA | Pong | 心跳 pong |

### 握手

```http
GET /ws HTTP/1.1
Host: gateway.example.com
Upgrade: websocket
Connection: Upgrade
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Sec-WebSocket-Version: 13

```

**服务器响应：**
```http
HTTP/1.1 101 Switching Protocols
Upgrade: websocket
Connection: Upgrade
Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=

```

`Sec-WebSocket-Accept` 计算方式：
```
base64(sha1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
```

### 客户端掩码

客户端到服务器的帧必须进行掩码处理：

```javascript
// 掩码示例
const maskKey = crypto.randomBytes(4);
const maskedPayload = payload.map((byte, i) => byte ^ maskKey[i % 4]);
```

### 消息限制

| 限制 | 值 | 描述 |
|------|-----|------|
| 帧大小 | 4 MB | 最大单帧负载 |
| 消息大小 | 4 MB | 最大聚合消息 |
| 缓冲区大小 | 65 KB | TLS 缓冲区大小 |

## MCP 集成

Model Context Protocol (MCP) 使 NullClaw 能够发现和使用来自第三方服务器的外部工具。

### 架构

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

### 服务器配置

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

**配置字段：**

| 字段 | 类型 | 必填 | 描述 |
|------|------|------|------|
| `command` | 字符串 | 是 | 可执行命令 |
| `args` | []string | 否 | 命令参数 |
| `env` | 对象 | 否 | 环境变量 |

### JSON-RPC 协议

MCP 使用 JSON-RPC 2.0 通过换行符分隔的 stdio 通信：

**初始化请求：**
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

**初始化响应：**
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

### 工具发现

**列出工具请求：**
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "method": "tools/list",
  "params": {}
}
```

**列出工具响应：**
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

### 工具执行

**调用工具请求：**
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

**调用工具响应：**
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

### 错误处理

**JSON-RPC 错误响应：**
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

**标准错误码：**

| 错误码 | 含义 |
|--------|------|
| -32700 | 解析错误 |
| -32600 | 无效请求 |
| -32601 | 方法未找到 |
| -32602 | 无效参数 |
| -32603 | 内部错误 |

### 工具名称前缀

MCP 工具会添加服务器名称前缀以避免冲突：

```
原始名称: read_file
添加前缀: filesystem__read_file
```

## 内置工具

NullClaw 包含全面的内置工具用于代理操作。

### 文件操作

| 工具 | 描述 |
|------|------|
| `file_read` | 读取文件内容 |
| `file_write` | 写入/创建文件 |
| `file_edit` | 基于行的文件编辑 |
| `file_append` | 追加到文件 |

### Shell 执行

| 工具 | 描述 |
|------|------|
| `shell` | 执行 shell 命令 |
| `spawn` | 生成后台进程 |

### 网络操作

| 工具 | 描述 |
|------|------|
| `http_request` | HTTP 客户端请求 |
| `web_fetch` | 获取网页内容 |
| `web_search` | 网页搜索集成 |

### 记忆操作

| 工具 | 描述 |
|------|------|
| `memory_store` | 存储记忆条目 |
| `memory_recall` | 回忆记忆 |
| `memory_forget` | 删除记忆 |

### 调度

| 工具 | 描述 |
|------|------|
| `cron_add` | 添加定时任务 |
| `cron_list` | 列出定时任务 |
| `cron_remove` | 移除定时任务 |
| `cron_runs` | 查看任务历史 |
| `cron_run` | 立即执行任务 |
| `cron_update` | 更新任务设置 |

### 通信

| 工具 | 描述 |
|------|------|
| `message` | 向频道发送消息 |
| `pushover` | 推送通知 |

### 硬件

| 工具 | 描述 |
|------|------|
| `hardware_info` | 设备信息 |
| `hardware_memory` | 硬件内存操作 |
| `i2c` | I2C 总线通信 |
| `spi` | SPI 总线通信 |

### 系统

| 工具 | 描述 |
|------|------|
| `git` | Git 操作 |
| `delegate` | 委托给子代理 |
| `browser` | 浏览器自动化 |
| `screenshot` | 截图 |
| `image` | 图像处理 |
| `schema` | JSON schema 验证 |

## Tool VTable 接口

所有工具实现标准 VTable 接口：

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

## 速率限制

### 滑动窗口算法

网关使用滑动窗口速率限制器：

```
窗口: 60 秒
限制: 每个端点可配置

时间线:
  [----- 60s 窗口 -----]
  |  |  |  |  |  X  X  X  <- 请求时间戳
  └──────────────────────┘
       允许（未超限）

达到限制后:
  [----- 60s 窗口 -----]
  |  |  |  |  |  X  X  X  X <- 新请求被拒绝
  └──────────────────────┘
```

### 速率限制头

响应包含速率限制信息：

| 头 | 描述 |
|----|------|
| `X-RateLimit-Limit` | 每个窗口最大请求数 |
| `X-RateLimit-Remaining` | 窗口内剩余请求数 |
| `X-RateLimit-Reset` | 窗口重置时间戳 |

## 幂等性

### 请求去重

幂等存储防止重复处理：

```http
POST /webhook
Idempotency-Key: req_abc123
```

**行为：**
1. 首次请求：正常处理，存储键
2. 重复请求：返回缓存响应（在 TTL 内）
3. TTL 后：键过期，重新处理请求

**配置：**
```json
{
  "gateway": {
    "idempotency_ttl_secs": 300
  }
}
```

## 认证流程

### 配对序列

```
┌─────────┐                              ┌─────────┐
│  客户端 │                              │  网关   │
└────┬────┘                              └────┬────┘
     │                                        │
     │  1. 显示配对码 (123456)                │
     │◄───────────────────────────────────────┤
     │                                        │
     │  2. POST /pair 携带 X-Pairing-Code     │
     ├───────────────────────────────────────►│
     │                                        │
     │  3. 返回 bearer token                  │
     │◄───────────────────────────────────────┤
     │                                        │
     │  4. 携带 Authorization 调用 API        │
     ├───────────────────────────────────────►│
     │                                        │
```

### Bearer Token 使用

```http
POST /webhook HTTP/1.1
Host: localhost:3000
Authorization: Bearer zc_abc123def456...
Content-Type: application/json

{"message": "你好"}
```

### Token 验证

Token 根据 `gateway.paired_tokens` 验证：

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

## 错误响应

### 标准错误格式

```json
{
  "error": "error_code",
  "message": "人类可读的描述"
}
```

### HTTP 状态码

| 状态码 | 含义 | 网关用途 |
|--------|------|----------|
| 200 | OK | 请求成功 |
| 400 | Bad Request | 请求格式无效 |
| 401 | Unauthorized | 需要认证 |
| 403 | Forbidden | 访问被拒绝 |
| 404 | Not Found | 未知端点 |
| 405 | Method Not Allowed | 错误的 HTTP 方法 |
| 409 | Conflict | 资源状态冲突 |
| 429 | Too Many Requests | 超过速率限制 |
| 500 | Internal Error | 服务器错误 |
| 503 | Service Unavailable | 组件未就绪 |

## 另见

- [配置](./configuration.md) — Gateway 配置选项
- [频道](./channels.md) — 消息频道设置
- [安全](./security.md) — 认证和安全实践
- [工具](./tools.md) — CLI 命令参考
