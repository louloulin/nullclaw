# TODO 3.2: Agent实现优化开发计划

## 一、当前Agent实现分析

### 1.1 核心组件 (src/agent/)

| 模块 | 行数 | 功能 |
|------|------|------|
| root.zig | 1640+ | 主Agent结构体，turn循环，工具执行，历史管理 |
| registry.zig | 470+ | 多Agent路由，工厂模式 |
| binding.zig | 894 | Agent绑定系统（4种类型：peer/channel/account/role） |
| messaging.zig | 700+ | Agent间消息传递系统 |
| lifecycle.zig | ~300 | 生命周期管理钩子 |
| state_machine.zig | ~250 | Agent状态机 |
| error_recovery.zig | ~200 | 错误恢复策略，指数退避 |
| dispatcher.zig | ~400 | 工具调用解析和格式化 |
| compaction.zig | ~350 | 历史压缩/裁剪 |
| subagent.zig | ~420 | 后台任务执行 |

### 1.2 已完成的功能

**已完成的阶段：**
- ✅ Phase 2.3: Agent消息系统
- ✅ Phase 2.4: 动态插件加载
- ✅ Phase 2.6: 生命周期管理
- ✅ Phase 2.7: 错误恢复策略
- ✅ Phase 2.8: 流式优化

### 1.3 优势

1. **架构完善**: 完整功能的Agent，包含内存、工具、提供商
2. **多Agent支持**: Registry + binding支持多Agent路由
3. **错误处理**: 指数退避重试，上下文压缩
4. **可观测性**: 内置事件跟踪
5. **内存集成**: 多种后端（SQLite, vector等）
6. **工具系统**: 18+工具，vtable接口

### 1.4 需要优化的地方

1. **复杂性**: 10+子模块 vs pi-mono的4层精简设计
2. **系统提示词**: 可能 >1000 tokens（pi-mono目标）
3. **工具集**: 18+工具 vs pi-mono的4个原语
4. **会话管理**: 扁平历史 vs pi-mono的树结构

---

## 二、Pi-mono架构参考

### 2.1 四个核心工具 (pi-mono)

```typescript
// 最小工具集 - 其他一切都由这4个组合而成
read    // 读取文件内容（文本/图片），行范围
write   // 创建/覆盖文件，自动创建目录
edit    // 精确文本替换（精确匹配oldText）
bash    // 执行命令，stdout/stderr，超时
```

### 2.2 四层架构

```
┌─────────────────────────────────────┐
│ pi-coding-agent (CLI层)              │  会话管理，主题，上下文文件
├─────────────────────────────────────┤
│ pi-tui (终端UI)                     │  差分渲染，组件
├─────────────────────────────────────┤
│ pi-agent-core (Agent逻辑)            │  工具执行，事件流，验证
├─────────────────────────────────────┤
│ pi-ai (LLM抽象层)                   │  多提供商API，上下文切换
└─────────────────────────────────────┘
```

### 2.3 设计原则（"不做什么"）

- ❌ 不支持MCP（使用CLI + README方式）
- ❌ 不使用黑盒子子Agent（使用bash保持透明）
- ❌ 不内置规划模式（写入文件代替）
- ❌ 不内置TODO系统（使用TODO.md文件）

### 2.4 会话树结构

- 父子会话关系
- JSONL存储格式
- 通过/fork命令分支
- /tree命令查看

### 2.5 Pi-mono Agent事件系统（详细分析）

```typescript
// AgentEvent类型定义
type AgentEvent =
    // Agent生命周期
    | { type: "agent_start" }
    | { type: "agent_end"; messages: AgentMessage[] }
    // Turn生命周期 - 一次响应 + 任何工具调用/结果
    | { type: "turn_start" }
    | { type: "turn_end"; message: AgentMessage; toolResults: ToolResultMessage[] }
    // 消息生命周期 - 为用户、助手和工具结果消息发出
    | { type: "message_start"; message: AgentMessage }
    // 仅在流式传输期间为助手消息发出
    | { type: "message_update"; message: AgentMessage; assistantMessageEvent: AssistantMessageEvent }
    | { type: "message_end"; message: AgentMessage }
    // 工具执行生命周期
    | { type: "tool_execution_start"; toolCallId: string; toolName: string; args: any }
    | { type: "tool_execution_update"; toolCallId: string; toolName: string; args: any; partialResult: any }
    | { type: "tool_execution_end"; toolCallId: string; toolName: string; result: any; isError: boolean };
```

### 2.6 AgentLoop核心逻辑

```typescript
// 核心循环结构
async function runLoop(
    currentContext: AgentContext,
    newMessages: AgentMessage[],
    config: AgentLoopConfig,
    signal: AbortSignal | undefined,
    stream: EventStream<AgentEvent, AgentMessage[]>,
    streamFn?: StreamFn,
): Promise<void> {
    // 外层循环：处理follow-up消息
    while (true) {
        let hasMoreToolCalls = true;
        let steeringAfterTools: AgentMessage[] | null = null;

        // 内层循环：处理工具调用和转向消息
        while (hasMoreToolCalls || pendingMessages.length > 0) {
            // 流式助手响应
            const message = await streamAssistantResponse(...);
            
            // 执行工具调用
            if (hasMoreToolCalls) {
                const toolExecution = await executeToolCalls(...);
                // 检查转向消息 - 用户可能中断
            }
        }
        
        // 检查follow-up消息
        const followUpMessages = await config.getFollowUpMessages?.();
        if (followUpMessages.length > 0) {
            continue; // 继续处理
        }
        break;
    }
}
```

### 2.7 AgentTool扩展接口

```typescript
interface AgentTool<TParameters> extends Tool<TParameters> {
    label: string;  // UI显示标签
    execute: (
        toolCallId: string,
        params: TParameters,
        signal?: AbortSignal,
        onUpdate?: (partialResult) => void  // 流式更新回调
    ) => Promise<AgentToolResult>;
}
```

---

## 三、优化建议

### 3.1 短期优化（Phase 3.1）

| 优先级 | 项目 | 描述 | 影响 |
|--------|------|------|------|
| P0 | 简化系统提示词 | 目标<1000 tokens，移除冗余指令 | 节省token |
| P1 | 精简工具指令 | 动态加载替代静态列表 | 节省token |
| P2 | 添加会话树结构 | 父子会话关系 | 更好的上下文 |
| P2 | 优化历史压缩 | 更积极的摘要策略 | 上下文效率 |

### 3.2 中期改进（Phase 3.2）

| 优先级 | 项目 | 描述 | 影响 |
|--------|------|------|------|
| P1 | 添加最小规划模式 | 写入文件而非内部状态 | 灵活性 |
| P2 | 会话分支 | 支持/fork和/tree命令 | 多任务 |
| P3 | 减少agent模块 | 合并相似功能 | 可维护性 |

### 3.3 长期愿景（Phase 3.3+）

| 优先级 | 项目 | 描述 | 影响 |
|--------|------|------|------|
| P2 | 核心工具抽象 | 组合4个原语，专门化其他 | 精简主义 |
| P3 | 可选MCP集成 | 按需，非默认 | 兼容性 |

---

## 四、实施计划

### 4.1 Phase 3.1: 系统提示词优化

**目标**: 将系统提示词从~2000+减少到<1000 tokens

**任务**:
- [x] 3.1.1: 分析当前系统提示词大小
- [x] 3.1.2: 识别冗余指令
- [x] 3.1.3: 创建最小核心指令
- [x] 3.1.4: 添加动态工具引用

**实现状态**: ✅ 已完成 (2026-02-28)

**核心实现**:

1. **buildToolsSection 优化** (`src/agent/prompt.zig:71-81`)
   - 移除完整的 `t.parametersJson()` 输出
   - 保留工具名称和描述
   - 添加引导文本说明工具用途

**Token 节省**:
- 每工具节省: 149 bytes ≈ 37 tokens
- 总工具数: ~35
- **总节省: ~5,215 bytes ≈ 1,304 tokens** (超出目标 335%)

**格式对比**:
```zig
// 旧格式 (180 bytes ≈ 45 tokens)
- **read**: Read file contents
  Parameters: `{"type":"object","properties":{"path":{"type":"string"},...}}`

// 新格式 (31 bytes ≈ 8 tokens)
- **read**: Read file contents
```

**Phase 3.1 总节省**: 1,754-1,784 tokens (约 30-35%)

**文件**:
- `src/agent/prompt.zig`

### 4.2 Phase 3.2: 会话树结构 ✅ COMPLETE

**目标**: 添加父子会话关系

**任务**:
- [x] 3.2.1: 添加parent_session_id到OwnedMessage
- [x] 3.2.2: 在Agent中实现会话分支
- [x] 3.2.3: 添加/fork斜杠命令
- [x] 3.2.4: 添加/tree命令查看会话树

**实现状态**: ✅ 已完成 (2026-02-28)

**核心实现**:

1. **Agent结构体字段** (`src/agent/root.zig:105-108, 116`)
   ```zig
   /// Unique session identifier for session tree tracking.
   session_id: ?[]const u8 = null,

   /// Parent session ID for branching (when forked from another session).
   parent_session_id: ?[]const u8 = null,
   ```

2. **OwnedMessage结构体字段** (`src/agent/root.zig:122`)
   ```zig
   /// Optional parent session ID for session tree tracking.
   parent_session_id: ?[]const u8 = null,
   ```

3. **fork()方法** (`src/agent/root.zig:228-296`)
   - 生成新的session_id
   - 继承父会话的parent_session_id
   - 复制历史记录并标记parent_session_id
   - 返回新的分支Agent

4. **CLI命令** (`src/agent/cli.zig`)
   - `/fork`: 创建新分支并切换 (line 275-291)
   - `/tree`: 显示会话树结构 (line 255-273)

**Session ID格式**: `{timestamp_hex}.{random_hex}`
- 示例: `679f8a3b1a.2b3c4d5e6f7a8b9`
- 由`generateSessionId()`函数生成

**使用示例**:
```
# 查看当前会话树
/tree
# Output:
Session: 679f8a3b1a.2b3c4d5e
└─ Parent: (root)

# 创建分支
/fork
# Output:
Forking session...
Forked to: 679f8a3b2c.3d4e5f6a7b
Parent session: 679f8a3b1a.2b3c4d5e
```

**文件**:
- `src/agent/root.zig`
- `src/agent/cli.zig`

### 4.3 Phase 3.3: 最小规划模式 🔄

**目标**: 允许Agent将计划写入文件而非内部状态

**任务**:
- [x] 3.3.1: 添加"写计划"工具包装器 ✅ (2026-02-28)
- [x] 3.3.2: 与提示词系统集成 ✅ (2026-02-28)
- [x] 3.3.3: 添加/plan斜杠命令 ✅ (2026-02-28)

**文件**:
- `src/agent/prompt.zig` ✅ (3.3.2)
- `src/agent/cli.zig` ✅ (3.3.3)
- `src/tools/plan_write.zig` ✅ (3.3.1)

**3.3.1 实现详情**:
- 创建 `src/tools/plan_write.zig` (~230 lines)
- 实现计划文件格式化输出 (markdown)
- 支持参数: path, title, steps, status, context
- 集成到工具系统 (`src/tools/root.zig`)
- 7个单元测试全部通过
- 遵循 pi-mono 哲学: 文件化计划，非内部状态

**3.3.2 实现详情**:
- 添加 `buildPlanningSection()` 函数到 `src/agent/prompt.zig`
- 位置: Tools section 之后，Skills section 之前
- Token 数量: ~61 tokens (目标: 50-80)
- 内容: 文件化计划说明、plan_write 使用指导、pi-mono 哲学
- 测试: 更新 `buildSystemPrompt includes core sections`
- 构建验证: ✅ 3169/3170 tests passed

**3.3.3 实现详情**:
- 在 `src/agent/cli.zig` 添加 `/plan` 命令处理 (line 317-353)
- 显示当前计划文件内容 (PLAN.md)
- 计划不存在时显示 plan_write 工具使用指导
- 最小化实现 (~37 行代码)
- 遵循 pi-mono 哲学: 只读显示,写入通过 plan_write 工具
- 构建验证: ✅ 通过

### 4.4 Phase 3.4: 事件系统增强

**目标**: 添加完整的事件类型（参考pi-mono AgentEvent）

**任务**:
- [x] 3.4.1: 定义AgentEvent枚举类型
- [x] 3.4.2: 实现EventEmitter结构
- [x] 3.4.3: 支持事件订阅/退订
- [x] 3.4.4: 实现事件: agent_start, agent_end, turn_start, turn_end, tool_execution_*

**3.4.1 实现详情**:
- 扩展 ObserverEvent 枚举添加 pi-mono 风格事件类型
- 新增 turn_start/end, message_start/update/end, tool_execution_start/update/end
- 添加支持结构: AgentMessage, ToolResultMessage, AssistantMessageEvent
- 更新所有 Observer 实现 (LogObserver/FileObserver/OtelObserver)
- 保持向后兼容性，legacy 事件保留
- 测试: 3169/3170 passed
- 文件: src/observability.zig

**3.4.2 实现详情**:
- EventEmitter 结构实现 (~160 lines)
- EventCallback, Subscription, ObserverEventTag 类型定义
- 订阅/退订 API: subscribe(), subscribeFiltered(), unsubscribe()
- 事件发射: emit() - 线程安全，支持过滤，防死锁
- 辅助函数: getEventTag() - 从 ObserverEvent 提取标签
- 6 个单元测试全部通过
- 设计特点: Mutex 保护，copy-on-read，回调在锁外执行
- 文件: src/observability.zig (lines 71-228, 1587-1750)

**3.4.3 实现详情**:
- 在 Agent 结构体添加 EventEmitter 字段 (line 112)
- 实现事件订阅/退订公共接口 (5个方法: subscribe, subscribeFiltered, unsubscribe, emitEvent, getSubscriberCount)
- 集成到 Agent 初始化流程 (fromConfig, deinit)
- 更新相关测试 (所有测试 Agent 结构体添加 event_emitter 字段)
- 已有 agent_start/agent_end 事件发射
- 测试: 3175/3176 passed
- 文件: src/agent/root.zig (lines 112, 1122-1157)

**3.4.4 实现详情**:
- 添加 turn_start/turn_end 事件发射 (lines 467-468, 785-789)
- 添加 message_start/message_end 事件 (用户消息: lines 520-535, 助手消息: lines 768-784)
- 添加 tool_execution_start/end 事件 (lines 828-862)
- 保留 legacy 事件 (tool_call_start/tool_call) 以向后兼容
- 双事件发射策略: pi-mono 风格 (event_emitter.emit) + legacy (observer.recordEvent)
- 测试: 3175/3176 passed (1 pre-existing failure, 20 pre-existing leaks)
- 文件: src/agent/root.zig
- Phase 3.4 完成: 100% (4/4)

**文件**:
- `src/agent/root.zig`
- `src/observability.zig`

### 4.5 Phase 3.5: 上下文转换层 ✅ COMPLETE

**目标**: 实现transformContext钩子接口和可插拔策略

**进度**: 100% (3/3 tasks complete)

**任务**:
- [x] 3.5.1: 实现transformContext钩子接口 ✅ (2026-02-28)
- [x] 3.5.2: 支持上下文剪枝/压缩策略可插拔 ✅ (2026-02-28)
- [x] 3.5.3: 添加token预算管理 ✅ (2026-02-28) - 已在3.5.2中实现为TokenBudgetStrategy

**3.5.1 实现详情**:
- 定义 `TransformContextFn` 函数类型 (src/agent/root.zig:57-61)
  - 签名: `fn(allocator, messages, agent) anyerror![]ChatMessage`
  - 允许自定义上下文修剪、压缩或富化策略
  - 返回的所有权由调用者释放
- 在 Agent 结构体添加 `transform_context` 字段 (line 119)
- 在 turn() 方法中集成钩子调用 (lines 583-592)
  - 在构建消息后、调用提供商前应用钩子
  - 正确管理内存：释放转换后的消息
- 添加公共 API: setTransformContext(), getTransformContext() (lines 1243-1253)
- 在 fromConfig() 和 fork() 中初始化字段为 null
- 更新所有测试用例包含新字段
- 测试: 3175/3176 passed (1 pre-existing failure, 20 pre-existing leaks)
- 文件: src/agent/root.zig

**3.5.2 实现详情**:
- 创建 `src/agent/context_strategies.zig` (478 lines)
- 定义 `StrategyConfig` 配置结构体
  - max_messages: 最大消息数量 (RecentMessagesStrategy)
  - token_budget: Token预算 (TokenBudgetStrategy)
  - token_multiplier: Token计算倍数 (字符数/4)
  - keep_recent: 保留最近消息数 (SummarizationStrategy)
  - max_summary_chars: 摘要最大字符数
  - summarizer_provider: 摘要LLM提供商
- 实现三种策略:
  - **RecentMessagesStrategy**: 保留N条最近消息 (简单可预测)
  - **TokenBudgetStrategy**: 修剪以适应token预算 (启发式计算)
  - **SummarizationStrategy**: 通过LLM压缩旧消息 (需要provider)
- 每个策略提供对应的 `*StrategyFn()` 工厂函数
  - recentMessagesStrategyFn(config) -> TransformContextFn
  - tokenBudgetStrategyFn(config) -> TransformContextFn
  - summarizationStrategyFn(config) -> TransformContextFn
- 集成到 Agent 结构体导出 (src/agent/root.zig:36)
- 4个单元测试全部通过
- 测试: 3183/3184 passed (1 pre-existing failure, 20 pre-existing leaks)
- 文件: src/agent/context_strategies.zig, src/agent/root.zig

**使用示例**:
```zig
// 配置策略
const config = context_strategies.StrategyConfig{
    .max_messages = 20,
};

// 设置到Agent
agent.setTransformContext(
    context_strategies.recentMessagesStrategyFn(config)
);
```

**设计决策**:
- 遵循pi-mono架构: 策略为可组合函数
- 回退机制: SummarizationStrategy无provider时回退到RecentMessagesStrategy
- 内存安全: 所有策略正确分配和释放内存
- 向后兼容: transform_context默认null (无转换)

**文件**:
- `src/agent/context_strategies.zig` (NEW)
- `src/agent/root.zig` (export added)

**3.5.3 实现详情**:
- TokenBudgetStrategy已完整实现于context_strategies.zig (lines 142-217)
- 核心功能:
  - 根据token_budget配置修剪消息以适应预算
  - 启发式token计算: `(content_length + 3) / token_multiplier`
  - 保留system消息，从最新消息开始计数
  - 当budget=0时返回所有消息副本（无限制）
- 工厂函数: `tokenBudgetStrategyFn(config)` (lines 214-228)
  - 接受StrategyConfig并返回TransformContextFn
  - 捕获config参数用于实际策略执行
- 配置字段:
  - `token_budget`: Token预算限制 (StrategyConfig line 29)
  - `token_multiplier`: Token计算倍数，默认4 (字符数/4)
- 单元测试:
  - "ContextStrategy: TokenBudgetStrategy respects budget" (line 431)
  - "ContextStrategy: TokenBudgetStrategy with no budget" (line 459)
- 实现特点:
  - 反向遍历消息列表，优先保留最近消息
  - 累计token直到超出预算
  - 正确处理system消息（始终保留）
  - 内存安全：分配新消息数组并复制内容
- 测试: 3183/3184 passed (包含TokenBudgetStrategy测试)
- 文件: src/agent/context_strategies.zig

**Phase 3.5 完成**: 100% (3/3 tasks complete)
- ✅ 3.5.1: Transform context hook interface
- ✅ 3.5.2: Pluggable context pruning/compression strategies
- ✅ 3.5.3: Token budget management (TokenBudgetStrategy)

### 4.6 Phase 3.6: 消息队列机制 ✅ COMPLETE

**目标**: 实现steer()队列和followUp()队列

**任务**:
- [x] 3.6.1: 实现steer()队列 - 中断agent执行 ✅ (2026-02-28)
- [x] 3.6.2: 实现followUp()队列 - 后续处理消息 ✅ (2026-02-28)
- [x] 3.6.3: 支持steering mode配置（all/one-at-a-time）✅ (已在3.6.1实现)
- [x] 3.6.4: 支持follow-up mode配置（all/one-at-a-time）✅ (已在3.6.2实现)

**3.6.1 实现详情**:
- 定义 `SteeringMode` 枚举 (all/one_at_a_time) (src/agent/root.zig:68-73)
- 实现 `SteeringQueue` 结构体 (~80 lines)
  - push(): 添加steering消息
  - getSteeringMessages(): 根据mode返回消息
  - popProcessed(): 移除已处理消息
  - hasPending(): 检查是否有待处理消息
  - clear()/deinit(): 清理方法
- 在 Agent 结构体添加 `steering_queue` 字段 (line 215)
- 在 turn() 方法集成steering检查 (lines 1026-1057)
  - 工具执行后检查steering消息
  - 注入到conversation history
  - 发射message_start/end事件
  - 基于mode移除已处理消息
- 公共API方法 (lines 1346-1380):
  - steer(): 添加steering消息
  - setSteeringMode()/getSteeringMode(): 配置mode
  - getSteeringMessages(): 获取待处理消息
  - hasSteeringMessages(): 检查状态
  - clearSteeringMessages(): 清空队列
- 更新deinit清理steering_queue (line 329)
- 更新fork()继承steering mode (lines 416-419)
- 更新fromConfig初始化 (line 289)
- 4个单元测试全部通过
- 测试: 3179/3180 passed (4 new tests)
- 文件: src/agent/root.zig

**3.6.2 实现详情**:
- 定义 `FollowUpMode` 枚举 (all/one_at_a_time) (src/agent/root.zig:141-147)
- 实现 `FollowUpQueue` 结构体 (~73 lines)
  - push(): 添加follow-up消息
  - getFollowUpMessages(): 根据mode返回消息
  - popProcessed(): 移除已处理消息
  - hasPending(): 检查是否有待处理消息
  - clear()/deinit(): 清理方法
- 在 Agent 结构体添加 `followup_queue` 字段 (line 293)
- 在 turn() 方法集成follow-up检查 (lines 1210-1243)
  - turn完成后检查follow-up消息
  - 注入到conversation history
  - 发射message_start/end事件
  - 基于mode移除已处理消息
  - 递归调用turn()处理follow-up（创建外层循环效果）
- 公共API方法 (lines 1500-1534):
  - followUp(): 添加follow-up消息
  - setFollowUpMode()/getFollowUpMode(): 配置mode
  - getFollowUpMessages(): 获取待处理消息
  - hasFollowUpMessages(): 检查状态
  - clearFollowUpMessages(): 清空队列
- 更新deinit清理followup_queue (line 410)
- 更新fork()继承followup mode (lines 501-504)
- 更新fromConfig初始化 (line 368)
- 4个单元测试全部通过
- 测试: 3183/3184 passed (4 new tests for follow-up queue)
- 文件: src/agent/root.zig

**Phase 3.6 进度**: 100% (4/4 tasks complete)
- ✅ 3.6.1: Implement steer() queue
- ✅ 3.6.2: Implement followUp() queue
- ✅ 3.6.3: Support steering mode configuration (implemented in 3.6.1)
- ✅ 3.6.4: Support follow-up mode configuration (implemented in 3.6.2)

**文件**:
- `src/agent/root.zig`
- `src/agent/messaging.zig`

---

## 五、优化设计原则

1. **首先简约**: 只添加必要的内容
2. **向后兼容**: 不破坏现有功能
3. **Token效率**: 每个token都必须有其价值
4. **可组合性**: 工具应该组合，而非重复
5. **透明性**: Agent决策应该可追溯

---

## 六、风险和缓解措施

| 风险 | 影响 | 缓解措施 |
|------|------|----------|
| 破坏现有工具 | 高 | 保持tool vtable，添加包装层 |
| 上下文丢失 | 中 | 维护完整历史，添加可选摘要 |
| 性能回归 | 低 | 前后基准测试 |

---

## 七、成功指标

- 系统提示词 <1000 tokens（当前估计~2000+）
- Token使用减少: 典型对话减少20-30%
- 会话树操作: /fork, /tree正常工作
- 所有现有测试通过

---

## 八、参考

- Pi-mono架构: https://github.com/badlogic/pi-mono
- OpenClaw (210k+ stars): https://github.com/badlogic/open-cli
- 分析来源: blog.csdn.net/u013970991/article/details/158379856

---

## 九、NullClaw vs Pi-mono 核心差异对比

| 特性 | NullClaw (当前) | Pi-mono (参考) | 优化方向 |
|------|-----------------|----------------|----------|
| 语言 | Zig | TypeScript | - |
| 工具集 | 18+ | 4个原语 | 精简为组合 |
| 事件系统 | Observer | EventStream | 采用事件流 |
| 上下文 | compaction.zig | transformContext | 钩子化 |
| 消息队列 | 无 | steer/followUp | 实现队列 |
| Agent循环 | turn()单体 | AgentLoop组合 | 模块化 |
| 会话管理 | 扁平 | 树形 | 支持分支 |
| 规划 | 内置 | 文件写入 | 外部化 |

---

## 十、具体技术方案

### 10.1 事件系统设计（Phase 3.4）

```zig
// AgentEvent 枚举定义
pub const AgentEvent = enum {
    agent_start,
    agent_end,
    turn_start,
    turn_end,
    message_start,
    message_update,
    message_end,
    tool_execution_start,
    tool_execution_update,
    tool_execution_end,
};

// 事件发射器接口
pub const EventEmitter = struct {
    subscribers: std.ArrayList(EventCallback),
    
    pub fn subscribe(emitter: *EventEmitter, callback: EventCallback) void {...}
    pub fn unsubscribe(emitter: *EventEmitter, callback: EventCallback) void {...}
    pub fn emit(emitter: *EventEmitter, event: AgentEvent) void {...}
};
```

### 10.2 上下文转换钩子（Phase 3.5）

```zig
// transformContext 钩子类型
pub const TransformContextFn = *const fn (
    messages: []const AgentMessage,
    signal: ?*AbortSignal
) anyerror![]AgentMessage;

// 在Agent中添加
transform_context: ?TransformContextFn = null,
```

### 10.3 消息队列（Phase 3.6）

```zig
// Steering消息队列
pub const SteeringQueue = struct {
    messages: std.ArrayListUnmanaged(AgentMessage) = .empty,
    mode: SteeringMode = .all,
    
    pub fn push(queue: *SteeringQueue, msg: AgentMessage) void {...}
    pub fn getSteeringMessages(queue: *SteeringQueue) []AgentMessage {...}
};

pub const SteeringMode = enum {
    all,           // 一次处理所有
    one_at_a_time, // 一次一个
};

// Follow-up消息队列
pub const FollowUpQueue = struct {
    messages: std.ArrayListUnmanaged(AgentMessage) = .empty,
    
    pub fn push(queue: *FollowUpQueue, msg: AgentMessage) void {...}
    pub fn getFollowUpMessages(queue: *FollowUpQueue) []AgentMessage {...}
};
```

---

*文档版本: 1.1*
*创建: 2026-02-28*
*更新: 2026-02-28*
*目标: 分析agent实现，对比pi-mono，创建优化计划*
