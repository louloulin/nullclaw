# nullclaw 后续计划 (todo10.md)

**生成日期**: 2026-03-17
**基于分析**: PROMPT.md 第1-8轮全面分析 + 实跑验证 (含12轮Runtime验证)
**当前状态**: 部分P0任务已完成，待续

---

## 核心结论

nullclaw 当前最关键的问题是 **"已实现但未接线"**：
- Agent 内核已经很强（有完整 tool-use loop、retry、compaction、session）
- Memory 后端能力不弱（SQLite/FTS5/vector/embedding cache 都有）
- Skills 有基础设施但未形成运行时（主要是 prompt asset，不是 runtime）
- 真正该做的是把已有能力接入主运行路径，而不是继续堆新基础设施

### PROMPT.md 12轮Runtime验证核心发现

**Phase 1-2 完成度**: 所有 8 项基础设施任务已完成
- agent registry、binding/router、16-type hooks、plugin system
- Zap+Tokamak gateway、Landlock sandbox、context guard + token counter、tool strategy

**Phase 3 验证结果**: 通过 12 轮实际运行验证，确认以下关键Gap:

1. **Memory self-echo**: 当前 turn 用户消息被 autosave 后立即 recall，导致被错误回灌为 `[Memory context]`
2. **Session 隔离**: `-s` 参数是显示标签，`session_id` 实际为 null，导致跨 session 污染
3. **Gateway memory 泄露**: 同一 bearer token 的请求能通过 memory recall 获取其他 token 的内容
4. **Skills 快照缺失**: skills 每次 Agent 创建时重新扫描磁盘，不是 session state

---

## 阶段一：修复 Memory 主链路断点 (P0)

### [P0-1] 修复 same-turn memory self-echo 问题 ⏳ 待处理
- **问题**: Agent.turn() 先 autosave 当前用户消息，再立刻 recall，导致 self-echo
- **证据**: 实跑验证显示 autosave_user_<ts> 已写入 memory，但 recall 会把当前消息也召回
- **修复**: 调整 autosave/recall 顺序，或在 recall 时排除当前 turn 的内容
- **验证**: 用假 provider 抓包确认不再出现 `[Memory context]` 包含当前消息
- **关联**: 这是当前 ready task: task-1773731337-a9a2

### [P0-2] 将 session_id 注入 memory autosave/recall ✅ 已完成
- **问题**: autosave/recall 都传 `session_id=null`，导致跨 session 污染
- **修复**: 从 Agent.runtime_session_key 或 Session 获取真实 session_id 并传入
- **验证**: 用 `-s left` / `-s right` 分别运行，确认 memory 隔离生效
- **提交**: f5fad03 agent: scope autosave memory by session

### [P0-3] 把 mem_opt 注入 memory tools ✅ 已完成
- **问题**: `memory_store/memory_recall/memory_forget` 在 `tools.allTools()` 中创建时是 `.{}`，没有 backend
- **证据**: 源码 `src/tools/root.zig:388-399` 确认 mst/mrt/mft 都是空状态创建
- **修复**: 在 `allTools()` 之前创建 memory backend 并注入
- **验证**: 强制 tool loop 调用 memory_recall，确认返回真实结果而非 "not configured"
- **提交**: 68337fb agent: wire memory backend into memory tools

### [P0-4] 修复 TUI 模式的 memory backend 初始化 ✅ 已完成
- **问题**: TUI 路径 `mem_opt` 默认为 null
- **修复**: 在 TUI 模式也初始化 memory backend (通过 SessionManager 统一初始化)
- **验证**: TUI 下执行 `/status` 确认 memory 状态可见
- **提交**: 9ca2f4e tui: route local sessions through manager

---

## 阶段二：统一 Session Runtime (P1)

### [P1-1] 让 CLI 单消息路径经过 SessionManager ✅ 已完成
- **问题**: `nullclaw agent -m ...` 不走 `SessionManager.processMessage()`
- **修复**: 重构 CLI 入口，统一经过 session runtime
- **验证**: 运行后 `messages` 表有内容，不再为空
- **提交**: 78c718e cli: route local sessions through manager

### [P1-2] 将 `-s` session key 绑定到 session runtime
- **问题**: `-s` 只是显示标签，不参与 runtime 状态
- **修复**: 让 `-s` 对应 durable session_key，影响 autosave/recall/skills
- **验证**: 相同 `-s` 重入能恢复 prior turns

### [P1-3] 实现 session-scoped /new (reset)
- **问题**: 当前 `/new` 是全局 autosave 清除
- **修复**: 只清除当前 session 的 autosave 和 metadata
- **验证**: 一个 session 执行 `/new` 不影响另一个 session 的记忆

---

## 阶段三：Skills 运行时化 (P1)

### [P1-4] 实现 session-scoped skills_snapshot
- **问题**: skills 每次 Agent 创建时重新扫描磁盘，不是 session state
- **修复**: 新 session 时构建 skills_snapshot，后续复用
- **验证**: skill 变化后，相同 `-s` 的后续请求不立刻反映变化

### [P1-5] 给 skills 增加 eligibility 视图
- **问题**: 没有 runtime 视角的"哪些技能可用"
- **修复**: 按 `requires_bins/requires_env/平台` 做运行时过滤
- **验证**: 缺少依赖的 skill 在 prompt 中标记为 unavailable

### [P1-6] 统一 skills CLI 文案与实现
- **问题**: help 说支持 GitHub URL，但只实现了本地 path
- **修复**: 明确只支持本地 path，或补全 GitHub 安装
- **验证**: `skills install` 的实际行为与 help 一致

---

## 阶段四：Memory 产品化 (P2)

### [P2-1] 添加最小 memory CLI 管理面
- **问题**: 文档有 memory CLI，但代码未注册
- **修复**: 添加 `memory list/search/get/forget` 子命令
- **验证**: `nullclaw memory status` 返回 backend 状态

### [P2-2] 实现 session-aware memory recall
- **问题**: recall 固定用 `mem.recall(..., null)`
- **修复**: 支持按 session_id 过滤 recall 结果
- **验证**: 不同 session 的记忆不互相混入

### [P2-3] 暴露 memory 运维面到 gateway/doctor
- **问题**: memory 健康状态不可见
- **修复**: gateway 添加 memory status 端点
- **验证**: `gateway/doctor` 返回 FTS/vector 索引状态

---

## 阶段五：配置与边界修复 (P2)

### [P2-4] 修复顶层 default_model 解析
- **问题**: 配置的顶层 `default_model` 被忽略
- **证据**: 实跑验证显示配置了 top-level default_model 但 /status 显示不同模型
- **修复**: 让 `config_parse.zig` 也解析顶层字段
- **验证**: 设置后 `/status` 显示正确模型

### [P2-5] 修复 codex-cli provider 协议适配
- **问题**: 当前调用 `--quiet` 但本机 CLI 不支持
- **证据**: 本机 codex-cli 0.114.0 拒绝 --quiet 参数
- **修复**: 更新 provider 代码适配新 CLI 协议
- **验证**: 本地 codex-cli provider 能正常响应

---

## 阶段六：Plugin/SkillForge 整合 (P3)

### [P3-1] 明确 plugins 和 skills 的关系
- **问题**: 两套基础设施，关系不清晰
- **修复**: 统一入口，让 plugin 可提供 skills
- **验证**: plugin 目录的 skills 可被发现

### [P3-2] 让 skillforge 进入主 CLI
- **问题**: skillforge 是独立模块，未接入主入口
- **修复**: 添加 `skillforge scout/evaluate/integrate` 命令
- **验证**: `nullclaw skillforge scout nullclaw` 返回结果

---

## 优先级矩阵

| 优先级 | 任务 | 预期影响 |
|--------|------|----------|
| P0 | Memory self-echo + session_id 注入 + memory tools 注入 | 核心运行时正确性 |
| P1 | Session 统一 + skills snapshot | 产品体验闭环 |
| P2 | Memory CLI + recall 隔离 + 配置修复 | 可运维性 |
| P3 | Plugin/SkillForge 整合 | 生态扩展 |

---

## 实跑验证关键发现

### 已确认成立 (8轮Runtime验证)
1. Agent CLI 能启动，memory backend 会在主链路初始化
2. `memory.db` 会创建，包含 memories/messages/sessions 等表
3. autosave 逻辑在 provider 失败时也执行（user message 已写入 memory）
4. CLI 路径已通过 SessionManager，messages 表开始有数据
5. memory tools backend 注入已完成，模型调用不再返回 "not configured"
6. TUI 路径已通过 SessionManager 统一初始化

### 已确认失败
1. **self-echo 问题仍存在** - P0-1 待处理：autosave 后立即 recall 导致当前消息被回灌
2. codex-cli provider 因 CLI 协议变动已失配
3. 顶层 default_model 配置被忽略

---

## 执行策略

1. **先接线，后扩面**: 先修复 P0 阶段的核心运行时问题
2. **先 session runtime，再供应链**: 先统一 session 再扩展 skills/memory 功能
3. **保持 Zig 极简**: 不照搬 openclaw 的 Node 重量依赖
4. **每轮验证**: 用隔离 HOME + 临时 workspace 做真机测试

---

## 验证方法

每个任务完成后，使用以下真实验证：
1. 隔离 HOME + 临时 workspace
2. 假 provider 抓包验证 prompt 内容
3. SQLite 查询验证数据持久化
4. 强制 tool loop 验证工具可用性
