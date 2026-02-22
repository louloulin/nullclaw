# NullClaw 文档

[English Documentation](../en/README.md)

## 什么是 NullClaw？

NullClaw 是最小的完全自主 AI 助手基础设施 —— 一个静态 Zig 二进制文件，可以运行在任何 5 美元的开发板上，毫秒级启动，只需要 libc。

**核心亮点：**
- **678 KB** 静态二进制文件
- **~1 MB** 峰值内存占用
- **<2 ms** Apple Silicon 启动时间
- **22+** 个 AI 模型提供商支持
- **13** 个消息通道
- **18+** 个内置工具

## 快速开始

初次使用 NullClaw？从这里开始：

1. [**简介**](./introduction.md) — 什么是 NullClaw，为什么选择它
2. [**快速入门**](./getting-started.md) — 安装和第一步

## 文档索引

### 核心概念

| 文档 | 描述 |
|------|------|
| [简介](./introduction.md) | 项目概述、核心特性和设计理念 |
| [快速入门](./getting-started.md) | 安装、快速启动和基本配置 |
| [架构](./architecture.md) | 系统架构、组件和数据流 |

### 配置与安全

| 文档 | 描述 |
|------|------|
| [配置](./configuration.md) | 完整的配置参考和示例 |
| [安全](./security.md) | 安全模型、沙箱机制和最佳实践 |

### 集成

| 文档 | 描述 |
|------|------|
| [提供商](./providers.md) | AI 提供商配置（OpenAI、Anthropic、Ollama 等） |
| [通道](./channels.md) | 消息通道设置（Telegram、Discord、Slack 等） |

### 高级功能

| 文档 | 描述 |
|------|------|
| [记忆](./memory.md) | 持久化记忆系统，支持 FTS5 和向量搜索 |
| [工具](./tools.md) | 内置工具和 CLI 命令参考 |

### 技术参考

| 文档 | 描述 |
|------|------|
| [API 参考](./api.md) | HTTP/WebSocket API、MCP 集成和错误处理 |
| 开发指南 | *待编写* — 构建、测试和贡献 |

## 阅读路径

### 用户

```
简介 → 快速入门 → 配置 → 提供商 → 通道
```

### 开发者

```
架构 → API 参考 → 开发指南 → 工具
```

### 安全审查员

```
安全 → 架构 → API 参考
```

## 语言切换

- [English](../en/README.md)
- **中文**（当前）

## 贡献

有关构建、测试和贡献 NullClaw 的信息，请参阅英文版 [Development](../en/development.md)。
