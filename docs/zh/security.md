# 安全

本文档描述 NullClaw 的多层安全架构，旨在为自主 AI 操作提供纵深防御保护。

## 安全理念

NullClaw 实现了**纵深防御**方法，采用多个独立的安全层。每一层都可以独立运行，但共同提供全面的保护，防止意外误用和恶意利用。

### 核心原则

1. **默认安全**：除非明确禁用，否则启用所有安全功能
2. **故障安全**：安全故障默认拒绝，而非允许
3. **最小权限**：代理以最小必要权限运行
4. **可审计性**：所有安全相关事件都被记录和追踪

## 安全架构

```
┌─────────────────────────────────────────────────────────────────┐
│                         安全层级                                 │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 1 层：网关配对（令牌认证）                            │   │
│  │ • Bearer 令牌认证                                       │   │
│  │ • 一次性配对码                                          │   │
│  │ • 暴力破解保护（5 次尝试 → 5 分钟锁定）                 │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 2 层：自主性控制（行为策略）                         │   │
│  │ • read_only / supervised / full 自主级别                │   │
│  │ • 命令白名单                                            │   │
│  │ • 基于风险的审批门控                                    │   │
│  │ • 速率限制（每小时操作数）                              │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 3 层：命令过滤（输入验证）                           │   │
│  │ • 注入攻击防护                                          │   │
│  │ • 危险模式阻断                                          │   │
│  │ • 最大命令长度强制执行                                  │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 4 层：沙箱隔离（操作系统级隔离）                     │   │
│  │ • Landlock（Linux 原生）                                │   │
│  │ • Firejail（Linux 外部）                                │   │
│  │ • Bubblewrap（Linux 容器）                              │   │
│  │ • Docker（跨平台）                                      │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 5 层：密钥加密（数据保护）                           │   │
│  │ • ChaCha20-Poly1305 AEAD 加密                           │   │
│  │ • 每安装实例独立随机密钥                                │   │
│  │ • 静态数据自动加密                                      │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ 第 6 层：审计日志（可追溯性）                           │   │
│  │ • 结构化 JSON 事件日志                                  │   │
│  │ • 自动日志轮转                                          │   │
│  │ • 安全事件追踪                                          │   │
│  └─────────────────────────────────────────────────────────┘   │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

## 第 1 层：网关配对

HTTP 网关要求所有 API 请求进行基于令牌的认证。这可以防止对代理 HTTP 端点的未授权访问。

### 配对工作原理

1. **首次启动**：如果启用了 `require_pairing` 且不存在令牌，NullClaw 会生成一个 6 位配对码
2. **配对请求**：客户端将配对码发送到 `/pair` 端点
3. **令牌生成**：服务器生成一个 256 位 bearer 令牌（前缀为 `zc_`）
4. **令牌存储**：令牌以 SHA-256 哈希形式存储（永不明文保存）
5. **后续请求**：客户端包含 `Authorization: Bearer zc_...` 请求头

### 配置

```json
{
  "gateway": {
    "port": 3000,
    "host": "127.0.0.1",
    "require_pairing": true,
    "allow_public_bind": false,
    "pair_rate_limit_per_minute": 10,
    "webhook_rate_limit_per_minute": 60,
    "paired_tokens": []
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `require_pairing` | bool | `true` | 要求网关访问认证 |
| `allow_public_bind` | bool | `false` | 允许绑定到非本地地址 |
| `pair_rate_limit_per_minute` | u32 | `10` | 每分钟最大配对尝试次数 |
| `webhook_rate_limit_per_minute` | u32 | `60` | 每分钟最大 webhook 请求数 |
| `paired_tokens` | []string | `[]` | 预配置的 bearer 令牌（或其 SHA-256 哈希） |

### 安全特性

- **暴力破解保护**：5 次失败尝试 → 5 分钟锁定
- **常量时间比较**：防止对配对码的时序攻击
- **令牌哈希**：令牌以 SHA-256 哈希存储，永不明文
- **密码学随机性**：配对码和令牌使用安全随机生成

### 绑定安全

默认情况下，网关仅绑定到 `127.0.0.1`（本地主机）。要绑定到公共接口：

```json
{
  "gateway": {
    "host": "0.0.0.0",
    "allow_public_bind": true
  }
}
```

必须设置 `allow_public_bind` 标志以防止意外暴露。

## 第 2 层：自主性控制

自主性系统控制代理在无需人工批准的情况下可以执行的操作。

### 自主级别

| 级别 | 描述 | 使用场景 |
|------|------|----------|
| `read_only` | 只能观察，不能执行命令 | 监控、分析 |
| `supervised` | 执行允许的命令，有风险的操作需要批准 | 开发、测试 |
| `full` | 在策略边界内自主执行 | 生产环境、可信环境 |

### 配置

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "max_actions_per_hour": 20,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true,
    "allowed_commands": ["git", "npm", "cargo", "ls", "cat", "grep"],
    "allowed_paths": []
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `level` | string | `"supervised"` | 自主级别：`read_only`、`supervised` 或 `full` |
| `workspace_only` | bool | `true` | 将文件操作限制在工作区目录 |
| `max_actions_per_hour` | u32 | `20` | 自主操作的速率限制 |
| `require_approval_for_medium_risk` | bool | `true` | 中风险命令需要批准 |
| `block_high_risk_commands` | bool | `true` | 即使有批准也阻止高风险命令 |
| `allowed_commands` | []string | 见下文 | 可执行命令白名单 |
| `allowed_paths` | []string | `[]` | 代理可访问的其他目录 |

### 默认允许的命令

```json
["git", "npm", "cargo", "ls", "cat", "grep", "find", "echo", "pwd", "wc", "head", "tail"]
```

## 第 3 层：命令过滤

每个 shell 命令在执行前都会进行安全风险分析。

### 风险分类

| 风险级别 | 示例 | 默认行为 |
|----------|------|----------|
| **低** | `ls`、`cat`、`git status` | 无需批准即可执行 |
| **中** | `git commit`、`npm install`、`touch` | 需要批准（如果已配置） |
| **高** | `rm`、`sudo`、`curl`、`dd` | 默认阻止 |

### 高风险命令（默认始终阻止）

```
rm, mkfs, dd, shutdown, reboot, halt, poweroff, sudo, su, chown, chmod,
useradd, userdel, usermod, passwd, mount, umount, iptables, ufw,
firewall-cmd, curl, wget, nc, ncat, netcat, scp, ssh, ftp, telnet
```

### 注入攻击防护

NullClaw 阻止包含以下内容的命令：

| 模式 | 示例 | 原因 |
|------|------|------|
| 命令替换 | `` `whoami` ``、`$(cmd)` | 任意命令执行 |
| 环境变量扩展 | `${VAR}` | 绕过路径限制 |
| 进程替换 | `<(cmd)`、`>(cmd)` | 任意文件描述符访问 |
| 输出重定向 | `>`、`>>` | 任意文件写入 |
| 后台执行 | `cmd &` | 逃避超时控制 |
| Shell 链接（选择性） | `cmd; rm -rf /` | 隐藏破坏性命令 |
| Fork 炸弹 | `:(){ :|:& };:` | 资源耗尽 |

### 危险参数检测

某些命令允许执行，但会阻止危险参数：

| 命令 | 阻止的参数 | 原因 |
|------|------------|------|
| `find` | `-exec`、`-ok` | 任意命令执行 |
| `git` | `config`、`alias`、`-c` | 配置操作 |
| `tee` | （整个命令） | 绕过重定向限制 |

### 命令长度限制

超过 16KB 的命令会被直接拒绝（不会被截断），以防止缓冲区溢出攻击和"尾部绕过"利用，即恶意命令隐藏在分析限制之后。

## 第 4 层：沙箱隔离

沙箱为命令执行提供操作系统级隔离，限制潜在漏洞利用的影响范围。

### 可用的沙箱后端

| 后端 | 平台 | 描述 | 隔离级别 |
|------|------|------|----------|
| **Landlock** | Linux | 原生内核沙箱（5.13+） | 高 |
| **Firejail** | Linux | 外部沙箱程序 | 高 |
| **Bubblewrap** | Linux | 类容器隔离 | 高 |
| **Docker** | 跨平台 | 基于容器的隔离 | 非常高 |
| **None** | 所有 | 无额外隔离 | 仅应用级 |

### 自动检测优先级

在 Linux 上：`landlock` → `firejail` → `bubblewrap` → `docker` → `none`
在 macOS 上：`docker` → `none`

### 配置

```json
{
  "security": {
    "sandbox": {
      "enabled": null,
      "backend": "auto",
      "firejail_args": []
    }
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool? | `null` | 覆盖自动检测（null = 自动） |
| `backend` | string | `"auto"` | 沙箱后端：`auto`、`none`、`landlock`、`firejail`、`bubblewrap`、`docker` |
| `firejail_args` | []string | `[]` | 额外的 Firejail 参数 |

### 沙箱后端详情

#### Landlock（Linux 推荐）

- **要求**：Linux 内核 5.13+，`landlock_create_ruleset` 系统调用
- **隔离**：文件系统访问控制，默认无网络
- **性能**：开销极小（原生内核功能）
- **适用于**：生产环境 Linux 部署

#### Firejail

- **要求**：已安装 `firejail` 二进制文件
- **隔离**：命名空间、seccomp、capabilities
- **性能**：低开销
- **适用于**：预装 Firejail 的系统

#### Bubblewrap

- **要求**：已安装 `bwrap` 二进制文件
- **隔离**：用户命名空间、挂载命名空间
- **性能**：极低开销
- **适用于**：无需 Docker 的类容器隔离

#### Docker

- **要求**：Docker 已安装并运行
- **隔离**：完整容器隔离
- **性能**：中等开销
- **适用于**：跨平台一致性、最大隔离

### Docker 沙箱配置

```json
{
  "runtime": {
    "kind": "docker",
    "docker": {
      "image": "alpine:3.20",
      "network": "none",
      "memory_limit_mb": 512,
      "cpu_limit": 1.0,
      "read_only_rootfs": true,
      "mount_workspace": true
    }
  }
}
```

## 第 5 层：密钥加密

API 密钥和敏感配置值使用 ChaCha20-Poly1305 AEAD 加密进行静态加密。

### 工作原理

1. **密钥生成**：首次使用时，生成一个 256 位随机密钥
2. **密钥存储**：密钥以 0600 权限（仅所有者）存储在 `.secret_key` 中
3. **加密**：密钥存储时添加 `enc2:` 前缀
4. **解密**：读取密钥时自动解密

### 加密密钥格式

```
enc2:<hex(nonce || ciphertext || tag)>
```

- **Nonce**：12 字节（每次加密随机生成）
- **密文**：可变长度
- **Tag**：16 字节（认证）

### 配置

```json
{
  "secrets": {
    "encrypt": true
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `encrypt` | bool | `true` | 启用 API 密钥和密钥加密 |

### 安全属性

- **算法**：ChaCha20-Poly1305（认证加密）
- **密钥大小**：256 位
- **Nonce 大小**：96 位（随机，永不重复）
- **完整性**：Poly1305 认证标签防止篡改
- **密钥隔离**：每个安装实例有独立密钥

### 示例

```json
{
  "models": {
    "providers": [
      {
        "name": "openai",
        "api_key": "enc2:3a7f8c...encrypted_hex...",
        "base_url": null
      }
    ]
  }
}
```

明文 API 密钥在首次加载时自动加密。也可以提供预加密的值。

## 第 6 层：审计日志

所有安全相关事件以结构化 JSON 格式记录，用于可追溯性和取证。

### 审计事件类型

| 事件类型 | 描述 |
|----------|------|
| `command_execution` | Shell 命令执行 |
| `file_access` | 文件读/写操作 |
| `config_change` | 配置修改 |
| `auth_success` | 成功认证 |
| `auth_failure` | 认证失败尝试 |
| `policy_violation` | 安全策略违规 |
| `security_event` | 常规安全事件 |

### 事件结构

```json
{
  "timestamp_s": 1709600000,
  "event_id": 42,
  "event_type": "command_execution",
  "actor": {
    "channel": "cli",
    "user_id": "user123",
    "username": "alice"
  },
  "action": {
    "command": "git status",
    "risk_level": "low",
    "approved": false,
    "allowed": true
  },
  "result": {
    "success": true,
    "exit_code": 0,
    "duration_ms": 15
  },
  "security": {
    "policy_violation": false,
    "sandbox_backend": "landlock"
  }
}
```

### 配置

```json
{
  "security": {
    "audit": {
      "enabled": true,
      "log_file": null,
      "log_path": "audit.log",
      "retention_days": 90,
      "max_size_mb": 100,
      "sign_events": false
    }
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `enabled` | bool | `true` | 启用审计日志 |
| `log_file` | string? | `null` | 已弃用：使用 `log_path` |
| `log_path` | string | `"audit.log"` | 审计日志文件路径 |
| `retention_days` | u32 | `90` | 日志保留期 |
| `max_size_mb` | u32 | `100` | 轮转前最大日志大小 |
| `sign_events` | bool | `false` | 加密签名事件（未来功能） |

### 日志轮转

当日志超过 `max_size_mb` 时，自动进行轮转：

1. 现有的 `.N.log` 文件移动：`.9.log` → `.10.log` 等
2. 当前日志重命名为 `.1.log`
3. 创建新的空日志

最多保留 10 个轮转日志。

## 资源限制

除了以安全为重点的控制外，NullClaw 还强制执行资源限制以防止失控操作。

### 配置

```json
{
  "security": {
    "resources": {
      "max_memory_mb": 512,
      "max_cpu_percent": 80,
      "max_disk_mb": 1024,
      "max_cpu_time_seconds": 60,
      "max_subprocesses": 10,
      "memory_monitoring": true
    }
  }
}
```

| 选项 | 类型 | 默认值 | 描述 |
|------|------|--------|------|
| `max_memory_mb` | u32 | `512` | 每次操作最大内存使用量 |
| `max_cpu_percent` | u32 | `80` | 最大 CPU 百分比 |
| `max_disk_mb` | u32 | `1024` | 最大磁盘使用量 |
| `max_cpu_time_seconds` | u64 | `60` | 每个命令最大 CPU 时间 |
| `max_subprocesses` | u32 | `10` | 最大并发子进程数 |
| `memory_monitoring` | bool | `true` | 启用内存使用监控 |

## 最佳实践

### 开发环境

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true
  },
  "security": {
    "sandbox": {
      "backend": "none"
    }
  }
}
```

### 生产环境

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true
  },
  "security": {
    "sandbox": {
      "backend": "auto"
    },
    "audit": {
      "enabled": true
    }
  },
  "gateway": {
    "require_pairing": true,
    "allow_public_bind": false
  }
}
```

### 高安全环境

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "max_actions_per_hour": 10,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true
  },
  "security": {
    "sandbox": {
      "backend": "docker"
    },
    "audit": {
      "enabled": true,
      "retention_days": 365
    },
    "resources": {
      "max_memory_mb": 256,
      "max_cpu_time_seconds": 30
    }
  },
  "runtime": {
    "kind": "docker",
    "docker": {
      "read_only_rootfs": true,
      "network": "none"
    }
  }
}
```

## 安全检查清单

部署 NullClaw 前：

- [ ] 为网关访问启用 `require_pairing`
- [ ] 除非明确需要，否则将 `allow_public_bind` 设置为 `false`
- [ ] 生产环境使用 `supervised` 自主级别
- [ ] 配置适当的 `allowed_commands` 白名单
- [ ] 使用 `backend: "auto"` 或特定后端启用沙箱
- [ ] 启用审计日志
- [ ] 设置适当的资源限制
- [ ] 在不可信环境中使用 Docker 运行时以获得最大隔离
- [ ] 定期检查和轮换 `paired_tokens`
- [ ] 设置 `secrets.encrypt: true`（默认）

## 另见

- [配置指南](./configuration.md) - 完整配置参考
- [架构](./architecture.md) - 系统架构概述
- [快速开始](./getting-started.md) - 初始设置指南
