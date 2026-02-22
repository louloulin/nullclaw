# 架构

本文档描述 NullClaw 的内部架构，面向想要理解、扩展或贡献本项目的开发者。

## 设计理念

NullClaw 基于三个核心原则构建：

1. **零开销 (Null Overhead)**：无运行时膨胀、无垃圾回收器、无虚拟机 —— 仅为静态二进制文件
2. **零妥协 (Null Compromise)**：最小占用同时完整功能 —— 2,843 个测试证明这一点
3. **100% 不可知 (100% Agnostic)**：每个组件都可通过 vtable 接口替换

## 高层架构

```
┌─────────────────────────────────────────────────────────────────┐
│                         CLI 入口点                              │
│                        (src/main.zig)                           │
└─────────────────────────────────────────────────────────────────┘
                                │
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                          Agent 核心                             │
│                      (src/agent/root.zig)                       │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐ │
│  │ Turn 循环   │  │ 上下文压缩  │  │ 工具分发器              │ │
│  │ (迭代)      │  │ (context)   │  │ (函数调用)              │ │
│  └─────────────┘  └─────────────┘  └─────────────────────────┘ │
└─────────────────────────────────────────────────────────────────┘
                                │
        ┌───────────────────────┼───────────────────────┐
        ▼                       ▼                       ▼
┌───────────────┐     ┌─────────────────┐     ┌─────────────────┐
│   提供商      │     │     记忆        │     │     工具        │
│   (22+ AI)    │     │  (SQLite/MD)    │     │   (18+ 工具)    │
└───────────────┘     └─────────────────┘     └─────────────────┘
        │                       │                       │
        └───────────────────────┼───────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                        基础设施                                 │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐           │
│  │  通道    │ │  网关    │ │  安全    │ │  运行时  │           │
│  │  (13+)   │ │  (HTTP)  │ │ (沙箱)   │ │ (原生)   │           │
│  └──────────┘ └──────────┘ └──────────┘ └──────────┘           │
└─────────────────────────────────────────────────────────────────┘
```

## VTable 接口系统

每个主要子系统都使用 Zig 的 vtable 模式实现运行时多态。这使得：

- **零代码替换**：通过配置更改行为
- **易于扩展**：实现接口，插入使用
- **测试友好**：单元测试可使用模拟实现
- **无泛型膨胀**：类型擦除接口保持二进制文件精简

### VTable 模式示例

```zig
pub const Memory = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        store: *const fn (ptr: *anyopaque, key: []const u8, content: []const u8, ...) anyerror!void,
        recall: *const fn (ptr: *anyopaque, allocator: Allocator, query: []const u8, ...) anyerror![]MemoryEntry,
        get: *const fn (ptr: *anyopaque, allocator: Allocator, key: []const u8) anyerror!?MemoryEntry,
        forget: *const fn (ptr: *anyopaque, key: []const u8) anyerror!bool,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn store(self: Memory, key: []const u8, content: []const u8, ...) !void {
        return self.vtable.store(self.ptr, key, content, ...);
    }
};
```

## 核心子系统

### 1. Agent (src/agent/)

Agent 是 NullClaw 的核心 —— 它管理对话历史、执行工具调用，并协调提供商、记忆和工具之间的交互。

**组件：**
| 文件 | 用途 |
|------|------|
| `root.zig` | Agent 结构体、Turn 循环、消息处理 |
| `dispatcher.zig` | 工具调用解析、执行路由 |
| `compaction.zig` | 上下文窗口管理、历史摘要 |
| `prompt.zig` | 系统提示构建 |
| `memory_loader.zig` | 记忆丰富到上下文 |
| `cli.zig` | REPL 和 CLI 接口 |

**Turn 循环：**
1. 用户消息 → 添加到历史
2. 构建上下文（系统提示 + 记忆 + 历史）
3. 调用提供商（流式或批量）
4. 从响应解析工具调用
5. 执行工具，追加结果
6. 重复直到无工具调用或达到最大迭代次数

### 2. 提供商 (src/providers/)

遵循通用接口的 AI 提供商实现。

**内置提供商：**
| 提供商 | 键名 | 备注 |
|--------|------|------|
| OpenRouter | `openrouter` | 多模型聚合器 |
| Anthropic | `anthropic` | 直接 Claude API |
| OpenAI | `openai` | GPT 模型 |
| Google Gemini | `gemini` | Google 的 LLM |
| Groq | `groq` | 快速推理 |
| Ollama | `ollama` | 本地模型 |
| DeepSeek | `deepseek` | 中国 AI 实验室 |
| xAI | `xai` | Grok 模型 |
| Mistral | `mistral` | 欧洲 AI |
| 自定义 | `custom:https://...` | 任何 OpenAI 兼容接口 |

**架构：**
```
Provider 接口 (vtable)
├── openai.zig      (基础 OpenAI 兼容)
├── anthropic.zig   (Claude 专用)
├── ollama.zig      (本地推理)
├── gemini.zig      (Google 专用)
├── openrouter.zig  (路由/聚合器)
├── compatible.zig  (通用 OpenAI 兼容)
└── reliable.zig    (重试包装器)
```

### 3. 记忆 (src/memory/)

具有混合搜索能力的持久化知识存储。

**后端：**
| 后端 | 描述 |
|------|------|
| SQLite | FTS5 全文搜索 + 向量嵌入 |
| Markdown | 基于文件的 MEMORY.md |
| None | 空操作（无状态）|
| Lucid | 内存中，可选持久化 |

**组件：**
| 文件 | 用途 |
|------|------|
| `sqlite.zig` | SQLite 后端，支持 FTS5 + 向量搜索 |
| `markdown.zig` | 基于文件的记忆存储 |
| `embeddings.zig` | 嵌入提供商接口 |
| `vector.zig` | 余弦相似度、混合合并 |
| `hygiene.zig` | 记忆清理、归档 |
| `snapshot.zig` | 导出/导入用于迁移 |
| `chunker.zig` | 大文档分割 |

**混合搜索：**
```
查询 → ┬→ FTS5 (BM25 关键词评分)
       └→ 向量 (余弦相似度)
              ↓
         加权合并 (可配置)
              ↓
         排序结果
```

### 4. 通道 (src/channels/)

用于多渠道访问的消息平台集成。

**支持的通道：**
| 通道 | 协议 | 备注 |
|------|------|------|
| CLI | stdin/stdout | 内置 REPL |
| Telegram | Bot API (轮询) | 群组、话题 |
| Discord | WebSocket Gateway | 服务器、私信 |
| Slack | RTM/Events API | 工作区 |
| WhatsApp | Webhook | Meta Business API |
| Matrix | Client-Server API | 联邦协议 |
| IRC | TLS socket | 传统 IRC |
| iMessage | AppleScript | 仅 macOS |
| Email | IMAP/SMTP | 标准邮件 |
| Lark/飞书 | HTTP 回调 | 字节跳动 |
| DingTalk | WebSocket | 阿里巴巴 |
| QQ | OneBot 协议 | 腾讯 |
| LINE | Webhook | 日本/泰国 |
| MaixCam | HTTP | Sipeed 硬件 |

**通道接口：**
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

### 5. 工具 (src/tools/)

作为函数调用暴露的 Agent 能力。

**内置工具：**
| 类别 | 工具 |
|------|------|
| 文件 I/O | `file_read`, `file_write`, `file_edit`, `file_append` |
| Shell | `shell` (沙箱命令执行) |
| 记忆 | `memory_store`, `memory_recall`, `memory_forget` |
| 调度 | `cron_add`, `cron_list`, `cron_remove`, `cron_run` |
| 网络 | `http_request`, `web_search`, `web_fetch` |
| 浏览器 | `browser`, `browser_open`, `screenshot` |
| 硬件 | `hardware_info`, `hardware_memory`, `i2c`, `spi` |
| 消息 | `message`, `pushover` |
| 委托 | `delegate`, `spawn` |
| 集成 | `composio`, `git`, `image` |

**工具接口：**
```zig
pub const Tool = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        description: *const fn (ptr: *anyopaque) []const u8,
        parametersJson: *const fn (ptr: *anyopaque) []const u8,
        execute: *const fn (ptr: *anyopaque, allocator: Allocator, args: JsonObjectMap) ToolResult,
    };
};
```

### 6. 安全 (src/security/)

多层安全基础设施。

**组件：**
| 层级 | 实现 |
|------|------|
| **网关** | 127.0.0.1 绑定、隧道要求 |
| **配对** | 6 位 OTP → bearer token |
| **文件系统** | 工作区范围限制、空字节阻断 |
| **沙箱** | Landlock、Firejail、Bubblewrap、Docker |
| **密钥** | ChaCha20-Poly1305 加密 |
| **审计** | 签名事件日志 |
| **速率限制** | 滑动窗口追踪器 |

**沙箱后端：**
```
Sandbox 接口
├── landlock.zig    (Linux 内核 LSM)
├── firejail.zig    (命名空间)
├── bubblewrap.zig  (bubblewrap 容器)
├── docker.zig      (Docker 容器)
└── detect.zig      (自动检测最佳可用)
```

### 7. 网关 (src/gateway.zig)

用于 webhook 集成和远程访问的 HTTP 服务器。

**端点：**
| 端点 | 方法 | 认证 | 用途 |
|------|------|------|------|
| `/health` | GET | 无 | 健康检查 |
| `/pair` | POST | OTP | Token 交换 |
| `/webhook` | POST | Bearer | 消息端点 |
| `/whatsapp` | GET/POST | Meta | WhatsApp webhook |

**安全：**
- 默认绑定 127.0.0.1
- 公网访问需要活跃隧道
- 6 位配对码用于初始认证
- Bearer token 用于后续请求

### 8. 运行时 (src/runtime.zig)

执行环境抽象。

**实现：**
| 运行时 | Shell | 文件系统 | 用例 |
|--------|-------|----------|------|
| Native | 是 | 是 | 本地开发 |
| Docker | 是 | 挂载 | 隔离执行 |
| WASM | 否 | 虚拟 | 沙箱插件 |

### 9. 隧道 (src/tunnel.zig)

通过隧道提供商实现外部访问。

**提供商：**
| 提供商 | 协议 | 备注 |
|--------|------|------|
| None | — | 仅本地 |
| Cloudflare | cloudflared | 零信任 |
| Tailscale | Funnel | 网格 VPN |
| ngrok | ngrok agent | 经典隧道 |
| 自定义 | Shell 命令 | 任何隧道二进制 |

### 10. 外设 (src/peripherals.zig)

硬件设备集成。

**支持的设备：**
| 类型 | 示例 |
|------|------|
| 串口 | STM32 Nucleo、Arduino |
| GPIO | Raspberry Pi |
| I2C/SPI | 传感器、显示器 |

**外设接口：**
```zig
pub const Peripheral = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        boardType: *const fn (ptr: *anyopaque) []const u8,
        healthCheck: *const fn (ptr: *anyopaque) bool,
        initPeripheral: *const fn (ptr: *anyopaque) PeripheralError!void,
        read: *const fn (ptr: *anyopaque, addr: u32) PeripheralError!u8,
        write: *const fn (ptr: *anyopaque, addr: u32, data: u8) PeripheralError!void,
        flash: *const fn (ptr: *anyopaque, firmware_path: []const u8) PeripheralError!void,
        capabilities: *const fn (ptr: *anyopaque) PeripheralCapabilities,
    };
};
```

## 支持模块

### 配置 (src/config.zig)

包含 30+ 子结构的 JSON 配置。OpenClaw 兼容的 snake_case 格式。

**主要配置节：**
- `default_provider` — 主要 AI 提供商
- `models.providers` — API 密钥和端点
- `agents` — Agent 定义和默认值
- `channels` — 消息平台配置
- `memory` — 存储后端设置
- `security` — 沙箱和审计选项
- `gateway` — HTTP 服务器配置
- `tunnel` — 外部访问设置

### 可观测性 (src/observability.zig)

事件日志和指标。

**Observer 接口：**
```zig
pub const Observer = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        record: *const fn (ptr: *anyopaque, event: ObserverEvent) void,
    };
};
```

**内置 Observers：**
- Noop (静默)
- Log (stdout)
- File (JSON lines)
- Multi (组合)

### Cron 调度器 (src/cron.zig)

计划任务执行。

**特性：**
- 标准 cron 表达式
- 一次性定时器
- JSON 持久化
- 时区支持

### 健康注册表 (src/health.zig)

组件健康追踪。

**健康检查模式：**
```zig
pub fn healthCheck(self: Component) bool {
    // 如果正常运行则返回 true
}
```

### MCP 集成 (src/mcp.zig)

Model Context Protocol 支持，用于外部工具服务器。

**能力：**
- Stdio 传输
- 工具发现
- 资源访问
- 提示模板

## 数据流

### 消息处理流程

```
用户消息
     │
     ▼
┌─────────────┐
│    通道     │ ← Telegram/Discord/CLI/...
└─────────────┘
     │
     ▼
┌─────────────┐     ┌─────────────┐
│    Agent    │ ←→  │    记忆     │
└─────────────┘     └─────────────┘
     │
     ▼
┌─────────────┐
│   提供商    │ ← OpenAI/Anthropic/...
└─────────────┘
     │
     ▼
┌─────────────┐
│  工具调用   │ ← shell/file/http/...
└─────────────┘
     │
     ▼
┌─────────────┐
│    响应     │
└─────────────┘
     │
     ▼
┌─────────────┐
│    通道     │ → 回复用户
└─────────────┘
```

### 上下文构建

```
系统提示
     │
     ├── Agent 身份 (PERSONA.md)
     ├── 行为规则 (RULES.md)
     └── 工具描述
     │
     ▼
记忆上下文
     │
     ├── 核心记忆
     ├── 最近对话
     └── 相关召回 (混合搜索)
     │
     ▼
对话历史
     │
     ├── 用户消息
     ├── 助手响应
     └── 工具结果
     │
     ▼
   上下文
```

## 内存管理

### 分配器策略

NullClaw 使用 Zig 的显式分配器模式：

- **Arena 分配器**：用于有界操作（请求处理）
- **通用分配器 (GPA)**：用于长生命周期数据
- **固定缓冲区**：用于嵌入式/低内存环境

### 资源限制

可配置的限制防止资源耗尽：

```json
{
  "agent": {
    "max_tool_iterations": 25,
    "max_history_messages": 50,
    "token_limit": 128000
  },
  "security": {
    "resources": {
      "max_memory_mb": 512,
      "max_cpu_percent": 80
    }
  }
}
```

## 构建配置

### 构建模式

| 模式 | 大小 | 速度 | 用例 |
|------|------|------|------|
| Debug | ~2 MB | 慢 | 开发 |
| ReleaseSafe | ~1 MB | 快 | 生产 |
| ReleaseSmall | 678 KB | 快 | 嵌入式 |
| ReleaseFast | ~1.5 MB | 最快 | 基准测试 |

### 构建命令

```bash
# 开发
zig build

# 生产（最小）
zig build -Doptimize=ReleaseSmall

# 生产（最快）
zig build -Doptimize=ReleaseFast

# 运行测试
zig build test --summary all
```

## 扩展点

### 添加新提供商

1. 创建 `src/providers/myprovider.zig`
2. 实现 `Provider` vtable
3. 在 `src/providers/factory.zig` 中注册
4. 在 `src/config_types.zig` 中添加配置解析

### 添加新通道

1. 创建 `src/channels/mychannel.zig`
2. 实现 `Channel` vtable
3. 在 `src/channels/dispatch.zig` 中注册
4. 在 `src/config_types.zig` 中添加配置类型

### 添加新工具

1. 创建 `src/tools/my_tool.zig`
2. 实现 `Tool` vtable
3. 在 `src/tools/root.zig` 中注册
4. 添加到 agent 初始化

### 添加新记忆后端

1. 创建 `src/memory/mybackend.zig`
2. 实现 `Memory` vtable
3. 在 `src/memory/root.zig` 中注册
4. 添加配置选项

## 测试

NullClaw 拥有 2,843 个测试，覆盖：

- 单元测试（每模块）
- 集成测试（子系统交互）
- 边缘情况（错误处理、限制）
- 模糊测试（输入验证）

### 测试类别

| 类别 | 覆盖范围 |
|------|----------|
| 提供商 | API 格式、流式、错误 |
| 记忆 | 存储、召回、搜索、清理 |
| 工具 | 参数解析、执行 |
| 安全 | 加密、沙箱、审计 |
| Agent | Turn 循环、压缩 |
| 通道 | 消息格式、发送/接收 |

### 运行测试

```bash
# 所有测试
zig build test --summary all

# 特定模块
zig build test --filter "memory"

# 详细输出
zig build test --verbose
```

## 性能特征

### 二进制大小分解

| 组件 | 大约大小 |
|------|----------|
| 核心 (agent, config) | ~150 KB |
| 提供商 | ~100 KB |
| 记忆 | ~80 KB |
| 通道 | ~120 KB |
| 工具 | ~100 KB |
| 安全 | ~60 KB |
| 依赖 (libc) | ~68 KB 外部 |

### 内存使用

| 场景 | 峰值 RSS |
|------|----------|
| 空闲 | ~500 KB |
| 单条消息 | ~1 MB |
| 长对话 | ~2 MB |
| 带嵌入 | ~5 MB |

### 启动时间

| 平台 | 启动时间 |
|------|----------|
| Apple Silicon (M1) | <2 ms |
| x86-64 (现代) | <5 ms |
| ARM (0.8 GHz) | <8 ms |
| Raspberry Pi Zero | <50 ms |

## 另见

- [配置](./configuration.md) — 完整配置参考
- [提供商](./providers.md) — 提供商特定文档
- [通道](./channels.md) — 通道设置指南
- [工具](./tools.md) — 工具文档
- [开发](./development.md) — 贡献指南
