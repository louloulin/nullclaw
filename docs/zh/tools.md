# 工具

本文档涵盖所有 NullClaw CLI 命令及其用法。NullClaw 提供了全面的命令行界面，用于管理 AI 代理、频道、服务和系统操作。

## 概述

```
┌─────────────────────────────────────────────────────────────────┐
│                    nullclaw <命令> [选项]                        │
└─────────────────────────────────────────────────────────────────┘
                                │
    ┌───────────┬───────────┬───┴───┬───────────┬───────────────┐
    ▼           ▼           ▼       ▼           ▼               ▼
┌───────┐ ┌─────────┐ ┌─────────┐ ┌───────┐ ┌─────────┐ ┌───────────┐
│agent  │ │gateway  │ │ daemon  │ │service│ │ channel │ │   cron    │
│(REPL) │ │ (HTTP)  │ │(运行时) │ │(系统服务)│ │(消息应用)│ │(调度器)  │
└───────┘ └─────────┘ └─────────┘ └───────┘ └─────────┘ └───────────┘
    │           │           │           │           │           │
    └───────────┴───────────┴───────────┴───────────┴───────────┘
                                │
    ┌───────────┬───────────┬───┴───┬───────────┬───────────────┐
    ▼           ▼           ▼       ▼           ▼               ▼
┌───────┐ ┌─────────┐ ┌─────────┐ ┌───────┐ ┌─────────┐ ┌───────────┐
│onboard│ │ doctor  │ │  status │ │skills │ │ hardware│ │   auth    │
│(安装) │ │(诊断)   │ │(信息)   │ │(扩展) │ │ (IoT)   │ │  (OAuth)  │
└───────┘ └─────────┘ └─────────┘ └───────┘ └─────────┘ └───────────┘
```

## 全局命令

### `nullclaw version`

显示当前 NullClaw 版本。

```bash
nullclaw version
nullclaw --version
nullclaw -V
```

**输出：**
```
nullclaw 0.1.0
```

### `nullclaw help`

显示使用信息和可用命令。

```bash
nullclaw help
nullclaw --help
nullclaw -h
```

## 安装与配置

### `nullclaw onboard`

初始化 NullClaw 工作区和配置。这是安装后首先要运行的命令。

**用法：**
```bash
# 使用默认设置快速安装（推荐）
nullclaw onboard

# 使用指定选项快速安装
nullclaw onboard --api-key YOUR_API_KEY --provider anthropic --memory sqlite

# 交互式向导（引导式设置）
nullclaw onboard --interactive

# 仅配置频道
nullclaw onboard --channels-only
```

**选项：**
| 标志 | 描述 |
|------|------|
| `--api-key <key>` | 直接设置 API 密钥 |
| `--provider <name>` | 设置默认提供商（anthropic、openai、gemini、ollama 等） |
| `--memory <backend>` | 设置记忆后端（sqlite、markdown、lucid、none） |
| `--interactive` | 启动交互式配置向导 |
| `--channels-only` | 仅配置消息频道 |

**创建内容：**
- `~/.nullclaw/config.json` — 主配置文件
- `~/.nullclaw/workspace/` — 默认工作区目录
- `~/.nullclaw/workspace/memory.db` — SQLite 记忆数据库（如果使用 sqlite 后端）

### `nullclaw status`

显示当前系统状态，包括配置、提供商、频道和功能状态。

```bash
nullclaw status
```

**输出示例：**
```
nullclaw 状态

版本:        0.1.0
工作区:      /home/user/.nullclaw/workspace
配置:        /home/user/.nullclaw/config.json

提供商:      anthropic
模型:        claude-3.5-sonnet
温度:        0.7

记忆:        sqlite (自动保存: 开启)
心跳:        已启用
安全:        workspace_only=yes, max_actions/hr=100

频道:
  CLI:       总是
  Telegram:  已配置
  Discord:   未配置
```

### `nullclaw doctor`

运行全面的系统诊断，识别配置问题。

```bash
nullclaw doctor
```

**诊断类别：**
- **配置语义**：提供商有效性、温度范围、路由配置
- **工作区**：写入权限、磁盘空间、关键文件
- **守护进程状态**：运行时状态、过期心跳检测
- **环境**：git、curl、shell、主目录
- **沙箱**：安全策略可用性
- **Cron 状态**：调度器健康状态
- **频道**：连接状态

**输出示例：**
```
nullclaw 诊断 (增强版)

  [配置]
    [ok] 提供商 'anthropic' 有效
    [ok] 温度 0.7 在范围 [0.0, 2.0] 内
    [warn] 未配置频道

  [工作区]
    [ok] 目录可写
    [ok] 磁盘空间: 可用 127GB

  [环境]
    [ok] git 已找到: /usr/bin/git
    [ok] curl 已找到: /usr/bin/curl
```

## 代理命令

### `nullclaw agent`

以单消息或交互式 REPL 模式启动 AI 代理。

**用法：**
```bash
# 交互式 REPL 模式
nullclaw agent

# 单消息模式
nullclaw agent -m "解释架构"
nullclaw agent --message "你好，世界！"

# 使用指定会话
nullclaw agent -s my-session -m "继续我们的讨论"
```

**选项：**
| 标志 | 描述 |
|------|------|
| `-m, --message <text>` | 发送单条消息并退出 |
| `-s, --session <id>` | 用于对话连续性的会话标识符 |

**交互模式：**
```
nullclaw 代理 -- 交互模式
提供商: anthropic | 模型: claude-3.5-sonnet
流式输出: 已启用
输入消息 (Ctrl+D 或 'exit' 退出):

> 你好！
你好！今天我能帮你什么？

> 你能做什么？
我可以帮助你...
```

**退出命令：** `exit`、`quit`、`:q`、`/quit`、`/exit` 或 Ctrl+D

## 服务器命令

### `nullclaw gateway`

启动用于 API 访问的 HTTP/WebSocket 网关服务器。

**用法：**
```bash
# 使用配置默认值启动
nullclaw gateway

# 自定义端口和主机
nullclaw gateway --port 8080 --host 0.0.0.0
nullclaw gateway -p 8080
```

**选项：**
| 标志 | 描述 |
|------|------|
| `--port, -p <port>` | 网关端口（默认：从配置读取） |
| `--host <host>` | 绑定主机（默认：从配置读取） |

**端点：**
| 端点 | 描述 |
|------|------|
| `GET /health` | 健康检查 |
| `POST /chat` | 发送消息给代理 |
| `GET /ws` | WebSocket 连接 |

### `nullclaw daemon`

启动长期运行的运行时守护进程（网关 + 频道 + 心跳）。

**用法：**
```bash
nullclaw daemon
nullclaw daemon --port 3000 --host 127.0.0.1
```

守护进程包含：
- HTTP/WebSocket 网关
- 频道监听器（Telegram、Discord 等）
- 心跳监控
- Cron 调度器

### `nullclaw service`

将 NullClaw 管理为操作系统级服务（macOS 为 launchd，Linux 为 systemd）。

**用法：**
```bash
# 安装为用户服务
nullclaw service install

# 启动服务
nullclaw service start

# 检查服务状态
nullclaw service status

# 停止服务
nullclaw service stop

# 移除服务
nullclaw service uninstall
```

**创建的服务文件：**
- **macOS**: `~/Library/LaunchAgents/com.nullclaw.daemon.plist`
- **Linux**: `~/.config/systemd/user/nullclaw.service`

## 频道命令

### `nullclaw channel`

管理消息频道（Telegram、Discord、Slack 等）。

**用法：**
```bash
# 列出已配置的频道
nullclaw channel list

# 启动频道监听器
nullclaw channel start

# 运行健康检查
nullclaw channel doctor

# 添加频道指导
nullclaw channel add telegram
nullclaw channel add discord

# 移除频道指导
nullclaw channel remove telegram
```

**支持的频道：**
| 频道 | 配置键 | 功能 |
|------|--------|------|
| CLI | `cli` | 内置，始终可用 |
| Telegram | `telegram` | Bot API，语音转录 |
| Discord | `discord` | Bot Gateway |
| Slack | `slack` | App/Bot 集成 |
| Matrix | `matrix` | Homeserver 客户端 |
| WhatsApp | `whatsapp` | Web API |
| IRC | `irc` | IRC 协议 |
| Lark/飞书 | `lark` | 飞书/Lark 机器人 |
| 钉钉 | `dingtalk` | 钉钉机器人 |
| Webhook | `webhook` | HTTP 回调 |

## 调度器命令

### `nullclaw cron`

管理计划任务和 cron 作业。

**用法：**
```bash
# 列出所有计划任务
nullclaw cron list

# 添加周期性 cron 作业
nullclaw cron add "0 9 * * *" "echo '早上好！'"

# 添加一次性延迟任务
nullclaw cron once 30m "backup.sh"
nullclaw cron once 2h "notify.sh"
nullclaw cron once 1d "report.sh"

# 管理作业
nullclaw cron remove <job-id>
nullclaw cron pause <job-id>
nullclaw cron resume <job-id>
nullclaw cron run <job-id>

# 更新作业设置
nullclaw cron update <job-id> --expression "*/30 * * * *"
nullclaw cron update <job-id> --command "new_command.sh"
nullclaw cron update <job-id> --enable
nullclaw cron update <job-id> --disable

# 查看运行历史
nullclaw cron runs <job-id>
```

**`once` 的持续时间后缀：**
| 后缀 | 单位 | 示例 |
|------|------|------|
| `s` | 秒 | `30s` |
| `m` | 分钟 | `30m` |
| `h` | 小时 | `2h` |
| `d` | 天 | `1d` |
| `w` | 周 | `1w` |

**Cron 表达式格式：**
```
┌───────────── 分钟 (0 - 59)
│ ┌───────────── 小时 (0 - 23)
│ │ ┌───────────── 日期 (1 - 31)
│ │ │ ┌───────────── 月份 (1 - 12)
│ │ │ │ ┌───────────── 星期 (0 - 6) (周日 = 0)
│ │ │ │ │
* * * * *
```

## 技能命令

### `nullclaw skills`

管理已安装的技能（可扩展能力）。

**用法：**
```bash
# 列出已安装的技能
nullclaw skills list

# 从路径或 GitHub URL 安装
nullclaw skills install /path/to/skill
nullclaw skills install https://github.com/user/skill-name

# 移除技能
nullclaw skills remove <name>

# 显示技能详情
nullclaw skills info <name>
```

**技能结构：**
```
~/.nullclaw/workspace/skills/<skill-name>/
├── skill.json    # 清单（名称、版本、描述、作者）
└── SKILL.md      # 说明（可选）
```

**技能清单（skill.json）：**
```json
{
  "name": "docker",
  "version": "1.0.0",
  "description": "Docker 容器管理",
  "author": "nullclaw",
  "always": false,
  "requires_bins": ["docker"],
  "requires_env": []
}
```

## 硬件命令

### `nullclaw hardware`

发现和管理连接的硬件设备。

**用法：**
```bash
# 扫描硬件设备
nullclaw hardware scan

# 刷写固件（计划中）
nullclaw hardware flash firmware.bin --target esp32

# 监控设备（计划中）
nullclaw hardware monitor
```

**支持的开发板：**
- ESP32、ESP8266
- Arduino（Uno、Mega、Nano）
- Raspberry Pi Pico
- STM32 系列
- MaixCam

## 认证命令

### `nullclaw auth`

管理需要登录流程的提供商的 OAuth 认证。

**用法：**
```bash
# 通过设备码流程登录
nullclaw auth login openai-codex

# 从 Codex CLI 导入
nullclaw auth login openai-codex --import-codex

# 检查认证状态
nullclaw auth status openai-codex

# 移除存储的凭据
nullclaw auth logout openai-codex
```

**OAuth 流程（openai-codex）：**
1. 运行 `nullclaw auth login openai-codex`
2. 在浏览器中打开提供的 URL
3. 输入显示的代码
4. 授权应用程序
5. 凭据将被安全存储

**凭据存储：**
- **macOS**: Keychain
- **Linux**: Secret Service API（GNOME Keyring、KWallet）
- **Windows**: 凭据管理器

## 迁移命令

### `nullclaw migrate`

从其他代理运行时导入数据。

**用法：**
```bash
# 从 OpenClaw 迁移
nullclaw migrate openclaw

# 预览但不写入
nullclaw migrate openclaw --dry-run

# 指定源路径
nullclaw migrate openclaw --source /path/to/openclaw/workspace
```

**迁移导入：**
- 记忆条目
- 配置设置
- 对话历史（如适用）

## 模型命令

### `nullclaw models`

管理提供商模型目录。

**用法：**
```bash
# 列出可用模型
nullclaw models list

# 显示模型详情
nullclaw models info claude-3.5-sonnet

# 运行延迟基准测试
nullclaw models benchmark

# 刷新模型目录
nullclaw models refresh
```

## 命令参考表

| 命令 | 用途 | 前提条件 |
|------|------|----------|
| `onboard` | 初始安装 | 无 |
| `agent` | 交互式 AI | 配置存在 |
| `gateway` | HTTP 服务器 | 配置存在 |
| `daemon` | 完整运行时 | 配置存在 |
| `service` | 系统服务 | 配置存在 |
| `status` | 系统信息 | 配置存在 |
| `doctor` | 诊断 | 无 |
| `version` | 显示版本 | 无 |
| `help` | 显示帮助 | 无 |
| `channel` | 消息应用 | 配置存在 |
| `cron` | 任务调度 | 无 |
| `skills` | 技能管理 | 配置存在 |
| `hardware` | 设备发现 | 无 |
| `migrate` | 数据导入 | 配置存在 |
| `models` | 模型目录 | 无 |
| `auth` | OAuth 登录 | 无 |

## 环境变量

| 变量 | 描述 |
|------|------|
| `ANTHROPIC_API_KEY` | Anthropic API 密钥（后备） |
| `OPENAI_API_KEY` | OpenAI API 密钥（后备） |
| `GEMINI_API_KEY` | Google Gemini API 密钥（后备） |
| `OLLAMA_HOST` | Ollama 服务器 URL（默认：localhost） |
| `NULLCLAW_CONFIG` | 自定义配置路径 |

## 退出码

| 代码 | 含义 |
|------|------|
| 0 | 成功 |
| 1 | 一般错误 |
| 2 | 无效参数 |
| 3 | 配置错误 |
| 4 | 网络错误 |
| 5 | 认证错误 |

## 相关文档

- [配置](./configuration.md) — 配置文件参考
- [提供商](./providers.md) — AI 提供商设置
- [频道](./channels.md) — 消息频道配置
- [记忆系统](./memory.md) — 记忆后端配置
