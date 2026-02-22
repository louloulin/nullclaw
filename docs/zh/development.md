# 开发指南

本指南介绍如何从源代码构建 NullClaw、设置开发环境、测试以及为项目做出贡献。

## 前置要求

### 必需

| 依赖项 | 版本 | 用途 |
|--------|------|------|
| **Zig** | 0.15.2 | 编译器和构建系统 |
| **libc** | 任意 | C 运行时（系统提供） |

### 可选

| 依赖项 | 用途 |
|--------|------|
| **SQLite3** | 作为依赖项包含；启用 FTS5 |
| **Docker** | 容器化运行时测试 |
| **strip** (macOS) | 二进制文件大小优化 |

## 构建

### 快速开始

```bash
# 克隆仓库
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw

# 开发构建（调试符号，约 2 MB）
zig build

# 生产构建（最小，678 KB）
zig build -Doptimize=ReleaseSmall

# 生产构建（最快，约 1.5 MB）
zig build -Doptimize=ReleaseFast

# 生产构建（安全，约 1 MB）
zig build -Doptimize=ReleaseSafe
```

### 构建输出

```bash
# 二进制文件位置
zig-out/bin/nullclaw

# 无需全局安装即可运行
zig-out/bin/nullclaw --version
zig-out/bin/nullclaw status
```

### 构建模式

| 模式 | 标志 | 二进制大小 | 速度 | 用途 |
|------|------|------------|------|------|
| Debug | (默认) | 约 2 MB | 慢 | 开发 |
| ReleaseSmall | `-Doptimize=ReleaseSmall` | 678 KB | 快 | 嵌入式/生产 |
| ReleaseFast | `-Doptimize=ReleaseFast` | 约 1.5 MB | 最快 | 性能测试 |
| ReleaseSafe | `-Doptimize=ReleaseSafe` | 约 1 MB | 快 | 生产（带安全检查） |

### 自定义版本

```bash
# 嵌入自定义版本字符串
zig build -Dversion=2026.3.1-custom
```

### 交叉编译

```bash
# Linux ARM64（用于 Termux、Raspberry Pi 等）
zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSmall

# 从 Linux/macOS 编译 Windows 版本
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall

# 从 macOS 编译 Linux 版本（静态 musl）
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSmall
```

### 构建系统

NullClaw 使用 Zig 内置的构建系统（`build.zig`）。主要特性：

- **SQLite3 依赖**：自动获取并编译，启用 FTS5
- **模块系统**：库模块（`nullclaw`）可被其他 Zig 项目导入
- **版本嵌入**：构建时版本字符串注入
- **构建后 strip**：macOS 二进制文件被 strip 以实现最小体积

## 测试

NullClaw 拥有覆盖所有子系统的 **2,843 个测试**。

### 运行所有测试

```bash
# 运行完整测试套件并显示摘要
zig build test --summary all

# 运行并显示详细输出
zig build test --verbose
```

### 运行特定测试

```bash
# 按测试名称模式过滤
zig build test --filter "memory"
zig build test --filter "provider"
zig build test --filter "channel"

# 运行特定模块的测试
zig build test --filter "sqlite"
zig build test --filter "sandbox"
```

### 测试类别

| 类别 | 覆盖范围 | 位置 |
|------|----------|------|
| **Providers** | API 格式、流式传输、错误处理 | `src/providers/*.zig` |
| **Memory** | 存储、召回、搜索、清理、快照 | `src/memory/*.zig` |
| **Tools** | 参数解析、执行、结果 | `src/tools/*.zig` |
| **Security** | 加密、沙箱、审计、配对 | `src/security/*.zig` |
| **Agent** | 轮次循环、压缩、工具调度 | `src/agent/*.zig` |
| **Channels** | 消息格式、发送/接收 | `src/channels/*.zig` |
| **Gateway** | HTTP 端点、速率限制、WebSocket | `src/gateway.zig`、`src/websocket.zig` |
| **Config** | 解析、验证、默认值 | `src/config*.zig` |

### 测试模式

每个模块都包含使用 Zig `test` 块的内联测试：

```zig
test "memory store and recall" {
    const allocator = testing.allocator;
    var mem = try SQLiteMemory.init(allocator, ":memory:");
    defer mem.deinit();

    try mem.store("key1", "content here", null);
    const results = try mem.recall("content", 5);
    try testing.expect(results.len > 0);
}
```

## 项目结构

```
nullclaw/
├── build.zig              # 构建配置
├── src/
│   ├── main.zig           # CLI 入口点，参数解析
│   ├── root.zig           # 模块层次结构（公共 API）
│   ├── config.zig         # 配置加载器 + 30 个子结构
│   ├── config_types.zig   # 配置类型定义
│   ├── config_parse.zig   # JSON 解析工具
│   │
│   ├── agent.zig          # Agent 核心
│   ├── agent/
│   │   ├── cli.zig        # REPL 和 CLI 接口
│   │   ├── compaction.zig # 上下文窗口管理
│   │   ├── dispatcher.zig # 工具调用路由
│   │   ├── memory_loader.zig
│   │   ├── prompt.zig     # 系统提示构建
│   │   └── root.zig       # Agent 结构，轮次循环
│   │
│   ├── providers/         # AI 提供商实现
│   │   ├── root.zig       # Provider 接口
│   │   ├── factory.zig    # Provider 创建
│   │   ├── openai.zig
│   │   ├── anthropic.zig
│   │   ├── gemini.zig
│   │   ├── ollama.zig
│   │   └── ...            # 22+ 提供商
│   │
│   ├── memory/            # 存储后端
│   │   ├── root.zig       # Memory 接口
│   │   ├── sqlite.zig     # SQLite + FTS5 + 向量
│   │   ├── markdown.zig   # MEMORY.md 后端
│   │   ├── embeddings.zig # 嵌入提供商
│   │   ├── vector.zig     # 余弦相似度
│   │   ├── hygiene.zig    # 内存清理
│   │   └── snapshot.zig   # 导出/导入
│   │
│   ├── channels/          # 消息平台
│   │   ├── root.zig       # Channel 接口
│   │   ├── dispatch.zig   # Channel 路由
│   │   ├── telegram.zig
│   │   ├── discord.zig
│   │   ├── slack.zig
│   │   └── ...            # 13 个频道
│   │
│   ├── tools/             # 工具实现
│   │   ├── root.zig       # Tool 接口
│   │   └── ...            # 18+ 工具
│   │
│   ├── security/          # 安全子系统
│   │   ├── root.zig
│   │   ├── sandbox.zig    # 沙箱接口
│   │   ├── landlock.zig   # Linux LSM
│   │   ├── firejail.zig
│   │   ├── bubblewrap.zig
│   │   ├── docker.zig
│   │   ├── secrets.zig    # ChaCha20-Poly1305
│   │   ├── audit.zig
│   │   └── pairing.zig
│   │
│   ├── gateway.zig        # HTTP 服务器
│   ├── websocket.zig      # WebSocket 协议
│   ├── daemon.zig         # 后台运行时
│   ├── cron.zig           # 调度器
│   ├── health.zig         # 健康注册表
│   ├── tunnel.zig         # 隧道提供商
│   ├── peripherals.zig    # 硬件接口
│   ├── runtime.zig        # 运行时适配器
│   ├── mcp.zig            # Model Context Protocol
│   └── ...                # 更多模块
│
├── docs/
│   ├── en/                # 英文文档
│   └── zh/                # 中文文档
│
└── .github/
    ├── workflows/
    │   ├── ci.yml         # CI 管道
    │   └── release.yml    # 发布自动化
    └── ISSUE_TEMPLATE/
```

## 代码风格

### Zig 约定

遵循 [Zig 风格指南](https://ziglang.org/documentation/0.15.0/#Style-Guide)：

- **缩进**：4 个空格（无制表符）
- **行长度**：最多 100 个字符
- **命名**：
  - `snake_case` 用于函数、变量
  - `PascalCase` 用于类型
  - `camelCase` 用于方法（当封装 OOP 模式时）

### 项目模式

#### VTable 接口模式

所有主要子系统都使用 vtable 接口实现运行时多态：

```zig
pub const Provider = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        complete: *const fn (ptr: *anyopaque, allocator: Allocator, messages: []Message) anyerror!Completion,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn complete(self: Provider, allocator: Allocator, messages: []Message) !Completion {
        return self.vtable.complete(self.ptr, allocator, messages);
    }
};
```

#### 错误处理

使用 Zig 的错误联合模式：

```zig
pub fn store(self: Memory, key: []const u8, content: []const u8) !void {
    if (key.len == 0) return error.EmptyKey;
    // 实现
}
```

#### 分配器模式

所有分配都是显式的：

```zig
pub fn recall(self: Memory, allocator: Allocator, query: []const u8, limit: usize) ![]MemoryEntry {
    var results = std.ArrayList(MemoryEntry).init(allocator);
    // 填充结果
    return results.toOwnedSlice();
}
```

#### 测试模式

每个模块都包含内联测试：

```zig
test "provider complete returns valid response" {
    const allocator = testing.allocator;
    var provider = try TestProvider.init(allocator);
    defer provider.deinit();

    const messages = [_]Message{.{ .role = .user, .content = "Hello" }};
    const completion = try provider.complete(allocator, &messages);

    try testing.expect(completion.content.len > 0);
}
```

## 贡献指南

### 入门

1. Fork 仓库
2. 创建功能分支：`git checkout -b feature/my-feature`
3. 进行更改
4. 运行测试：`zig build test --summary all`
5. 构建发布版本：`zig build -Doptimize=ReleaseSmall`
6. 提交 Pull Request

### 扩展点

| 添加 | 位置 | 实现 |
|------|------|------|
| **新 Provider** | `src/providers/myprovider.zig` | 实现 `Provider` vtable，在 `factory.zig` 中注册 |
| **新 Channel** | `src/channels/mychannel.zig` | 实现 `Channel` vtable，在 `dispatch.zig` 中注册 |
| **新 Tool** | `src/tools/my_tool.zig` | 实现 `Tool` vtable，在 `root.zig` 中注册 |
| **新 Memory 后端** | `src/memory/mybackend.zig` | 实现 `Memory` vtable，在 `root.zig` 中注册 |
| **新 Sandbox** | `src/security/mysandbox.zig` | 实现 `Sandbox` vtable，在 `detect.zig` 中注册 |
| **新 Tunnel** | `src/tunnel.zig` | 添加到 `TunnelProvider` 枚举 |
| **新 Peripheral** | `src/peripherals.zig` | 实现 `Peripheral` vtable |

### Pull Request 指南

1. **每个 PR 一个逻辑更改**：保持更改聚焦
2. **需要测试**：所有新代码必须有测试
3. **文档**：更新面向用户的更改文档
4. **无破坏性更改**：保持向后兼容性
5. **本地运行 CI**：`zig build test --summary all`

### 提交消息格式

```
<type>: <description>

[可选正文]

[可选页脚]
```

**类型：**
- `feat`：新功能
- `fix`：错误修复
- `docs`：文档
- `refactor`：代码重构
- `test`：测试添加/更改
- `chore`：维护

**示例：**
```
feat: add support for Mistral provider

- Implement MistralProvider struct
- Add to provider factory
- Include streaming support
- Add tests for completion
```

## CI/CD

### 持续集成

CI 管道在每次推送和 Pull Request 时运行：

| 平台 | 目标 | 测试 | 构建 |
|------|------|------|------|
| Ubuntu | linux-x86_64 | 2,843 个测试 | ReleaseSmall |
| macOS | macos-aarch64 | 2,843 个测试 | ReleaseSmall |
| Windows | windows-x86_64 | 2,843 个测试 | ReleaseSmall |
| Linux ARM | linux-aarch64 | 仅交叉编译 | ReleaseSmall |

### 发布流程

发布由版本标签触发：

```bash
# 创建发布
git tag v2026.2.22
git push origin v2026.2.22
```

发布工作流程：
1. 为所有平台构建二进制文件
2. 创建带有二进制文件的 GitHub 发布
3. 构建并推送 Docker 镜像到 ghcr.io

### 发布产物

| 产物 | 平台 | 二进制 |
|------|------|--------|
| `nullclaw-linux-x86_64.bin` | Linux x64 | 静态 musl |
| `nullclaw-linux-aarch64.bin` | Linux ARM64 | 静态 musl |
| `nullclaw-macos-aarch64.bin` | macOS Apple Silicon | Universal |
| `nullclaw-windows-x86_64.exe` | Windows x64 | MinGW |

## Docker

### 构建 Docker 镜像

```bash
# 本地构建
docker build -t nullclaw:latest .

# 运行容器
docker run -it nullclaw:latest nullclaw --version
```

### 可用镜像

预构建镜像位于 `ghcr.io/nullclaw/nullclaw`：

```bash
docker pull ghcr.io/nullclaw/nullclaw:latest
docker pull ghcr.io/nullclaw/nullclaw:v2026.2.22
```

## 调试

### 调试构建

```bash
# 构建带调试符号的版本
zig build

# 使用调试器运行
lldb zig-out/bin/nullclaw
(gdb) run agent -m "test"
```

### 日志

```bash
# 启用调试日志（如果已配置）
RUST_LOG=debug zig-out/bin/nullclaw daemon

# 或使用 Zig 内置日志
zig build -Dlog-level=debug
```

### 内存调试

```bash
# 使用带安全检查的通用分配器
zig build -Doptimize=Debug

# GPA 将检测内存泄漏和双重释放
```

## 性能

### 性能分析

```bash
# 计时执行
/usr/bin/time -l zig-out/bin/nullclaw status

# 使用 instruments 分析（macOS）
instruments -t "Time Profiler" zig-out/bin/nullclaw agent -m "hello"
```

### 基准测试

```bash
# 构建最快变体
zig build -Doptimize=ReleaseFast

# 测量启动时间
time zig-out/bin/nullclaw --version

# 测量内存使用
/usr/bin/time -l zig-out/bin/nullclaw status 2>&1 | grep "maximum resident set size"
```

### 目标指标

| 指标 | 目标 | 实测 |
|------|------|------|
| 二进制大小 | < 700 KB | 678 KB |
| 启动时间 | < 10 ms | < 2 ms (M1) |
| 峰值 RSS | < 2 MB | 约 1 MB |
| 测试覆盖 | > 2,500 个测试 | 2,843 个测试 |

## 相关文档

- [架构](./architecture.md) — 系统设计和内部机制
- [配置](./configuration.md) — 配置参考
- [API](./api.md) — Gateway API 文档
- [工具](./tools.md) — 工具开发指南
