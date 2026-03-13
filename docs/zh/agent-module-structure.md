# Agent 模块结构分析

本文档整理 `src/agent.zig`、`src/agent/root.zig` 与 `src/agent/*.zig` 的当前职责边界，用于后续 `agent` 子系统收敛和重构拆分。

## 分析范围

- 入口层：`src/agent.zig`
- 主协调器：`src/agent/root.zig`
- 子模块：`src/agent/*.zig`
- 外部接入点：`src/main.zig`、`src/gateway.zig`、`src/channel_loop.zig`、`src/session.zig`

## 当前结构结论

### 1. `src/agent.zig` 只是重导出薄封装

`src/agent.zig` 只负责从 `src/agent/root.zig` 重导出 `Agent`、`run` 和 `registry`，本身不承载业务逻辑。

### 2. `src/agent/root.zig` 仍是主执行路径的协调中心

`src/agent/root.zig` 当前直接持有并协调以下核心职责：

- `Agent` 主结构体与配置装配
- 会话历史、session lineage、fork 复制
- `turn()` 工具循环与 slash command 处理
- transform-context hook、steering/follow-up queue
- compaction 触发、trim、error recovery 兜底
- observer/event emission

主执行路径上直接被 `root.zig` 调用的 helper 主要是：

- `dispatcher.zig`
- `compaction.zig`
- `prompt.zig`
- `memory_loader.zig`
- `error_recovery.zig`

这几个模块组成了当前 live runtime path。

### 3. `registry.zig` 已有真实生产接入

`src/agent/registry.zig` 虽然不在 `Agent.turn()` 内部，但已经被以下入口实际接入：

- `src/main.zig`
- `src/gateway.zig`
- `src/channel_loop.zig`
- `src/session.zig`

这说明 `registry.zig` 属于活跃的运行时模块，只是服务于多 agent 路由层，而不是单个 agent 的 turn loop。

### 4. 多数 `src/agent/*` 模块当前是“导出能力库”

基于代码搜索，以下模块目前主要表现为：

- 从 `src/agent/root.zig` 导出
- 拥有独立实现和测试
- 但没有接入 `Agent.turn()` 主执行路径

当前属于这类状态的模块包括：

- `binding.zig`
- `messaging.zig`
- `lifecycle.zig`
- `state_machine.zig`
- `context_guard.zig`
- `token_counter.zig`
- `tool_strategy.zig`
- `context_strategies.zig`

这些模块不是无效代码，但它们更像“待接线的能力层”，而不是已经参与生产主链路的子系统。

## 建议的重构边界

后续对 `agent` 模块的收敛应先明确两条边界：

1. 主 turn loop helper
   这部分继续围绕 `root.zig`，优先拆出真正被主路径依赖的 helper，并降低 `root.zig` 的体积和职责密度。

2. 可选能力子系统
   像 `state_machine`、`context_guard`、`token_counter`、`tool_strategy` 这类模块，要么接入真实路径形成有效功能，要么保持为独立 capability library，避免在导出表里和主链路混杂。

## 推荐的后续实现顺序

1. 把 `state_machine.zig` 接入 `Agent.turn()`，让状态转换进入真实运行路径。
2. 把 `token_counter.zig` 和 `context_guard.zig` 接入 compaction 判定逻辑，替换或增强当前简单启发式。
3. 评估 `tool_strategy.zig`、`context_strategies.zig` 是否要进入生产路径；若短期不会接入，应明确其实验性定位。
