# NullClaw 改进进度记录

**文档版本**: v1.0  
**开始日期**: 2026-02-27  
**基于计划**: PROMPT.md v1.5

---

## 📊 总体进度概览

| 阶段 | 名称 | 状态 | 进度 | 开始日期 | 完成日期 |
|------|------|------|------|----------|----------|
| Phase 0 | MCP 与 Agent Skills | ✅ 已完成 | 100% | 2026-02-26 | 2026-02-26 |
| Phase 1 | 核心基础 | 🔄 进行中 | 75% | 2026-02-26 | - |
| Phase 2 | 高级特性 | ⏳ 待开始 | 0% | - | - |
| Phase 3 | 生态完善 | ⏳ 待开始 | 0% | - | - |

---

## ✅ Phase 0: MCP 与 Agent Skills (已完成)

### 完成内容

#### 0.1 MCP 客户端实现 ✅
**文件**: `src/mcp.zig`  
**功能**:
- ✅ 实现 stdio 传输层
- ✅ 实现 JSON-RPC 2.0 协议
- ✅ McpServer 结构体,支持 connect/listTools/callTool
- ✅ 错误处理和重连机制

**代码示例**:
```zig
pub const McpServer = struct {
    pub fn connect(self: *Self, config: McpServerConfig) !void;
    pub fn listTools(self: *Self) ![]McpTool;
    pub fn callTool(self: *Self, name: []const u8, args: json.Value) !json.Value;
};
```

#### 0.2 MCP 工具桥接 ✅
**文件**: `src/mcp_bridge.zig`  
**功能**:
- ✅ initMcpTools 函数将 MCP 工具包装为 Tool vtable
- ✅ 与现有工具系统无缝集成
- ✅ 支持动态工具发现

#### 0.3 Agent Skills 框架 ✅
**文件**: `src/skills.zig`  
**功能**:
- ✅ Skill 结构体定义
- ✅ loadSkill 从路径加载技能
- ✅ listSkills 列出可用技能
- ✅ checkRequirements 验证依赖
- ✅ installSkillFromPath 安装技能
- ✅ 社区技能同步

**代码示例**:
```zig
pub const Skill = struct {
    name: []const u8,
    description: []const u8,
    tools: [][]const u8,
    requirements: [][]const u8,
    always: bool = false,
};

pub fn loadSkill(allocator: std.mem.Allocator, skill_path: []const u8) !Skill;
pub fn listSkills(allocator: std.mem.Allocator) ![]Skill;
```

#### 0.4 动态提示注入 ✅
**文件**: `src/agent/prompt.zig`  
**功能**:
- ✅ appendSkillsSection 函数
- ✅ always=true 技能每轮注入
- ✅ always=false 技能按需加载
- ✅ 渐进式上下文加载

**代码示例**:
```zig
pub fn appendSkillsSection(
    allocator: std.mem.Allocator,
    context: *AgentContext,
    skills: []const Skill,
) !void;
```

### 集成点
- ✅ main.zig: 启动时调用 initMcpTools
- ✅ agent/cli.zig: Agent 初始化时加载技能
- ✅ channel_loop.zig: 频道循环中集成 MCP 工具

### 内存记录
- **mem-1772119783-8535**: Phase 0 MCP & Agent Skills 完成记录

---

## 🔄 Phase 1: 核心基础 (进行中)

### 目标
建立核心架构基础,实现 Agent 编排、路由、钩子、插件和网关等核心能力。

### 任务列表

| ID | 任务 | 预计工时 | 依赖 | 状态 | 开始日期 | 完成日期 |
|----|------|---------|------|------|----------|----------|
| 1.1 | Agent 注册表系统 | 3-5 天 | 无 | ✅ 已完成 | 2026-02-26 | 2026-02-27 |
| 1.2 | 路由系统实现 | 5-7 天 | 1.1 | ✅ 已完成 | 2026-02-26 | 2026-02-27 |
| 1.3 | 钩子系统框架 | 5-7 天 | 无 | ✅ 已完成 | 2026-02-26 | 2026-02-27 |
| 1.4 | 插件清单系统 | 3-5 天 | 无 | ✅ 已完成 | 2026-02-26 | 2026-02-27 |
| 1.5 | 网关服务器架构 (Zap+Tokamak) | 7-10 天 | 1.1, 1.2 | ⏳ 待开始 | - | - |
| 1.6 | 沙盒系统基础 | 7-10 天 | 无 | ⏳ 待开始 | - | - |
| 1.7 | 上下文管理增强 | 5-7 天 | 无 | ✅ 已完成 | 2026-02-26 | 2026-02-27 |
| 1.8 | 工具策略系统 | 5-7 天 | 1.3 | ✅ 已完成 | 2026-02-27 | 2026-02-27 |

---

### ✅ Phase 1.1: Agent 注册表系统 (已完成)

**文件**: `src/agent/registry.zig`

**核心组件**:

#### AgentFactory
```zig
pub const AgentFactory = struct {
    id: []const u8,
    provider: Provider,
    model_name: []const u8,
    temperature: f64,
    max_tokens: ?u32,
    system_prompt_override: ?[]const u8,

    pub fn fromConfig(alloc, config, global_providers) !AgentFactory;
    pub fn createAgent(self, tools, mem, observer) !Agent;
};
```

#### AgentRegistry
```zig
pub const AgentRegistry = struct {
    factories: std.StringHashMapUnmanaged(AgentFactory),
    routing: []ChannelAgentRouting,

    pub fn fromConfig(alloc, config, global_providers) !AgentRegistry;
    pub fn selectAgent(self, channel_type, session_key) !*AgentFactory;
    pub fn getFactory(self, id) ?*AgentFactory;
};
```

**路由策略**:
- `sticky`: 相同会话总是路由到相同 Agent
- `round_robin`: 按顺序分配会话
- `random`: 随机选择 Agent
- `default`: 使用默认 Agent

**配置示例** (config.yaml):
```yaml
multi_agent:
  enabled: true
  agents:
    - id: claude-default
      provider: anthropic
      model: claude-sonnet-4
      temperature: 0.7
    - id: gpt4-coder
      provider: openai
      model: gpt-4-turbo
      temperature: 0.5
  routing:
    - channel_type: telegram
      mode: sticky
      agent_ids: [claude-default, gpt4-coder]
```

---

### ✅ Phase 1.3: 钩子系统框架 (已完成)

**文件**: `src/hooks/`

**核心组件**:

#### HookName (钩子事件类型)
```zig
pub const HookName = enum(u8) {
    // Gateway lifecycle
    gateway_start, gateway_stop,
    // Session lifecycle
    session_start, session_end,
    // Message flow
    message_received, message_sending, message_sent,
    // Agent lifecycle
    agent_start, agent_end,
    // Tool execution
    tool_before, tool_after, tool_result_persist,
    // History compaction
    compaction_before, compaction_after,
    // LLM interaction
    llm_input, llm_output,
};
```

#### HookRegistry
```zig
pub const HookRegistry = struct {
    hooks: std.AutoHashMap(HookName, std.ArrayList(Hook)),

    pub fn register(registry: *Self, hook: Hook) !void;
    pub fn getHooks(registry: *Self, name: HookName) []const Hook;
};
```

#### HookExecutor
```zig
pub const HookExecutor = struct {
    pub fn execute(executor: *Self, name: HookName, ctx: *Context) !ExecutionResult;
};
```

**使用示例**:
```zig
var registry = HookRegistry.init(allocator);
try registry.register(.{ .name = .message_received, .handler = myHandler });

var executor = HookExecutor.init(allocator, &registry);
try executor.execute(.message_received, &context);
```

---

### ✅ Phase 1.4: 插件清单系统 (已完成)

**文件**: `src/plugins/`

**核心组件**:

#### PluginManifest
```zig
pub const PluginManifest = struct {
    id: []const u8,
    name: []const u8,
    version: []const u8,
    kind: PluginKind,
    channels: [][]const u8,
    providers: [][]const u8,
    tools: [][]const u8,
    config_schema: ?ConfigSchema,

    pub fn loadFromFile(alloc, path) !PluginManifest;
    pub fn validate(manifest) !void;
};
```

#### PluginKind
```zig
pub const PluginKind = enum {
    channel,   // 通信渠道插件
    provider,  // LLM 提供商插件
    tool,      // Agent 工具插件
    skill,     // Agent 技能插件
    extension, // 通用扩展插件
};
```

#### PluginRegistry
```zig
pub const PluginRegistry = struct {
    plugins: std.StringHashMap(Plugin),
    tools: std.StringHashMap(ToolFactory),
    channels: std.StringHashMap(ChannelFactory),

    pub fn registerTool(registry: *Self, factory: ToolFactory) !void;
    pub fn registerChannel(registry: *Self, factory: ChannelFactory) !void;
    pub fn resolve(registry: *Self, plugin_id) ?Plugin;
};
```

**插件清单示例** (plugin.yaml):
```yaml
id: my-custom-tool
name: My Custom Tool
version: 1.0.0
kind: tool
description: A custom tool plugin
tools:
  - my_tool
config_schema:
  type: object
  properties:
    api_key:
      type: string
      description: API key for the tool
      required: true
```

---

### ✅ Phase 1.7: 上下文管理增强 (已完成)

**文件**: `src/agent/context_guard.zig`, `src/agent/token_counter.zig`

#### ContextWindowGuard
```zig
pub const ContextWindowGuard = struct {
    hard_min_tokens: u64 = 4096,
    warn_below_tokens: u64 = 8192,
    max_tokens: u64,

    pub fn evaluate(guard: *const Self, current_tokens: u64) GuardAction;
    pub fn shouldForceCompact(guard: *const Self, current_tokens: u64) bool;
    pub fn remainingTokens(guard: *const Self, current_tokens: u64) u64;
    pub fn usagePercent(guard: *const Self, current_tokens: u64) f64;
};

pub const GuardAction = union(enum) {
    ok: void,
    warn: u64,  // remaining tokens
    force_compact: void,
};
```

#### TokenCounter
```zig
pub const TokenCounter = struct {
    /// 智能估算 Token (支持英文/中文/代码)
    pub fn estimate(text: []const u8) u64;

    /// 简单估算 (chars / 4)
    pub fn estimateSimple(text: []const u8) u64;

    /// 估算消息 Token (含角色开销)
    pub fn estimateMessage(text: []const u8) u64;

    /// 获取语言分布
    pub fn getLanguageDistribution(text: []const u8) LanguageDistribution;
};
```

**Token 估算算法**:
- 英文: ~4 字符/Token
- 中文: ~1.5 字符/Token
- 代码: ~2.5 字符/Token
- 消息开销: +4 Tokens (角色标签)

---

### ✅ Phase 1.8: 工具策略系统 (已完成)

**实现日期**: 2026-02-27

**文件**:
- `src/tools/policy.zig` (主策略系统)
- `src/tools/policies/display_policy.zig` (显示策略)
- `src/tools/policies/sandbox_policy.zig` (沙盒策略)
- `src/tools/policies/permission_policy.zig` (权限策略)

**核心组件**:

#### PolicyDecision (策略决策)
```zig
pub const PolicyDecision = enum {
    allow,     // 允许执行
    deny,      // 拒绝执行
    hide,      // 对 LLM 隐藏工具
    modify,    // 修改工具参数

    pub fn combine(self: PolicyDecision, other: PolicyDecision) PolicyDecision;
};
```

#### ToolPolicy (策略接口)
```zig
pub const ToolPolicy = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub fn check(self: ToolPolicy, tool: []const u8, ctx: *Context) !PolicyDecision;
    pub fn name(self: ToolPolicy) []const u8;
    pub fn deinit(self: ToolPolicy, allocator: Allocator) void;
};
```

#### ToolPolicyPipeline (策略管道)
```zig
pub const ToolPolicyPipeline = struct {
    policies: std.ArrayList(ToolPolicy),
    allocator: Allocator,

    pub fn init(allocator: Allocator) ToolPolicyPipeline;
    pub fn addPolicy(self: *Self, policy: ToolPolicy) !void;
    pub fn check(self: *Self, tool: []const u8, ctx: *Context) !PolicyDecision;
    pub fn filterTools(self: *Self, allocator: Allocator, tools: []const []const u8, ctx: *Context) ![][]const u8;
};
```

#### Context (策略上下文)
```zig
pub const Context = struct {
    allocator: Allocator,
    user_id: ?[]const u8 = null,
    sandbox_mode: bool = false,
    autonomy_level: u8 = 50,  // 0-100
    workspace_allowed: bool = false,
    metadata: std.StringHashMap([]const u8),
};
```

**三种策略实现**:

##### 1. DisplayPolicy (显示策略)
控制工具在 LLM 上下文中的可见性:

```zig
pub const Condition = enum {
    high_autonomy,      // autonomy_level >= 70
    workspace_allowed,  // workspace_allowed == true
    sandbox_mode,       // sandbox_mode == true
    always,             // 总是应用
    never,              // 从不应用
};

pub const Action = enum {
    show,   // 显示工具
    hide,   // 隐藏工具
};

pub const DisplayPolicy = struct {
    pub fn init(allocator: Allocator) DisplayPolicy;
    pub fn addRule(self: *DisplayPolicy, allocator: Allocator, rule: Rule) !void;
    pub fn policy(self: *DisplayPolicy) ToolPolicy;
};
```

**使用示例**:
```zig
var policy = DisplayPolicy.init(allocator);
defer policy.deinit(allocator);

// 仅在高自主模式下显示 shell 工具
try policy.addRule(allocator, .{
    .tools = &[_][]const u8{"shell"},
    .condition = .high_autonomy,
    .action = .show,
});
```

##### 2. SandboxPolicy (沙盒策略)
沙盒环境下的工具限制:

```zig
pub const SandboxMode = enum {
    disabled,   // 无沙盒
    permissive, // 宽松模式
    strict,     // 严格模式
};

pub const Action = enum {
    block,  // 阻止工具
    allow,  // 允许工具
};

pub const SandboxPolicy = struct {
    pub fn init(allocator: Allocator) SandboxPolicy;
    pub fn addRule(self: *SandboxPolicy, allocator: Allocator, rule: Rule) !void;
    pub fn policy(self: *SandboxPolicy) ToolPolicy;
};
```

**使用示例**:
```zig
var policy = SandboxPolicy.init(allocator);
defer policy.deinit(allocator);

// 在严格沙盒模式下阻止危险工具
try policy.addRule(allocator, .{
    .tools = &[_][]const u8{ "shell", "spawn", "file_write" },
    .sandbox_mode = .strict,
    .action = .block,
});
```

##### 3. PermissionPolicy (权限策略)
基于用户的细粒度访问控制:

```zig
pub const EntryType = enum {
    allow,
    deny,
    hide,
};

pub const PermissionPolicy = struct {
    pub fn init(allocator: Allocator) PermissionPolicy;
    pub fn addAllow(self: *Self, user: []const u8, tool: []const u8) !void;
    pub fn addDeny(self: *Self, user: []const u8, tool: []const u8) !void;
    pub fn addHide(self: *Self, user: []const u8, tool: []const u8) !void;
    pub fn policy(self: *Self) ToolPolicy;
};
```

**使用示例**:
```zig
var policy = PermissionPolicy.init(allocator);
defer policy.deinit(allocator);

// 允许所有用户使用安全工具
try policy.addAllow("*", "file_read");
try policy.addAllow("*", "web_search");

// 拒绝非信任用户使用危险工具
try policy.addDeny("untrusted", "shell");
try policy.addDeny("untrusted", "spawn");

// 对普通用户隐藏管理工具
try policy.addHide("regular", "admin_panel");
```

**集成到工具系统**:

在 `src/tools/root.zig` 中添加了策略过滤函数:

```zig
pub fn filterToolsByPolicy(
    allocator: std.mem.Allocator,
    tools: []const Tool,
    policy_pipeline: *policy.ToolPolicyPipeline,
    ctx: *policy.Context,
) ![]Tool;
```

**配置示例** (config.yaml):

```yaml
tool_policies:
  enabled: true

  # 工具显示策略
  display:
    - tools: [file_read, file_write]
      condition: "workspace_allowed"
      action: "show"

    - tools: [shell, spawn]
      condition: "high_autonomy"
      action: "show"

  # 沙盒策略
  sandbox:
    - tools: [shell, spawn, file_write]
      sandbox_mode: "strict"
      action: "block"

  # 权限策略
  permissions:
    allowlist:
      - user: "*"
        tools: [file_read, web_search]

    denylist:
      - user: "untrusted"
        tools: [shell, spawn, file_delete]
```

**测试覆盖**:
- ✅ PolicyDecision.combine (组合逻辑)
- ✅ ToolPolicyPipeline (空管道、策略组合、工具过滤)
- ✅ DisplayPolicy (高自主模式、工作区权限、隐藏动作)
- ✅ SandboxPolicy (严格模式、非沙盒模式、通配符匹配)
- ✅ PermissionPolicy (允许所有、拒绝特定用户、通配符工具、隐藏工具、规则组合)

**代码统计**:
- policy.zig: ~310 行
- display_policy.zig: ~220 行
- sandbox_policy.zig: ~210 行
- permission_policy.zig: ~240 行
- **总计**: ~980 行

**设计亮点**:
1. **类型擦除接口**: 使用 vtable 实现策略的统一接口
2. **策略组合**: 多个策略可以同时生效,采用最 restrictive 决策
3. **上下文感知**: 策略决策基于运行时上下文 (用户、沙盒模式、自主级别等)
4. **通配符支持**: 用户和工具匹配支持 "*" 通配符
5. **条件显示**: 支持基于复杂条件的工具可见性控制

**对标 OpenClaw**:
- ✅ ToolPolicyPipeline ≈ tool-policy-pipeline
- ✅ PolicyDecision (allow/deny/hide/modify)
- ✅ 三种基础策略 (display/sandbox/permission)
- ✅ 集成到工具系统

---

## ⏳ Phase 2: 高级特性 (待开始)

### 目标
实现高级编排能力,包括子 Agent、绑定系统、插件动态加载等。

### 任务列表

| ID | 任务 | 预计工时 | 依赖 | 状态 |
|----|------|---------|------|------|
| 2.1 | 子 Agent 编排 | 7-10 天 | 1.1, 1.2 | ⏳ 待开始 |
| 2.2 | 绑定系统 | 5-7 天 | 1.2 | ⏳ 待开始 |
| 2.3 | Agent 通信机制 | 5-7 天 | 1.1 | ⏳ 待开始 |
| 2.4 | 插件动态加载 | 7-10 天 | 1.4 | ⏳ 待开始 |
| 2.5 | 插件发现机制 | 3-5 天 | 2.4 | ⏳ 待开始 |
| 2.6 | 生命周期管理 | 5-7 天 | 1.3 | ⏳ 待开始 |
| 2.7 | 错误恢复策略 | 5-7 天 | 1.1 | ⏳ 待开始 |
| 2.8 | 流式优化 | 3-5 天 | 无 | ⏳ 待开始 |

---

## ⏳ Phase 3: 生态完善 (待开始)

### 目标
完善生态系统,提供 Web 界面、设备配对、健康监控等功能。

### 任务列表

| ID | 任务 | 预计工时 | 依赖 | 状态 |
|----|------|---------|------|------|
| 3.1 | Web 控制界面 | 10-14 天 | 1.5 | ⏳ 待开始 |
| 3.2 | 设备配对系统 | 7-10 天 | 1.5 | ⏳ 待开始 |
| 3.3 | 健康监控增强 | 5-7 天 | 1.5 | ⏳ 待开始 |
| 3.4 | 日志诊断系统 | 5-7 天 | 无 | ⏳ 待开始 |
| 3.5 | 配置管理 UI | 5-7 天 | 3.1 | ⏳ 待开始 |
| 3.6 | 审计日志 | 5-7 天 | 1.8 | ⏳ 待开始 |

---

## 📝 实现详情

### [2026-02-27] Phase 1.8 工具策略系统已完成

**当前状态**: Phase 1 进度达到 75% (6/8 任务完成)

**最新完成任务**: Phase 1.8 - 工具策略系统 ✅

**实现内容**:
- `src/tools/policy.zig` (~310 行) - 主策略系统
  - PolicyDecision (allow/deny/hide/modify)
  - ToolPolicy trait (类型擦除接口)
  - ToolPolicyPipeline (策略管道)
  - Context (策略上下文)

- `src/tools/policies/display_policy.zig` (~220 行) - 显示策略
  - 控制工具在 LLM 上下文中的可见性
  - 支持条件: high_autonomy, workspace_allowed, sandbox_mode, always, never

- `src/tools/policies/sandbox_policy.zig` (~210 行) - 沙盒策略
  - 沙盒环境下的工具限制
  - 支持模式: disabled, permissive, strict

- `src/tools/policies/permission_policy.zig` (~240 行) - 权限策略
  - 基于用户的细粒度访问控制
  - 支持 allowlist/denylist 和通配符

**测试覆盖**: ✅ 全部通过
- PolicyDecision.combine (组合逻辑)
- ToolPolicyPipeline (空管道、策略组合、工具过滤)
- DisplayPolicy (高自主模式、工作区权限、隐藏动作)
- SandboxPolicy (严格模式、非沙盒模式、通配符匹配)
- PermissionPolicy (允许所有、拒绝特定用户、通配符工具、隐藏工具、规则组合)

**设计亮点**:
1. **类型擦除接口**: 使用 vtable 实现策略的统一接口
2. **策略组合**: 多个策略可以同时生效,采用最 restrictive 决策
3. **上下文感知**: 策略决策基于运行时上下文 (用户、沙盒模式、自主级别等)
4. **通配符支持**: 用户和工具匹配支持 "*" 通配符
5. **条件显示**: 支持基于复杂条件的工具可见性控制

**代码统计**: ~980 行 (policy.zig + 3 个策略文件)

**已完成任务** (6/8):

1. **Phase 1.1 - Agent 注册表系统** ✅
   - 文件: `src/agent/registry.zig`
   - 实现: AgentFactory, AgentRegistry
   - 路由策略: sticky, round_robin, random, default

2. **Phase 1.2 - 路由系统实现** ✅ (集成在 1.1 中)
   - ChannelAgentRouting 配置
   - 多种路由模式支持

3. **Phase 1.3 - 钩子系统框架** ✅
   - 文件: `src/hooks/*.zig`
   - 组件: HookName, Hook, HookRegistry, HookExecutor
   - 事件类型: 15 种生命周期事件

4. **Phase 1.4 - 插件清单系统** ✅
   - 文件: `src/plugins/*.zig`
   - 组件: PluginManifest, PluginRegistry, PluginLoader
   - 插件类型: 5 种 (channel/provider/tool/skill/extension)

5. **Phase 1.7 - 上下文管理增强** ✅
   - 文件: `src/agent/context_guard.zig`, `src/agent/token_counter.zig`
   - 组件: ContextWindowGuard, TokenCounter
   - 功能: Token 估算、上下文窗口保护、语言检测

6. **Phase 1.8 - 工具策略系统** ✅ (NEW)
   - 文件: `src/tools/policy.zig`, `src/tools/policies/*.zig`
   - 组件: ToolPolicyPipeline, DisplayPolicy, SandboxPolicy, PermissionPolicy
   - 功能: 细粒度工具访问控制策略

**待完成任务** (2/8):

7. **Phase 1.5 - 网关服务器架构** ⏳ (需要 Zig 依赖 Zap+Tokamak)
8. **Phase 1.6 - 沙盒系统基础** ⏳

**代码统计**:
- Agent 注册表: ~471 行 (src/agent/registry.zig)
- 钩子系统: ~500 行 (src/hooks/)
- 插件系统: ~800 行 (src/plugins/)
- 上下文管理: ~430 行 (context_guard.zig + token_counter.zig)
- 工具策略: ~980 行 (policy.zig + 3 个策略文件)
- **总计**: ~3180+ 行高质量 Zig 代码

**下一步计划**:
1. 开始 Phase 1.6: 沙盒系统基础 (无外部依赖)
2. 研究 Phase 1.5: 网关服务器架构 (需要评估 Zap+Tokamak 集成)

**预计完成时间**:
- Phase 1.6 (沙盒系统): 7-10 天
- Phase 1.5 (网关服务器): 7-10 天
- **Phase 1 完成总计**: 预计 2-3 周

**Phase 1 进度**: 75% (6/8 完成) 🎯

---

### [2026-02-26] Phase 1 任务创建完成

**创建的任务**: (已在 2026-02-27 完成并验证)

1. **task-1772199642-fd21**: Phase 1.1 - Agent 注册表系统 (P1) ✅
2. **task-1772199645-e06a**: Phase 1.3 - 钩子系统框架 (P1) ✅
3. **task-1772199648-b92d**: Phase 1.4 - 插件清单系统 (P1) ✅
4. **task-1772199650-cf92**: Phase 1.7 - 上下文管理增强 (P2) ✅

**实现发现**: 这些任务在代码库中已经实现,本次迭代进行了验证和文档记录。

---

## 🎯 关键里程碑

- [x] **M0**: Phase 0 完成 - MCP 与 Agent Skills 实现 (2026-02-26)
- [ ] **M1**: Phase 1 完成 - 核心基础建立 (预计 6 周)
- [ ] **M2**: Phase 2 完成 - 高级特性实现 (预计 12 周)
- [ ] **M3**: Phase 3 完成 - 生态完善 (预计 16 周)

---

## 📊 技术栈决策

| 组件 | 选择 | 理由 |
|------|------|------|
| HTTP/WebSocket | Zap + Tokamak | 高性能异步 |
| JSON 解析 | zimdjson | GB/s 级性能 |
| 数据库 | zig-sqlite | 已验证稳定 |
| Redis | zig-okredis | 零分配 |
| MCP | 自研 | 无现成库 |
| Skills | 自研 | 无现成库 |

---

## 🔍 当前焦点

**正在处理**: Phase 1 核心任务持续推进中 (6/8 = 75%)

**最新进展** (2026-02-27):
- ✅ Agent 注册表系统 (registry.zig)
- ✅ 路由系统 (集成在 registry.zig)
- ✅ 钩子系统框架 (hooks/)
- ✅ 插件清单系统 (plugins/)
- ✅ 上下文管理增强 (context_guard.zig, token_counter.zig)
- ✅ 工具策略系统 (policy.zig, policies/) - **刚刚完成!**

**下一步优先级**:
1. **Phase 1.6**: 沙盒系统基础 (无外部依赖, 可立即开始)
2. **Phase 1.5**: 网关服务器架构 (需要 Zap+Tokamak 集成研究)

**阻塞问题**: 无

**下次更新**: Phase 1.6 或 Phase 1.5 实现开始后

