# NullClaw 开发路线图

> 差距分析与未来开发计划
> 生成日期：2026-02-22
> 对标项目：OpenClaw (v2026.x, 195K+ GitHub Stars)

## 执行摘要

本路线图识别 NullClaw 与 OpenClaw 之间的差距，优先考虑能为用户提供最大价值的功能，同时保持 NullClaw 的核心原则：最小占用空间、零依赖、硬件优先设计。

### 核心发现

- **NullClaw 优势**：更广泛的提供商支持、更多渠道（尤其是中国市场）、先进的记忆系统、灵活的沙箱机制、硬件集成
- **OpenClaw 优势**：OAuth 认证流程、配套应用、Canvas/A2UI、Tailscale 集成、语音唤醒、托管技能注册中心

---

## 第一阶段：关键功能对齐（2026年Q2）

### P0 - 必须实现

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| WebChat 渠道 | 中 | 高 | 内置 Web 界面，支持浏览器访问 ✅ 已完成 |
| Canvas/A2UI | 大 | 高 | AI 驱动的可视化工作空间 ✅ 已完成 |
| OpenAI OAuth | 中 | 高 | ChatGPT Plus/Pro 订阅认证 |
| ~~Anthropic OAuth~~ | - | - | ⚠️ **不支持** - Anthropic 自 2025 年 1 月起将 OAuth 限制为 claude-code-only 作用域。第三方工具无法使用 Claude Pro/Max 订阅。仅支持 API Key。 |

### P1 - 应该实现

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| Signal 渠道 | 小 | 中 | 通过 signal-cli 实现隐私优先的消息服务 |
| 摄像头集成 | 中 | 中 | 摄像头拍照/视频工具 |
| 屏幕录制 | 中 | 中 | 屏幕捕获功能 |

---

## 第二阶段：增强能力（2026年Q3）

### P1 - 用户体验

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| 语音唤醒 | 大 | 高 | 常驻语音检测 |
| 对话模式 | 中 | 高 | 持续对话覆盖层 |
| TTS 集成 | 小 | 中 | 文本转语音支持（ElevenLabs） |
| Whisper 集成 | 中 | 中 | 语音转文字转录 |

### P2 - 集成能力

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| Tailscale 原生支持 | 中 | 中 | 内置 Tailscale Serve/Funnel |
| Google Chat | 中 | 中 | 企业 Google Workspace 集成 |
| Microsoft Teams | 中 | 中 | 企业 Office 365 集成 |
| Gmail Pub-Sub | 中 | 中 | 邮件触发自动化 |

---

## 第三阶段：生态增长（2026年Q4）

### P1 - 平台建设

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| 技能注册中心 | 大 | 高 | 托管技能发现（类似 ClawHub） |
| 配套应用（macOS） | 大 | 中 | 带语音唤醒的菜单栏应用 |
| iOS 节点 | 超大 | 中 | Canvas、语音、摄像头节点 |
| Android 节点 | 超大 | 中 | Canvas、语音、摄像头节点 |

### P2 - 高级功能

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| 多智能体路由 | 中 | 高 | 渠道到智能体的映射 |
| 模型配置轮换 | 小 | 中 | 自动模型切换 |
| 位置服务 | 中 | 低 | GPS/定位工具 |

---

## 第四阶段：企业级与规模化（2027年）

### P1 - 企业功能

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| Kubernetes 部署 | 大 | 高 | K8s 操作器和配置清单 |
| 高可用性 | 大 | 高 | 多实例部署 |
| 企业 SSO | 中 | 高 | SAML/OIDC 集成 |
| 审计日志 | 中 | 中 | 企业审计需求 |

### P2 - 规模化

| 功能 | 工作量 | 影响 | 描述 |
|------|--------|------|------|
| 水平扩展 | 大 | 高 | 负载均衡、会话分发 |
| Redis 后端 | 中 | 中 | 替代记忆/缓存后端 |
| PostgreSQL 后端 | 中 | 中 | 替代记忆后端 |
| 指标与可观测性 | 中 | 高 | Prometheus、Grafana 仪表板 |

---

## 工作量说明

| 规模 | 代码行数 | 预估时间 | 复杂度 |
|------|----------|----------|--------|
| **小** | <500 | 数天 | 单模块 |
| **中** | 500-2000 | 数周 | 多模块 |
| **大** | 2000-5000 | 数月 | 主要子系统 |
| **超大** | >5000 | 数季度 | 平台规模 |

---

## UI 功能详细规划

本节详细规划 NullClaw 的用户界面生态系统，包括 Web 界面、Canvas 可视化工作空间、语音交互和配套应用。

### 3.1 Canvas/A2UI 可视化工作空间

Canvas 是 AI 驱动的可视化工作空间，允许 Agent 创建和操作可视化内容，提供比纯文本更丰富的交互体验。

#### 架构设计

```
┌─────────────────────────────────────────────────────────────┐
│                      Canvas 架构                             │
├─────────────────────────────────────────────────────────────┤
│  Frontend (React/TypeScript)                                 │
│  ├── 白板引擎 (基于 Excalidraw/Yjs)                          │
│  ├── 实时协作层 (WebSocket + CRDT)                           │
│  ├── 组件库 (文本、形状、图片、代码块)                        │
│  └── A2UI 协议层 (Agent-to-UI 通信)                          │
├─────────────────────────────────────────────────────────────┤
│  Backend (Zig)                                               │
│  ├── WebSocket 服务器                                        │
│  ├── 会话管理                                                │
│  ├── 状态同步 (Yjs 文档)                                     │
│  └── Agent 工具接口                                          │
└─────────────────────────────────────────────────────────────┘
```

#### A2UI 协议定义

```typescript
// Agent 推送到 Canvas 的操作类型
interface A2UIMessage {
  type: 'canvas_push' | 'canvas_reset' | 'canvas_eval' | 'canvas_snapshot';
  payload: {
    elements?: CanvasElement[];      // 可视化元素
    operations?: CanvasOperation[];  // 操作序列
    code?: string;                   // 可执行代码
  };
}

interface CanvasElement {
  id: string;
  type: 'text' | 'rectangle' | 'ellipse' | 'line' | 'image' | 'code' | 'embed';
  x: number;
  y: number;
  width?: number;
  height?: number;
  content?: string;
  style?: ElementStyle;
}
```

#### 技术选型

| 组件 | 推荐方案 | 开源参考 | 说明 |
|------|----------|----------|------|
| **白板引擎** | Excalidraw | [excalidraw](https://github.com/excalidraw/excalidraw) | 72k stars, 手绘风格 |
| **实时协作** | Yjs + y-websocket | [yjs](https://github.com/yjs/yjs) | CRDT 无冲突同步 |
| **Canvas 框架** | Konva.js | [konva](https://github.com/konvajs/konva) | 高性能 2D Canvas |
| **参考实现** | Open Canvas | [open-canvas](https://github.com/langchain-ai/open-canvas) | LangChain 官方 |
| **桌面集成** | Tauri | [tauri](https://github.com/tauri-apps/tauri) | 85k stars, Rust 跨平台 |

#### 实现路线

| 里程碑 | 功能 | 预估代码量 |
|--------|------|-----------|
| **M1: 基础 Canvas** | 白板渲染、基本形状、文本 | ~2000 行 |
| **M2: Agent 集成** | A2UI 协议、工具接口 | ~1500 行 |
| **M3: 实时协作** | WebSocket 同步、CRDT | ~1000 行 |
| **M4: 高级功能** | 代码执行、图片嵌入、导出 | ~1500 行 |

---

### 3.2 WebChat 渠道实现

WebChat 是 NullClaw 的内置 Web 界面，提供浏览器访问能力，无需安装即可使用。

#### 架构设计

```
┌─────────────────────────────────────────────────────────────┐
│                     WebChat 架构                             │
├─────────────────────────────────────────────────────────────┤
│  Frontend                                                    │
│  ├── React + TypeScript                                     │
│  ├── 状态管理 (Zustand/Jotai)                               │
│  ├── UI 组件 (shadcn/ui + Tailwind CSS)                     │
│  └── WebSocket 客户端                                       │
├─────────────────────────────────────────────────────────────┤
│  Backend (Zig)                                               │
│  ├── HTTP 服务器 (静态文件服务)                              │
│  ├── WebSocket 端点 (/ws)                                   │
│  ├── 会话管理                                                │
│  └── 消息路由 (到 Agent 核心)                                │
└─────────────────────────────────────────────────────────────┘
```

#### WebSocket 协议

```typescript
// 客户端 → 服务端
interface ClientMessage {
  type: 'chat' | 'reset' | 'config' | 'tool_result';
  session_id?: string;
  content?: string;
  config?: ConfigUpdate;
}

// 服务端 → 客户端
interface ServerMessage {
  type: 'token' | 'message' | 'tool_call' | 'error' | 'status';
  session_id: string;
  content?: string;
  tool?: ToolInfo;
}
```

#### 技术选型

| 组件 | 推荐方案 | 开源参考 | 说明 |
|------|----------|----------|------|
| **UI 框架** | React 18 | [lobe-chat](https://github.com/lobehub/lobe-chat) | 60k stars, 美观 UI |
| **组件库** | shadcn/ui | [shadcn-ui](https://github.com/shadcn-ui/ui) | 78k stars, 高可定制 |
| **Markdown** | react-markdown + remark | - | 支持 GFM、代码高亮 |
| **代码高亮** | Shiki / Prism | - | 多语言语法高亮 |
| **参考实现** | Open WebUI | [open-webui](https://github.com/open-webui/open-webui) | 104k stars, 企业级 |

#### 实现路线

| 里程碑 | 功能 | 预估代码量 |
|--------|------|-----------|
| **M1: 基础聊天** | 消息收发、Markdown 渲染 | ~1500 行 |
| **M2: 会话管理** | 多会话、历史记录、持久化 | ~1000 行 |
| **M3: 高级功能** | 文件上传、工具调用显示 | ~1000 行 |
| **M4: 优化** | 响应式设计、深色模式、PWA | ~500 行 |

---

### 3.3 语音功能规划

完整的语音交互能力，包括语音唤醒、语音识别 (STT) 和语音合成 (TTS)。

#### 架构设计

```
┌─────────────────────────────────────────────────────────────┐
│                     语音交互架构                             │
├─────────────────────────────────────────────────────────────┤
│  语音唤醒 (Wake Word)                                        │
│  ├── 本地检测 (Porcupine/Vosk)                              │
│  ├── 低功耗监听                                              │
│  └── 触发激活 → 开始录音                                     │
├─────────────────────────────────────────────────────────────┤
│  语音识别 (STT)                                              │
│  ├── 实时流式 (WhisperLiveKit)                              │
│  ├── 批量转录 (OpenAI Whisper API)                          │
│  └── 多语言支持                                              │
├─────────────────────────────────────────────────────────────┤
│  语音合成 (TTS)                                              │
│  ├── 云端 API (ElevenLabs/OpenAI)                           │
│  ├── 本地引擎 (Chatterbox/Coqui)                            │
│  └── 声音克隆支持                                            │
└─────────────────────────────────────────────────────────────┘
```

#### 技术选型

| 功能 | 推荐方案 | 开源参考 | 说明 |
|------|----------|----------|------|
| **语音唤醒** | Porcupine | [porcupine](https://github.com/Picovoice/porcupine) | 跨平台深度学习 |
| **语音唤醒 (备选)** | Vosk API | [vosk-api](https://github.com/alphacep/vosk-api) | 离线 20+ 语言 |
| **语音唤醒 (轻量)** | microWakeWord | [microWakeWord](https://github.com/kahrendt/microWakeWord) | TensorFlow 低功耗 |
| **实时 STT** | WhisperLiveKit | [WhisperLiveKit](https://github.com/pipegal-ai/WhisperLiveKit) | 实时本地转录 |
| **批量 STT** | OpenAI Whisper | [whisper](https://github.com/openai/whisper) | 5.4x 提速 Turbo |
| **云端 TTS** | ElevenLabs | - | 70+ 语言，情感建模 |
| **本地 TTS** | Chatterbox | [chatterbox](https://github.com/resemble-ai/chatterbox) | 匹敌 ElevenLabs |
| **本地 TTS (备选)** | Coqui TTS | [TTS](https://github.com/coqui-ai/TTS) | 34k stars |

#### 语音唤醒实现细节

```zig
// 语音唤醒 VTable 接口
const VoiceWakeVTable = struct {
    init: *const fn (config: WakeConfig) anyerror!VoiceWake,
    process: *const fn (self: *VoiceWake, samples: []const i16) anyerror!?WakeResult,
    deinit: *const fn (self: *VoiceWake) void,
};

const WakeConfig = struct {
    wake_words: []const []const u8,  // 唤醒词列表
    sensitivity: f32,                 // 灵敏度 (0.0-1.0)
    model_path: ?[]const u8,          // 自定义模型路径
};
```

#### 实现路线

| 里程碑 | 功能 | 预估代码量 |
|--------|------|-----------|
| **M1: TTS 集成** | ElevenLabs/OpenAI API 集成 | ~500 行 |
| **M2: STT 集成** | Whisper API 集成 | ~800 行 |
| **M3: 实时 STT** | WhisperLiveKit 集成 | ~1000 行 |
| **M4: 语音唤醒** | Porcupine/Vosk 集成 | ~1500 行 |
| **M5: 本地 TTS** | Chatterbox 集成 | ~800 行 |

---

### 3.4 技能注册中心设计

托管技能发现和分发平台，类似 DockerHub 的技能市场模式。

#### 架构设计

```
┌─────────────────────────────────────────────────────────────┐
│                   技能注册中心架构                           │
├─────────────────────────────────────────────────────────────┤
│  技能仓库 (Registry)                                         │
│  ├── 技能索引 (SQLite/PostgreSQL)                           │
│  ├── 版本管理 (Semantic Versioning)                         │
│  ├── 依赖解析                                                │
│  └── 安全扫描                                                │
├─────────────────────────────────────────────────────────────┤
│  技能元数据                                                   │
│  ├── SKILL.md (声明式定义)                                  │
│  ├── 依赖声明                                                │
│  ├── 权限要求                                                │
│  └── 兼容性声明                                              │
├─────────────────────────────────────────────────────────────┤
│  CLI 命令                                                    │
│  ├── nullclaw skill search <query>                          │
│  ├── nullclaw skill install <skill>@<version>               │
│  ├── nullclaw skill publish                                 │
│  └── nullclaw skill verify                                  │
└─────────────────────────────────────────────────────────────┘
```

#### SKILL.md 规范

```yaml
# skill.yaml - 技能声明式定义
name: weather-forecast
version: 1.2.0
description: 获取天气和预报信息
author: nullclaw-community

# 依赖
dependencies:
  - http-client >= 1.0.0

# 权限要求
permissions:
  - network:outbound
  - location:read

# 兼容性
compatibility:
  nullclaw: ">=0.5.0"
  channels: [cli, telegram, webchat]

# 入口点
entry: main.zig
tools:
  - get_weather
  - get_forecast
```

#### 技术选型

| 组件 | 推荐方案 | 开源参考 | 说明 |
|------|----------|----------|------|
| **市场模式** | DockerHub 风格 | - | 镜像仓库架构 |
| **技能市场** | Skills.sh | [skills.sh](https://skills.sh) | 61,000+ 技能 |
| **注册中心** | SkillRegistry | [skill-registry](https://github.com/anthropics/skill-registry) | DockerHub 模式 |
| **版本管理** | SemVer | - | 语义化版本 |
| **包格式** | .ncs (NullClaw Skill) | - | 压缩技能包 |

#### 实现路线

| 里程碑 | 功能 | 预估代码量 |
|--------|------|-----------|
| **M1: 技能格式** | SKILL.md 解析、验证 | ~800 行 |
| **M2: 本地安装** | 安装、卸载、列表 | ~1000 行 |
| **M3: 注册中心** | 搜索、下载、发布 | ~2000 行 |
| **M4: 安全** | 签名验证、沙箱 | ~1500 行 |

---

### 3.5 配套应用架构

跨平台配套应用，提供语音唤醒、系统托盘、设备节点功能。

#### 架构设计

```
┌─────────────────────────────────────────────────────────────┐
│                   配套应用架构                               │
├─────────────────────────────────────────────────────────────┤
│  macOS 菜单栏应用                                            │
│  ├── 系统托盘图标                                           │
│  ├── 语音唤醒监听                                           │
│  ├── 快捷键触发 (全局热键)                                   │
│  ├── PTT 覆盖层 (Push-to-Talk)                              │
│  └── 与 Gateway WebSocket 通信                              │
├─────────────────────────────────────────────────────────────┤
│  iOS 节点                                                    │
│  ├── Canvas 渲染                                            │
│  ├── 语音唤醒 (Siri 捷径)                                   │
│  ├── 摄像头/照片工具                                        │
│  ├── 屏幕录制                                               │
│  └── Bonjour 服务发现                                       │
├─────────────────────────────────────────────────────────────┤
│  Android 节点                                                │
│  ├── Canvas 渲染                                            │
│  ├── 对话模式 (Talk Mode)                                   │
│  ├── 摄像头/屏幕工具                                        │
│  ├── SMS 集成                                               │
│  └── 后台服务                                               │
└─────────────────────────────────────────────────────────────┘
```

#### 技术选型

| 平台 | 推荐方案 | 开源参考 | 说明 |
|------|----------|----------|------|
| **macOS** | SwiftUI + Tauri | - | 原生体验 + Web 混合 |
| **iOS** | SwiftUI | - | 原生开发 |
| **Android** | Kotlin + Jetpack Compose | - | 现代 Android 开发 |
| **跨平台 (备选)** | Flutter | - | 一套代码多端运行 |
| **桌面参考** | AionUi | [AionUi](https://github.com/aion-ui/aion-ui) | 15.2k stars |
| **桌面参考** | UI-TARS | [UI-TARS](https://github.com/bytedance/UI-TARS) | 字节开源 |

#### 跨平台通信协议

```typescript
// 节点 → Gateway 通信
interface NodeMessage {
  node_id: string;
  type: 'camera_snap' | 'camera_clip' | 'screen_record' |
        'location' | 'notification' | 'voice_audio';
  payload: {
    data?: string;      // Base64 编码数据
    mime_type?: string;
    metadata?: Record<string, any>;
  };
  timestamp: number;
}

// Gateway → 节点命令
interface GatewayCommand {
  type: 'start_recording' | 'stop_recording' | 'take_photo' |
        'get_location' | 'show_notification' | 'canvas_update';
  params?: Record<string, any>;
}
```

#### 实现路线

| 里程碑 | 功能 | 预估工作量 |
|--------|------|-----------|
| **M1: macOS 基础** | 菜单栏、WebSocket 连接 | 中型项目 |
| **M2: macOS 语音** | 语音唤醒、PTT 覆盖 | 中型项目 |
| **M3: iOS 基础** | Canvas、摄像头、通信 | 大型项目 |
| **M4: Android 基础** | Canvas、摄像头、通信 | 大型项目 |
| **M5: 跨平台优化** | 统一协议、性能优化 | 中型项目 |

---

### UI 功能优先级总结

| 功能 | 优先级 | 阶段 | 主要价值 |
|------|--------|------|----------|
| **WebChat** | P0 | 第一阶段 | 零门槛访问，最广泛用户覆盖 |
| **Canvas/A2UI** | P0 | 第一阶段 | 差异化体验，可视化交互 |
| **TTS 集成** | P1 | 第二阶段 | 无障碍支持，语音反馈 |
| **STT 集成** | P1 | 第二阶段 | 语音输入，便捷交互 |
| **语音唤醒** | P1 | 第二阶段 | 免手持体验，智能助手感 |
| **技能注册中心** | P2 | 第三阶段 | 生态增长，社区贡献 |
| **macOS 配套应用** | P2 | 第三阶段 | 桌面深度集成 |
| **iOS/Android 节点** | P2 | 第三阶段 | 移动端能力扩展 |

---

## 详细差距分析

### NullClaw 领域

| 类别 | NullClaw 优势 | 建议 |
|------|---------------|------|
| **提供商** | 8+ 提供商（OpenRouter、Gemini、Ollama、CLI） | 保持领先，添加 OAuth |
| **渠道** | 14 个渠道，专注中国市场 | 文档化优势 |
| **记忆系统** | SQLite+FTS5、向量搜索、RAG 集成 | 保持领先 |
| **沙箱** | 4+ 后端，自动检测 | 保持领先 |
| **硬件** | I2C、SPI、外设 VTable | 扩展 IoT 用例 |
| **体积** | 678KB 二进制，<2ms 启动 | 保持最小占用 |
| **安全** | 加密密钥、审计追踪 | 文档化优势 |

### OpenClaw 领域

| 类别 | OpenClaw 优势 | 优先级 | 建议 |
|------|---------------|--------|------|
| **OAuth** | 订阅认证流程 | P0 | 第一阶段实现 |
| **WebChat** | 内置 Web 界面 | P0 | 第一阶段实现 |
| **Canvas** | A2UI 可视化工作空间 | P0 | 第一阶段实现 |
| **语音** | 语音唤醒、对话模式 | P1 | 第二阶段实现 |
| **Tailscale** | 原生集成 | P1 | 第二阶段实现 |
| **配套应用** | macOS/iOS/Android 应用 | P2 | 第三阶段考虑 |
| **注册中心** | ClawHub 技能发现 | P2 | 第三阶段实现 |

---

## 渠道路线图

### 当前状态（14 个渠道）
CLI、Telegram、Discord、Slack、IRC、Matrix、WhatsApp、iMessage、Lark（飞书）、DingTalk（钉钉）、QQ、LINE、Email、MaixCam

### 计划新增

| 渠道 | 阶段 | 工作量 | 说明 |
|------|------|--------|------|
| WebChat | 1 | 中 | 内置 WebSocket Web 界面 |
| Signal | 1 | 小 | signal-cli 集成 |
| Google Chat | 2 | 中 | 企业集成 |
| Teams | 2 | 中 | 企业集成 |

---

## 提供商路线图

### 当前状态（8+ 提供商）
Anthropic、OpenAI、OpenRouter、Gemini、Ollama、Compatible、Claude CLI、Codex CLI

### 计划新增

| 功能 | 阶段 | 工作量 | 说明 |
|------|------|--------|------|
| OAuth（Anthropic） | 1 | 中 | Claude Pro/Max 订阅 |
| OAuth（OpenAI） | 1 | 中 | ChatGPT Plus/Pro 订阅 |
| 配置轮换 | 2 | 小 | 自动模型切换 |

---

## 工具路线图

### 当前状态（35+ 工具）
文件操作、记忆、Web、Shell、硬件、Cron、Git、集成

### 计划新增

| 工具 | 阶段 | 工作量 | 说明 |
|------|------|--------|------|
| Canvas/A2UI | 1 | 大 | 可视化工作空间 |
| 摄像头拍照 | 1 | 中 | 摄像头捕获 |
| 屏幕录制 | 1 | 中 | 屏幕录制 |
| 位置服务 | 2 | 中 | GPS 服务 |
| 语音唤醒 | 2 | 大 | 常驻语音 |

---

## 架构决策

### 保持
- ✅ Zig 语言（性能、安全、零依赖）
- ✅ VTable 接口（可替换后端）
- ✅ 最小占用（<1MB）
- ✅ 硬件优先设计
- ✅ 中国市场渠道

### 新增
- 🆕 OAuth 认证流程
- 🆕 Web 界面
- 🆕 语音/音频能力
- 🆕 可视化工作空间（Canvas）
- 🆕 配套应用架构

### 避免
- ❌ 重量级运行时依赖
- ❌ JavaScript/Node.js 桥接
- ❌ 二进制文件膨胀
- ❌ 复杂配置

---

## 成功指标

### 第一阶段目标
- [ ] WebChat 功能正常，延迟 <10ms
- [ ] Anthropic/OpenAI OAuth 流程可用
- [ ] Canvas/A2UI 基本功能

### 第二阶段目标
- [ ] 语音唤醒响应 <500ms
- [ ] Tailscale 集成可用
- [ ] 新增 2+ 企业渠道

### 第三阶段目标
- [ ] 技能注册中心包含 10+ 技能
- [ ] macOS 配套应用发布
- [ ] 多智能体路由可用

### 第四阶段目标
- [ ] K8s 部署就绪
- [ ] 企业 SSO 集成
- [ ] 水平扩展验证

---

## 风险评估

| 风险 | 概率 | 影响 | 缓解措施 |
|------|------|------|----------|
| OAuth 复杂度 | 中 | 高 | 从一个提供商开始 |
| 语音延迟 | 中 | 中 | 使用 WebRTC 模式 |
| 配套应用工作量 | 高 | 中 | 考虑跨平台（Flutter） |
| Canvas 复杂度 | 中 | 高 | 从基础 A2UI 开始 |

---

## WebAssembly (WASM) 集成规划

NullClaw 可以通过 WebAssembly 技术扩展其应用场景，实现跨平台部署和浏览器运行。

### Zig 到 WASM 编译

Zig 原生支持编译到 WebAssembly 目标：

```bash
# 编译为独立 WASM 模块
zig build-lib nullclaw.zig -target wasm32-freestanding -dynamic

# 编译为 WASI 应用（系统接口）
zig build-exe nullclaw.zig -target wasm32-wasi -O ReleaseSmall

# 优化后编译（去除调试信息）
zig build-exe nullclaw.zig -target wasm32-wasi -O ReleaseSmall -s STRIP_ALL=1
```

### WASM 目标架构

```
┌─────────────────────────────────────────────────────────────┐
│                   WASM 集成架构                              │
├─────────────────────────────────────────────────────────────┤
│  浏览器运行时                                                │
│  ├── Chrome/V8                                              │
│  ├── Firefox/SpiderMonkey                                   │
│  ├── Safari/JavaScriptCore                                  │
│  └── Edge/V8                                                │
├─────────────────────────────────────────────────────────────┤
│  边缘运行时                                                  │
│  ├── WasmEdge (推荐) - 边缘AI、K8s集成                       │
│  ├── Wasmer - 多语言SDK                                     │
│  ├── Wasmtime - Bytecode Alliance                           │
│  └── WAMR - Intel 微控制器运行时                            │
├─────────────────────────────────────────────────────────────┤
│  NullClaw WASM 模块                                          │
│  ├── 核心引擎 (wasm32-freestanding)                         │
│  ├── WASI 版本 (wasm32-wasi)                                │
│  ├── Provider 客户端 (HTTP via fetch)                       │
│  └── 记忆存储 (IndexedDB/OPFS)                              │
└─────────────────────────────────────────────────────────────┘
```

### WasmEdge 集成方案

[WasmEdge](https://wasmedge.org/) 是一个轻量级、高性能的 WebAssembly 运行时，特别适合边缘计算和 AI 场景。

#### 优势

| 特性 | 说明 |
|------|------|
| **边缘AI** | 支持 TensorFlow、PyTorch、ONNX 推理 |
| **K8s集成** | 作为容器运行时替代 Docker |
| **WASI 支持** | 完整的 WASI 系统接口 |
| **性能** | 接近原生的执行速度 |
| **资源占用** | 低内存、快速启动 |

#### 集成场景

```bash
# 在 WasmEdge 中运行 NullClaw
wasmedge --dir .:. nullclaw.wasm agent -m "Hello"

# 与 Kubernetes 集成
kubectl apply -f nullclaw-wasm-deployment.yaml
```

#### 边缘 AI 推理

```
┌─────────────────────────────────────────────────────────────┐
│                 WasmEdge 边缘 AI 架构                        │
├─────────────────────────────────────────────────────────────┤
│  NullClaw WASM 模块                                          │
│  ├── Agent 核心逻辑                                          │
│  ├── Provider 接口 (调用 WasmEdge AI 插件)                   │
│  └── 记忆管理                                                │
├─────────────────────────────────────────────────────────────┤
│  WasmEdge 插件                                               │
│  ├── wasmedge_tensorflowlite - TFLite 推理                  │
│  ├── wasmedge_onnx - ONNX 模型                              │
│  ├── wasmedge_process - 进程管理                            │
│  └── wasmedge_networking - 网络扩展                         │
├─────────────────────────────────────────────────────────────┤
│  本地模型                                                    │
│  ├── Qwen2.5-0.5B (量化)                                    │
│  ├── Whisper-Tiny (STT)                                     │
│  └── 唤醒词模型 (TinyML)                                    │
└─────────────────────────────────────────────────────────────┘
```

### shadcn/ui + WASM 集成

[shadcn/ui](https://ui.shadcn.com/) 是 2025 年最流行的 React 组件库（78k stars），可以与 NullClaw WASM 模块结合构建现代 Web 界面。

#### 技术栈组合

```
┌─────────────────────────────────────────────────────────────┐
│              shadcn/ui + WASM 技术栈                         │
├─────────────────────────────────────────────────────────────┤
│  前端 (React/TypeScript)                                    │
│  ├── shadcn/ui 组件库                                       │
│  ├── Tailwind CSS 样式                                      │
│  ├── React 18 并发渲染                                      │
│  └── 状态管理 (Zustand/Jotai)                               │
├─────────────────────────────────────────────────────────────┤
│  WASM 集成层                                                 │
│  ├── wasm-bindgen (Rust) 或 Zig WASM                       │
│  ├── Web Workers (后台处理)                                 │
│  ├── SharedArrayBuffer (多线程)                             │
│  └── IndexedDB/OPFS (本地存储)                              │
├─────────────────────────────────────────────────────────────┤
│  NullClaw WASM 核心                                          │
│  ├── Agent 处理逻辑                                         │
│  ├── Provider HTTP 调用                                     │
│  └── 记忆管理                                               │
└─────────────────────────────────────────────────────────────┘
```

#### WebChat 2.0 架构

```tsx
// 使用 shadcn/ui 构建的聊天界面
import { Button, Input, Card, ScrollArea } from "@/components/ui";

function NullClawChat() {
  const [messages, setMessages] = useState<Message[]>([]);
  const wasmModule = useWasmModule(); // 加载 NullClaw WASM

  const handleSend = async (text: string) => {
    // 调用 WASM 模块处理消息
    const response = await wasmModule.agent_chat(text);
    setMessages([...messages, { role: 'user', text }, response]);
  };

  return (
    <Card className="h-screen flex flex-col">
      <ScrollArea className="flex-1">
        {messages.map(msg => <MessageBubble {...msg} />)}
      </ScrollArea>
      <div className="p-4 border-t">
        <Input onSubmit={handleSend} placeholder="发送消息..." />
      </div>
    </Card>
  );
}
```

### WASM 版本功能矩阵

| 功能 | 浏览器 | WasmEdge | Wasmer | 说明 |
|------|--------|----------|--------|------|
| **Agent 核心** | ✅ | ✅ | ✅ | 完全支持 |
| **Provider HTTP** | ✅ fetch | ✅ socket | ✅ socket | 不同后端 |
| **本地存储** | IndexedDB | SQLite | SQLite | 存储适配 |
| **文件系统** | OPFS | WASI | WASI | 文件访问 |
| **AI 推理** | ❌ | ✅ TFLite | ❌ | WasmEdge 独有 |
| **多线程** | ✅ | ✅ | ✅ | Web Workers |
| **SIMD 加速** | ✅ | ✅ | ✅ | 性能优化 |

### 实现路线

| 里程碑 | 功能 | 预估工作量 |
|--------|------|-----------|
| **M1: 基础 WASM** | Zig → wasm32-wasi 编译 | 中 |
| **M2: 浏览器版本** | fetch API、IndexedDB | 中 |
| **M3: WasmEdge 集成** | AI 插件、边缘部署 | 大 |
| **M4: shadcn/ui WebChat** | React 界面、WASM 通信 | 中 |
| **M5: 性能优化** | SIMD、多线程 | 中 |

### 优先级建议

| 功能 | 优先级 | 阶段 | 价值 |
|------|--------|------|------|
| **WASM 核心编译** | P1 | 第二阶段 | 跨平台能力 |
| **shadcn/ui WebChat** | P1 | 第一阶段 | 现代化界面 |
| **WasmEdge 集成** | P2 | 第三阶段 | 边缘 AI 能力 |
| **浏览器版本** | P2 | 第二阶段 | 无需安装访问 |

---

## 嵌入式与低功耗特性规划

NullClaw 的核心优势之一是其轻量化设计（678KB 二进制，<2ms 启动）。本节详细规划如何利用这一优势，扩展嵌入式和边缘设备应用场景。

### 目标平台

| 平台 | CPU | 内存 | 存储 | 用例 |
|------|-----|------|------|------|
| **Raspberry Pi 5** | ARM Cortex-A76 | 4-8GB | 32GB+ | 边缘网关 |
| **LicheeRV-Nano** | RISC-V SG2002 | 256MB | 16MB | 超低成本节点 |
| **ESP32-S3** | Xtensa LX7 | 512KB SRAM | 8MB Flash | 微控制器 |
| **STM32H7** | ARM Cortex-M7 | 1MB SRAM | 2MB Flash | 工业控制 |
| **MaixCAM** | RISC-V K210 | 8MB | 16MB | AIoT 设备 |

### 本地 LLM 推理支持

NullClaw 可与轻量级本地推理引擎集成，在边缘设备上运行小型语言模型。

#### 支持的推理框架

| 框架 | 特点 | 适用场景 | 开源地址 |
|------|------|----------|----------|
| **llama.cpp** | 纯 C/C++，ARM64 优化好，内存占用低 | 嵌入式设备首选 | [github.com/ggerganov/llama.cpp](https://github.com/ggerganov/llama.cpp) |
| **Ollama** | 一键拉取运行，用户友好 | 快速原型开发 | [github.com/ollama/ollama](https://github.com/ollama/ollama) |
| **whisper.cpp** | Whisper C++ 移植，高效语音识别 | 本地 STT | [github.com/ggerganov/whisper.cpp](https://github.com/ggerganov/whisper.cpp) |

#### 推荐模型配置

| 模型 | 参数量 | 量化 | 内存需求 | 适用平台 |
|------|--------|------|----------|----------|
| **Qwen2.5-0.5B** | 0.5B | Q4_K_M | ~350MB | Pi 5, RISC-V |
| **DeepSeek-R1-1.5B** | 1.5B | Q5 | ~1.1GB | Pi 5 (4GB+) |
| **Phi-3-mini** | 3.8B | Q4 | ~2.3GB | Pi 5 (8GB) |
| **Whisper-Tiny** | 39M | int8 | ~40MB | 全平台 |

#### 实现架构

```
┌─────────────────────────────────────────────────────────────┐
│                   本地推理集成架构                           │
├─────────────────────────────────────────────────────────────┤
│  NullClaw Core (Zig)                                        │
│  ├── Provider VTable 接口                                   │
│  ├── Local Provider (新增)                                  │
│  │   ├── llama.cpp 绑定                                    │
│  │   ├── whisper.cpp 绑定                                  │
│  │   └── Ollama API 客户端                                 │
│  └── 配置：本地模型路径、量化级别、上下文长度               │
├─────────────────────────────────────────────────────────────┤
│  推理引擎层                                                  │
│  ├── llama.cpp (CPU/GPU/NPU)                               │
│  ├── whisper.cpp (CPU)                                     │
│  └── 可选: Ethos-U85 NPU 加速                              │
└─────────────────────────────────────────────────────────────┘
```

### TinyML 语音唤醒方案

针对资源受限的微控制器设备，TinyML 方案可实现超低功耗的常驻语音唤醒。

#### 技术选型

| 方案 | 内存需求 | 模型大小 | 延迟 | 开源参考 |
|------|----------|----------|------|----------|
| **TensorFlow Lite Micro** | 10-100KB | 18-50KB | <200ms | [tensorflow/lite-micro](https://github.com/tensorflow/tflite-micro) |
| **microWakeWord** | <50KB | ~20KB | <100ms | [microWakeWord](https://github.com/kahrendt/microWakeWord) |
| **Porcupine** | ~100KB | 自定义 | <50ms | [Picovoice/porcupine](https://github.com/Picovoice/porcupine) |
| **Vosk** | ~50MB | 20-100MB | <500ms | [alphacep/vosk-api](https://github.com/alphacep/vosk-api) |

#### 优化技术

- **8-bit 量化**：模型体积减少 4x，推理速度提升 2-4x
- **知识蒸馏**：教师-学生模型训练，保持精度
- **剪枝**：移除不必要权重，减少计算量
- **CMSIS-NN 加速**：ARM Cortex-M 优化库

#### 级联架构

```
┌─────────────────────────────────────────────────────────────┐
│                   语音唤醒级联架构                           │
├─────────────────────────────────────────────────────────────┤
│  第一级：TinyML 唤醒词检测 (MCU 端)                          │
│  ├── 模型: DS-CNN / TC-ResNet (26KB)                       │
│  ├── 功耗: <1mW 待机                                       │
│  └── 触发后 → 激活第二级                                    │
├─────────────────────────────────────────────────────────────┤
│  第二级：Whisper 语音识别 (主机/Gateway)                     │
│  ├── 模型: Whisper-Tiny/Base                               │
│  ├── 功耗: ~1-2W (激活时)                                  │
│  └── 输出: 文本 → Agent 处理                               │
└─────────────────────────────────────────────────────────────┘
```

### Zig GUI 框架研究

针对嵌入式和桌面端的原生 GUI 需求，以下是与 Zig 兼容的轻量级 GUI 方案。

#### 即时模式 GUI (Immediate Mode GUI)

| 框架 | 语言 | 依赖 | 特点 | 开源地址 |
|------|------|------|------|----------|
| **Nuklear** | ANSI C | 零依赖 | 单头文件，适合嵌入 | [Immediate-Mode-UI/Nuklear](https://github.com/Immediate-Mode-UI/Nuklear) |
| **Dear ImGui** | C++ | 最小依赖 | 功能丰富，社区活跃 | [ocornut/imgui](https://github.com/ocornut/imgui) |
| **cimgui** | C | 无 | ImGui 的 C 绑定，便于 Zig 集成 | [cimgui/cimgui](https://github.com/cimgui/cimgui) |

#### Nuklear 集成方案（推荐）

Nuklear 是最适合 Zig 嵌入式项目的 GUI 方案：

- **单头文件**：只需 `nuklear.h`，编译简单
- **零外部依赖**：不依赖任何第三方库
- **高度可定制**：渲染后端可插拔（OpenGL、Vulkan、Metal）
- **内存可控**：可预分配所有内存，无动态分配

```zig
// Zig 中使用 Nuklear 示例
const nk = @cImport({
    @cInclude("nuklear.h");
});

// 初始化上下文
var ctx: *nk.nk_context = nk.nk_init(...);
defer nk.nk_free(ctx);

// 主循环
while (running) {
    nk.nk_input_begin(ctx);
    // 处理输入...
    nk.nk_input_end(ctx);

    // 构建界面
    if (nk.nk_begin(ctx, "NullClaw", rect, 0)) {
        nk.nk_layout_row_static(ctx, 30, 80, 1);
        if (nk.nk_button_label(ctx, "发送") != 0) {
            // 处理按钮点击
        }
    }
    nk.nk_end(ctx);

    // 渲染
    nk.nk_clear(ctx);
}
```

#### 保留模式 GUI (Retained Mode GUI)

| 框架 | 语言 | 特点 | 开源地址 |
|------|------|------|----------|
| **LVGL** | C | 30+ 控件，MCU 优化，MIT 许可 | [lvgl/lvgl](https://github.com/lvgl/lvgl) |
| **GuiLite** | C++ | 4000 行代码，全平台 | [idea4good/GuiLite](https://github.com/idea4good/GuiLite) |

#### LVGL 集成方案

LVGL 是嵌入式 GUI 的首选方案，特别适合 STM32/ESP32 等微控制器：

- **最小需求**：32KB RAM、128KB Flash、帧缓冲
- **丰富控件**：30+ 内置控件（按钮、图表、列表、滑块等）
- **GPU 加速**：支持 DMA2D 硬件加速
- **设计工具**：SquareLine Studio 可视化设计器

```
硬件需求对比:
┌─────────────────────────────────────────────────────────────┐
│  配置级别      │ RAM      │ Flash    │ 显示分辨率 │ 帧率   │
├─────────────────────────────────────────────────────────────┤
│  最小配置      │ 32KB     │ 128KB    │ 240x240   │ 15fps  │
│  推荐配置      │ 64KB     │ 256KB    │ 320x240   │ 30fps  │
│  完整配置      │ 128KB+   │ 512KB+   │ 800x480   │ 60fps  │
└─────────────────────────────────────────────────────────────┘
```

#### Zig GUI 生态项目

| 项目 | 类型 | 说明 | 开源地址 |
|------|------|------|----------|
| **zig-gamedev** | 游戏引擎 | 包含 GUI 组件，wgpu/DX12 后端 | [zig-gamedev/zig-gamedev](https://github.com/zig-gamedev/zig-gamedev) |
| **mach** | 游戏引擎 | 图形工具包，跨平台 | [hexops/mach](https://github.com/hexops/mach) |
| **capy** | 原生 UI | 跨平台桌面 UI 库 | [capy-ui/capy](https://github.com/capy-ui/capy) |

### 嵌入式部署目标

| 阶段 | 目标 | 内存占用 | 启动时间 |
|------|------|----------|----------|
| **当前** | 678KB 二进制 | ~1MB RSS | <2ms |
| **目标 1** | 完整功能 + 本地推理 | ~200MB (含模型) | <5s |
| **目标 2** | 精简版 + TinyML | ~10MB | <500ms |
| **目标 3** | MCU 版本 | ~2MB Flash, 256KB RAM | <100ms |

### 嵌入式优先级

| 功能 | 优先级 | 嵌入式适配 | 说明 |
|------|--------|------------|------|
| **本地 LLM Provider** | P1 | llama.cpp 绑定 | 支持 Qwen2.5-0.5B 等小模型 |
| **TinyML 语音唤醒** | P1 | TFLite Micro 集成 | <100KB 模型 |
| **Nuklear GUI** | P2 | Zig 绑定 | 嵌入式原生界面 |
| **LVGL 集成** | P2 | C 绑定 | MCU 图形界面 |
| **低功耗模式** | P2 | 睡眠/唤醒策略 | 电池供电设备 |

---

## 结论

NullClaw 拥有坚实的架构基础和多领域的领先优势（提供商、渠道、记忆系统、安全）。本路线图专注于在面向用户的功能（WebChat、OAuth、Canvas、语音）上实现对齐，同时保持 NullClaw 的核心优势：最小占用和硬件集成。

**差异化定位：**
- **vs OpenClaw**：轻量化、嵌入式友好、中国市场
- **vs PicoClaw**：更丰富的功能、Zig 原生、更强的提供商支持

**下一步行动：**
1. 开始第一阶段，实现 WebChat
2. 研究 OAuth 流程需求
3. 设计 Canvas/A2UI 架构
4. 建立季度评审机制
5. 研究本地 LLM Provider 集成（llama.cpp）
6. 评估 TinyML 语音唤醒方案

---

## 附录：功能对比矩阵

### 渠道支持对比

| 渠道 | NullClaw | OpenClaw |
|------|----------|----------|
| CLI | ✅ | ✅ |
| Telegram | ✅ | ✅ |
| Discord | ✅ | ✅ |
| Slack | ✅ | ✅ |
| IRC | ✅ | ❌ |
| Matrix | ✅ | ✅ |
| WhatsApp | ✅ (Business API) | ✅ (Baileys) |
| iMessage | ✅ | ✅ |
| 飞书/Lark | ✅ | ❌ |
| 钉钉/DingTalk | ✅ | ❌ |
| QQ | ✅ | ❌ |
| LINE | ✅ | ❌ |
| Email | ✅ | ❌ |
| MaixCam | ✅ | ❌ |
| WebChat | ❌ | ✅ |
| Google Chat | ❌ | ✅ |
| Signal | ❌ | ✅ |
| Microsoft Teams | ❌ | ✅ |
| Zalo | ❌ | ✅ |

### 提供商支持对比

| 提供商 | NullClaw | OpenClaw |
|--------|----------|----------|
| Anthropic Claude | ✅ API | ✅ OAuth |
| OpenAI GPT | ✅ API | ✅ OAuth |
| OpenRouter | ✅ | ❌ |
| Google Gemini | ✅ | ❌ |
| Ollama | ✅ | ❌ |
| Claude CLI | ✅ | ❌ |
| Codex CLI | ✅ | ❌ |
| OpenAI 兼容 | ✅ | ✅ |

### 安全特性对比

| 特性 | NullClaw | OpenClaw |
|------|----------|----------|
| DM 配对 | ✅ 6位码 | ✅ 6位码 |
| 白名单 | ✅ | ✅ |
| 沙箱 | ✅ 多后端 | ✅ Docker |
| 加密密钥 | ✅ ChaCha20-Poly1305 | ❌ |
| 审计追踪 | ✅ | ❌ |
| 安全策略 | ✅ | ❌ |
| Tailscale | ✅ | ✅ |

---

## 参考资源

### 开源项目

| 项目 | Stars | 说明 | 链接 |
|-------|-------|------|------|
| **Open WebUI** | 104k | LLM Web UI 参考实现 | [open-webui/open-webui](https://github.com/open-webui/open-webui) |
| **Dify** | 109k | LLM 应用开发平台 | [langgenius/dify](https://github.com/langgenius/dify) |
| **LobeChat** | 60k+ | Next.js 聊天 UI | [lobehub/lobe-chat](https://github.com/lobehub/lobe-chat) |
| **shadcn/ui** | 78k+ | 现代化 React 组件库 | [shadcn-ui/ui](https://github.com/shadcn-ui/ui) |
| **Open Canvas** | - | LangChain 官方 Canvas | [langchain-ai/open-canvas](https://github.com/langchain-ai/open-canvas) |
| **AionUi** | 15.2k | AI 助手桌面应用 | [aion-ui/aion-ui](https://github.com/aion-ui/aion-ui) |
| **UI-TARS Desktop** | - | 字节开源桌面 Agent | [bytedance/UI-TARS](https://github.com/bytedance/UI-TARS) |
| **llama.cpp** | 70k+ | 本地 LLM 推理 | [ggerganov/llama.cpp](https://github.com/ggerganov/llama.cpp) |
| **whisper.cpp** | 35k+ | 本地 STT | [ggerganov/whisper.cpp](https://github.com/ggerganov/whisper.cpp) |
| **Chatterbox TTS** | - | 开源 TTS（匹敌 ElevenLabs） | [resemble-ai/chatterbox](https://github.com/resemble-ai/chatterbox) |
| **WasmEdge** | 8k+ | 边缘 WASM 运行时 | [WasmEdge/WasmEdge](https://github.com/WasmEdge/WasmEdge) |
| **LVGL** | 20k+ | 嵌入式 GUI | [lvgl/lvgl](https://github.com/lvgl/lvgl) |
| **Nuklear** | 9k+ | 即时模式 GUI | [Immediate-Mode-UI/Nuklear](https://github.com/Immediate-Mode-UI/Nuklear) |
| **Dear ImGui** | 60k+ | 即时模式 GUI | [ocornut/imgui](https://github.com/ocornut/imgui) |
| **Vosk API** | 8k+ | 离线语音识别 | [alphacep/vosk-api](https://github.com/alphacep/vosk-api) |
| **Porcupine** | - | 跨平台语音唤醒 | [Picovoice/porcupine](https://github.com/Picovoice/porcupine) |
| **microWakeWord** | - | TensorFlow 低功耗唤醒 | [microWakeWord](https://github.com/kahrendt/microWakeWord) |
| **TensorFlow Lite Micro** | - | TinyML 框架 | [tensorflow/tflite-micro](https://github.com/tensorflow/tflite-micro) |

### Claw 家族对比

| 项目 | 语言 | 二进制大小 | 内存需求 | 特点 |
|------|------|-----------|----------|------|
| **NullClaw** | Zig | 678KB | ~1MB | 极致轻量、嵌入式友好 |
| **ZeroClaw** | Rust | ~3.4MB | <5MB | 性能优先、安全导向 |
| **OpenClaw** | TypeScript | ~28MB | >1GB | 功能完整、企业级 |
| **PicoClaw** | Go | ~8MB | <10MB | 边缘AI、低成本 |
| **Nanobot** | Python | ~4k行 | >100MB | 教育最小实现 |
| **Myclaw** | Go | ~2k行 | - | 轻量替代 |

### 硬件平台

| 平台 | 架构 | 说明 |
|------|------|------|
| **Raspberry Pi 5** | ARM | 边缘 AI 网关 |
| **LicheeRV-Nano** | RISC-V | 超低成本开发板 |
| **VisionFive 2** | RISC-V | RISC-V 单板计算机 |
| **ESP32-S3** | Xtensa | AI 增强微控制器 |
| **STM32H7** | ARM Cortex-M7 | 工业级 MCU |
| **MaixCAM** | RISC-V K210 | AIoT 设备 |

### 技术文档

- [TinyML: TensorFlow Lite 在 Arduino 和超低功耗微控制器上部署机器学习](https://www.oreilly.com/library/view/tinyml-ji-yu-tensorflow-lite-zai-arduino/9787111664222/)
- [LVGL 官方文档](https://docs.lvgl.io)
- [Nuklear 官方 Wiki](https://github.com/Immediate-Mode-UI/Nuklear/wiki)
- [Zig 语言指南](https://ziglang.org/documentation/)

---

*文档版本：2026-02-22 (v4 - WASM & UI 增强版)*
