# Agent实现优化开发计划

## 分析总结

### NullClaw Agent (当前实现)
- **语言**: Zig (高性能, 内存安全)
- **核心组件**:
  - `root.zig`: Agent主循环, turn(), tool执行
  - `registry.zig`: Agent注册表
  - `binding.zig`: 绑定系统 (peer/channel/account/role)
  - `messaging.zig`: Agent间消息传递
  - `lifecycle.zig`: 生命周期管理
  - `state_machine.zig`: 状态机
  - `error_recovery.zig`: 错误恢复
  - `compaction.zig`: 历史压缩

### Pi-Mono Agent (参考实现)
- **语言**: TypeScript
- **核心概念**:
  - `AgentLoop`: 可组合的agent循环
  - `transformContext`: 上下文转换钩子
  - `steer()` / `followUp()`: 消息队列机制
  - 事件驱动: message_start, message_update, tool_execution_start等
  - 流式处理: AsyncIterable事件流

## 核心设计理念

1. **事件驱动架构**: Agent通过事件与外部系统解耦
2. **可组合性**: AgentLoop作为独立组件,可插拔
3. **上下文转换**: transformContext提供灵活的上下文管理
4. **消息队列**: steer/followUp支持中断和后续处理
5. **工具执行抽象**: AgentTool扩展Tool,带执行能力和回调

## 开发计划

### Phase 3.1: 事件系统增强
- [ ] 添加完整的事件类型 (参考pi-mono AgentEvent)
- [ ] 实现事件发射器 (EventEmitter)
- [ ] 支持事件订阅/退订
- [ ] 事件: agent_start, agent_end, turn_start, turn_end, tool_execution_*

### Phase 3.2: 上下文转换层
- [ ] 实现 `transformContext` 钩子接口
- [ ] 支持上下文剪枝/压缩策略可插拔
- [ ] 添加 token 预算管理

### Phase 3.3: 消息队列机制
- [ ] 实现 steer() 队列 - 中断agent执行
- [ ] 实现 followUp() 队列 - 后续处理消息
- [ ] 支持 steering mode 配置 (all/one-at-a-time)
- [ ] 支持 follow-up mode 配置

### Phase 3.4: Agent Loop 重构
- [ ] 将 turn() 拆分为可组合的 AgentLoop
- [ ] 支持流式/阻塞模式切换
- [ ] 添加 continue() 支持断点恢复

### Phase 3.5: 工具系统增强
- [ ] 添加工具执行回调 (onUpdate)
- [ ] 支持 AbortSignal
- [ ] 添加工具执行状态事件

### Phase 3.6: 状态持久化
- [ ] 实现 AgentState 序列化
- [ ] 支持会话恢复
- [ ] 添加 session ID 管理

## 技术选型

| 功能 | 当前实现 | 优化方向 |
|------|---------|---------|
| 事件系统 | Observer (observability) | EventEmitter + 事件流 |
| 上下文 | compaction.zig | transformContext 钩子 |
| 消息队列 | 无 | steer/followUp |
| Agent循环 | turn() 单体 | AgentLoop 组合 |
| 工具执行 | executeTool | AgentTool + 回调 |

## 设计原则

1. **保持Zig高性能**: 事件系统使用零分配设计
2. **向pi-mono学习**: 保持API简洁和可组合性
3. **向后兼容**: 现有接口不破坏
4. **类型安全**: 充分利用Zig类型系统
