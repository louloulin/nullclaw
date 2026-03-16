# NullClaw vs OpenClaw/Claude Agent SDK 差距分析与改进计划 v1.11

**日期**: 2026-03-16
**版本**: v1.11 (2026-03-16 更新，Phase 3.6 审计日志已完成)
**状态**: Phase 1 & Phase 2 完成，Phase 3.1 Web UI、Phase 3.2 设备配对、Phase 3.3 健康监控、Phase 3.4 日志诊断、Phase 3.5 配置管理 UI、Phase 3.6 审计日志 已完成

---

## 📊 执行摘要

### 当前状态对比

| 维度 | OpenClaw | Claude Agent SDK | NullClaw | 差距评估 |
|------|----------|------------------|----------|----------|
| **代码规模** | ~565K TS 行 | N/A (SDK) | ~175K Zig 行 | ✅ NullClaw 精简 |
| **运行时内存** | >1GB (Node.js) | N/A | ~1MB | ✅ NullClaw 优势 |
| **二进制大小** | N/A (解释型) | N/A | ~678KB | ✅ NullClaw 优势 |
| **Agent SDK** | Pi Agent SDK | 自研完整框架 | ✅ 自研完整实现 | ✅ 已实现 |
| **渠道数量** | 13+ 内置 + 扩展 | N/A | 22 内置 | ✅ NullClaw 领先 |
| **提供商** | 22+ | 多模型支持 | 8 内置 | ⚠️ 需扩展 |
| **工具数量** | ~40 工具 | 内置 + MCP | 45 工具 | ✅ 基本满足 |
| **插件系统** | 完整插件架构 | MCP 协议 | ✅ 完整实现 | ✅ 已实现 |
| **多 Agent** | 完整编排系统 | Sub-agent 支持 | ✅ 完整编排 | ✅ 已实现 |
| **内存系统** | 长期记忆 | Memory Tool | 向量+FTS5 | ✅ 技术先进 |
| **MCP 支持** | 无 | ✅ 原生支持 | ✅ 已实现 | ✅ 已实现 |
| **Agent Skills** | 无 | ✅ 技能框架 | ✅ 已实现 | ✅ 已实现 |
| **事件驱动** | 钩子系统 | 事件循环 | ✅ 16类型钩子 | ✅ 已实现 |
| **沙盒系统** | 基础沙盒 | 内置沙盒 | ✅ Landlock支持 | ✅ 已实现 |
| **网关架构** | 网关系统 | N/A | ✅ Zap+Tokamak | ✅ 已实现 |

### 核心差距识别

#### ✅ Phase 0 已完成 (P0+)
1. **MCP 集成**: ✅ 已实现 Model Context Protocol 客户端 (src/mcp.zig)
2. **Agent Skills**: ✅ 已实现技能框架和动态提示注入 (src/skills.zig, src/agent/prompt.zig)

#### ✅ Phase 1 已完成 (P0) - 2026-03-16
3. **Agent SDK 集成**: ✅ 已实现 Agent 注册表系统 (src/agent/registry.zig)
4. **路由系统**: ✅ 已实现绑定/路由系统 (src/agent/binding.zig)
5. **钩子系统**: ✅ 已实现 16 类型钩子框架 (src/hooks/)
6. **插件系统**: ✅ 已实现插件清单/注册表/加载器 (src/plugins/)
7. **网关架构**: ✅ 已实现 Zap+Tokamak 网关服务器 (src/gateway/)
8. **沙盒系统**: ✅ 已实现 Landlock 兼容沙盒 (src/sandbox/)
9. **上下文管理**: ✅ 已实现上下文守卫和 Token 计数器 (src/agent/context_guard.zig, src/agent/token_counter.zig)
10. **工具策略**: ✅ 已实现工具策略系统 (src/agent/tool_strategy.zig)

#### ✅ Phase 2 已完成 (P1) - 2026-03-16
11. **多 Agent 编排**: ✅ 已实现子 Agent 编排和批量执行 (src/subagent.zig, src/tools/spawn.zig)
12. **绑定系统**: ✅ 已实现完整绑定系统
13. **Agent 通信**: ✅ 已实现 inter-agent 消息传递 (src/agent/messaging.zig, src/tools/agent_message.zig)
14. **生命周期管理**: ✅ 已实现完整生命周期钩子 (src/agent/lifecycle.zig)
15. **流式统计**: ✅ 已实现流式统计监控 (src/agent/streaming_stats.zig)

#### ✅ Phase 3 已完成 (P2)
16. **Canvas Host**: Agent 可编辑 UI 功能待实现
17. **Web UI**: ✅ 已实现 (HTML 控制界面, /ui 端点, API 端点)
18. **设备配对**: ✅ 已实现 (10位数字配对码, /api/pair端点, Web UI集成)
19. **健康监控**: ✅ 已增强 (HTTP/内存/磁盘/CPU 监控，后台线程，Prometheus)
20. **日志诊断**: ✅ 已实现 (日志收集/查询/统计, /api/logs 端点)
21. **配置管理**: ✅ 已实现 (PUT /api/config 运行时更新, Web UI编辑)
22. **审计日志**: ✅ 已实现 (审计事件记录, JSON格式, 日志轮转)

---

## 🔍 OpenClaw 架构深度分析

### 1. Agent SDK 集成

#### 核心实现
OpenClaw 基于 **Pi Agent SDK** (`@mariozechner/pi-agent-core`) 构建其 Agent 能力:

```typescript
// src/agents/pi-embedded-runner/run.ts
export async function runEmbeddedPiAgent(
  params: RunEmbeddedPiAgentParams
): Promise<EmbeddedPiRunResult>
```

#### 关键特性

**1. 嵌入式运行时**
- Agent 作为嵌入式会话运行
- 支持流式响应
- 低延迟交互

**2. 系统提示覆盖**
```typescript
createSystemPromptOverride()
```
- 动态修改系统提示
- 上下文注入
- 工具能力描述

**3. 沙盒支持**
```typescript
buildEmbeddedSandboxInfo()
```
- 工作区隔离
- 文件系统访问限制
- 网络访问控制

**4. 历史压缩**
```typescript
compactEmbeddedPiSession()
```
- 智能压缩长对话
- 保留关键信息
- Token 优化

**5. 多轮工具调用**
- 自动迭代
- 错误恢复
- 结果验证

### 2. 工具/函数调用系统

#### 工具定义 (`src/agents/tools/`)

**基础工具类型**:
```typescript
export type AnyAgentTool = AgentTool<any, unknown>;

export type OpenClawPluginToolContext = {
  config?: OpenClawConfig;
  workspaceDir?: string;
  agentDir?: string;
  agentId?: string;
  sessionKey?: string;
  messageChannel?: string;
  agentAccountId?: string;
  sandboxed?: boolean;
};
```

#### 内置工具类别

**1. Bash 工具** (`bash-tools.ts`)
- Shell 命令执行
- PTY 交互
- 流式输出

**2. 渠道工具** (`channel-tools.ts`)
- 跨渠道消息发送
- 消息格式化
- 媒体处理

**3. OpenClaw 工具** (`openclaw-tools.ts`)
- 核心功能工具
- 配置管理
- 状态查询

**4. 子 Agent 工具** (`subagent-spawn.ts`)
- 多 Agent 协作
- 任务委托
- 结果聚合

**5. 文件操作工具**
- 读写文件
- 搜索文件
- 编辑文件

**6. 媒体处理工具**
- 图像处理
- 音频处理
- 视频处理

#### 工具策略

**策略管道** (`tool-policy-pipeline.ts`):
```typescript
export function createToolPolicyPipeline(
    policies: ToolPolicy[]
): ToolPolicy {
    // 多层权限检查
    // 1. 工具可见性检查
    // 2. 权限验证
    // 3. 沙盒限制
    // 4. 参数验证
}
```

**策略类型**:
- **工具显示策略** (`tool-display.ts`): 控制工具可见性
- **沙盒工具策略** (`sandbox-tool-policy.ts`): 沙盒环境工具限制
- **权限策略**: 细粒度权限控制

### 3. 内存与上下文管理

#### 会话管理

**会话存储** (`src/sessions/session-store.ts`):
```typescript
export class SessionStore {
    private sessions: Map<string, Session>;

    create(sessionKey: string): Session;
    get(sessionKey: string): Session | undefined;
    delete(sessionKey: string): void;
}
```

**会话键生成** (`src/sessions/session-key.ts`):
```typescript
export function createSessionKey(
    channel: string,
    accountId: string,
    peer?: string
): string;
```

#### 上下文窗口保护

```typescript
// src/agents/context-window-guard.ts
export const CONTEXT_WINDOW_HARD_MIN_TOKENS = 4096;
export const CONTEXT_WINDOW_WARN_BELOW_TOKENS = 8192;

export function evaluateContextWindowGuard(
    currentTokens: number,
    maxTokens: number
): GuardAction;
```

#### 历史管理

**DM 历史限制**:
```typescript
function getDmHistoryLimitFromSessionKey(
    sessionKey: string
): number;
```

**历史压缩**:
```typescript
async function compactEmbeddedPiSession(
    session: EmbeddedPiSession,
    options: CompactionOptions
): Promise<CompactionResult>;
```

### 4. 多 Agent 编排

#### 子 Agent 注册 (`src/agents/subagent-registry.ts`)

```typescript
export type SubagentRegistry = {
  subagents: Map<string, SubagentDefinition>;
  store: SubagentStore;
  announcer: SubagentAnnouncer;
};

export async function spawnSubagent(
  params: SpawnSubagentParams
): Promise<SubagentSpawnResult>;
```

#### Agent 路由 (`src/routing/resolve-route.ts`)

```typescript
export type ResolveAgentRouteInput = {
  cfg: OpenClawConfig;
  channel: string;
  accountId?: string | null;
  peer?: RoutePeer | null;
  guildId?: string | null;
  teamId?: string | null;
  memberRoleIds?: string[];
};

export type ResolvedAgentRoute = {
  agentId: string;
  channel: string;
  accountId: string;
  sessionKey: string;
  mainSessionKey: string;
  matchedBy: "binding.peer" | "binding.guild" | "default" | ...;
};
```

#### 绑定系统

**绑定类型**:
- **对等绑定**: 特定用户 → 特定 Agent
- **频道绑定**: 整个频道 → Agent
- **账户绑定**: 服务账户 → Agent
- **角色绑定**: Discord/Slack 角色 → Agent

**绑定配置**:
```typescript
type BindingConfig = {
  kind: "peer" | "channel" | "account" | "role";
  agentId: string;
  channel: string;
  criteria: BindingCriteria;
};
```

### 5. 事件处理与工作流

#### 钩子系统 (`src/hooks/types.ts`)

**钩子事件类型**:
```typescript
type PluginHookName =
  | "gateway:start" | "gateway:stop"
  | "session:start" | "session:end"
  | "message:received" | "message:sending" | "message:sent"
  | "agent:start" | "agent:end"
  | "tool:before" | "tool:after" | "tool:result:persist"
  | "compaction:before" | "compaction:after"
  | "llm:input" | "llm:output";
```

#### 钩子执行 (`src/plugins/hooks.ts`)

```typescript
export function createHookRunner(
  registry: PluginRegistry,
  options: HookRunnerOptions = {}
) {
  // 按优先级排序
  // 并行执行 fire-and-forget 钩子
  // 顺序执行带返回值的钩子
  // 错误处理与日志
}
```

### 6. 网关架构

#### 网关核心 (`src/gateway/server.impl.ts`)

```typescript
export type GatewayServerOptions = {
  bind?: "loopback" | "lan" | "tailnet" | "auto";
  host?: string;
  controlUiEnabled?: boolean;
  openAiChatCompletionsEnabled?: boolean;
  openResponsesEnabled?: boolean;
  auth?: GatewayAuthConfig;
  tailscale?: GatewayTailscaleConfig;
};

export async function startGatewayServer(
  options: GatewayServerOptions
): Promise<GatewayServer>;
```

#### 网关组件

**核心组件**:
- **WebSocket 服务器**: 客户端通信
- **HTTP 服务器**: Control UI、Canvas Host、API 端点
- **频道管理器** (`server-channels.ts`): 渠道生命周期
- **Agent 事件处理** (`server-chat.ts`): Agent 消息事件
- **节点注册表** (`node-registry.ts`): 远程节点管理
- **健康监控** (`channel-health-monitor.ts`): 频道健康检查

#### WebSocket 协议

**连接握手**:
```typescript
type ConnectRequest = {
  type: "req";
  id: string;
  method: "connect";
  params: {
    version: string;
    role?: "client" | "node";
    auth?: { token?: string };
    capabilities?: string[];
    device?: {
      id: string;
      name: string;
      os: string;
      arch: string;
    };
  };
};
```

**事件类型**:
- `agent`: Agent 执行进度/流式响应
- `chat`: 聊天消息事件
- `presence`: 在线状态变更
- `health`: 健康快照
- `tick`: 定期心跳
- `heartbeat`: 频道心跳
- `cron`: 定时任务触发

### 7. 插件系统

#### 插件清单 (`src/plugins/manifest.ts`)

```typescript
export type PluginManifest = {
  id: string;
  configSchema: Record<string, unknown>;
  kind?: PluginKind;
  channels?: string[];
  providers?: string[];
  skills?: string[];
  name?: string;
  description?: string;
  version?: string;
  uiHints?: Record<string, PluginConfigUiHint>;
};
```

#### 插件 API (`src/plugins/types.ts`)

**插件类型**:
```typescript
// 工厂函数
export type OpenClawPluginToolFactory = (
  ctx: OpenClawPluginToolContext
) => AnyAgentTool | AnyAgentTool[] | null | undefined;

// 网关方法
export type OpenClawPluginGatewayMethod = {
  method: string;
  handler: GatewayRequestHandler;
};

// 提供商认证
export type ProviderPlugin = {
  id: string;
  label: string;
  docsPath?: string;
  aliases?: string[];
  envVars?: string[];
  models?: ModelProviderConfig;
  auth: ProviderAuthMethod[];
  formatApiKey?: (cred: AuthProfileCredential) => string;
  refreshOAuth?: (cred: OAuthCredential) => Promise<OAuthCredential>;
};
```

#### 插件发现与加载

**加载顺序**:
1. 配置路径: `plugins.load.paths`
2. 工作区扩展: `<workspace>/.openclaw/extensions/`
3. 全局扩展: `~/.openclaw/extensions/`
4. 内置扩展: `extensions/` (需显式启用)

**运行时加载**:
- 使用 `jiti` 动态导入
- 配置验证不执行插件代码
- 基于 JSON Schema 验证

---

## 🤖 Claude Agent SDK 深度分析 (2026 更新)

### 1. 核心架构

Claude Agent SDK (2026) 是 Anthropic 推出的生产级 Agent 开发框架，采用 **事件驱动架构** 和 **Agentic Loop** 设计模式。

#### Agentic Loop ( Gather → Act → Verify )

**2026 最新特性**: 完整的 Agentic Loop 实现

```
┌─────────────────────────────────────────────────────────┐
│              Claude Agent SDK Core Loop (2026)          │
├─────────────────────────────────────────────────────────┤
│  1. Gather Context → Agentic Search + Memory Folders    │
│  2. Take Action    → Tools + Sub-agents + MCP + Code    │
│  3. Verify & Update→ Structured Notes + Compaction      │
└─────────────────────────────────────────────────────────┘
```

**三大核心阶段**:

1. **Collect Context (收集上下文)**
   - Agentic Search: 智能搜索策略
   - Semantic Search: 语义检索
   - Sub-agents: 并行子 Agent 搜索
   - Context Compaction: 上下文压缩

2. **Execute Operations (执行操作)**
   - Tools: 18+ 内置工具
   - Bash Commands: Shell 命令执行
   - Code Generation: 代码生成模式
   - MCP: Model Context Protocol 集成

3. **Verify Results (验证结果)**
   - Rules Definition: 规则定义
   - Visual Feedback: 视觉反馈
   - LLM as Judge: LLM 评判

#### 核心组件

| 组件 | 描述 | NullClaw 对比 |
|------|------|---------------|
| **Agent Skills** | 模块化任务包 (SKILL.md) | ✅ 已实现 |
| **MCP 集成** | Model Context Protocol 支持 | ✅ 已实现 |
| **Context Engineering** | 上下文工程优于提示工程 | ⚠️ 部分 |
| **Sub-agents** | 并行子 Agent 执行 | ⚠️ 简单实现 |
| **Memory Tool** | 文件化持久存储 | ✅ 已实现 |
| **Compaction** | 自动历史压缩 | ✅ 已实现 |

### 2. Agent Skills 框架

**Agent Skills** 是 Anthropic 2025年10月推出的核心功能，用于模块化、可复用的任务工作流。

#### Skill 结构

```yaml
# SKILL.md 示例
---
name: processing-pdfs
description: Extract and analyze PDF documents
tools:
  - read
  - bash
  - web_search
---

# 技能指令
When processing PDFs:
1. First check file size and type
2. Use appropriate extraction tool
3. Validate extracted content
4. Store results in structured format
```

#### Skill vs 普通工具对比

| 特性 | 普通工具 | Skill 工具 |
|------|----------|------------|
| 本质 | 直接执行器 | 提示注入 + 上下文修改 |
| Token 开销 | ~100 tokens | ~1,500+ tokens/轮 |
| 上下文 | 静态 | 动态 (每轮修改) |
| 适用场景 | 简单任务 | 复杂引导工作流 |
| 跨产品 | 否 | ✅ Claude.ai + Code + Platform |

### 3. MCP (Model Context Protocol) 集成

MCP 是 Anthropic 推动的开放标准，被称为 **"AI 集成的 USB-C"**。

#### MCP 核心概念

```
┌─────────────────────────────────────────────────────────┐
│                   MCP Architecture                      │
├─────────────────────────────────────────────────────────┤
│  MCP Client (Claude) ←→ MCP Server (External Tools)     │
├─────────────────────────────────────────────────────────┤
│  • Tools: 类型化操作 (GitHub, Slack, Drive...)          │
│  • Resources: 数据源 (数据库, API, 文件系统)            │
│  • Prompts: 可复用模板                                  │
├─────────────────────────────────────────────────────────┤
│  Transport: stdio (本地) / HTTP+SSE (远程)              │
│  Security: OAuth 2.1, TLS, 沙盒, 权限范围               │
└─────────────────────────────────────────────────────────┘
```

#### MCP Code Execution (2025-11-04 发布)

**革命性特性**: Agent 生成 Python 代码调用工具，而非传递 50+ 工具 schema。

```python
# Agent 生成的代码示例
# 无需在 prompt 中加载所有工具 schema

def analyze_repository():
    files = github.list_files("owner/repo")
    for file in files:
        if file.endswith('.py'):
            content = github.read_file(file)
            issues = code_analyzer.check(content)
            if issues:
                github.create_issue(title=f"Issues in {file}", body=issues)

analyze_repository()
```

**优势**:
- 支持 **100+ 工具** 而不膨胀上下文
- 复杂工作流 (循环、条件、错误处理)
- 代码可审查、可调试

### 4. 工具系统对比

#### Claude Agent SDK 内置工具

| 工具 | 描述 | 需权限 | NullClaw 对应 |
|------|------|--------|---------------|
| Agent | 运行子 Agent | 否 | `delegate` |
| Bash | 执行 shell | ✅ | `shell` |
| Edit | 精准文件编辑 | ✅ | `file_edit` |
| Read/Write | 文件操作 | 否/✅ | `file_read/write` |
| WebSearch | 网络搜索 | ✅ | `web_search` |
| MCP | 外部工具集成 | 可变 | ✅ 已实现 |

#### 2025-2026 新特性时间线

| 日期 | 特性 | 描述 |
|------|------|------|
| 2025-09-29 | Agent SDK | 生产级工具包 |
| 2025-10-16 | Agent Skills | 技能框架 |
| 2025-10-20 | 安全增强 | 文件系统/网络沙盒 |
| 2025-11-04 | MCP Code Execution | 代码生成工具调用 |
| 2025-Q4 | Memory Tool (Beta) | 文件化持久上下文 |
| 2025-Q4 | Context Editing | 自动工具调用清理 |
| **2026-01** | **Agentic Loops 完整实现** | **完整的三阶段循环系统** |
| **2026-01** | **多 Agent 并行编排** | **Explore/Plan/General Agent** |
| **2026-02** | **Microsoft Agent Framework 集成** | **统一多提供商抽象** |

### 1.5 多 Agent 编排 (2026 新增)

#### Claude Code 的三大子 Agent

**Explore Agent** (运行在 Haiku)
- **用途**: 快速代码库搜索和只读分析
- **触发**: 需要搜索代码、理解架构时
- **特点**: 快速、轻量、只读

**Plan Agent** (运行在 Sonnet)
- **用途**: 计划阶段的上下文收集
- **触发**: 需要制定实现计划时
- **特点**: 深度分析、规划能力

**General Agent** (运行在 Sonnet)
- **用途**: 处理复杂的多步骤任务
- **触发**: 需要探索和修改代码
- **特点**: 全功能、可执行任何操作

#### 子 Agent 约束
- **禁止递归生成**: 子 Agent 不能生成更多子 Agent
- **原因**: 防止无限嵌套、Token 成本爆炸、错误累积
- **架构原则**: 三层架构，最多三级深度

### 5. 与 NullClaw 的关键差距

#### ✅ 已完成 (Completed)

1. **MCP 支持** ✅ 已实现
   - Claude SDK: 原生 MCP 客户端
   - NullClaw: ✅ 已实现 (src/mcp.zig: stdio transport, JSON-RPC 2.0)
   - **状态**: MCP 客户端、工具桥接均已完成

2. **Agent Skills** ✅ 已实现
   - Claude SDK: 完整的技能框架
   - NullClaw: ✅ 已实现 (src/skills.zig, src/agent/prompt.zig)
   - **状态**: 技能加载、列表、动态提示注入均已完成

#### 🔴 Critical Gaps (关键差距)

3. **Code Execution 模式**
   - Claude SDK: 生成代码调用工具
   - NullClaw: 直接工具调用
   - **影响**: 工具数量受限，复杂工作流困难

#### 🟡 Important Gaps (重要差距)

4. **Context Engineering**
   - Claude SDK: 结构化笔记、智能压缩
   - NullClaw: 基础压缩实现
   - **差距**: 上下文管理精细度

5. **Sub-agent 编排**
   - Claude SDK: 并行子 Agent、结果聚合
   - NullClaw: 简单子 Agent
   - **差距**: 复杂任务分解能力

#### 🟢 Minor Gaps (次要差距)

6. **权限系统**
   - Claude SDK: 细粒度允许/拒绝列表
   - NullClaw: 基础安全策略
   - **差距**: 权限控制粒度

### 6. 改进建议 (基于 Claude SDK)

#### 短期 (1-2 月)

1. **MCP 客户端实现**
   ```zig
   // src/mcp/client.zig
   pub const McpClient = struct {
       transport: Transport,  // stdio or HTTP+SSE
       servers: std.StringHashMap(McpServer),

       pub fn connect(self: *Self, server_config: McpServerConfig) !void;
       pub fn listTools(self: *Self) []McpTool;
       pub fn callTool(self: *Self, tool_name: []const u8, args: json.Value) !json.Value;
   };
   ```

2. **Agent Skills 框架**
   ```zig
   // src/skills/manager.zig
   pub const SkillManager = struct {
       skills: std.StringHashMap(Skill),

       pub fn loadSkill(self: *Self, skill_path: []const u8) !void;
       pub fn injectSkillPrompt(self: *Self, skill_id: []const u8, context: *Context) !void;
   };
   ```

#### 中期 (3-6 月)

3. **代码执行模式**
   - 集成 Zig 脚本引擎或 Lua
   - 实现工具调用的代码生成

4. **增强上下文管理**
   - 结构化笔记系统
   - 智能上下文编辑

#### 长期 (6-12 月)

5. **完整 MCP 生态**
   - 内置 MCP 服务器
   - 社区 MCP 市场

---

## 🔬 NullClaw 当前架构分析

### 1. Agent 实现

#### 核心结构 (`src/agent/root.zig`)

```zig
pub const Agent = struct {
    allocator: std.mem.Allocator,
    provider: Provider,
    tools: []const Tool,
    tool_specs: []const ToolSpec,
    mem: ?Memory,
    observer: Observer,
    model_name: []const u8,
    temperature: f64,
    workspace_dir: []const u8,
    max_tool_iterations: u32,
    max_history_messages: u32,
    auto_save: bool,
    token_limit: u64 = 0,
    max_tokens: ?u32 = null,
    reasoning_effort: ?[]const u8 = null,
    message_timeout_secs: u64 = 0,
    compaction_keep_recent: u32 = 10,
    compaction_max_summary_chars: u32 = 2000,
    compaction_max_source_chars: u32 = 8000,

    /// 可选的安全策略
    policy: ?*const SecurityPolicy = null,

    /// 流式回调
    stream_callback: ?providers.StreamCallback = null,
    stream_ctx: ?*anyopaque = null,

    /// 对话历史
    history: std.ArrayListUnmanaged(OwnedMessage) = .empty,

    /// Token 统计
    total_tokens: u64 = 0,

    /// 系统提示状态
    has_system_prompt: bool = false,

    /// 压缩状态
    last_turn_compacted: bool = false,
    context_was_compacted: bool = false,
};
```

#### 已有功能

**✅ 已实现**:
- 基础 turn 循环
- 工具调用分发 (`dispatcher.zig`)
- 历史管理
- 历史压缩 (`compaction.zig`)
- 系统提示 (`prompt.zig`)
- 内存加载 (`memory_loader.zig`)
- 流式响应支持

**❌ 缺失**:
- Agent 状态机
- 错误恢复策略
- 工具编排优化
- 动态提示注入

### 2. 工具系统

#### 工具统计

```
总工具数: 45
文件数: 45
```

#### 工具分类

**文件操作** (9):
- file_read, file_write, file_append, file_edit
- path_security

**Shell/进程** (5):
- shell, spawn, git

**网络** (3):
- web_search, web_fetch, http_request

**硬件** (7):
- hardware_info, hardware_memory
- camera, screenshot, screen_record
- spi, i2c

**语音** (5):
- whisper, tts, wake_word, talk_mode
- browser_open

**内存** (3):
- memory_store, memory_recall, memory_forget

**调度** (4):
- cron_add, cron_remove, cron_update, cron_run, cron_runs

**其他** (9):
- delegate, image, composio, location
- message, pushover, tailscale, schedule, schema

#### 工具接口

```zig
// src/tools/root.zig
pub const Tool = struct {
    name: []const u8,
    description: []const u8,
    parameters: Schema,
    execute: *const fn (ctx: *Context) anyerror!Result,
};
```

**现状**: ✅ 基础接口完善,⚠️ 缺少策略系统

### 3. 渠道系统

#### 渠道统计

```
总渠道数: 22
```

#### 渠道列表

**主流渠道** (13):
- telegram, discord, slack, whatsapp, signal
- irc, matrix, line, qq, webchat

**企业渠道** (4):
- teams, dingtalk, lark, google_chat

**特殊渠道** (5):
- email, gmail, imessage, onebot, maixcam

#### 渠道接口

```zig
// src/channels/root.zig
pub const Channel = struct {
    vtable: *const VTable,

    pub const VTable = struct {
        deinit: *const fn (channel: *Channel) void,
        start: *const fn (channel: *Channel) anyerror!void,
        stop: *const fn (channel: *Channel) anyerror!void,
        send: *const fn (channel: *Channel, msg: Message) anyerror!void,
    };
};
```

**现状**: ✅ Vtable 接口完善,✅ 22 个内置渠道

### 4. 提供商系统

#### 提供商列表

**主流提供商** (8):
- anthropic, openai, gemini, ollama
- openrouter, compatible, reliable, router

**CLI 工具** (3):
- claude_cli, codex_cli, openai_codex

**工具** (3):
- scrub, api_key, factory, helpers, sse

#### 支持特性

**✅ 已实现**:
- 流式响应
- 多模态 (图像)
- 工具调用 (OpenAI/Anthropic 格式)
- API 密钥管理
- 错误处理
- 响应缓存 (reliable)

**现状**: ✅ 功能完善

### 5. 内存系统

#### 实现 (`src/memory/root.zig`)

**SQLite + FTS5**:
```zig
pub const Memory = struct {
    db: *sqlite.SQLite,
    allocator: std.mem.Allocator,

    pub fn store(memory: *Self, content: []const u8) !MemoryEntry;
    pub fn recall(memory: *Self, query: []const u8) ![]MemoryEntry;
    pub fn forget(memory: *Self, id: i64) !void;
};
```

**特性**:
- ✅ 向量嵌入 (支持多种嵌入模型)
- ✅ 全文搜索 (FTS5)
- ✅ 持久化存储
- ✅ 语义检索

**现状**: ✅ 技术先进

### 6. 安全系统

#### 安全策略 (`src/security/policy.zig`)

```zig
pub const SecurityPolicy = struct {
    autonomy_level: AutonomyLevel,
    rate_limits: std.StringHashMap(u64),
    workspace_dir: []const u8,

    pub fn checkAutonomy(policy: *Self, action: []const u8) !void;
    pub fn checkRateLimit(policy: *Self, tool: []const u8) !void;
};
```

**现状**: ⚠️ 基础实现,缺少细粒度控制

---

## 📋 详细差距分析

### 差距 1: Agent SDK 集成

#### OpenClaw 能力

| 能力 | 描述 | 优先级 |
|------|------|--------|
| 嵌入式运行时 | 高效的会话管理 | P0 |
| 系统提示覆盖 | 动态提示注入 | P1 |
| 沙盒隔离 | 工作区隔离 | P0 |
| 流式响应 | 实时流式输出 | ✅ |
| 错误恢复 | 重试和回退 | P1 |
| 工具调用优化 | 多步骤优化 | P1 |

#### NullClaw 现状

- ✅ 基础 Agent 实现
- ✅ 流式响应
- ⚠️ 简单错误处理
- ❌ 缺少状态机
- ❌ 缺少恢复策略

#### 改进方案

**增强 Agent 实现** (不集成外部 SDK):

```zig
// src/agent/state_machine.zig (新增)
pub const AgentState = enum {
    idle,
    thinking,
    tool_executing,
    waiting_for_user,
    error,
    compacting,
};

pub const AgentStateMachine = struct {
    current_state: AgentState,
    previous_state: ?AgentState,
    error_count: u32,

    pub fn transition(machine: *Self, new_state: AgentState) !void {
        // 状态转换验证
        // 错误恢复
        // 状态持久化
    }

    pub fn handleError(machine: *Self, err: anyerror) ! RecoveryAction {
        machine.error_count += 1;

        if (machine.error_count < 3) {
            return RecoveryAction{ .retry = .{ .delay_ms = machine.error_count * 1000 } };
        } else {
            return RecoveryAction{ .fallback = "safe_mode" };
        }
    }
};
```

```zig
// src/agent/error_recovery.zig (新增)
pub const ErrorRecoveryStrategy = enum {
    retry,
    fallback_to_safe_mode,
    ask_user,
    abort,
};

pub const ErrorRecovery = struct {
    max_retries: u32 = 3,
    retry_delay_ms: u32 = 1000,

    pub fn recover(
        recovery: *Self,
        agent: *Agent,
        err: anyerror,
    ) !ErrorRecoveryResult {
        // 分析错误类型
        // 选择恢复策略
        // 执行恢复操作
    }
};
```

---

### 差距 2: 多 Agent 编排

#### OpenClaw 能力

| 组件 | 描述 | NullClaw |
|------|------|----------|
| 子 Agent 注册 | Agent 注册表 | ❌ |
| 路由系统 | 智能路由 | ❌ |
| 绑定系统 | 多种绑定 | ❌ |
| Agent 通信 | 消息传递 | ❌ |
| 生命周期 | 完整管理 | ⚠️ 部分 |

#### NullClaw 现状

```zig
// src/subagent.zig - 简单实现
pub fn spawnSubagent(
    allocator: std.mem.Allocator,
    provider: Provider,
    prompt: []const u8,
    tools: []const Tool,
) !SubagentResult
```

#### 改进方案

**1. Agent 注册表**

```zig
// src/agent/registry.zig (新增)
pub const AgentRegistry = struct {
    allocator: std.mem.Allocator,
    agents: std.StringHashMap(AgentDefinition),
    store: AgentStore,
    announcer: AgentAnnouncer,

    pub fn init(allocator: std.mem.Allocator) !Self;
    pub fn deinit(registry: *Self) void;

    pub fn register(
        registry: *Self,
        def: AgentDefinition,
    ) !void;

    pub fn resolve(
        registry: *Self,
        agent_id: []const u8,
    ) ?AgentDefinition;

    pub fn spawn(
        registry: *Self,
        agent_id: []const u8,
        ctx: *SpawnContext,
    ) !Agent;
};

pub const AgentDefinition = struct {
    id: []const u8,
    name: []const u8,
    description: []const u8,
    system_prompt: []const u8,
    tools: [][]const u8,
    model: []const u8,
    temperature: f64,
};
```

**2. 路由系统**

```zig
// src/routing/router.zig (新增)
pub const Router = struct {
    allocator: std.mem.Allocator,
    bindings: std.ArrayList(Binding),

    pub fn init(allocator: std.mem.Allocator) Self;
    pub fn deinit(router: *Self) void;

    pub fn addBinding(router: *Self, binding: Binding) !void;

    pub fn resolveRoute(
        router: *Self,
        channel: []const u8,
        peer: ?Peer,
        guild_id: ?[]const u8,
    ) !ResolvedRoute;

    pub fn matchBindings(
        router: *Self,
        ctx: *MatchContext,
    ) []const Binding;
};

pub const Binding = struct {
    kind: enum {
        peer,      // 特定用户
        channel,   // 整个频道
        account,   // 服务账户
        role,      // 角色
    },
    agent_id: []const u8,
    channel: []const u8,
    priority: u32,
    criteria: union(enum) {
        peer_id: []const u8,
        channel_id: []const u8,
        account_id: []const u8,
        role_id: []const u8,
    },
};

pub const ResolvedRoute = struct {
    agent_id: []const u8,
    channel: []const u8,
    account_id: []const u8,
    session_key: []const u8,
    main_session_key: []const u8,
    matched_by: enum {
        peer_binding,
        channel_binding,
        account_binding,
        role_binding,
        default,
    },
};
```

**3. Agent 通信**

```zig
// src/agent/messaging.zig (新增)
pub const AgentMessage = struct {
    id: []const u8,
    from: []const u8,
    to: []const u8,
    content: Content,
    timestamp: i64,
    reply_to: ?[]const u8 = null,
};

pub const Content = union(enum) {
    text: []const u8,
    data: std.StringHashMap(Value),
    tool_call: ToolCall,
    tool_result: ToolResult,
};

pub const AgentMessenger = struct {
    allocator: std.mem.Allocator,
    inbox: std.StringHashMap(std.ArrayList(AgentMessage)),
    outbox: std.ArrayList(AgentMessage),

    pub fn send(messenger: *Self, msg: AgentMessage) !void;
    pub fn receive(messenger: *Self, agent_id: []const u8) ?AgentMessage;
    pub fn broadcast(messenger: *Self, msg: AgentMessage) !void;
};
```

---

### 差距 3: 插件系统

#### OpenClaw 插件架构

**清单系统**:
```typescript
type PluginManifest = {
  id: string;
  configSchema: Record<string, unknown>;
  kind?: PluginKind;
  channels?: string[];
  providers?: string[];
  skills?: string[];
  name?: string;
  description?: string;
  version?: string;
  uiHints?: Record<string, PluginConfigUiHint>;
};
```

**插件类型**:
- 工具插件
- 网关方法
- 提供商插件
- 命令处理

**发现机制**:
1. 配置路径加载
2. 工作区扩展
3. 全局扩展
4. 内置扩展

#### NullClaw 现状

- ✅ Vtable 接口 (渠道/工具)
- ✅ 配置类型定义
- ❌ 缺少插件清单
- ❌ 缺少动态加载
- ❌ 缺少插件发现

#### 改进方案

**1. 插件清单**

```zig
// src/plugins/manifest.zig (新增)
pub const PluginManifest = struct {
    id: []const u8,
    name: []const u8,
    version: []const u8,
    description: []const u8,
    kind: PluginKind,
    channels: [][]const u8,
    providers: [][]const u8,
    tools: [][]const u8,
    config_schema: ?ConfigSchema,

    pub fn loadFromFile(
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !PluginManifest;

    pub fn validate(
        manifest: *const PluginManifest,
    ) !void;
};

pub const PluginKind = enum {
    channel,
    provider,
    tool,
    skill,
    extension,
};

pub const ConfigSchema = struct {
    type: SchemaType,
    properties: std.StringHashMap(Property),
    required: [][]const u8,
};

pub const SchemaType = enum {
    object,
    string,
    number,
    boolean,
    array,
};

pub const Property = struct {
    type: SchemaType,
    description: []const u8,
    default: ?Value = null,
    required: bool = false,
};
```

**2. 插件加载器**

```zig
// src/plugins/loader.zig (新增)
pub const PluginLoader = struct {
    allocator: std.mem.Allocator,
    search_paths: [][]const u8,
    registry: *PluginRegistry,

    pub fn init(
        allocator: std.mem.Allocator,
        registry: *PluginRegistry,
    ) !Self;

    pub fn deinit(loader: *Self) void;

    pub fn discover(
        loader: *Self,
    ) ![]PluginManifest;

    pub fn load(
        loader: *Self,
        manifest: PluginManifest,
    ) !Plugin;

    pub fn unload(
        loader: *Self,
        plugin_id: []const u8,
    ) !void;

    pub fn reload(
        loader: *Self,
        plugin_id: []const u8,
    ) !void;

    fn searchDirectory(
        loader: *Self,
        dir: []const u8,
    ) ![]PluginManifest;

    fn loadPluginLibrary(
        loader: *Self,
        path: []const u8,
    ) !*anyopaque;
};
```

**3. 插件注册表**

```zig
// src/plugins/registry.zig (新增)
pub const PluginRegistry = struct {
    allocator: std.mem.Allocator,
    plugins: std.StringHashMap(Plugin),
    tools: std.StringHashMap(ToolFactory),
    channels: std.StringHashMap(ChannelFactory),
    providers: std.StringHashMap(ProviderFactory),

    pub fn init(allocator: std.mem.Allocator) Self;
    pub fn deinit(registry: *Self) void;

    // 注册工具工厂
    pub fn registerTool(
        registry: *Self,
        factory: ToolFactory,
    ) !void;

    // 注册渠道工厂
    pub fn registerChannel(
        registry: *Self,
        factory: ChannelFactory,
    ) !void;

    // 注册提供商工厂
    pub fn registerProvider(
        registry: *Self,
        factory: ProviderFactory,
    ) !void;

    // 解析插件
    pub fn resolve(
        registry: *Self,
        plugin_id: []const u8,
    ) ?Plugin;

    // 获取工具
    pub fn getTool(
        registry: *Self,
        tool_name: []const u8,
    ) ?ToolFactory;

    // 获取渠道
    pub fn getChannel(
        registry: *Self,
        channel_name: []const u8,
    ) ?ChannelFactory;
};

pub const ToolFactory = struct {
    name: []const u8,
    create: *const fn (allocator: std.mem.Allocator) anyerror!Tool,
};

pub const ChannelFactory = struct {
    name: []const u8,
    create: *const fn (
        allocator: std.mem.Allocator,
        config: ChannelConfig,
    ) anyerror!Channel,
};

pub const ProviderFactory = struct {
    name: []const u8,
    create: *const fn (
        allocator: std.mem.Allocator,
        config: ProviderConfig,
    ) anyerror!Provider,
};
```

---

### 差距 4: 钩子系统

#### OpenClaw 钩子事件

```typescript
type PluginHookName =
  | "gateway:start" | "gateway:stop"
  | "session:start" | "session:end"
  | "message:received" | "message:sending" | "message:sent"
  | "agent:start" | "agent:end"
  | "tool:before" | "tool:after" | "tool:result:persist"
  | "compaction:before" | "compaction:after"
  | "llm:input" | "llm:output";
```

#### NullClaw 现状

- ❌ 完全缺失
- ⚠️ 部分硬编码通知

#### 改进方案

**1. 钩子类型**

```zig
// src/hooks/types.zig (新增)
pub const HookName = enum {
    // 网关钩子
    gateway_start,
    gateway_stop,

    // 会话钩子
    session_start,
    session_end,

    // 消息钩子
    message_received,
    message_sending,
    message_sent,

    // Agent 钩子
    agent_start,
    agent_end,

    // 工具钩子
    tool_before,
    tool_after,
    tool_result_persist,

    // 压缩钩子
    compaction_before,
    compaction_after,

    // LLM 钩子
    llm_input,
    llm_output,

    pub fn toString(self: HookName) []const u8 {
        return switch (self) {
            .gateway_start => "gateway:start",
            .gateway_stop => "gateway:stop",
            .session_start => "session:start",
            .session_end => "session:end",
            .message_received => "message:received",
            .message_sending => "message:sending",
            .message_sent => "message:sent",
            .agent_start => "agent:start",
            .agent_end => "agent:end",
            .tool_before => "tool:before",
            .tool_after => "tool:after",
            .tool_result_persist => "tool:result:persist",
            .compaction_before => "compaction:before",
            .compaction_after => "compaction:after",
            .llm_input => "llm:input",
            .llm_output => "llm:output",
        };
    }
};

pub const Hook = struct {
    name: HookName,
    priority: u32,
    handler: Handler,
    async: bool,
    id: []const u8,

    pub const Handler = union(enum) {
        fire_and_forget: *const fn (ctx: *Context) anyerror!void,
        returns_value: *const fn (ctx: *Context) anyerror!?Value,
    };
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    event_data: std.StringHashMap(Value),
    metadata: std.StringHashMap([]const u8),

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .event_data = std.StringHashMap(Value).init(allocator),
            .metadata = std.StringHashMap([]const u8).init(allocator),
        };
    }

    pub fn deinit(ctx: *Self) void {
        var iter = ctx.event_data.iterator();
        while (iter.next()) |entry| {
            // 清理 Value
        }
        ctx.event_data.deinit();

        var meta_iter = ctx.metadata.iterator();
        while (meta_iter.next()) |entry| {
            ctx.allocator.free(entry.value_ptr.*);
        }
        ctx.metadata.deinit();
    }

    pub fn setData(
        ctx: *Self,
        key: []const u8,
        value: Value,
    ) !void {
        try ctx.event_data.put(key, value);
    }

    pub fn getData(
        ctx: *Self,
        key: []const u8,
    ) ?Value {
        return ctx.event_data.get(key);
    }

    pub fn setMetadata(
        ctx: *Self,
        key: []const u8,
        value: []const u8,
    ) !void {
        const copy = try ctx.allocator.dupe(u8, value);
        try ctx.metadata.put(key, copy);
    }
};
```

**2. 钩子注册表**

```zig
// src/hooks/registry.zig (新增)
pub const HookRegistry = struct {
    allocator: std.mem.Allocator,
    hooks: std.AutoHashMap(HookName, std.ArrayList(Hook)),

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .hooks = std.AutoHashMap(HookName, std.ArrayList(Hook)).init(allocator),
        };
    }

    pub fn deinit(registry: *Self) void {
        var iter = registry.hooks.iterator();
        while (iter.next()) |entry| {
            for (entry.value_ptr.items) |hook| {
                registry.allocator.free(hook.id);
            }
            entry.value_ptr.deinit();
        }
        registry.hooks.deinit();
    }

    pub fn register(
        registry: *Self,
        hook: Hook,
    ) !void {
        const list = try registry.hooks.getOrPut(hook.name, .{});
        if (!list.found) {
            list.value_ptr.* = std.ArrayList(Hook).init(registry.allocator);
        }
        try list.value_ptr.append(hook);
    }

    pub fn unregister(
        registry: *Self,
        name: HookName,
        handler: Handler,
    ) !void {
        if (registry.hooks.get(name)) |list| {
            for (list.items, 0..) |hook, i| {
                if (std.meta.eql(handler, hook.handler)) {
                    _ = list.orderedRemove(i);
                    registry.allocator.free(hook.id);
                    return;
                }
            }
        }
        return error.HookNotFound;
    }

    pub fn getHooks(
        registry: *Self,
        name: HookName,
    ) []const Hook {
        if (registry.hooks.get(name)) |list| {
            return list.items;
        }
        return &.{};
    }
};
```

**3. 钩子执行器**

```zig
// src/hooks/executor.zig (新增)
pub const HookExecutor = struct {
    allocator: std.mem.Allocator,
    registry: *HookRegistry,

    pub fn init(
        allocator: std.mem.Allocator,
        registry: *HookRegistry,
    ) Self {
        return .{
            .allocator = allocator,
            .registry = registry,
        };
    }

    pub fn execute(
        executor: *Self,
        name: HookName,
        ctx: *Context,
    ) !ExecutionResult {
        const hooks = executor.registry.getHooks(name);

        // 按优先级排序
        const sorted_hooks = try executor.sortByPriority(hooks);
        defer executor.allocator.free(sorted_hooks);

        var results = std.ArrayList(HookResult).init(executor.allocator);

        // 执行钩子
        for (sorted_hooks) |hook| {
            const result = try executor.executeHook(hook, ctx);
            try results.append(result);
        }

        return ExecutionResult{
            .hooks = results.items,
            .success = true,
        };
    }

    fn executeHook(
        executor: *Self,
        hook: Hook,
        ctx: *Context,
    ) !HookResult {
        const start_time = std.time.nanoTimestamp();

        const result = if (hook.async)
            try executor.executeAsync(hook, ctx)
        else
            try executor.executeSync(hook, ctx);

        const end_time = std.time.nanoTimestamp();
        const duration_ns = end_time - start_time;

        return HookResult{
            .hook_id = hook.id,
            .success = result,
            .duration_ns = duration_ns,
        };
    }

    fn executeSync(
        executor: *Self,
        hook: Hook,
        ctx: *Context,
    ) !bool {
        return switch (hook.handler) {
            .fire_and_forget => |fn_ptr| {
                try fn_ptr(ctx);
                return true;
            },
            .returns_value => |fn_ptr| {
                _ = try fn_ptr(ctx);
                return true;
            },
        };
    }

    fn executeAsync(
        executor: *Self,
        hook: Hook,
        ctx: *Context,
    ) !bool {
        _ = executor;
        _ = hook;
        _ = ctx;
        // TODO: 实现异步执行
        // 可以使用线程池
        return error.NotImplemented;
    }

    fn sortByPriority(
        executor: *Self,
        hooks: []const Hook,
    ) ![]const Hook {
        const sorted = try executor.allocator.dupe(Hook, hooks);
        std.sort.insertion(Hook, sorted, {}, compareHooks);
        return sorted;
    }
};

fn compareHooks(
    context: void,
    a: Hook,
    b: Hook,
) std.math.Order {
    _ = context;
    return std.math.order(a.priority, b.priority);
}

pub const ExecutionResult = struct {
    hooks: []const HookResult,
    success: bool,
};

pub const HookResult = struct {
    hook_id: []const u8,
    success: bool,
    duration_ns: i64,
};
```

---

### 差距 5: 上下文管理

#### OpenClaw 实现

**上下文窗口保护**:
```typescript
export const CONTEXT_WINDOW_HARD_MIN_TOKENS = 4096;
export const CONTEXT_WINDOW_WARN_BELOW_TOKENS = 8192;

evaluateContextWindowGuard()
```

**智能压缩**:
- 保留关键信息
- 生成摘要
- Token 优化

#### NullClaw 现状

**已有实现** (`src/agent/compaction.zig`):
```zig
pub const DEFAULT_COMPACTION_KEEP_RECENT: u32 = 10;
pub const DEFAULT_COMPACTION_MAX_SUMMARY_CHARS: u32 = 2000;
pub const DEFAULT_COMPACTION_MAX_SOURCE_CHARS: u32 = 8000;

pub fn compactHistory(
    agent: *Agent,
    allocator: std.mem.Allocator,
) !void
```

**现状**:
- ✅ 基础压缩
- ✅ 最近消息保留
- ⚠️ 压缩策略简单
- ❌ 缺少智能评估

#### 改进方案

**1. 上下文窗口保护**

```zig
// src/agent/context_guard.zig (新增)
pub const ContextWindowGuard = struct {
    hard_min_tokens: u64 = 4096,
    warn_below_tokens: u64 = 8192,
    max_tokens: u64,

    pub fn init(max_tokens: u64) Self {
        return .{
            .max_tokens = max_tokens,
        };
    }

    pub fn evaluate(
        guard: *Self,
        current_tokens: u64,
    ) GuardAction {
        if (current_tokens < guard.hard_min_tokens) {
            return GuardAction{
                .force_compact = true,
            };
        } else if (current_tokens < guard.warn_below_tokens) {
            return GuardAction{
                .warn = true,
                .remaining_tokens = current_tokens,
            };
        }
        return GuardAction{
            .ok = true,
        };
    }

    pub fn shouldCompact(
        guard: *Self,
        agent: *Agent,
    ) bool {
        const token_count = agent.estimateTokens();
        const action = guard.evaluate(token_count);
        return action == .force_compact;
    }
};

pub const GuardAction = union(enum) {
    ok: bool,
    warn: bool,
    force_compact: bool,
    remaining_tokens: u64,
};
```

**2. 智能压缩策略**

```zig
// src/agent/compaction_strategy.zig (新增)
pub const CompactionStrategy = struct {
    allocator: std.mem.Allocator,
    keep_recent: u32,
    max_summary_chars: u32,
    max_source_chars: u32,
    preserve_tools: bool = true,
    preserve_errors: bool = true,
    preserve_user_messages: bool = true,

    pub fn init(
        allocator: std.mem.Allocator,
        options: CompactionOptions,
    ) Self {
        return .{
            .allocator = allocator,
            .keep_recent = options.keep_recent,
            .max_summary_chars = options.max_summary_chars,
            .max_source_chars = options.max_source_chars,
            .preserve_tools = options.preserve_tools,
            .preserve_errors = options.preserve_errors,
            .preserve_user_messages = options.preserve_user_messages,
        };
    }

    pub fn shouldCompact(
        strategy: *Self,
        agent: *Agent,
    ) bool {
        const token_count = agent.estimateTokens();
        const message_count = agent.history.items.len;

        return token_count > strategy.max_source_chars or
            message_count > agent.max_history_messages;
    }

    pub fn selectMessagesToCompact(
        strategy: *Self,
        messages: []const OwnedMessage,
    ) !CompactionPlan {
        var plan = CompactionPlan.init(strategy.allocator);

        for (messages) |msg| {
            if (strategy.shouldPreserve(msg)) {
                try plan.keep.append(msg);
            } else {
                try plan.compact.append(msg);
            }
        }

        return plan;
    }

    fn shouldPreserve(
        strategy: *Self,
        msg: OwnedMessage,
    ) bool {
        // 保留最近的用户消息
        if (strategy.preserve_user_messages and msg.role == .user) {
            return true;
        }

        const content = msg.content;

        // 保留工具调用
        if (strategy.preserve_tools) {
            if (std.mem.indexOf(u8, content, "tool_result") != null or
                std.mem.indexOf(u8, content, "tool_use") != null)
            {
                return true;
            }
        }

        // 保留错误
        if (strategy.preserve_errors) {
            if (std.mem.indexOf(u8, content, "error") != null or
                std.mem.indexOf(u8, content, "failed") != null)
            {
                return true;
            }
        }

        return false;
    }
};

pub const CompactionOptions = struct {
    keep_recent: u32 = 10,
    max_summary_chars: u32 = 2000,
    max_source_chars: u32 = 8000,
    preserve_tools: bool = true,
    preserve_errors: bool = true,
    preserve_user_messages: bool = true,
};

pub const CompactionPlan = struct {
    keep: std.ArrayList(OwnedMessage),
    compact: std.ArrayList(OwnedMessage),

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .keep = std.ArrayList(OwnedMessage).init(allocator),
            .compact = std.ArrayList(OwnedMessage).init(allocator),
        };
    }

    pub fn deinit(plan: *Self) void {
        plan.keep.deinit();
        plan.compact.deinit();
    }
};
```

**3. Token 计数器**

```zig
// src/agent/token_counter.zig (新增)
pub const TokenCounter = struct {
    // 使用启发式方法估算 Token
    // 英文: ~4 字符/token
    // 中文: ~1.5 字符/token
    // 代码: ~2 字符/token

    pub fn countTokens(text: []const u8) u64 {
        var english_chars: u64 = 0;
        var chinese_chars: u64 = 0;
        var code_chars: u64 = 0;

        var i: u64 = 0;
        while (i < text.len) {
            const byte = text[i];
            if (byte < 0x80) {
                // ASCII
                if (byte == ' ' or byte == '\n' or byte == '\t') {
                    // 忽略空白
                } else if (byte >= '0' and byte <= '9') {
                    code_chars += 1;
                } else {
                    english_chars += 1;
                }
                i += 1;
            } else if (byte >= 0xE0 and byte <= 0xEF) {
                // UTF-8 中文 (3 字节)
                chinese_chars += 1;
                i += 3;
            } else {
                // 其他 Unicode
                i += 1;
            }
        }

        const english_tokens = @floatToInt(u64, @intToFloat(f64, english_chars) / 4.0);
        const chinese_tokens = @floatToInt(u64, @intToFloat(f64, chinese_chars) / 1.5);
        const code_tokens = @floatToInt(u64, @intToFloat(f64, code_chars) / 2.0);

        return english_tokens + chinese_tokens + code_tokens;
    }

    pub fn countMessageTokens(msg: ChatMessage) u64 {
        // 基础 Token 加上开销
        const base_tokens = countTokens(msg.content);
        const overhead: u64 = 10; // 元数据开销
        return base_tokens + overhead;
    }

    pub fn countHistoryTokens(
        messages: []const ChatMessage,
    ) u64 {
        var total: u64 = 0;
        for (messages) |msg| {
            total += countMessageTokens(msg);
        }
        return total;
    }
};
```

---

### 差距 6: 网关架构

#### OpenClaw 网关

**组件**:
- WebSocket 服务器
- HTTP 服务器
- 频道管理器
- Agent 事件处理
- 节点注册表
- 健康监控

#### NullClaw 现状

- ✅ WebSocket 服务器 (`src/websocket_server.zig`)
- ✅ WebChat 频道
- ⚠️ 缺少统一网关
- ❌ 缺少节点管理
- ❌ 缺少健康监控

#### 改进方案

**1. 网关服务器**

```zig
// src/gateway/server.zig (新增)
pub const GatewayServer = struct {
    allocator: std.mem.Allocator,
    config: GatewayConfig,
    ws_server: *WsServer,
    http_server: *HttpServer,
    channel_manager: *ChannelManager,
    node_registry: *NodeRegistry,
    health_monitor: *HealthMonitor,
    running: bool,

    pub fn init(
        allocator: std.mem.Allocator,
        config: GatewayConfig,
    ) !Self;

    pub fn deinit(server: *Self) void;

    pub fn start(server: *Self) !void {
        server.running = true;

        // 启动 WebSocket 服务器
        try server.ws_server.start();

        // 启动 HTTP 服务器
        try server.http_server.start();

        // 启动健康监控
        try server.health_monitor.start();

        log.info("Gateway server started on {s}:{d}", .{
            server.config.host,
            server.config.port,
        });
    }

    pub fn stop(server: *Self) !void {
        server.running = false;

        // 停止健康监控
        try server.health_monitor.stop();

        // 停止 HTTP 服务器
        try server.http_server.stop();

        // 停止 WebSocket 服务器
        try server.ws_server.stop();

        log.info("Gateway server stopped", .{});
    }

    pub fn handleConnect(
        server: *Self,
        conn: *WsConn,
        req: ConnectRequest,
    ) !ConnectResponse {
        // 验证认证
        if (server.config.auth) |auth| {
            if (!try server.authenticate(req.auth, auth)) {
                return ConnectResponse{
                    .ok = false,
                    .error = "Authentication failed",
                };
            }
        }

        // 注册客户端
        const client_id = try server.generateClientId();

        return ConnectResponse{
            .ok = true,
            .client_id = client_id,
            .server_info = .{
                .version = "1.0.0",
                .capabilities = &[_][]const u8{
                    "agent",
                    "chat",
                    "health",
                },
            },
        };
    }

    fn authenticate(
        server: *Self,
        client_auth: ?Auth,
        server_auth: AuthConfig,
    ) !bool {
        _ = server;
        _ = client_auth;
        _ = server_auth;
        // TODO: 实现 Token 验证
        return true;
    }

    fn generateClientId(server: *Self) ![]const u8 {
        const timestamp = std.time.nanoTimestamp();
        const random = std.crypto.random.int(u64);
        return std.fmt.allocPrint(
            server.allocator,
            "client_{x}_{x}",
            .{ timestamp, random },
        );
    }
};

pub const GatewayConfig = struct {
    bind: BindMode,
    host: []const u8,
    port: u16,
    auth: ?AuthConfig = null,
    control_ui: bool = false,
    openai_chat: bool = false,
};

pub const BindMode = enum {
    loopback,
    lan,
    tailnet,
    auto,
};

pub const AuthConfig = struct {
    token: []const u8,
    type: AuthType,
};

pub const AuthType = enum {
    bearer,
    basic,
    custom,
};

pub const ConnectRequest = struct {
    version: []const u8,
    role: ?ClientRole,
    auth: ?Auth,
    capabilities: [][]const u8,
    device: ?DeviceInfo,
};

pub const ClientRole = enum {
    client,
    node,
};

pub const Auth = struct {
    token: []const u8,
    type: AuthType,
};

pub const DeviceInfo = struct {
    id: []const u8,
    name: []const u8,
    os: []const u8,
    arch: []const u8,
};

pub const ConnectResponse = struct {
    ok: bool,
    client_id: ?[]const u8 = null,
    server_info: ?ServerInfo = null,
    error: ?[]const u8 = null,
};

pub const ServerInfo = struct {
    version: []const u8,
    capabilities: [][]const u8,
};
```

**2. 频道管理器**

```zig
// src/gateway/channel_manager.zig (新增)
pub const ChannelManager = struct {
    allocator: std.mem.Allocator,
    channels: std.StringHashMap(ChannelContext),
    health_monitor: *HealthMonitor,

    pub fn init(
        allocator: std.mem.Allocator,
        health_monitor: *HealthMonitor,
    ) Self {
        return .{
            .allocator = allocator,
            .channels = std.StringHashMap(ChannelContext).init(allocator),
            .health_monitor = health_monitor,
        };
    }

    pub fn deinit(manager: *Self) void {
        var iter = manager.channels.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.deinit();
        }
        manager.channels.deinit();
    }

    pub fn startChannel(
        manager: *Self,
        channel_id: []const u8,
        config: ChannelConfig,
    ) !void {
        const ctx = try ChannelContext.init(manager.allocator, config);
        try manager.channels.put(channel_id, ctx);

        log.info("Channel {s} started", .{channel_id});
    }

    pub fn stopChannel(
        manager: *Self,
        channel_id: []const u8,
    ) !void {
        const entry = manager.channels.fetchRemove(channel_id) orelse
            return error.ChannelNotFound;

        entry.value.deinit();

        log.info("Channel {s} stopped", .{channel_id});
    }

    pub fn getChannelStatus(
        manager: *Self,
        channel_id: []const u8,
    ) ?ChannelStatus {
        const ctx = manager.channels.get(channel_id) orelse return null;

        return ChannelStatus{
            .id = channel_id,
            .running = ctx.running,
            .uptime_seconds = ctx.getUptime(),
            .message_count = ctx.message_count,
            .error_count = ctx.error_count,
        };
    }

    pub fn listChannels(manager: *Self) []ChannelStatus {
        const statuses = try manager.allocator.alloc(ChannelStatus, manager.channels.count());

        var i: usize = 0;
        var iter = manager.channels.iterator();
        while (iter.next()) |entry| {
            statuses[i] = manager.getChannelStatus(entry.key_ptr.*).?;
            i += 1;
        }

        return statuses;
    }
};

pub const ChannelContext = struct {
    allocator: std.mem.Allocator,
    config: ChannelConfig,
    running: bool,
    start_time: i64,
    message_count: u64,
    error_count: u64,

    pub fn init(
        allocator: std.mem.Allocator,
        config: ChannelConfig,
    ) !Self {
        return .{
            .allocator = allocator,
            .config = config,
            .running = false,
            .start_time = std.time.nanoTimestamp(),
            .message_count = 0,
            .error_count = 0,
        };
    }

    pub fn deinit(ctx: *Self) void {
        // 清理资源
    }

    pub fn getUptime(ctx: *Self) u64 {
        const now = std.time.nanoTimestamp();
        const elapsed_ns = now - ctx.start_time;
        return @intCast(u64, elapsed_ns / 1_000_000_000); // 转换为秒
    }
};

pub const ChannelStatus = struct {
    id: []const u8,
    running: bool,
    uptime_seconds: u64,
    message_count: u64,
    error_count: u64,
};
```

**3. 节点注册表**

```zig
// src/gateway/node_registry.zig (新增)
pub const NodeRegistry = struct {
    allocator: std.mem.Allocator,
    nodes: std.StringHashMap(Node),

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .nodes = std.StringHashMap(Node).init(allocator),
        };
    }

    pub fn deinit(registry: *Self) void {
        var iter = registry.nodes.iterator();
        while (iter.next()) |entry| {
            entry.value_ptr.deinit(registry.allocator);
        }
        registry.nodes.deinit();
    }

    pub fn register(
        registry: *Self,
        node: Node,
    ) !void {
        try registry.nodes.put(node.id, node);

        log.info("Node {s} registered", .{node.id});
    }

    pub fn unregister(
        registry: *Self,
        node_id: []const u8,
    ) !void {
        const entry = registry.nodes.fetchRemove(node_id) orelse
            return error.NodeNotFound;

        entry.value.deinit(registry.allocator);

        log.info("Node {s} unregistered", .{node_id});
    }

    pub fn getNode(
        registry: *Self,
        node_id: []const u8,
    ) ?Node {
        return registry.nodes.get(node_id);
    }

    pub fn listActiveNodes(
        registry: *Self,
    ) []const Node {
        const active = std.ArrayList(Node).init(registry.allocator);

        var iter = registry.nodes.iterator();
        while (iter.next()) |entry| {
            if (entry.value_ptr.status == .online) {
                active.append(entry.value_ptr.*) catch {};
            }
        }

        return active.toOwnedSlice() catch &.{};
    }

    pub fn heartbeat(
        registry: *Self,
        node_id: []const u8,
    ) !void {
        const node = registry.nodes.getPtr(node_id) orelse
            return error.NodeNotFound;

        node.last_seen = std.time.nanoTimestamp();

        // 检查是否离线太久
        const now = std.time.nanoTimestamp();
        const elapsed_secs = (now - node.last_seen) / 1_000_000_000;

        if (elapsed_secs > 60) {
            node.status = .offline;
        } else {
            node.status = .online;
        }
    }
};

pub const Node = struct {
    id: []const u8,
    name: []const u8,
    os: []const u8,
    arch: []const u8,
    capabilities: [][]const u8,
    last_seen: i64,
    status: NodeStatus,

    pub fn deinit(node: *Node, allocator: std.mem.Allocator) void {
        allocator.free(node.id);
        allocator.free(node.name);
        allocator.free(node.os);
        allocator.free(node.arch);

        for (node.capabilities) |cap| {
            allocator.free(cap);
        }
        allocator.free(node.capabilities);
    }
};

pub const NodeStatus = enum {
    online,
    offline,
    degraded,
};
```

**4. 健康监控**

```zig
// src/gateway/health_monitor.zig (新增)
pub const HealthMonitor = struct {
    allocator: std.mem.Allocator,
    checks: std.ArrayList(HealthCheck),
    interval: u64, // seconds
    running: bool,
    thread: ?std.Thread,

    pub fn init(
        allocator: std.mem.Allocator,
        interval: u64,
    ) Self {
        return .{
            .allocator = allocator,
            .checks = std.ArrayList(HealthCheck).init(allocator),
            .interval = interval,
            .running = false,
            .thread = null,
        };
    }

    pub fn deinit(monitor: *Self) void {
        for (monitor.checks.items) |check| {
            monitor.allocator.free(check.name);
        }
        monitor.checks.deinit();
    }

    pub fn start(monitor: *Self) !void {
        monitor.running = true;

        // 启动监控线程
        monitor.thread = try std.Thread.spawn(
            .{},
            monitorThread,
            .{monitor},
        );

        log.info("Health monitor started", .{});
    }

    pub fn stop(monitor: *Self) !void {
        monitor.running = false;

        if (monitor.thread) |thread| {
            thread.join();
            monitor.thread = null;
        }

        log.info("Health monitor stopped", .{});
    }

    pub fn registerCheck(
        monitor: *Self,
        check: HealthCheck,
    ) !void {
        try monitor.checks.append(check);

        log.info("Registered health check: {s}", .{check.name});
    }

    pub fn getHealthSnapshot(
        monitor: *Self,
    ) HealthSnapshot {
        var snapshot = HealthSnapshot.init(monitor.allocator);

        for (monitor.checks.items) |check| {
            const result = check.check_fn() catch |err| {
                return HealthCheckResult{
                    .name = check.name,
                    .healthy = false,
                    .message = @errorName(err),
                    .timestamp = std.time.nanoTimestamp(),
                };
            };

            try snapshot.results.append(result);
        }

        return snapshot;
    }

    fn monitorThread(monitor: *Self) void {
        while (monitor.running) {
            // 执行所有健康检查
            for (monitor.checks.items) |check| {
                const result = check.check_fn() catch |err| {
                    log.err(
                        "Health check {s} failed: {s}",
                        .{ check.name, @errorName(err) },
                    );
                    continue;
                };

                if (!result.healthy) {
                    log.warn(
                        "Health check {s}: {s}",
                        .{ check.name, result.message },
                    );
                }
            }

            // 等待下一次检查
            std.time.sleep(monitor.interval * 1_000_000_000);
        }
    }
};

pub const HealthCheck = struct {
    name: []const u8,
    check_fn: *const fn () anyerror!HealthCheckResult,
    interval: u64,
};

pub const HealthCheckResult = struct {
    healthy: bool,
    message: []const u8,
    timestamp: i64,
};

pub const HealthSnapshot = struct {
    results: std.ArrayList(HealthCheckResult),
    timestamp: i64,

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .results = std.ArrayList(HealthCheckResult).init(allocator),
            .timestamp = std.time.nanoTimestamp(),
        };
    }

    pub fn deinit(snapshot: *Self) void {
        for (snapshot.results.items) |result| {
            snapshot.allocator.free(result.message);
        }
        snapshot.results.deinit();
    }
};
```

---

## 🎯 改进优先级与路线图 (v1.5 更新)

### ✅ Phase 0: MCP 与 Agent Skills (P0+) - 已完成 ⭐

**目标**: 对齐 Claude Agent SDK 核心能力
**状态**: ✅ 所有 P0+ 任务已完成 (2026-02-26)

| ID | 任务 | 预计工时 | 依赖 | 状态 | 优先级 |
|----|------|---------|------|------|--------|
| 0.1 | **MCP 客户端实现** | 5-7 天 | 无 | ✅ 已完成 | P0 |
| 0.2 | **MCP 工具桥接** | 3-5 天 | 0.1 | ✅ 已完成 | P0 |
| 0.3 | **Agent Skills 框架** | 5-7 天 | 无 | ✅ 已完成 | P0 |
| 0.4 | **动态提示注入** | 3-5 天 | 0.3 | ✅ 已完成 | P1 |
| 0.5 | **代码执行模式** | 7-10 天 | 0.1 | 🟡 规划中 | P1 |

**MCP 实现细节**:
```zig
// Phase 0.1: MCP 客户端
pub const McpClient = struct {
    transport: Transport,  // stdio | HTTP+SSE
    servers: std.StringHashMap(McpServer),
    tools: std.StringHashMap(McpTool),

    pub fn connect(self: *Self, config: McpServerConfig) !void;
    pub fn listTools(self: *Self) ![]McpTool;
    pub fn callTool(self: *Self, name: []const u8, args: json.Value) !json.Value;
};

// Phase 0.3: Agent Skills
pub const SkillManager = struct {
    skills: std.StringHashMap(Skill),

    pub fn loadSkill(self: *Self, path: []const u8) !void;
    pub fn injectPrompt(self: *Self, skill_id: []const u8, ctx: *AgentContext) !void;
    pub fn matchSkill(self: *Self, intent: []const u8) ?Skill;
};
```

### Phase 1: 核心基础 (P0) - 4-6 周 ✅ 已完成

**目标**: 建立核心架构基础
**完成日期**: 2026-03-16

| ID | 任务 | 预计工时 | 依赖 | 状态 |
|----|------|---------|------|------|
| 1.1 | Agent 注册表系统 | 3-5 天 | 无 | ✅ 已完成 |
| 1.2 | 路由系统实现 | 5-7 天 | 1.1 | ✅ 已完成 |
| 1.3 | 钩子系统框架 | 5-7 天 | 无 | ✅ 已完成 |
| 1.4 | 插件清单系统 | 3-5 天 | 无 | ✅ 已完成 |
| 1.5 | 网关服务器架构 (Zap+Tokamak) | 7-10 天 | 1.1, 1.2 | ✅ 已完成 |
| 1.6 | 沙盒系统基础 | 7-10 天 | 无 | ✅ 已完成 |
| 1.7 | 上下文管理增强 | 5-7 天 | 无 | ✅ 已完成 |
| 1.8 | 工具策略系统 | 5-7 天 | 1.3 | ✅ 已完成 |

### Phase 2: 高级特性 (P1) - 4-6 周 ✅ 已完成

**目标**: 实现高级编排能力
**完成日期**: 2026-03-16

| ID | 任务 | 预计工时 | 依赖 | 状态 |
|----|------|---------|------|------|
| 2.1 | 子 Agent 编排 | 7-10 天 | 1.1, 1.2 | ✅ 已完成 |
| 2.2 | 绑定系统 | 5-7 天 | 1.2 | ✅ 已完成 |
| 2.3 | Agent 通信机制 | 5-7 天 | 1.1 | ✅ 已完成 |
| 2.4 | 插件动态加载 | 7-10 天 | 1.4 | ✅ 已完成 |
| 2.5 | 插件发现机制 | 3-5 天 | 2.4 | ✅ 已完成 |
| 2.6 | 生命周期管理 | 5-7 天 | 1.3 | ✅ 已完成 |
| 2.7 | 错误恢复策略 | 5-7 天 | 1.1 | ✅ 已完成 |
| 2.8 | 流式优化 | 3-5 天 | 无 | ✅ 已完成 |

### Phase 3: 生态完善 (P2) - 2-4 周

**目标**: 完善生态系统

| ID | 任务 | 预计工时 | 依赖 | 状态 |
|----|------|---------|------|------|
| 3.1 | Web 控制界面 | 10-14 天 | 1.5 | ✅ 已完成 |
| 3.2 | 设备配对系统 | 7-10 天 | 1.5 | ✅ 已完成 |
| 3.3 | 健康监控增强 | 5-7 天 | 1.5 | ✅ 已完成 |
| 3.4 | 日志诊断系统 | 5-7 天 | 无 | ✅ 已完成 |
| 3.5 | 配置管理 UI | 5-7 天 | 3.1 | ✅ 已完成 |
| 3.6 | 审计日志 | 5-7 天 | 1.8 | ✅ 已完成 |

---

## 🛠️ Zig 生态调研 (2026 更新)

### Zig 版本与标准库 (2026 最新)

**当前版本**:
- **稳定版**: Zig 0.14.1 (2025 年 12 月发布)
- **开发版**: Zig 0.15.0-dev (开发中)

**Zig 0.14.0+ 标准库增强**:
- ✅ **std.http.Client**: 内置 HTTP 客户端
- ✅ **std.http.Server**: 内置 HTTP 服务器
- ✅ **HTTP/1.1**: 完整协议支持
- ✅ **TLS**: 通过系统 SSL 库支持
- ✅ **WebSocket**: RFC 6455 支持
- ✅ **JSON**: std.json2 (更快)

**标准库 HTTP 示例**:
```zig
const std = @import("std");

// HTTP 客户端
var client = std.http.Client{ .allocator = allocator };
defer client.deinit();

var req = try client.open(.GET, url, .{ "accept" = "application/json" });
defer req.deinit();
try req.send();
try req.wait();

// HTTP 服务器
var server = std.http.Server.init(allocator, .{ .port = 8080 });
try server.listen();
```

Zig 0.11+ 使用 **`zig fetch`** 和 **`build.zig.zon`** 作为官方包管理系统:

```zig
// build.zig.zon 示例
.{
    .name = "nullclaw",
    .version = "1.2.0",
    .dependencies = .{
        .sqlite = .{
            .url = "https://github.com/vrischmann/zig-sqlite/archive/refs/heads/master.tar.gz",
            .hash = "1220...",
        },
        .okredis = .{
            .url = "https://github.com/kristoff-it/zig-okredis/archive/refs/heads/master.tar.gz",
            .hash = "1220...",
        },
        .zimdjson = .{
            .url = "https://github.com/Validark/zimdjson/archive/refs/heads/main.tar.gz",
            .hash = "1220...",
        },
    },
}
```

### 可复用的 Zig 库

#### HTTP/WebSocket (2025 推荐)

| 库 | 用途 | 状态 | 推荐度 |
|----|------|------|--------|
| **Zap** ⚡ | HTTP 服务器 + WebSocket | 活跃开发 | ⭐⭐⭐⭐⭐ |
| **http.zig** | HTTP 基础库 | 稳定 | ⭐⭐⭐⭐ |
| **tokamak** 🔥 | 异步运行时 | 成熟 | ⭐⭐⭐⭐⭐ |
| **websocket_server.zig** | 自研实现 | 已使用 | ✅ 保留 |

**推荐架构**:
```
Tokamak (async runtime)
    ↓
Zap (HTTP/WebSocket server)
    ↓
Application Logic
```

#### JSON (2025 更新)

| 库 | 描述 | 性能 | 推荐度 |
|----|------|------|--------|
| **zimdjson** | SIMD JSON 解析 (simdjson Zig 移植) | GB/s 级 | ⭐⭐⭐⭐⭐ |
| **std.json** | 标准库 JSON | 中等 | ⭐⭐⭐ |
| **zig-json5** | JSON5 支持 | 中等 | ⭐⭐⭐ |

**建议**: 使用 **zimdjson** 处理大 JSON，标准库处理简单场景。

#### 数据库

| 库 | 描述 | Stars | 推荐度 |
|----|------|-------|--------|
| **zig-sqlite** ⭐498 | SQLite 包装器 | 498 | ⭐⭐⭐⭐⭐ |
| **zig-okredis** ⭐249 | 零分配 Redis 客户端 | 249 | ⭐⭐⭐⭐⭐ |
| **redis-cuckoofilter** ⭐233 | Cuckoo 过滤器 | 233 | ⭐⭐⭐ |

**zig-sqlite 特性**:
- 编译时检查绑定参数
- 支持系统 SQLite 和捆绑源码
- 线程安全多模式

#### 异步运行时 (2025)

| 库 | 描述 | 状态 | 推荐度 |
|----|------|------|--------|
| **tokamak** | 类 Tokio 异步运行时 | 成熟 | ⭐⭐⭐⭐⭐ |
| **zig-async** | 实验性异步 | 不成熟 | ⭐⭐ |

**建议**: 使用 **Tokamak** 构建高性能并发应用，或继续使用线程 + 事件循环。

#### 加密

| 库 | 描述 | 推荐度 |
|----|------|--------|
| **zig-crypto** | 纯 Zig 加密 | ⭐⭐⭐⭐ |
| **openssl-zig** | OpenSSL 绑定 | ⭐⭐⭐⭐ |

#### 日志

| 库 | 描述 | 推荐度 |
|----|------|--------|
| **zig-log** | 结构化日志 | ⭐⭐⭐⭐ |
| **std.log.scoped** | 标准库 (已使用) | ✅ 保留 |

### 新库推荐 (2025)

#### 1. Zap + Tokamak 组合
用于构建高性能网关服务器:

```zig
// build.zig.zon
.{
    .dependencies = .{
        .tokamak = .{
            .url = "https://github.com/cztomsik/tokamak/archive/main.tar.gz",
            .hash = "1220...",
        },
        .zap = .{
            .url = "https://github.com/zigzap/zap/archive/master.tar.gz",
            .hash = "1220...",
        },
    },
}
```

#### 2. zimdjson 高性能 JSON
```zig
const zimdjson = @import("zimdjson");

// 解析 GB 级 JSON
var parser = zimdjson.Parser.init(allocator);
defer parser.deinit();

const doc = try parser.parse(big_json_string);
```

#### 3. zig-okredis 零分配 Redis
```zig
const okredis = @import("okredis");

// 零分配 Redis 客户端
var client = okredis.Client.init(allocator, "127.0.0.1", 6379);
defer client.deinit();
```

### 需要新开发的组件

#### 1. MCP 客户端
**新需求**: 实现 Model Context Protocol 客户端
```zig
// src/mcp/client.zig
pub const McpClient = struct {
    transport: Transport,  // stdio or HTTP+SSE
    servers: std.StringHashMap(McpServer),

    pub fn connect(self: *Self, config: McpServerConfig) !void;
    pub fn listTools(self: *Self) []McpTool;
    pub fn callTool(self: *Self, name: []const u8, args: json.Value) !json.Value;
};
```

#### 2. Agent Skills 框架
**新需求**: 动态技能加载和提示注入
```zig
// src/skills/manager.zig
pub const SkillManager = struct {
    skills: std.StringHashMap(Skill),

    pub fn loadSkill(self: *Self, path: []const u8) !void;
    pub fn injectPrompt(self: *Self, skill_id: []const u8, ctx: *Context) !void;
};
```

#### 3. Agent 编排引擎
**不使用外部库**, 参考 Pi Agent SDK 和 Claude SDK 自行实现

#### 4. 插件加载器
**不使用外部库**, 使用动态库加载:
- Linux: `dlopen`
- macOS: `dlopen`
- Windows: `LoadLibraryA`

#### 5. 沙盒系统
使用平台原生能力:
- Linux: Landlock, seccomp
- macOS: sandbox_exec
- Windows: Job Objects

---

## 📦 依赖安装

### 系统依赖

#### Linux (Ubuntu/Debian)
```bash
# HTTP/WebSocket
sudo apt install libcurl4-openssl-dev

# 数据库
sudo apt install sqlite3 libsqlite3-dev

# 沙盒
sudo apt install liblandlock-dev bubblewrap firejail

# 加密
sudo apt install libssl-dev

# 音频 (语音功能)
sudo apt install portaudio19-dev
```

#### macOS
```bash
# 使用 Homebrew
brew install curl sqlite3 openssl

# 沙盒 (macOS 内置)
# 无需额外安装

# 音频
brew install portaudio
```

### Zig 包管理

修改 `build.zig` 添加依赖:

```zig
// 在 build.zig 中添加
const sqlite_pkg = b.dependency("sqlite", .{
    .target = target,
    .optimize = optimize,
});

// 添加到模块
exe.root_module.addImport("sqlite", sqlite_pkg.module("sqlite"));
```

---

## 🧪 测试策略

### 单元测试
- 每个模块必须有测试
- 使用 Zig 内置测试框架
- 目标覆盖率: >80%

### 集成测试
- 测试模块间交互
- 使用测试配置
- Mock 外部依赖

### 端到端测试
- 完整工作流测试
- 使用真实环境
- 自动化测试套件

---

## 📚 文档计划

### 代码文档
- 每个公共 API 必须有文档注释
- 复杂逻辑必须有解释
- 使用 `zig doc` 生成文档

### 架构文档
- 系统架构图
- 模块交互图
- 数据流图

### 用户文档
- 快速入门指南
- 配置参考
- API 文档
- 插件开发指南

---

## 🎓 学习资源

### Agent 开发
- LangChain: https://python.langchain.com/
- AutoGen: https://microsoft.github.io/autogen/
- Pi Agent SDK: 参考 OpenClaw 代码

### Zig 语言
- Zig 官方文档: https://ziglang.org/documentation/master/
- Zig Learn: https://ziglearn.org/
- Zig Guide: https://zig.guide/

### 系统编程
- Unix 环境高级编程
- POSIX 线程编程
- 网络编程实战

---

## 🔐 安全考虑

### 沙盒隔离
- 文件系统访问限制
- 网络访问限制
- 系统调用限制

### 权限控制
- 工具执行权限
- 资源访问权限
- 用户身份验证

### 数据保护
- API 密钥加密存储
- 敏感数据脱敏
- 通信加密

---

## 📊 成功指标

### 功能完整性
- ✅ 实现 Phase 1 所有 P0 任务
- ✅ 实现 Phase 2 所有 P1 任务
- ✅ 实现 50% Phase 3 P2 任务

### 性能指标
- 内存占用 <10MB
- 启动时间 <100ms
- 工具调用延迟 <50ms

### 质量指标
- 单元测试覆盖率 >80%
- 零内存泄漏
- 零已知安全漏洞

---

## 🔄 迭代计划

### 每周迭代
- 周一: 规划任务
- 周二-周四: 开发
- 周五: 测试 + 代码审查

### 每月发布
- 每月最后一个周五发布新版本
- 版本号: v1.3.0, v1.4.0, ...

### 里程碑
- M1: Phase 1 完成 (6 周)
- M2: Phase 2 完成 (12 周)
- M3: Phase 3 完成 (16 周)

---

## 📝 总结 (v1.3 更新)

### 核心优势 (保持)
1. ✅ **极致性能**: Zig 原生,~1MB 内存, ~678KB 二进制
2. ✅ **零依赖**: 自包含二进制
3. ✅ **类型安全**: 编译时检查 + VTable 模式
4. ✅ **跨平台**: Linux/macOS/Windows
5. ✅ **丰富渠道**: 22 内置渠道 (领先 OpenClaw)
6. ✅ **丰富工具**: 45 内置工具
7. ✅ **向量内存**: SQLite FTS5 + 向量搜索
8. ✅ **安全沙盒**: 5 种沙盒后端

### 关键差距 (改进优先级排序)

#### 🔴 Critical (P0) - 对齐 Claude Agent SDK
1. **MCP 集成**: 实现 Model Context Protocol 客户端
2. **Agent Skills**: 技能框架和动态提示注入
3. **代码执行**: 代码生成工具调用模式

#### 🟡 High (P1) - 对齐 OpenClaw
4. **Agent 编排**: 多 Agent 注册表和路由
5. **插件系统**: 动态加载和发现机制
6. **钩子系统**: 生命周期事件框架
7. **网关架构**: Zap + Tokamak 高性能网关

#### 🟢 Medium (P2) - 生态完善
8. **Web UI**: 控制界面和配置管理
9. **健康监控**: 系统健康检查和诊断

### 技术选型决策

| 组件 | 选择 | 理由 |
|------|------|------|
| **HTTP/WebSocket** | Zap + Tokamak | 高性能异步 |
| **JSON 解析** | zimdjson | GB/s 级性能 |
| **数据库** | zig-sqlite | 已验证稳定 |
| **Redis** | zig-okredis | 零分配 |
| **MCP** | 自研 | 无现成库 |
| **Skills** | 自研 | 无现成库 |

### 发展方向
1. **MCP 优先**: 对接 Claude 生态, 扩展工具能力
2. **Skills 框架**: 模块化可复用工作流
3. **性能保持**: 始终维持 <1MB 内存优势
4. **渐进增强**: 保持 Zig 优势, 参考 OpenClaw/Claude SDK
5. **生态开放**: 开源协作, 社区驱动

### 关键成功指标
- MCP 服务器兼容 100%
- Agent Skills 加载 <100ms
- 内存占用保持 <10MB
- 启动时间 <100ms
- 单元测试覆盖率 >80%

---

**文档版本**: v1.3
**最后更新**: 2026-02-26
**更新内容**: 新增 Claude Agent SDK 分析、MCP 集成计划、Zig 生态 2025 更新
**下次审查**: 每周迭代会议
