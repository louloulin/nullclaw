# 简介

## 什么是 NullClaw？

NullClaw 是最小的完全自主 AI 助手基础设施 —— 一个静态 Zig 二进制文件，可以运行在任何 5 美元的开发板上，毫秒级启动，只需要 libc。

**关键指标：**
- **678 KB** 静态二进制文件 —— 无运行时、无虚拟机、无框架开销
- **~1 MB** 峰值内存占用 —— 可在最便宜的 ARM 单板计算机和微控制器上舒适运行
- **<2 ms** Apple Silicon 启动时间，**<8 ms** 在 0.8 GHz 边缘核心上
- **2,843** 个测试用例，全面覆盖
- **22+** 个 AI 模型提供商支持
- **13** 个消息通道
- **18+** 个内置工具
- **零依赖**（除 libc + 可选的 SQLite）

## 为什么选择 NullClaw？

### 极致精简

NullClaw 编译成极小的静态二进制文件。没有分配器开销，没有垃圾回收，没有运行时。这使它非常适合：

- **边缘设备**：在 Raspberry Pi Zero、ESP32 或任何 5 美元的微控制器上运行
- **资源受限环境**：容器、嵌入式系统、物联网设备
- **快速部署**：单个二进制文件，无需安装依赖

### 安全设计

安全在每一层都得到强制执行：

| 层级 | 实现方式 |
|------|----------|
| **网关** | 默认绑定 `127.0.0.1`，没有隧道拒绝公共绑定 |
| **配对** | 需要 6 位一次性代码才能访问 API |
| **文件系统** | 工作空间范围限制，空字节注入阻止，符号链接逃逸检测 |
| **沙箱** | 自动检测最佳后端：Landlock、Firejail、Bubblewrap 或 Docker |
| **密钥** | API 密钥使用 ChaCha20-Poly1305 加密 |
| **审计** | 签名事件跟踪，可配置保留期限 |

### 完全可替换

每个核心系统都使用 vtable 接口 —— 通过配置更改即可切换实现，无需修改代码：

| 子系统 | 内置支持 |
|--------|----------|
| **提供商** | OpenRouter、Anthropic、OpenAI、Ollama、Groq、Mistral、xAI、DeepSeek 等 14+ 个 |
| **通道** | CLI、Telegram、Discord、Slack、iMessage、Matrix、WhatsApp、IRC 等 |
| **记忆** | SQLite 混合 FTS5 + 向量搜索 |
| **工具** | Shell、文件操作、浏览器、HTTP、硬件等 |
| **沙箱** | Landlock、Firejail、Bubblewrap、Docker |
| **隧道** | Cloudflare、Tailscale、ngrok、自定义 |

### 无锁定

- OpenAI 兼容的提供商支持
- 可插拔的自定义端点
- OpenClaw 兼容的配置格式
- 标准的 SQLite 用于记忆存储

## 性能对比

| 指标 | OpenClaw | NanoBot | PicoClaw | ZeroClaw | **NullClaw** |
|------|----------|---------|----------|----------|--------------|
| **语言** | TypeScript | Python | Go | Rust | **Zig** |
| **内存** | > 1 GB | > 100 MB | < 10 MB | < 5 MB | **~1 MB** |
| **启动 (0.8 GHz)** | > 500 s | > 30 s | < 1 s | < 10 ms | **< 8 ms** |
| **二进制大小** | ~28 MB | N/A | ~8 MB | 3.4 MB | **678 KB** |
| **测试数** | — | — | — | 1,017 | **2,843** |
| **硬件成本** | $599 | ~$50 | ~$10 | ~$10 | **~$5** |

## 设计理念

NullClaw 体现三个核心原则：

1. **零开销**：无运行时膨胀，无不必要的抽象
2. **零妥协**：尽管占用极小，但功能完整
3. **100% 中立**：可替换任何组件，可部署到任何地方

## 使用场景

- **个人 AI 助手**：在廉价硬件上运行自己的私有 AI
- **边缘 AI 处理**：以最小资源在边缘部署 AI 能力
- **嵌入式系统**：将 AI 集成到物联网设备和微控制器
- **开发与测试**：快速本地 AI 代理用于开发工作流
- **安全环境**：有严格安全要求的隔离系统

## 快速示例

```bash
# 构建 (678 KB 二进制)
zig build -Doptimize=ReleaseSmall

# 快速设置
nullclaw onboard --api-key sk-... --provider openrouter

# 开始对话
nullclaw agent -m "你好，NullClaw！"

# 或交互模式
nullclaw agent
```

## 下一步

- [快速开始](./getting-started.md) —— 安装和基本使用
- [架构设计](./architecture.md) —— 理解 vtable 接口
- [配置指南](./configuration.md) —— 完整配置参考
- [模型提供商](./providers.md) —— 支持的 AI 提供商和自定义端点
