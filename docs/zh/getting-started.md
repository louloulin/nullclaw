# 快速开始

本指南将引导您完成 NullClaw 的安装、配置和首次运行。

## 前置要求

- **Zig 0.15.2+** — 从源代码构建所需
- **C 编译器** — GCC 或 Clang（用于 SQLite 编译）
- **libc** — 唯一的运行时依赖

### 安装 Zig

**macOS (Homebrew):**
```bash
brew install zig
```

**Linux (使用 zigup):**
```bash
curl -L https://ziglang.org/deps/zigup/zigup | sh
```

**Windows (scoop):**
```powershell
scoop install zig
```

**或直接从 [ziglang.org](https://ziglang.org/download/) 下载**

## 安装

### 从源代码构建

```bash
# 克隆仓库
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw

# 开发构建（编译更快）
zig build

# 发布构建（678 KB 二进制）
zig build -Doptimize=ReleaseSmall
```

二进制文件输出到 `zig-out/bin/nullclaw`。

### 全局安装（可选）

```bash
# macOS / Linux
sudo cp zig-out/bin/nullclaw /usr/local/bin/

# 或在 ~/.zshrc 或 ~/.bashrc 中添加到 PATH
export PATH="$PATH:/path/to/nullclaw/zig-out/bin"
```

### 验证安装

```bash
nullclaw --version
# 输出: nullclaw 2026.2.21

nullclaw --help
```

## 快速设置

最快速的入门方式是使用快速设置命令：

```bash
nullclaw onboard --api-key sk-or-v1-xxx --provider openrouter
```

这将在 `~/.nullclaw/config.json` 创建最小配置，包含：
- 为指定提供商配置的 API 密钥
- 所有设置的合理默认值
- 可立即使用的工作空间

### 支持的提供商

| 提供商 | 键名 | 获取 API 密钥 |
|--------|------|---------------|
| OpenRouter | `openrouter` | [openrouter.ai](https://openrouter.ai) |
| Anthropic | `anthropic` | [console.anthropic.com](https://console.anthropic.com) |
| OpenAI | `openai` | [platform.openai.com](https://platform.openai.com) |
| Google Gemini | `gemini` | [aistudio.google.com](https://aistudio.google.com) |
| Groq | `groq` | [console.groq.com](https://console.groq.com) |
| DeepSeek | `deepseek` | [platform.deepseek.com](https://platform.deepseek.com) |
| Ollama (本地) | `ollama` | 无需 API 密钥 |

## 交互式设置

如需更多配置控制，可使用交互式向导：

```bash
nullclaw onboard --interactive
```

向导将引导您完成：

1. **提供商选择** — 从支持的选项中选择 AI 提供商
2. **API 密钥** — 输入 API 密钥（或使用环境变量）
3. **模型选择** — 从可用模型中选择或输入自定义模型 ID
4. **代理配置** — 设置代理名称和个性
5. **记忆后端** — 选择 SQLite（推荐）或 Markdown
6. **通道设置** — 配置消息通道（可选）
7. **安全选项** — 配对、沙箱和工作空间范围
8. **工作空间脚手架** — 创建 MEMORY.md、PERSONA.md、RULES.md

### 环境变量

您可以通过环境变量预配置 API 密钥：

```bash
# 提供商专用环境变量
export OPENROUTER_API_KEY="sk-or-v1-xxx"
export ANTHROPIC_API_KEY="sk-ant-xxx"
export OPENAI_API_KEY="sk-xxx"
export GEMINI_API_KEY="xxx"
export GROQ_API_KEY="gsk_xxx"
export DEEPSEEK_API_KEY="sk-xxx"
```

NullClaw 会自动检测这些变量并在设置时作为默认值使用。

## 基本使用

### 单消息模式

发送单条消息并获取响应：

```bash
nullclaw agent -m "你好，NullClaw！"
```

### 交互模式

启动交互式聊天会话：

```bash
nullclaw agent
```

输入消息并按回车。使用 `Ctrl+C` 或输入 `exit` 退出。

### 指定模型

覆盖默认模型：

```bash
nullclaw agent -m "解释量子计算" --model anthropic/claude-opus-4
```

## 网关模式

启动 HTTP 网关以进行 Webhook 集成：

```bash
# 默认: 127.0.0.1:3000
nullclaw gateway

# 自定义端口
nullclaw gateway --port 8080

# 自定义主机（需要隧道或明确允许）
nullclaw gateway --host 0.0.0.0 --port 8080
```

### 配对

首次启动网关时，您会看到一个配对码：

```
Pairing code: 123456
```

交换为 Bearer 令牌：

```bash
curl -X POST http://127.0.0.1:3000/pair \
  -H "X-Pairing-Code: 123456"
```

使用令牌进行认证请求：

```bash
curl -X POST http://127.0.0.1:3000/webhook \
  -H "Authorization: Bearer <token>" \
  -H "Content-Type: application/json" \
  -d '{"message": "来自 webhook 的问候！"}'
```

## 守护进程模式

将 NullClaw 作为长期运行的自主代理运行：

```bash
nullclaw daemon
```

守护进程会：
- 监听配置的通道（Telegram、Discord 等）
- 执行 HEARTBEAT.md 中的定时任务
- 跨会话维护持久记忆

### 后台服务

安装为系统服务：

```bash
# 安装
nullclaw service install

# 启动
nullclaw service start

# 检查状态
nullclaw service status

# 停止
nullclaw service stop

# 卸载
nullclaw service uninstall
```

## 系统诊断

检查系统健康状态：

```bash
# 完整系统状态
nullclaw status

# 运行诊断
nullclaw doctor

# 通道健康检查
nullclaw channel doctor
```

## 配置文件

配置存储在 `~/.nullclaw/config.json`：

```json
{
  "default_provider": "openrouter",
  "default_temperature": 0.7,
  "models": {
    "providers": {
      "openrouter": { "api_key": "sk-or-..." }
    }
  },
  "agents": {
    "defaults": {
      "model": { "primary": "anthropic/claude-sonnet-4.5" }
    }
  },
  "memory": {
    "backend": "sqlite",
    "auto_save": true
  },
  "gateway": {
    "port": 3000,
    "require_pairing": true
  }
}
```

完整参考请参见 [配置指南](./configuration.md)。

## 工作空间结构

NullClaw 在 `~/.nullclaw/workspace/` 创建工作空间：

```
~/.nullclaw/
├── config.json        # 主配置
├── workspace/
│   ├── MEMORY.md      # 代理记忆（Markdown 格式）
│   ├── PERSONA.md     # 代理个性
│   ├── RULES.md       # 行为规则
│   └── skills/        # 自定义技能
├── data/
│   └── memory.db      # SQLite 记忆数据库
├── state/
│   └── models_cache.json
└── secrets/
    └── key            # 密钥加密密钥
```

## 运行测试

验证您的构建：

```bash
zig build test --summary all
```

全部 2,843 个测试应该通过。

## 故障排除

### 常见问题

**"zig: command not found"**
- 安装 Zig 或添加到 PATH

**"error: unable to find sqlite3"**
- 安装 SQLite 开发头文件：
  - Ubuntu/Debian: `sudo apt install libsqlite3-dev`
  - macOS: `brew install sqlite`
  - Fedora: `sudo dnf install sqlite-devel`

**"API key not configured"**
- 运行 `nullclaw onboard --api-key YOUR_KEY --provider PROVIDER`
- 或设置相应的环境变量

**网关出现 "Permission denied"**
- 网关默认绑定到 127.0.0.1
- 使用隧道（Tailscale、Cloudflare）进行外部访问

### 获取帮助

- 运行 `nullclaw doctor` 进行诊断
- 检查 `nullclaw status` 查看当前配置
- 访问 [GitHub Issues](https://github.com/nullclaw/nullclaw/issues) 报告问题

## 下一步

- [架构设计](./architecture.md) — 理解 vtable 接口系统
- [配置指南](./configuration.md) — 完整配置参考
- [模型提供商](./providers.md) — 支持的 AI 提供商和自定义端点
- [消息通道](./channels.md) — 设置 Telegram、Discord、Slack 等
- [工具系统](./tools.md) — 内置工具和创建自定义工具
