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
| WebChat 渠道 | 中 | 高 | 内置 Web 界面，支持浏览器访问 |
| OAuth 认证流程 | 中 | 高 | Anthropic/OpenAI 订阅认证 |
| Canvas/A2UI | 大 | 高 | AI 驱动的可视化工作空间 |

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

## 结论

NullClaw 拥有坚实的架构基础和多领域的领先优势（提供商、渠道、记忆系统、安全）。本路线图专注于在面向用户的功能（WebChat、OAuth、Canvas、语音）上实现对齐，同时保持 NullClaw 的核心优势：最小占用和硬件集成。

**下一步行动：**
1. 开始第一阶段，实现 WebChat
2. 研究 OAuth 流程需求
3. 设计 Canvas/A2UI 架构
4. 建立季度评审机制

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

*文档版本：2026-02-22 (v2 - UI 功能增强版)*
