真实的按照计划实现实现，实现后更新，并将进度写入changelog1.5.md
# nullclaw 首轮基线分析（仅针对 nullclaw，自身实现盘点）

本文是多轮对比分析的第 1 轮。本轮只做 `nullclaw` 自身的代码基线盘点，目标是回答三个问题：

1. `nullclaw` 现在真实已经实现了哪些 Agent / Memory / Skills 能力。
2. 哪些能力只是“有基础设施”，但还没有真正接入主运行路径。
3. 后续和 `../openclaw` 做真实对比时，最值得重点盯的缺口在哪里。

## 一句话结论

如果只看代码完成度，`nullclaw` 的 **Agent 内核明显强于它的 Skills 体系**，Memory 处于“后端能力不弱、运行时接线不完整”的状态。

- `Agent` 主循环已经是一个比较完整的自治执行框架，不只是简单聊天壳。
- `Memory` 后端做得不浅，SQLite/Markdown/Lucid/Redis、FTS5、session message 持久化、embedding cache、vector index 都有。
- `Skills` 目前更像“提示词技能包 + 本地目录管理 + 远程发现雏形”，还不是 `openclaw` 那种真正可编排、可执行、可组合的技能系统。

## 1. Agent 基线：已经是一个比较完整的自治执行内核

### 1.1 主循环不是薄封装，而是完整 tool-use loop

`src/agent/root.zig` 的 `Agent.turn()` 已经具备完整自治执行链路：

- 首轮注入 system prompt，并把工具描述拼进 prompt。
- 对用户消息做 memory enrichment。
- 调 provider，支持 blocking 和 streaming 两条路径。
- 支持 provider 重试、指数退避、context exhaustion 后强制 compact。
- 同时支持 native tool calls 和 XML fallback tool calls。
- 把 tool result 回灌到 history，再继续推理。
- tool iteration 超限时，不是直接失败，而是强制进入一个 text-only summary 收尾路径。

这说明 `nullclaw` 的 Agent 不是“只能调一次模型”的结构，而是已经有接近生产级 agent loop 的骨架。

### 1.2 Agent 周边能力也不弱

从 `src/agent/root.zig`、`src/subagent.zig`、`src/session.zig`、`src/agent/registry.zig` 看，周边能力已经不少：

- `state_machine`：Agent 有显式 turn state。
- `compaction`：有自动和强制 compact。
- `hooks`：LLM、tool、lifecycle、compaction 等路径都能发 hook。
- `steering_queue` / `followup_queue`：支持执行中插入 steering/follow-up 消息。
- `subagent`：支持异步 subagent 和 batch 并行。
- `session manager`：按 `session_key` 复用 agent 实例，保留对话状态。
- `multi-agent registry`：有 sticky / round_robin / random / default 四种路由模式。
- `agent_message` / `agent_receive`：已经有进程内 agent 间消息工具。

如果后面和 `openclaw` 比 Agent 核心能力，`nullclaw` 并不虚。它的问题不在“有没有 agent loop”，而在“外围系统有没有全部接通并产品化”。

### 1.3 但 multi-agent 还不是完全体

`src/agent/registry.zig` 里 `AgentRegistry` 和 `AgentFactory` 架子是对的，但真正的“多 provider agent 实例化”还没完全落地。

关键限制在 `AgentFactory.createProvider()`：

- 当 agent 没有 `api_key/base_url` override 时，直接复用全局 provider。
- 一旦需要为某个 agent 单独建 provider，就直接返回 `error.ProviderNotAvailable`。

这意味着：

- 现在的 multi-agent 更接近“多路由/多配置框架”。
- 但“每个 agent 独立 provider / 独立 base_url / 真正异构 provider 编排”并没有彻底打通。

所以 `nullclaw` 的 multi-agent 是“架构已立、产品未满”。

## 2. Memory 基线：后端能力不少，但运行时接线有明显断点

### 2.1 Memory 后端本身做得比表面看到的强

`src/memory/root.zig` 暴露的是标准 vtable 抽象，后端包括：

- `sqlite`
- `markdown`
- `lucid`
- `redis`
- `none`

`src/memory/sqlite.zig` 里，SQLite backend 不只是 KV：

- 有 `memories` 表。
- 有 `FTS5` 全文检索和触发器同步。
- 有 `session_id` 字段做隔离。
- 有 `messages` 表保存会话消息。
- 有 `embedding_cache` 和 `memory_embeddings` 表。

`src/memory/embeddings.zig`、`src/memory/vector.zig`、`src/memory/snapshot.zig` 也说明 Memory 体系已经往“可检索记忆 + embedding + 快照迁移”方向走了，不是临时拼的。

### 2.2 Agent 已经在使用 Memory，但用法还比较基础

`Agent.turn()` 对 Memory 的真实使用有两块：

- 自动保存 user / assistant 内容到 memory。
- 在用户输入前用 `memory_loader.enrichMessage()` 召回上下文。

但 `src/agent/memory_loader.zig` 的实现目前仍然偏基础：

- 只是 `mem.recall(user_message, 5, null)`。
- 还是关键词召回入口。
- 没有真正把 vector / hybrid recall 接入 Agent 主路径。
- 也没有用 `session_id` 做 recall 隔离，传的是 `null`。

所以 Memory 的“底层能力”比“Agent 实际利用率”强很多。

### 2.3 一个很实际的断点：memory tools 没有接上 backend

这是本轮最重要的发现之一。

`src/tools/memory_store.zig`、`src/tools/memory_recall.zig`、`src/tools/memory_forget.zig` 都定义了：

- `memory: ?Memory = null`

但是 `src/tools/root.zig` 的 `allTools()` 在创建它们时只是：

- `MemoryStoreTool{}`
- `MemoryRecallTool{}`
- `MemoryForgetTool{}`

没有把真实的 `mem_opt` 注进去。

结果是：

- Agent 自己会用 memory 做 autosave 和 enrich。
- 但模型通过工具调用 `memory_store` / `memory_recall` / `memory_forget` 时，很大概率会走“backend not configured”的降级文案。

这不是抽象问题，是明确的运行时接线缺口。

### 2.4 TUI 路径里的 Memory 甚至是直接关闭的

`src/agent/cli.zig` 的 TUI 模式里有一段更明显：

- `const memory_path: ?[]const u8 = null;`
- 然后 `mem_opt` 基本不会被初始化。

这意味着：

- CLI 单消息和 REPL 模式会尝试创建 memory backend。
- 但 TUI 模式当前默认没有真实 memory backend。

如果后面做“真实验证”，TUI 的 memory 行为要单独测，不能默认认为和 CLI 一样。

### 2.5 Session 持久化是有的，而且是 SQLite 特化

`src/session.zig` 会在 session 恢复时调用 SQLite backend 的：

- `loadMessages(session_key)`

并在每次 turn 后保存：

- `saveMessage(session_key, "user", content)`
- `saveMessage(session_key, "assistant", response)`

这说明 `nullclaw` 已经不是“每轮 stateless agent”，而是有会话级历史恢复能力的。但它目前明显偏 SQLite 路径，尚未抽象成所有 memory backend 都统一支持的 session runtime。

## 3. Skills 基线：现在更像 prompt skill，而不是 openclaw 式 skill runtime

### 3.1 本地 skills 的本质：目录里的 `skill.json + SKILL.md`

`src/skills.zig` 定义的 skill 结构很明确：

- `skill.json` 存 manifest
- `SKILL.md` 存说明/指令

Skill 的核心字段包括：

- `name`
- `description`
- `author`
- `always`
- `requires_bins`
- `requires_env`
- `instructions`

这套设计的真实语义是：

- Skill 首先是“可注入 prompt 的能力说明”。
- 不是“可执行的扩展模块”。

### 3.2 Skills 的真实运行接入点是 prompt，不是 runtime dispatcher

`src/agent/prompt.zig` 很关键。Skill 被接入系统的方式是：

- `always=true` 的 skill：完整 `SKILL.md` 直接塞进 system prompt。
- `always=false` 的 skill：只给 XML 摘要，提示 agent 需要时用 `read_file` 读取完整说明。
- 缺依赖的 skill：只暴露为 unavailable 条目。

这套机制有一定实用性，但它本质上仍然是：

- prompt-time guidance
- 不是 runtime skill orchestration
- 也不是 capability composition engine

换句话说，`nullclaw` 现在的 skill，更像“智能提示词资产”，不是“可独立编排的功能单元”。

### 3.3 CLI 的 skills 管理也偏轻

`src/main.zig` 暴露了：

- `nullclaw skills list`
- `nullclaw skills install`
- `nullclaw skills remove`
- `nullclaw skills info`

但这里还有一个实际落差：

- CLI help 写的是 `install <source>  Install from GitHub URL or path`
- 实现里调用的是 `installSkillFromPath()`
- `installSkillFromPath()` 只会把本地目录里的 `skill.json` / `SKILL.md` 复制到 workspace

也就是说：

- “从 GitHub URL 安装”目前并没有在这条主 CLI 路径里真正实现。
- 这又是一个“文案比实现更超前”的例子。

### 3.4 community skills 是补充素材，不是统一 skill runtime

`src/skills.zig` 还有一条社区技能同步链路：

- `OPEN_SKILLS_REPO_URL = https://github.com/besoeasy/open-skills`
- `syncCommunitySkills()`
- `loadCommunitySkills()`

这说明项目试图引入共享技能库，但当前落点依然偏内容侧：

- 拉一个仓库
- 读 `.md` 文件
- 作为 skill 文本资产使用

还不是统一的、可验证依赖、可执行的 skill 平台。

### 3.5 `skillforge` 是雏形，但还没有进入主产品路径

`src/skillforge.zig` 已经有完整的三段式结构：

- `scout`：从 GitHub 搜索 topic:nullclaw 仓库
- `evaluate`：按兼容性/质量/安全性打分
- `integrate`：`git clone` 到技能目录并验证 `skill.json/build.zig/root.zig`

这套东西说明作者已经在想“技能发现与自动集成”。

但当前它的问题也很明显：

- 没看到主 CLI 对它的直接暴露。
- 没看到 Agent runtime 对它的直接消费。
- clone 下来之后，也没有统一的执行/注册/沙箱/生命周期接入。

所以 `skillforge` 现在是“技能供应链的实验层”，不是“用户可直接依赖的核心能力”。

## 4. Plugins 基线：基础设施很重，但当前几乎没接入主链路

`src/plugins/` 下的量不小：

- manifest
- loader
- registry
- dynamic_loader
- discovery

从文件结构看，这是认真做过的 plugin system，不是空壳。

但本轮代码排查下来，主问题是两点：

1. 没看到它在 `main.zig`、`agent/cli.zig`、`session.zig` 这类核心路径里真正接起来。
2. `src/plugins/discovery.zig` 仍然在找 `.openclaw/extensions` 路径，说明这部分很像从 `openclaw` 迁移过来但还没彻底产品化完成。

我的判断是：

- 插件系统目前主要还是“基础设施库存”。
- 还不能算 `nullclaw` 当前对外成立的核心能力。

## 5. 本轮最关键的真实判断

### 5.1 `nullclaw` 最强的是 Agent 内核，不是 Skills

如果只看当前代码，`nullclaw` 已经能算一个：

- 有 tool loop
- 有 compaction
- 有 session
- 有 subagent
- 有 hooks
- 有 multi-agent routing 框架

的 Zig Agent Runtime。

这一层并不弱。

### 5.2 Memory 是“后端先行，产品接线滞后”

Memory 最大的问题不是后端能力，而是：

- Agent 只用了最基础的一小部分。
- memory tools 没接 backend。
- TUI memory 没打通。
- 向 vector/hybrid recall 的升级没有进入主 turn loop。

### 5.3 Skills 现在还不是 openclaw 意义上的 Skills

如果后续要和 `../openclaw` 做严肃对比，我现在的先验判断是：

- `nullclaw` 的 skill 更像 prompt-pack / instruction-pack。
- `openclaw` 的 skill 更可能是更接近执行单元、流程单元、能力单元。

这点需要下一轮去 `../openclaw` 里实锤代码，而不是凭印象下结论。

## 6. 对后续轮次最有价值的检查点

下一轮对比 `../openclaw` 时，我会重点对齐下面几类问题：

- `openclaw` 的 skill 到底是 prompt asset，还是 runtime capability。
- `openclaw` 的 memory 是否真正参与 agent runtime，而不只是独立 backend。
- `openclaw` 的 multi-agent 是否已经能做到异构 provider 真正可用。
- `openclaw` 的 extension/plugin/skill 三者关系是否已经统一。
- `nullclaw` 这些“已存在但未接线”的基础设施，在 `openclaw` 里是否已经走完最后一公里。

## 7. 本轮结论

本轮只看 `nullclaw` 自己，我的结论是：

- 它不是一个“只有概念没有实现”的 Zig AI Agent 项目。
- 它的 Agent 内核已经很像一个真正的 runtime。
- 它的 Memory 后端设计已经超出“玩具项目”。
- 但它的 Skills、Plugins、SkillForge 目前还没有统一收敛成一个可运行的核心能力系统。
- 如果目标是“以 agent + memory + skills 为核心复刻 openclaw”，当前最缺的不是继续堆基础设施，而是把已有能力真正接到主运行路径里。

下一轮再进入 `../openclaw`，做同维度实比。

# nullclaw 第 2 轮对比分析（`../openclaw` 的 Agent / Memory / Skills 基线）

本轮只做 `../openclaw` 的基线盘点，不做最终差距汇总。目标是把上一轮对 `nullclaw` 的判断，换成对 `openclaw` 的代码级实锤。

## 一句话结论

如果说 `nullclaw` 当前是“Agent 内核强，但 memory/skills 主链路接线还不完整”，那么 `openclaw` 的状态基本相反：

- 它的 `Agent / Memory / Skills` 已经被明确接进同一条产品主链路。
- `Skills` 不是单纯 prompt asset，而是带有资格过滤、环境注入、session snapshot、CLI/Gateway 管理面的真实运行时系统。
- `Memory` 不是孤立 backend，而是被 system prompt、agent tools、CLI、Gateway doctor/status 一起消费。
- 代价是系统明显更重，源码 checkout 不能像 `nullclaw` 一样接近零准备直接跑。

## 1. Agent 基线：不是裸 loop，而是围绕 session/gateway 产品化后的 agent runtime

### 1.1 `openclaw agent` 不是薄命令，而是 session-aware 的运行入口

从 `src/commands/agent.ts`、`src/commands/agent/session.ts` 看，`openclaw agent` 在进入模型前会先做一层完整的会话解析：

- 按 `sessionKey` / `sessionId` / `to` / `agentId` 决定复用哪个 session。
- 持久化 `thinking` / `verbose` 等会话级偏好。
- 给每个 session 绑定 agent id 和 workspace。
- 首轮就把 `skillsSnapshot` 写回 session store，后续轮次直接复用。

这和 `nullclaw` 里“session 有了，但 skills/memory 与 session 的耦合还不深”是明显不同的。

### 1.2 Agent 主路径明确消费 skills snapshot 和 memory 提示

`src/commands/agent.ts` 在 session 初始化时直接调用：

- `buildWorkspaceSkillSnapshot(...)`
- `getSkillsSnapshotVersion(workspaceDir)`
- `resolveAgentSkillsFilter(...)`

而 `src/agents/pi-embedded-runner/run/attempt.ts` 会在真实 agent 执行前：

- 读取 `skillsSnapshot` 或重新加载 skill entries。
- 通过 `applySkillEnvOverrides(...)` / `applySkillEnvOverridesFromSnapshot(...)` 注入技能所需环境变量。
- 通过 `resolveSkillsPromptForRun(...)` 生成本轮真正进入 system prompt 的 skills block。

也就是说，skills 在 openclaw 里不是“有个目录，可能会被 prompt 看见”，而是 session runtime 的一部分。

### 1.3 system prompt 对 skills 和 memory 都有明确强约束

`src/agents/system-prompt.ts` 很能说明 openclaw 的产品化程度：

- `Skills` 部分要求模型先扫描 `<available_skills>`，必要时只读一个 `SKILL.md`。
- `Memory Recall` 部分要求模型在涉及先前工作、决策、日期、偏好、待办时，先运行 `memory_search`，再用 `memory_get` 取局部片段。

这比 `nullclaw` 当前“skills 主要是 prompt 包、memory recall 只做 enrich”更进一步，因为它把技能和记忆都写成了 agent 的强操作规范。

## 2. Memory 基线：真实进入主运行链路，而不是只存在于 backend 层

### 2.1 `memory_search` / `memory_get` 是真正接线的 agent tools

`src/agents/tools/memory-tool.ts` 显示：

- 只有当 agent 的 memorySearch 配置存在时，memory tools 才会注册。
- `memory_search` 会调用 `getMemorySearchManager(...)`，把结果、provider/model、fallback、citation mode 一并返回。
- `memory_get` 会安全读取 `MEMORY.md` / `memory/*.md` 的局部片段。

和 `nullclaw` 当前 `memory_store/memory_recall/memory_forget` 默认没注入 backend 相比，openclaw 的 memory tool 接线是成立的。

### 2.2 Memory manager 是可切换 backend，并且有失败回退

`src/memory/search-manager.ts` 说明 openclaw 的 memory 不是单一实现：

- 优先走配置出的 memory backend。
- 当 backend 是 `qmd` 时，会先构建 `QmdMemoryManager`。
- 如果 `qmd` 失败，再自动回退到内建 `MemoryIndexManager`。

这比 `nullclaw` 当前的 memory 状态更像真正的运行时策略，而不是“后端能力很多，但调用方没接全”。

### 2.3 内建 memory index manager 已经是完整服务，不只是数据库封装

`src/memory/manager.ts` 暴露出的能力很重：

- `warmSession()`、`search()`、`sync()`、`readFile()`、`status()`
- watcher / session listener / interval sync
- embedding provider、FTS、vector、batch indexing、readonly recovery
- source 维度统计、fallback 原因、provider unavailable reason

尤其 `search()` 的行为已经是运行时逻辑，而不是单纯 SQL：

- provider 不可用时自动退化到 FTS-only。
- provider 可用时走 hybrid 检索。
- onSearch / onSessionStart 时机还会触发增量同步。

这和 `nullclaw` 当前 `Agent.turn()` 只做基础 recall 是两个成熟度层级。

### 2.4 Memory 不只被 agent 用，CLI 和 Gateway 也一起消费

从文档和代码可以确认 openclaw 给 memory 做了独立运维面：

- `docs/cli/memory.md` 定义了 `openclaw memory status/index/search`
- `src/gateway/server-methods/doctor.ts` 会探测 memory manager 和 embeddings/vector 可用性
- `src/gateway/server-startup-memory.test.ts` 说明 gateway 启动期也会考虑 memory warmup

这意味着 openclaw 的 memory 已经不是“agent 内部小能力”，而是产品的一等子系统。

## 3. Skills 基线：这是运行时系统，不只是提示词目录

### 3.1 Skills 的加载优先级、资格过滤、命令暴露都已成体系

`docs/tools/skills.md` 和 `src/agents/skills/workspace.ts` 一起看，可以确认 openclaw 的 skills 体系至少包含：

- 来源优先级：`<workspace>/skills` > `~/.openclaw/skills` > bundled skills > extraDirs
- 插件技能：plugin 可以通过 `openclaw.plugin.json` 暴露自己的 `skills` 目录
- 资格过滤：按 `os` / `requires.bins` / `requires.env` / `requires.config` / `allowBundled`
- 用户命令暴露：`buildWorkspaceSkillCommandSpecs(...)` 会把 eligible skills 变成 slash command 规格
- `disable-model-invocation` / `user-invocable` / `command-dispatch` 等 frontmatter 语义

这已经不是“一个技能目录 + 一段 prompt 注入”，而是能控制谁进模型、谁暴露给用户、谁只允许工具直达的系统。

### 3.2 Skills 不是每轮重扫，而是按 session snapshot 复用

`src/config/sessions/types.ts` 里直接定义了 `SessionSkillSnapshot`：

- `prompt`
- `skills`
- `skillFilter`
- `resolvedSkills`
- `version`

而 `src/commands/agent.ts`、`src/auto-reply/reply/session-updates.ts` 都会在新 session 或 snapshot version 变化时刷新它。

这件事很关键，因为它说明：

- openclaw 已经把 skills 当成 session runtime state。
- watcher / remote eligibility 变化可以更新 snapshot version。
- agent 并不需要每轮重新做完整发现和过滤。

`nullclaw` 当前完全没有这一层“session 级 skills snapshot”。

### 3.3 Skills 与远程节点、沙箱、环境变量也已经联动

从 `docs/tools/skills.md` 和 `src/agents/pi-embedded-runner/run/attempt.ts` 看，openclaw 已经把几个难点接起来了：

- 技能运行前会做按 run 级别的 env 注入，run 结束再恢复。
- Linux Gateway 遇到可用的远程 macOS node 时，可以把 macOS-only skills 视作 eligible。
- skills 目录会被同步进 sandbox workspace。

这说明 openclaw 的 skills 已经开始承担“能力调度”的职责，而不只是“告诉模型怎么做”。

### 3.4 CLI 和 Gateway 都暴露了 skills 管理面

文档和实现都指向这一点：

- `docs/cli/skills.md` 定义 `openclaw skills list/info/check`
- `src/gateway/server-methods/skills.ts` 暴露 `skills.status` / `skills.bins` / `skills.install` / `skills.update`

也就是说，skills 不只是 agent 私有 prompt 资源，而是外部界面可见、可检查、可配置、可安装的子系统。

## 4. 本轮真实验证结果与边界

本轮我做了两类真实验证，结果要和代码证据分开看：

### 4.1 已确认的真实入口行为

- 直接运行 `node openclaw.mjs --help`，当前 sibling checkout 明确失败，报错：
  `openclaw: missing dist/entry.(m)js (build output).`
- 这说明当前 `../openclaw` 仓库在未构建状态下不能像 `nullclaw` 一样直接从源码 checkout 进入 CLI 使用。

### 4.2 本轮未完成的执行验证

- 我尝试在 `../openclaw` 下执行 `pnpm install --frozen-lockfile`，但安装过程中拉起了大量原生/大体积依赖：
  `node-llama-cpp`、`lancedb`、`@napi-rs/canvas`、`@typescript/native-preview`、`@oxlint-tsgolint` 等。
- 在多次长下载和重试后，我主动中止了安装，因为它已经超出“本轮只做能力基线分析”的范围。
- 随后尝试跑最小测试集时，`pnpm exec vitest` 直接报 `Command "vitest" not found`，说明本轮安装并没有完成到可执行测试的程度。

所以本轮对 openclaw 的结论分成两层：

- “已实锤运行”的只有源码 checkout 下的入口失败面。
- “能力存在且已接线”的判断主要来自源码、文档和测试语料，而不是本轮完成的完整运行验证。

## 5. 对下一轮差距汇总最有价值的锚点

本轮做完后，下一轮可以围绕下面几个锚点直接汇总差距，而不用再重新考古 openclaw：

- `openclaw` 的 skills 已经是 session-aware runtime system；`nullclaw` 还主要是 prompt asset。
- `openclaw` 的 memory 已真实进入 tool path、system prompt 规范、CLI/Gateway 运维面；`nullclaw` 的 memory 主链路仍偏局部。
- `openclaw` 通过 snapshot/version/filter/watcher/remote eligibility 解决了“技能怎么稳定进入 agent runtime”的问题；`nullclaw` 还没走到这一步。
- `openclaw` 的系统重量和依赖复杂度明显更高；`nullclaw` 复刻时不能简单照搬整套供应链设计。

## 6. 本轮结论

如果只回答“`../openclaw` 在 Agent / Memory / Skills 这三个核心面上，真实处于什么成熟度”，我的结论是：

- `Agent`：已经是围绕 session、gateway、delivery、skills snapshot 做完产品化封装的 runtime。
- `Memory`：已经是被 agent/tool/CLI/Gateway 共同消费的一等能力，不是独立 backend 实验。
- `Skills`：已经是带资格过滤、session snapshot、env wiring、CLI/Gateway 管理面、插件接入和远程节点联动的运行时系统。
- 但 `openclaw` 的代价也很明确：依赖、构建和原生包链路明显更重，源码 checkout 的即用性远弱于 `nullclaw`。

下一轮再把这套基线与上一轮的 `nullclaw` 基线逐项对齐，专门输出差距和复刻路线。

# nullclaw 第 3 轮对比分析（差距汇总、实跑证据与复刻路线）

本轮开始把前两轮基线收敛成最终可执行结论：`nullclaw` 和 `openclaw` 到底差在哪，哪些差距是“代码还没写”，哪些是“已经写了但没接进主链路”，以及如果目标是 **以 agent + memory + skills 为核心复刻 openclaw**，路线应该怎么排。

## 一句话结论

`nullclaw` 当前离 `openclaw` 最近的地方，不是技能系统，而是 **Agent 内核**；离得最远的地方，不是后端存储，而是 **Memory / Skills 的产品化接线**。

更具体地说：

- `Agent`：`nullclaw` 已经有强 runtime 骨架，但外围编排和产品化弱于 `openclaw`。
- `Memory`：`nullclaw` 后端实现不少，但主链路、工具链路、CLI 管理面明显落后。
- `Skills`：`nullclaw` 现在主要还是 prompt asset；`openclaw` 已经是 session-aware runtime system。
- 真正该做的不是继续堆新基础设施，而是把已有 memory/skills/plugin/skillforge 统一接入同一条 agent runtime。

## 1. 本轮新增的真实验证证据

为了避免“路线结论只来自读代码”，本轮我补了 `nullclaw` 的真实 CLI 验证，使用隔离的临时 `HOME` 和临时 workspace：

### 1.1 已确认成立的 `skills` 成功链路

实际执行 `./zig-out/bin/nullclaw skills ...` 后，下面这条本地路径链路是成立的：

- `skills list`：空 workspace 下返回 `No skills installed.`
- `skills install <local-path>`：能把本地目录安装到 `~/.nullclaw/workspace/skills/<name>/`
- `skills info demo-skill`：能正确显示 `name/version/description/author/instructions bytes`
- `skills remove demo-skill`：能正确删除已安装技能

这说明 `nullclaw` 的 skills 至少具备一个真实可用的 **本地目录安装 + 元数据读取 + 删除** 闭环。

### 1.2 已确认不成立的两条文案/产品承诺

同一轮验证里，我还实测了两条失败路径：

- `nullclaw skills install https://github.com/example/repo`
  - 实际结果：`Failed to install skill: ManifestNotFound`
  - 含义：当前 CLI help 里的“Install from GitHub URL or path”并不成立，真正实现的只有 `installSkillFromPath()`

- `nullclaw memory list`
  - 实际结果：顶层返回 `Unknown command: memory`
  - 含义：文档里有完整 memory CLI 章节，但当前主 CLI 并没有 `memory` 子命令

这两个失败面都很关键，因为它们不是内部实现细节，而是 **用户会直接撞上的产品缺口**。

## 2. 能力差距总表：不是“有没有”，而是“接没接进主链路”

如果只比较核心三件套，我认为两边的真实差距可以归纳成下面这张表：

| 维度 | nullclaw 当前状态 | openclaw 当前状态 | 真实差距 |
|---|---|---|---|
| Agent loop | 已有完整 tool-use loop、retry、compaction、native/XML tools、session、subagent | 已围绕 session/gateway/skills snapshot/memory prompt 做完产品化 | `nullclaw` 核心不弱，差在外围主链路整合 |
| Memory backend | SQLite/Markdown/Lucid/Redis/none，FTS5、embedding cache、vector、snapshot 都有 | 内建/外置 backend + search manager + warmup + watcher + CLI/Gateway 状态面 | `nullclaw` 后端不差，差在 runtime 接线和运维入口 |
| Memory in agent | autosave + enrich recall，偏基础 | system prompt、memory_search/memory_get、session warmup、gateway/doctor 都会消费 | `nullclaw` 没把 memory 变成一等 runtime 能力 |
| Skills model | `skill.json + SKILL.md`，主要通过 prompt 注入 | 资格过滤、frontmatter、session snapshot、watcher/version、slash command、env wiring | `nullclaw` 还是 prompt skill，`openclaw` 已是 skill runtime |
| Skills delivery | 本地 path 安装/删除/信息查看可用 | CLI/Gateway 管理面、插件技能、remote eligibility、sandbox sync | `nullclaw` 缺完整供应链和主链路接入 |
| Plugin / SkillForge | 基础设施存在，但主 CLI/Agent 几乎不消费 | 已和 skills/runtime 管理面耦合 | `nullclaw` 缺“最后一公里” |
| 会话状态 | session 复用和 SQLite 历史恢复已存在 | session 内直接持有 skills snapshot、memory/runtime 偏好 | `nullclaw` session 还没成为 memory/skills 的统一承载层 |

核心判断是：

- `nullclaw` 的问题不是“没有 memory / skill / plugin 代码”。
- `nullclaw` 的问题是这些能力 **没有像 `openclaw` 那样在 session -> agent -> tools -> CLI/Gateway 之间形成闭环**。

## 3. 最关键的三条能力差距

### 3.1 差距一：`nullclaw` 还没有把 Memory 做成主产品面

这条差距最容易被低估，因为 `src/memory/` 本身已经很厚了。但和 `openclaw` 相比，`nullclaw` 当前至少还缺：

- `memory_*` 工具默认接线到真实 backend
- session-aware recall 策略，而不是 `mem.recall(user_message, 5, null)`
- CLI memory 管理面
- gateway/doctor/status 对 memory 健康与索引状态的显式暴露
- 把 vector / hybrid recall 真正接入 agent runtime

所以对用户来说，`nullclaw` 现在更像“agent 内部悄悄在用一点 memory”，不是“memory 是一个看得见、管得住、能调试的一等子系统”。

### 3.2 差距二：`nullclaw` 的 Skills 还不是运行时系统

`openclaw` 最强的一点不是“技能多”，而是它解决了四个 runtime 问题：

- 哪些技能有资格进入当前环境
- 本轮/本 session 实际启用了哪些技能
- 技能需要哪些环境变量或运行前注入
- 技能变化时如何稳定刷新，而不是每轮重扫

`nullclaw` 目前只有其中最前面的半步：

- 能发现技能
- 能读取 manifest
- 能把说明文本塞进 prompt

但它还没有：

- session 级 `skills snapshot`
- 版本/变更检测后的稳定刷新机制
- 技能资格过滤后的运行时视图
- 统一的 skill command / tool dispatch / env wiring

因此现在的 `nullclaw skill` 更接近“知识包”，而不是“运行单元”。

### 3.3 差距三：已有基础设施没有统一收口到 Session

这是我认为最该优先修的架构点。

`openclaw` 的 memory 和 skills 之所以能形成产品能力，本质上是它们都被 session state 承接了：

- 新 session 时构建 snapshot
- session 运行时复用 snapshot
- version 变化时刷新 snapshot
- gateway/CLI 也围绕 session/runtime 暴露状态

而 `nullclaw` 当前还是分散状态：

- agent 有 history
- SQLite session 有 messages
- memory backend 自己有 session_id
- skill loader 自己在扫目录
- skillforge/plugins 又是另一套基础设施

缺的是一个统一的 `session runtime state`，把这些拼回一条主链路。

## 4. 复刻 openclaw 的正确方式：不要从“功能清单”开始，要从“主链路接线”开始

如果目标是复刻 `openclaw` 的核心体验，我不建议从“做一个更复杂的 skill marketplace”或者“继续扩更多 memory backend”开始。正确顺序应该是：

### Phase 1：先把现有能力接通，形成最小闭环

目标：让 `nullclaw` 已有的 Agent + Memory + Skills 真正协同工作。

优先项：

1. 在 `tools.allTools()` 里把 `mem_opt` 注入 `memory_store` / `memory_recall` / `memory_forget`
2. 把 TUI 路径的 memory backend 初始化补齐，不再默认 `null`
3. 新增最小 `memory` CLI 管理面，至少覆盖：
   - `memory list`
   - `memory search`
   - `memory get`
   - `memory forget`
4. 统一 `skills` CLI 文案与实现，明确：
   - 只支持本地 path
   - 或真正补 GitHub URL 安装链路
5. 给 session/runtime 引入一个最小的 `skills_state`
   - 至少能记录本 session 已解析技能集合
   - 避免每轮重复扫描和重复 prompt 拼接

这一阶段做完，`nullclaw` 才会从“基础设施丰富”变成“核心体验闭环”。

### Phase 2：把 Skills 从 prompt asset 升级为 session runtime

目标：复刻 `openclaw` 最核心的那层 skills runtime，而不是先做外壳。

优先项：

1. 为 skill 增加 eligibility 视图
   - `requires_bins`
   - `requires_env`
   - 平台限制
   - workspace 级开关
2. 给 session 增加 `skills_snapshot`
   - 已解析技能
   - 可见 prompt 摘要
   - 当前过滤条件
   - snapshot version
3. 引入 skills watcher/version
   - skills 目录变化时刷新 snapshot
4. 设计最小 env wiring
   - 技能声明依赖的 env 可以在 agent run 前注入，只在本轮可见

到这里，`nullclaw` 才算真正开始接近 `openclaw` 的 skills 运行时，而不是只复刻了目录结构。

### Phase 3：把 Memory 从“底层库”升级为“一等运行时能力”

目标：让 memory 不只被 agent 暗中使用，而是进入工具、提示词、管理面和诊断面。

优先项：

1. 给 memory recall 引入 session-aware 查询
2. 在 `memory_loader` 里支持 vector / hybrid recall 策略切换
3. 给 agent system prompt 增加显式 memory 使用规范
4. 给 gateway/doctor/status 暴露 memory backend、FTS/vector、索引健康状态
5. 把 session message persistence 和 memory recall 策略统一起来，而不是两条并行逻辑

### Phase 4：最后再收敛 Plugin / SkillForge / 社区技能供应链

目标：让技能供应链为主链路服务，而不是先做一套孤立基础设施。

优先项：

1. 明确 `plugins` 和 `skills` 的关系
   - plugin 是否只提供代码扩展
   - skill 是否只提供 prompt/runtime 资产
   - 哪一层负责 tool 注册
2. 让 `skillforge` 真正进入 CLI 和 runtime
   - scout 结果可安装
   - integrate 结果可进入 skills snapshot
3. 在不破坏 Zig 极简目标的前提下，再考虑社区仓库同步、更新策略和签名/校验

## 5. 哪些 openclaw 设计不应该直接照搬

复刻不等于照抄。`openclaw` 有几类能力值得借鉴，但不适合原样搬进 `nullclaw`：

### 5.1 不要先复制它的重量级依赖和供应链

`openclaw` 当前一大现实代价就是：

- 源码 checkout 不能即跑
- 构建依赖重
- 原生扩展和平台差异明显

`nullclaw` 的价值恰恰在：

- Zig 单二进制
- 低内存
- 少依赖

所以复刻时要学的是它的 **runtime state 设计**，不是它的 Node/原生包生态体量。

### 5.2 不要过早做复杂市场和远程节点联动

`openclaw` 的 remote eligibility、sandbox skill sync、Gateway 安装面确实成熟，但这些都依赖于它已经有完整的 skills runtime。

`nullclaw` 现在如果直接追这些高级形态，风险是：

- 主链路仍然没闭环
- 代码量暴涨
- 最终只得到更多“已存在但未接线”的基础设施

先把本地 session runtime 跑通，收益远大于先做分布式技能供应链。

## 6. 最终优先级判断

如果只能给一个实现顺序，我建议是：

1. `P0`：打通 memory tools、TUI memory、最小 memory CLI、修正文案与实现不一致
2. `P1`：给 session 增加 skills snapshot 和 eligibility 视图
3. `P1`：把 skillforge/plugins/skills 收敛到统一 runtime 入口
4. `P2`：把 memory recall 升级为 session-aware hybrid recall
5. `P2`：补 gateway/doctor/status 的 memory/skills 管理面
6. `P3`：再考虑 GitHub 安装、社区同步、远程节点、沙箱同步等高级分发能力

这条路线的核心思路是：

- **先接线，再扩面**
- **先 session runtime，再供应链**
- **先复刻 `openclaw` 的核心体验，再决定是否复刻它的产品重量**

## 7. 本轮结论

到第 3 轮为止，我对这次对比的最终判断是：

- `nullclaw` 已经具备复刻 `openclaw` 核心体验所需的大部分底层积木，尤其是 agent loop 和 memory backend。
- 但它还没有把这些积木收敛成 `openclaw` 那种以 session 为中心的 runtime 主链路。
- 最大短板不是“没有技能”，而是“技能不是 runtime”；不是“没有记忆”，而是“记忆不是产品面”。
- 最有效的复刻路线，不是继续发明更多 subsystem，而是把现有 `agent + memory + skills + session + plugin/skillforge` 统一接线。

如果下一轮继续推进，最合适的原子任务应该不是再做大而全分析，而是开始把上面 `P0/P1` 路线拆成可验证的小改动项，逐个补主链路。

## 8. 第 4 轮补证：`nullclaw` 的 agent + memory 主链路已经部分可跑，但 memory tools 和本地 codex provider 都有真实断点

这一轮我不再只看源码，而是在隔离 `HOME` 下给 `nullclaw` 准备了最小配置：

```json
{
  "default_provider": "codex-cli",
  "default_model": "codex-mini-latest",
  "memory": {
    "backend": "sqlite",
    "auto_save": true
  }
}
```

然后直接跑真实二进制 `./zig-out/bin/nullclaw agent` 做两类验证。

### 8.1 成功链路：agent CLI 能启动，memory backend 也会在主链路被真正初始化

实跑结果：

- `HOME=$PWD/.tmp/t5-home ./zig-out/bin/nullclaw agent` 可以成功进入 REPL
- 输入 `/status` 后，程序返回：

```text
Model: anthropic/claude-sonnet-4
History: 0 messages
Tokens used: 0
Tools: 21 available
```

- 退出后，`.tmp/t5-home/.nullclaw/workspace/memory.db` 已实际生成
- 用 `sqlite3` 查看，库中已经包含 `memories`、`messages`、`sessions`、`memories_fts*`、`memory_embeddings`、`embedding_cache` 等表

这说明此前的静态判断是对的，但也需要细化：

- `src/agent/cli.zig` 的主链路确实会初始化 memory backend，不只是“代码里有接口”
- SQLite/FTS5/session message schema 也确实会在真实 agent 启动时落盘创建
- 所以 `nullclaw` 的 memory 底层不是假的，主问题不在 backend，而在 runtime 接线层

对应源码位置：

- `src/agent/cli.zig:123-146` 先构造 tools，再创建 `mem_opt`
- `src/agent/root.zig:1120-1137` 与 `src/agent/root.zig:1540-1546` 会在 turn 内 autosave user/assistant 内容

### 8.2 失败链路一：真实消息会在 provider 层失败，但 user message 已被 memory autosave

继续实跑：

```bash
HOME=$PWD/.tmp/t5-home ./zig-out/bin/nullclaw agent -m "Say exactly ping"
```

实际行为是：

- agent 启动后进入 `thinking`
- 发生两次 retry
- 最终报 `CliProcessFailed`

失败后再直接查 SQLite：

```text
autosave_user_1773711044|conversation|Say exactly ping
```

这条证据很关键，因为它证明了：

1. `Agent.turn()` 的 autosave 逻辑是真正在主链路执行的
2. 即使 provider 失败，user message 也已经写入 memory
3. 因此 `nullclaw` 当前并不是“没有 memory runtime”，而是 memory runtime 与 provider/tool runtime 解耦且接线不完整

### 8.3 失败链路二：`codex-cli` provider 在当前本机环境下已实际失配

本机安装的 CLI 是：

```text
codex-cli 0.114.0
```

但 `src/providers/codex_cli.zig:84-89` 仍然调用：

```zig
const argv = [_][]const u8{
    CLI_NAME,
    "--quiet",
    prompt,
};
```

而直接运行 `codex --help` 可见当前 CLI 入口已经是：

- `codex [OPTIONS] [PROMPT]`
- `codex exec ...`

并且本机直接执行 `codex --quiet "Reply with exactly: OK"` 会返回 `unexpected argument '--quiet'`。

这意味着：

- `nullclaw` 当前的 `codex-cli` provider 不是“理论上可能有问题”，而是已被真实运行证实与当前本机 Codex CLI 协议失配
- 任何把 `codex-cli` 当作本地离线/近离线验证入口的路径，当前都会在 provider 层失败

### 8.4 真实运行再结合源码后，memory 主链路的断点更清楚了

本轮最重要的新结论不是“memory 不工作”，而是它分成了两层：

#### 1. Agent 自身持有的 memory 是活的

- `src/agent/cli.zig:139-146` 会创建 `mem_opt`
- `src/agent/root.zig` 在 enrich/autosave 路径会直接用这个 `mem`
- 真实运行已经证明 `memory.db` 落盘、autosave 入库都成立

#### 2. 暴露给模型的 memory tools 仍然是未注线状态

`src/tools/root.zig:388-399` 里：

```zig
const mst = try allocator.create(memory_store.MemoryStoreTool);
mst.* = .{};

const mrt = try allocator.create(memory_recall.MemoryRecallTool);
mrt.* = .{};

const mft = try allocator.create(memory_forget.MemoryForgetTool);
mft.* = .{};
```

也就是：

- agent 的内部 memory backend 已创建
- 但 `memory_store / memory_recall / memory_forget` 没拿到 backend
- 所以模型即使看到这些工具，运行时拿到的也是 “not configured” 语义

这正是 `nullclaw` 和 `openclaw` 当前最本质的差异之一：

- `nullclaw` 的 memory 已经进入 agent internals
- 但还没有完整进入 agent-visible tools/runtime product surface

### 8.5 顺手暴露出的另一个配置面问题：顶层 `default_model` 文案与解析不一致

我这次隔离配置明确写了：

```json
"default_model": "codex-mini-latest"
```

但真实 REPL `/status` 仍显示：

```text
Model: anthropic/claude-sonnet-4
```

原因从源码也能直接对上：

- `src/config_parse.zig:30-33` 只解析了顶层 `default_provider`
- 注释明确写着 `default_model parsed below from agents.defaults.model.primary`
- `src/config_parse.zig:79-90` 只有 `agents.defaults.model.primary` 会写入 `self.default_model`

所以当前产品面还存在一个真实的不一致：

- 配置结构和用户直觉会以为顶层 `default_model` 生效
- 但运行时实际读取的是另一套更深的字段路径

这个问题虽然不是 memory 本身，但它会直接影响任何基于本地 provider 做 agent/runtime 验证的人。

## 9. 第 4 轮结论

这一轮把此前“memory 接线不完整”的判断，从静态阅读推进到了真实运行证据：

- `nullclaw` 的 agent 主链路确实会初始化并使用 memory backend
- `memory.db`、FTS5 表、autosave user message 都已经真实工作
- 但 memory tools 仍未与这个 backend 接通，所以 memory 还不是完整的 agent-visible runtime
- 同时，本地 `codex-cli` provider 当前也因为 CLI 协议变动而失效，削弱了 `nullclaw` 用本地 provider 做真实 agent 验证的可用性

如果继续下一轮，最值得做的不是重复证明 memory backend 很强，而是继续补下面两个最短闭环：

1. 把 `mem_opt` 注入 `memory_store / memory_recall / memory_forget`
2. 修复 `codex-cli` provider 对当前 Codex CLI 协议的适配

只有这两步做完，`nullclaw` 才会从“agent internals 有 memory”前进到“agent runtime 真的能稳定使用 memory”。

## 10. 第 5 轮：`openclaw` 运行入口与依赖边界的真实验证

这一轮不再展开 `openclaw` 的 agent/memory/skills 架构，而是专门回答一个更基础但也更关键的问题：

- 从 sibling checkout 直接启动 `openclaw`，真实会卡在哪一层？
- 它的“源码可运行”前提到底是 `Node`、`dist`、还是完整依赖安装？
- 这些部署边界对后续 `nullclaw` 复刻 `openclaw` 能力时，有什么直接启发？

### 10.1 入口脚本的第一层边界：Node 版本

`../openclaw/openclaw.mjs` 的 bootstrap 很明确：

- 它先检查 `Node >= 22.12`
- 再尝试加载 `./dist/warning-filter.(m)js`
- 最后必须能 import `./dist/entry.js` 或 `./dist/entry.mjs`

本机实跑：

```text
node -v
v23.11.0
```

所以当前 sibling checkout 的失败，不是因为 Node 太旧，而是后续构建产物和依赖状态不满足。

不过这里顺手暴露了一个很值得记住的边界不一致：

- `openclaw.mjs` 只要求 `22.12+`
- `package.json` 的 `engines.node` 却写成 `>=22.16.0`
- `docs/platforms/mac/dev-setup.md` 进一步把推荐环境写成 `Node 24 + pnpm`，同时说明 `22.16+` 仍受支持

也就是说，`openclaw` 的“最宽启动门槛”和“官方支持门槛”不是同一个数。

### 10.2 第二层边界：发布入口强依赖 `dist/`

真实执行：

```text
node ../openclaw/openclaw.mjs --help
```

结果直接失败：

```text
Error: openclaw: missing dist/entry.(m)js (build output).
```

同时仓库当前也确实没有 `../openclaw/dist/` 目录。

这说明一个非常具体的事实：

- `openclaw.mjs` 不是“源码入口”
- 它是“已构建产物入口”
- 如果 checkout 里没有 `dist/`，即使 Node 版本完全满足，CLI 也会立刻退出

这和 `nullclaw` 当前的部署形态差异非常直接：

- `nullclaw` 是 `zig build` 后得到单一可执行文件
- `openclaw` 的 npm/Node 入口在源码态下并不能自然等价于“可运行产品”

### 10.3 第三层边界：`pnpm openclaw` 也不是零前置条件

`README.md` 的源码开发流程写得很明确：

```text
pnpm install
pnpm ui:build
pnpm build
pnpm openclaw onboard --install-daemon
```

并且文档专门注明：

- `pnpm openclaw ...` 走 TypeScript 直跑路径
- `pnpm build` 才负责生成 `dist/`

为了验证这条说法在当前 checkout 上的真实表现，我直接运行：

```text
pnpm --dir ../openclaw openclaw --help
```

结果不是成功进入 TS CLI，而是：

```text
[openclaw] Building TypeScript (dist is stale).
ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL Command "tsdown" not found
```

这条失败很重要，因为它把边界拆得更细了：

1. `pnpm openclaw` 并不是无条件直跑 `src/entry.ts`
2. 它会先经过 `scripts/run-node.mjs`
3. 当 `dist` 缺失或过期时，会尝试本地补建
4. 当前 checkout 又因为缺少 `tsdown` 可执行而卡死在补建前

也就是说，`pnpm openclaw` 并不能绕过构建依赖边界；它只是在“依赖和工具都完整”时，帮你自动处理一部分构建状态。

### 10.4 第四层边界：当前 checkout 连 TS 直跑所需工具都不完整

为了排除是不是 `run-node.mjs` 自身逻辑问题，我又直接试了：

```text
pnpm --dir ../openclaw exec tsx src/entry.ts --help
```

结果是：

```text
ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL Command "tsx" not found
```

与此同时，目录中其实存在 `node_modules/`，但 `node_modules/.bin/tsdown` 不存在。

这说明当前 sibling checkout 处在一种很典型但也很容易误判的状态：

- 不是“完全没装依赖”
- 而是“依赖树处于不完整 bootstrap 状态”
- 在这种状态下，既不能走预编译产物入口，也不能走 TS 开发入口

因此，从真实可运行性的角度看，`openclaw` 的源码 checkout 不能简单理解为“有 Node 就能跑”。

### 10.5 依赖边界本身也明显更重

仅看 `package.json` 与 `pnpm-lock.yaml`，`openclaw` 的依赖面就已经说明它不是轻量运行时：

- 核心依赖包含 `@lancedb/lancedb`、`@lydell/node-pty`、`@whiskeysockets/baileys`、`sharp`
- peerDependencies 还包括 `@napi-rs/canvas`、`node-llama-cpp`
- `onlyBuiltDependencies` 继续点名 `node-pty`、`matrix-sdk-crypto-nodejs`、`canvas`、`authenticate-pam`、`node-llama-cpp`、`sharp`
- `pnpm-lock.yaml` 里还能看到大量平台相关预编译包：`sharp-*`、`lancedb-*`、`node-pty-*`、`node-llama-cpp-*`、`oxlint binding-*`

这和前几轮对 `openclaw` 产品面的观察是对得上的：

- 它的 skills / memory / plugins / channel runtime 已经更产品化
- 但代价就是更重的 Node 工作区、更多原生依赖、更多构建前置条件

### 10.6 这一轮对比结论

这轮验证后，`nullclaw` 和 `openclaw` 在“部署与运行入口”上的差异已经很清楚：

- `openclaw` 的能力面更成熟，但源码 checkout 的运行入口存在明显分层：
  - Node 版本要过门槛
  - `dist/` 产物要存在，或能被自动补建
  - TS 工具链如 `tsdown` / `tsx` 必须完整
  - 原生和平台相关依赖要能成功解析/安装
- `nullclaw` 当前最大的缺口不在“能不能启动”，而在“启动后 memory/skills 是否完整接入主 runtime”

这对后续“以 `agent + memory + skills` 为核心复刻 `openclaw`”的路线有一个非常直接的约束：

- 应该优先复刻 `openclaw` 的 session-aware memory、skill eligibility、snapshot、管理面
- 但不应该轻易复刻它那套更重的 Node/原生依赖边界

换句话说，`nullclaw` 最有价值的方向，不是把自己做成另一个依赖沉重的 `openclaw`，而是：

- 保留 Zig 单二进制和低部署摩擦
- 只把 `openclaw` 在 agent/memory/skills 产品面已经验证成立的那部分 runtime 能力迁进来

## 11. 第 6 轮：`skills` 主链路的真实验证

这一轮我不再只看源码，而是直接把 `nullclaw agent` 接到一个本地假的 `lmstudio` 兼容服务上，抓取它真实发出的 OpenAI-compatible 请求体，确认 skills 到底怎样进入运行时。

### 11.1 验证方法：真实 `skills install` + 真实 `agent` 请求抓包

我在隔离 `HOME` 下准备了一份最小配置：

- `default_provider = "lmstudio"`
- `agents.defaults.model.primary = "local-test-model"`

然后做了三步：

1. 用真实 CLI 安装两个本地 skill：
   - `full-skill`：`always=true`
   - `lazy-skill`：默认 `always=false`
2. 启动本地假 `lmstudio` 服务，监听 `127.0.0.1:1234`
3. 运行真实命令：

```text
HOME=$PWD/.tmp/t6-skillprobe/home ./zig-out/bin/nullclaw skills install $PWD/.tmp/t6-skillprobe/fixtures/full-skill
HOME=$PWD/.tmp/t6-skillprobe/home ./zig-out/bin/nullclaw skills install $PWD/.tmp/t6-skillprobe/fixtures/lazy-skill
HOME=$PWD/.tmp/t6-skillprobe/home ./zig-out/bin/nullclaw agent -m 'Reply with ok'
```

这个假服务会把 `nullclaw agent` 发出的真实请求体写到：

- `.tmp/t6-skillprobe/logs/request-1.json`
- `.tmp/t6-skillprobe/logs/request-2.json`

所以这一轮不是“推测 prompt 会长什么样”，而是直接看 agent 运行时实际送给 provider 的内容。

### 11.2 成功链路：`nullclaw` 的 skills 确实会进入 system prompt

第一条真实请求里，`messages[0]` 的 system prompt 同时包含了两种 skill 形态：

- `full-skill` 被完整注入到了 `## Skills` 段落
- `lazy-skill` 只以 `<available_skills>` XML 摘要出现，并带着 `SKILL.md` 路径

抓包片段如下：

```text
## Skills

### Skill: full-skill

Always injected test skill

FULL_SKILL_ACTIVE

...

## Available Skills

Use the read_file tool to load full skill instructions when needed.

<available_skills>
  <skill name="lazy-skill" description="Lazy summary test skill" path=".../workspace/skills/lazy-skill/SKILL.md"/>
</available_skills>
```

这和源码是完全对得上的：

- `src/agent/prompt.zig` 会把 `always=true` skill 全文写进 prompt，把其他 skill 写成 XML 摘要
- `src/agent/root.zig` 会在首轮 `turn()` 时构建 system prompt 并塞进 history

因此需要修正一个常见误判：

- `nullclaw` 不是“skills 根本没进 agent”
- 它已经真实进入了 agent 主链路
- 但进入方式是“prompt 注入”，不是“session-aware skill runtime”

### 11.3 失败链路：同一个 `-s` 会话下，skills 不会被冻结成 snapshot

为了验证它是否像 `openclaw` 一样把 skills 固定到 session，我继续做了一个对抗路径：

1. 删除 `full-skill`
2. 保持同一个 session 参数重跑：

```text
HOME=$PWD/.tmp/t6-skillprobe/home ./zig-out/bin/nullclaw skills remove full-skill
HOME=$PWD/.tmp/t6-skillprobe/home ./zig-out/bin/nullclaw agent -s sticky-skill-session -m 'Reply with ok again'
```

结果第二条真实请求 `request-2.json` 表现很明确：

- `FULL_SKILL_ACTIVE` 已经完全消失
- `full-skill` 也不再出现在 system prompt
- 只剩 `lazy-skill`
- prompt 中也没有任何 `sticky-skill-session` 的痕迹

这说明当前 `nullclaw` 的 skills 行为是：

- 每次新建 `Agent` 时重新从磁盘扫 skill 目录
- 当前 CLI 的 `-s/--session` 并不会把 skills 绑定到某个持久 session
- 也没有像 `openclaw` 那样把 skill prompt / metadata / filter 预先做成 snapshot

这点同样能从源码直接印证：

- `src/agent/cli.zig` 里 `session_id` 只是解析并打印，单消息路径没有把它灌进 `Agent.fromConfig()` 的持久状态
- `src/agent/root.zig` 在 `has_system_prompt == false` 时直接重新构建 prompt

所以本轮最重要的新结论是：

- `nullclaw` 的 skills 是 live prompt asset，不是 session state

### 11.4 和 `openclaw` 的关键差异：`openclaw` 的 skills 是会话快照

这一点和 `openclaw` 的主链路正好相反。

`openclaw` 在 `commands/agent.ts` 里会在新 session 上构建 `skillsSnapshot`，然后把它持久化回 session store。对应逻辑大致是：

- 新 session 或 session 里还没有 snapshot 时，调用 `buildWorkspaceSkillSnapshot(...)`
- 把生成出来的 `skillsSnapshot` 写回 `sessionEntry`

而 `buildWorkspaceSkillSnapshot()` 本身不只是 prompt 字符串，它还会把：

- prompt
- 可用 skill 列表
- `resolvedSkills`
- snapshot 版本号
- skill filter

一起封装起来。

更关键的是，`pi-embedded-runner/skills-runtime.ts` 会优先消费这个 snapshot：

- 如果已有 `skillsSnapshot.resolvedSkills`，就不再重新从磁盘加载 skill entries
- 也就是说，run 看到的是一个会话级、可复用、可版本化的 skills 视图

因此两者的差距已经非常具体，不再是抽象印象：

- `nullclaw`：skills = 每次现读现拼的 prompt asset
- `openclaw`：skills = session-aware runtime snapshot

### 11.5 这一轮对“以 agent + memory + skills 复刻 openclaw”的推进意义

这轮验证把 skills 路线的优先级收得更清楚了。

`nullclaw` 不需要从零发明 skills 主链路，因为已经有：

- 本地 skill 安装/删除/查看 CLI
- `always=true` / `always=false` 两种 prompt 注入策略
- requirement check
- workspace + community 双源扫描

但它要追上 `openclaw`，真正缺的是 runtime 这一层：

1. 给 session 引入 `skills_snapshot`
2. 让 CLI / REPL / TUI / gateway 统一消费这个 snapshot，而不是各自现扫磁盘
3. 把 skill filter / eligibility / version 变成显式状态
4. 再决定 `skillforge`、plugins、社区技能供应链怎么挂到这条主链路上

否则即使 `skillforge` 和 `plugins` 基础设施继续扩张，`nullclaw` 的 skills 仍然只是“提示词资产系统”，还不是 `openclaw` 那种真正的 agent runtime 子系统。

## 12. 第 7 轮：`memory + session` 主链路的真实验证

这一轮我把重点从 `skills` 切到 `memory`，目标不是再读一遍 `src/memory/**`，而是直接验证三件事：

- `nullclaw agent -m ... -s ...` 的 memory 到底有没有真正进入单消息主链路
- 这个 `-s/--session` 是否真的会影响 memory 的隔离和恢复
- prompt 里可见的 `memory_recall` / `memory_store` / `memory_forget`，在真实 tool loop 里是不是可用

### 12.1 验证方法：本地假 provider 抓包 + SQLite 对照 + 一条强制 tool-calling 路径

我继续用本地假的 OpenAI-compatible 服务抓请求体，但这次拆成了两组实验：

1. `t7-memoryprobe`
   - provider 用 `lmstudio`
   - 隔离 `HOME`
   - 真实运行多次 `nullclaw agent -s <label> -m ...`
   - 直接看 provider 收到的 `messages`
   - 再查对应 `memory.db`
2. `t7-toolprobe`
   - provider 改成 `custom:http://127.0.0.1:1235/v1`
   - 假服务第一轮强制返回一个 `memory_recall` tool call
   - 第二轮读取 `nullclaw` 回送的 tool result

这里还有一个需要记住的验证陷阱：

- 如果隔离 `HOME` 下只有 `~/.nullclaw/config.json`，没有预先建 `~/.nullclaw/workspace`，`src/agent/cli.zig` 会在 `createMemory()` 失败后静默把 `mem_opt` 降成 `null`
- 这会让 memory 验证出现假阴性，看起来像“没有注入”，实际只是 backend 根本没起来

所以后续样本我都显式创建了隔离 workspace，再跑 agent。

### 12.2 第一个真实结论：`nullclaw` 会把“当前这条用户消息”先 autosave，再立刻当成 memory context 回灌

这是本轮最先暴露出来的行为，而且比我预期更关键。

在隔离 workspace 下，我先跑：

```text
HOME=$PWD/.tmp/t7-memoryprobe-b/home ./zig-out/bin/nullclaw agent -s omega -m 'zebra-sentinel memory seed for cross session probe'
HOME=$PWD/.tmp/t7-memoryprobe-b/home ./zig-out/bin/nullclaw agent -s sigma -m 'What do you know about zebra-sentinel?'
```

第二条真实请求 `request-6.json` 里，user message 不是原始输入，而是：

```text
[Memory context]
- autosave_user_1773712904: What do you know about zebra-sentinel?

What do you know about zebra-sentinel?
```

也就是说，`nullclaw` 在同一轮里先把当前用户消息写入 memory，然后又把这条刚写进去的内容搜索出来，塞回当前 prompt。

这和源码完全一致：

- `src/agent/root.zig` 在 `turn()` 里先执行 `mem.store("autosave_user_<ts>", user_message, .conversation, null)`
- 然后才调用 `memory_loader.enrichMessage(...)`
- `src/agent/memory_loader.zig` 又固定用 `mem.recall(..., null)` 去搜

所以这不是偶发结果，而是现在的主链路语义：

- memory enrichment 不是“先取历史记忆，再发当前问题”
- 而是“把当前问题自己存进去，再把自己搜回来”

这会直接造成 self-echo。

### 12.3 第二个真实结论：CLI 的 `-s/--session` 不参与 memory 隔离，跨 session 污染在真实请求里可见

为了把 self-echo 和真正的跨 session 行为分开，我又做了一组相隔 2 秒的样本，避免 `autosave_user_<timestamp>` 秒级 key 被覆盖：

```text
HOME=$PWD/.tmp/t7-memoryprobe-c/home ./zig-out/bin/nullclaw agent -s left-session -m 'archive-signal-omega was said only in left-session'
sleep 2
HOME=$PWD/.tmp/t7-memoryprobe-c/home ./zig-out/bin/nullclaw agent -s right-session -m 'What was archive-signal-omega?'
```

第一条请求 `request-7.json` 已经出现了 self-echo：

```text
[Memory context]
- autosave_user_1773712948: archive-signal-omega was said only in left-session

archive-signal-omega was said only in left-session
```

第二条请求 `request-8.json` 则更直接：

```text
[Memory context]
- autosave_user_1773712956: What was archive-signal-omega?
- autosave_user_1773712948: archive-signal-omega was said only in left-session

What was archive-signal-omega?
```

注意这里第二条命令用的是 `-s right-session`，但 prompt 里仍然把上一条 `left-session` 的 autosave 记忆拉了进来。

SQLite 里的真实行也和抓包完全对得上：

```text
autosave_user_1773712948|conversation|<null>|archive-signal-omega was said only in left-session
autosave_assistant_1773712948|daily|<null>|probe-ok-7
autosave_user_1773712956|conversation|<null>|What was archive-signal-omega?
autosave_assistant_1773712956|daily|<null>|probe-ok-8
```

关键不是“session 过滤没生效”，而是更底层的问题：

- autosave 时传给 `mem.store(...)` 的 `session_id` 本来就是 `null`
- recall 时传给 `mem.recall(...)` 的 `session_id` 也还是 `null`

所以当前单消息 CLI 路径的真实状态是：

- `-s/--session` 会打印出来
- 但不会进入 memory autosave / recall 的调用参数
- memory 行为天然是跨 session 混流的

### 12.4 第三个真实结论：单消息 CLI 路径没有 session transcript 恢复，`messages` 表保持为空

我还查了同一个 `memory.db` 里的 `messages` 表。

结果在 `t7-memoryprobe-c` 这组真实 CLI 单消息运行后，`messages` 表是空的。

这和源码同样对得上：

- 真正会按 `session_key` 持久化和恢复消息的是 `src/session.zig`
- `SessionManager.getOrCreate()` 会从 SQLite `loadMessages(session_key)` 恢复历史
- `SessionManager.processMessage()` 会调用 `saveMessage(session_key, "user", ...)` / `saveMessage(session_key, "assistant", ...)`

但 `nullclaw agent -m ...` 这条路径走的是 `src/agent/cli.zig` 里的单次 `Agent.fromConfig(...).turn(...)`

- 它没有经过 `SessionManager.processMessage()`
- 所以不会往 `messages` 表写 session transcript
- 也不会从 `messages` 表恢复任何 prior turns

这解释了为什么当前 CLI 的 `-s` 更像“显示标签”，而不是 `openclaw` 式 session state。

### 12.5 第四个真实结论：memory tools 在 prompt 里可见，但真实 tool loop 里依然是“未配置 backend”

上面三点还主要是 memory enrichment / autosave 路径。为了验证 tool loop，我单独起了一组 `t7-toolprobe`：

- 配置 `default_provider = "custom:http://127.0.0.1:1235/v1"`
- 假服务第一轮强制返回：
  - `memory_recall`
  - `arguments = {"query":"archive-signal-omega","limit":3}`
- 第二轮只负责返回最终文本

真实运行命令：

```text
HOME=$PWD/.tmp/t7-toolprobe/home ./zig-out/bin/nullclaw agent -m 'Please answer after checking memory'
```

实际 CLI 输出不是抽象推测，而是明确出现了：

```text
[Tool results]
<tool_result name="memory_recall" status="ok">
Memory backend not configured. Cannot search for: archive-signal-omega
</tool_result>
```

而 provider 第二条收到的真实历史里，也能看到：

```text
<tool_call>
{"name": "memory_recall", "arguments": {"query":"archive-signal-omega","limit":3}}
</tool_call>

[Tool results]
<tool_result name="memory_recall" status="ok">
Memory backend not configured. Cannot search for: archive-signal-omega
</tool_result>
```

这把之前的源码判断变成了真实运行结论：

- `memory_store` / `memory_recall` / `memory_forget` 的 schema 确实会进入 system prompt
- 但 `src/tools/root.zig` 里创建这三个 tool 时仍然只是 `.{}`
- `src/agent/cli.zig` 也是先建 tools，再建 `mem_opt`
- 所以 tool loop 看得到 memory tool，却拿不到 backend

换句话说，当前单消息 agent 的真实行为是：

- memory enrichment / autosave：部分接通，但实现有 self-echo 和 session=null 问题
- memory tools：对模型可见，但真实执行时仍是 stub-like “未配置”

### 12.6 和 `openclaw` 的差异，这一轮已经可以具体到 runtime contract

`openclaw` 这边，对应链路明显更完整，而且 session-aware：

- `src/agents/tools/memory-tool.ts` 在创建 `memory_search` / `memory_get` 时，会从 `agentSessionKey` 推出 agent 上下文
- 真正执行时把 `sessionKey` 传给 `manager.search(...)`
- `src/memory/manager.ts` 里 `warmSession(sessionKey)`、`ensureSessionListener()`、watcher/sync/status 都在围绕 session-aware memory runtime 工作
- `src/memory/search-manager.ts` 又负责 qmd -> builtin fallback，而不是简单暴露一个 backend 接口

这意味着两边的差距现在已经非常清楚：

- `nullclaw` 有 memory backend、autosave、FTS5、session_id 字段，甚至还有 `SessionManager`
- 但 CLI/agent 主链路里，这些能力没有被统一成 session-aware runtime
- `openclaw` 则已经把 memory 做成真正的 agent runtime contract，而不是“后端能力存在，但接线分散”

### 12.7 对复刻路线的推进意义

这轮验证把 `memory` 路线的优先级也收紧了。

如果目标是“以 `agent + memory + skills` 为核心复刻 `openclaw`”，那 `nullclaw` 在 memory 上最优先不是继续扩后端，而是先把主链路接对：

1. 先修 `Agent.turn()` 的顺序和参数
   - 不要先 autosave 当前 user message 再 recall
   - autosave / recall / assistant autosave 都要带真实 `session_id`
2. 把 CLI / REPL / TUI / gateway 尽量统一到 `SessionManager` 或等效 session runtime
   - 至少不能让 `-s` 继续只是显示字段
3. 把 memory tools 真正注入 backend
   - `src/tools/root.zig` 不能再对 `memory_*` 用 `.{}`
4. 再考虑更高层的 hybrid/vector/snapshot/skill-memory 协同

否则 `nullclaw` 虽然“看起来有 memory”，但在真实 agent runtime 上仍然离 `openclaw` 差一层关键的 session contract。

## 13. 第 8 轮：`gateway/session runtime` 的真实验证

前一轮我已经确认 `nullclaw agent -m ... -s ...` 的单消息 CLI 路径并不是真正的 session-aware runtime。
这一轮要回答的是另一个更细的问题：

- `nullclaw` 到底是“整个产品都没有 session runtime”
- 还是“session runtime 已经存在，但只在 gateway/daemon 路径里，CLI 没复用”

这个区别很重要，因为它直接决定后续复刻 `openclaw` 时，应该优先“补统一入口”，还是“从零重做 session 系统”。

### 13.1 验证方法：真实 gateway + 假 provider + SQLite 对照

这一轮我不只看 `src/gateway.zig` / `src/session.zig`，而是直接跑了一条真实 HTTP 路径。

隔离 `HOME` 配置如下：

- `default_provider = "lmstudio"`
- `memory.backend = "sqlite"`
- `gateway.require_pairing = true`
- `gateway.paired_tokens = ["gateway-token", "other-token"]`

然后做了四步：

1. 启动本地假 `lmstudio` 兼容服务，监听 `127.0.0.1:1234`
   - 把每次 provider 请求体写到 `.tmp/t8-gatewayprobe/logs/provider-request-*.json`
2. 真实启动：

```text
HOME=$PWD/.tmp/t8-gatewayprobe/home ./zig-out/bin/nullclaw gateway --host 127.0.0.1 --port 3101
```

3. 打三条真实请求：
   - 无 `Authorization` 的 `/webhook`
   - `Bearer gateway-token` 的首次消息
   - 同一个 `Bearer gateway-token` 的第二条消息
   - 另一个 `Bearer other-token` 的对抗消息
4. 对照查看：
   - provider 抓包里的 `messages`
   - `memory.db` 里的 `messages` 表和 `memories` 表

所以这一轮的结论不是“从源码看应该如此”，而是基于真实 gateway 请求、真实 provider 入参和真实 SQLite 落盘。

### 13.2 第一个真实结论：`gateway` 路径确实已经走进 `SessionManager`

先看一条失败路径。未带 bearer token 的请求会真实返回：

```text
HTTP/1.1 401 Unauthorized
{"error":"unauthorized"}
```

这和 `src/gateway.zig` 的 `/webhook` 路由完全一致，说明当前验证确实打到了真正的网关鉴权路径，不是旁路。

再看成功链路。

第一条授权请求：

```text
Authorization: Bearer gateway-token
{"message":"alpha-gateway-unique was said in gateway-token session"}
```

返回：

```text
{"status":"ok","response":"gateway-probe-ok-1"}
```

第二条使用同一个 token 的请求：

```text
Authorization: Bearer gateway-token
{"message":"What phrase was said earlier in this session?"}
```

provider 抓到的第二条真实请求 `provider-request-2.json` 里，`messages` 数量变成了 `4`，而且明确包含：

- 上一轮 user turn
- 上一轮 assistant turn
- 当前 user turn

抓包摘要如下：

```text
count=4
user: [Memory context]
- autosave_user_1773713478: alpha-gateway-unique was said in gateway-token session

alpha-gateway-unique was said in gateway-token session
---
assistant: gateway-probe-ok-1
---
user: [Memory context]
- autosave_user_1773713486: What phrase was said earlier in this session?
- autosave_user_1773713478: alpha-gateway-unique was said in gateway-token session

What phrase was said earlier in this session?
```

SQLite `messages` 表也真实出现了按 token 派生的 session key：

```text
webhook:gateway-token|user|alpha-gateway-unique was said in gateway-token session
webhook:gateway-token|assistant|gateway-probe-ok-1
webhook:gateway-token|user|What phrase was said earlier in this session?
webhook:gateway-token|assistant|gateway-probe-ok-2
```

这说明一个关键事实：

- `nullclaw` 不是完全没有 session runtime
- `src/gateway.zig` 里的 `/webhook` 已经真的在调用 `SessionManager.processMessage()`
- 同 token 会复用同一个 agent 实例和 transcript

也就是说，`nullclaw` 当前的问题不是“session runtime 不存在”，而是“session runtime 只进入了部分入口”。

### 13.3 第二个真实结论：`gateway` 的 transcript 隔离成立，但 `memory` 仍然跨 session 污染

真正重要的对抗路径是第四条请求。

我改用另一个 token：

```text
Authorization: Bearer other-token
{"message":"What do you know about alpha-gateway-unique?"}
```

这条请求对应的 `provider-request-3.json` 很关键：

```text
count=2
user: [Memory context]
- autosave_user_1773713486: What do you know about alpha-gateway-unique?
- autosave_user_1773713478: alpha-gateway-unique was said in gateway-token session

What do you know about alpha-gateway-unique?
```

这里有两个同时成立的事实：

1. `count=2`
   - 说明 `other-token` 没有拿到 `gateway-token` 的 transcript history
   - `SessionManager` 级别的 session 隔离是成立的
2. 但 `[Memory context]` 里仍然出现了 `gateway-token` 之前说过的 `alpha-gateway-unique`
   - 说明 memory enrichment 仍然是跨 session 污染的

SQLite 侧也能直接看到这层断裂：

`messages` 表：

- 已经按 `webhook:gateway-token`
- `webhook:other-token`
- 分开保存 transcript

但 `memories` 表里这轮 autosave 的 `session_id` 仍然全是 `<null>`：

```text
autosave_user_1773713478|conversation|<null>|alpha-gateway-unique was said in gateway-token session
autosave_assistant_1773713478|daily|<null>|gateway-probe-ok-1
autosave_user_1773713486|conversation|<null>|What do you know about alpha-gateway-unique?
autosave_assistant_1773713486|daily|<null>|gateway-probe-ok-3
```

所以这一轮把一个之前容易混在一起的问题彻底拆开了：

- `session transcript runtime`：gateway 路径已经是真的
- `session-aware memory runtime`：即使在 gateway 路径里，也还没有真的成立

这和前一轮在 CLI 上看到的现象是连起来的，只是现在更精确：

- CLI 单消息路径：连 transcript session runtime 都没复用
- gateway 路径：transcript runtime 已接通，但 memory layer 还在全局混流

### 13.4 一个额外暴露的小问题：autosave key 还是秒级，快速请求会互相覆盖

这轮还有一个副发现，虽然不是本轮主目标，但很值得记住。

`memories` 表里没有保留第二条 gateway 请求的 autosave user/assistant，而是被后续同秒请求覆盖掉了。
从 key 形态可以直接看出来：

- `autosave_user_1773713486`
- `autosave_assistant_1773713486`

它们显然还是基于秒级时间戳生成的。

这意味着只要连续两次 turn 落在同一秒：

- autosave key 就可能冲突
- 后一条会覆盖前一条

这个问题不会改变本轮主结论，但会让 memory 证据和真实运行行为进一步失真，后面如果真要把 memory 做成 `openclaw` 级 runtime，最好一并修掉。

### 13.5 和 `openclaw` 的差异，这一轮已经能收敛到“入口统一性”

结合前几轮对 `../openclaw` 的代码阅读，这一轮的对照点已经很清楚。

`openclaw` 的 `src/commands/agent/session.ts` 和 `src/commands/agent.ts` 做的是：

- CLI 入口先 `resolveSession(...)`
- 直接命中统一的 session store
- 新 session 时先把 `skillsSnapshot` 持久化到 `SessionEntry`
- 运行完成后再 `updateSessionStoreAfterAgentRun(...)`

也就是说，`openclaw` 的 CLI/agent 主入口，从一开始就是 session-aware runtime 的一部分。

而 `nullclaw` 当前真实状态是分裂的：

- `gateway` / `daemon` / `channel_loop`：已经在用 `SessionManager`
- `agent -m ... -s ...`：仍然是单次 `Agent.fromConfig(...).turn(...)`
- `skills` 也还是 live-from-disk prompt asset，而不是 session snapshot

所以两边的核心差距，到这一轮可以更精确地表述成：

- `nullclaw` 已经有 session runtime 组件，但产品入口不统一
- `openclaw` 则是把 session store、skills snapshot、run state 都收束到了统一 agent command/runtime contract

### 13.6 对复刻路线的推进意义

这轮把复刻优先级又收紧了一次。

如果目标是“以 `agent + memory + skills` 为核心复刻 `openclaw`”，那下一阶段最高优先级不应该是继续扩 backend，而应该是先统一入口和 contract：

1. 让 CLI / REPL / TUI / gateway 尽量共享同一套 session runtime
   - 至少让 `agent -s` 真正进入 `SessionManager` 或等效层
2. 修 `Agent.turn()` 的 memory autosave / recall
   - 顺序不能再是“先存当前消息，再把自己搜回来”
   - `session_id` 不能继续是 `null`
3. 给 skills 引入 session snapshot / version contract
   - 不再每次从磁盘现扫现拼 prompt
4. 再考虑更高层的 manager/watcher/sync/status 管理面

现在最准确的判断已经不是“`nullclaw` 缺 session”，而是：

- 它已经有一半 session runtime
- 但这一半只活在 gateway/daemon 路径里
- memory 和 skills 还没有被统一收束成 session-aware product contract

这正是它和 `openclaw` 当前最核心、也最可操作的差距。

## 14. 第 9 轮：`daemon/webchat` 真实入口验证，确认同一进程内仍然是“gateway 已接线、webchat 断链”

这一轮我不再只看 `gateway`，而是专门验证 `nullclaw daemon` 里另外一个用户可见入口：`webchat`。

目标很明确：

- 证明 `daemon` 里的 `gateway` 是否继续复用 `SessionManager`
- 证明 `webchat` 是否也真的进入同一条 agent/session 主链路
- 给出至少一条对抗路径，避免把“同一进程启动了多个入口”误判成“多个入口都已统一接线”

### 14.1 先看代码：`daemon` 确实同时起了 `gateway` 和 `webchat`，但只有前者能直接看到 `SessionManager`

先把代码链路拆开：

- `src/daemon.zig` 会同时：
  - 起一个 `gatewayThread(...)`，实际执行 `gateway.run(...)`
  - 起一个 `webchat.WebChatChannel`
  - 再额外起 `runWebchatLoop(...)`
- `src/gateway.zig` 内部会直接创建 `session_mod.SessionManager`
  - `/webhook` 路径上明确调用 `sm.processMessage(...)`
- 但 `src/channels/webchat.zig` 虽然定义了：
  - `setMessageCallback(...)`
  - `WebClient.handleMessage(...)`
  - 收到 `{"type":"chat"}` 后调用 `on_message_fn`
- 整个仓库里并没有任何地方真正调用 `webchat.setMessageCallback(...)`

这意味着从代码静态接线看，`webchat` 当前更像是：

- 能接收浏览器连接
- 能生成一个 `session_id`
- 能给客户端发 `connected`

但浏览器发来的 `chat` 消息，并没有被真正转发到 `SessionManager.processMessage()`。

所以这一轮最值得验证的不是“它会不会有小 bug”，而是“它是不是根本没接到 agent runtime 上”。

### 14.2 真实运行：同一个 `daemon` 进程里的 `gateway` 仍然是活的 session runtime

我用隔离 HOME 跑了真实 `nullclaw daemon`：

- gateway：`127.0.0.1:3102`
- webchat：`127.0.0.1:3103`
- provider：本地假 OpenAI-compatible 服务 `127.0.0.1:4317`

这里还要记一个真实验证时暴露出来的小坑：

- `models.providers.<name>.base_url` 对 `lmstudio` 这类 compatible provider 现在并不会进入 `ProviderHolder.fromConfig(...)`
- 所以本轮验证不能直接写 `default_provider = "lmstudio"` + `models.providers.lmstudio.base_url`
- 必须改成 `default_provider = "custom:http://127.0.0.1:4317/v1"` 才能让 `daemon` 真打到本地假服务

在这个前提下，对 `daemon` 内嵌的 `gateway` 发两次同 bearer 的 `/webhook`：

- 第 1 次 provider 请求只有：
  - system
  - `daemon gateway turn one alpha`
- 第 2 次 provider 请求变成：
  - system
  - `daemon gateway turn one alpha`
  - assistant `daemon-gateway-ok`
  - `daemon gateway turn two beta`

也就是说，在 `daemon` 进程里，`gateway` 那条入口仍然和上一轮单独跑 `nullclaw gateway` 一样：

- 会命中 `SessionManager`
- 会保留 transcript
- 会把同一 bearer 视为同一 session

所以“daemon 里完全没有 session runtime”这个说法是不对的。

### 14.3 真实运行：`webchat` 只返回 `connected`，发 `chat` 后没有任何 agent/provider 后续

接着我对同一个 `daemon` 进程里的 `webchat` 做了更低层的真实验证。

我没有只停留在浏览器页面，而是直接做了原始 WebSocket 握手和帧发送，这样更容易把问题切干净：

1. 向 `ws://127.0.0.1:3103/ws` 发标准 WebSocket upgrade
2. 收到了服务端的 `101 Switching Protocols`
3. 收到了第一条 text frame：

```json
{"type":"connected","session_id":"sess_1773714422_b878130f","server_version":"2026.2.21"}
```

4. 紧接着发一条真实 `chat` 帧：

```json
{"type":"chat","content":"webchat raw probe epsilon unique"}
```

5. 之后 2.5 秒内，服务端没有再返回任何 frame
6. 本地 fake provider 的请求计数仍然停留在 gateway 产生的 `2` 条，没有新增第 3 条请求

这一点非常关键，因为它把问题定性得很清楚：

- `webchat` 不是“进了 agent 但失败了”
- 不是“provider 调用了但报错了”
- 而是“浏览器 chat message 根本没有进入 provider/agent 主链路”

这和前面的代码阅读完全对上：

- `WebClient.handleMessage()` 确实能解析 `chat`
- 但 `on_message_fn` 没有人注入
- 所以收到 `chat` 之后，实际什么都不会发生

换句话说，`webchat` 当前连“CLI 那种空壳 session flag”都不是，它是一个更前面的断点：

- 能建连接
- 但消息还没进 runtime

### 14.4 对抗路径：单个 WebSocket 连接会占住 accept loop，连静态页面请求都能被拖死

这一轮最有价值的对抗路径不是 provider 错误，而是 `webchat` 本身的并发模型。

`src/daemon.zig` 里的 `runWebchatLoop(...)` 是：

- `while (webchat_ch.running) webchat_ch.acceptAndHandle()`

而 `src/channels/webchat.zig` 里的 `acceptAndHandle()` 在拿到 WebSocket 后会直接进入：

- `handleWebSocket(...)`
- 内部一直 `readFrame()` 循环到客户端断开

也就是说：

- accept loop 是串行的
- 一个活着的 WebSocket 连接，会长期占住整条 accept 线程

这个点我也做了真实运行对抗验证：

1. 先建立一个 WebSocket 连接并保持 10 秒不关闭
2. 在这 10 秒内，从另一个客户端请求 `http://127.0.0.1:3103/index.html`
3. `curl --max-time 2` 在 2 秒后直接超时，0 字节返回

这说明当前 `webchat` 还有第二层真实缺陷：

- 它不只是“chat 没接进 agent”
- 它连 server accept 模型都是单连接占用式

所以现在的 `webchat` 真实状态更接近：

- demo 级单连接 socket 入口
- 不是可以稳定承载浏览器会话的产品入口

### 14.5 这一轮对 `openclaw` 对照的推进：差距不再只是 session contract，而是“入口是否真正接到统一 runtime”

前几轮已经确认 `openclaw` 的 CLI/agent 主入口会先 `resolveSession(...)`，再把：

- `sessionKey`
- `sessionStore`
- `SessionEntry`
- `skillsSnapshot`

收束到统一的 `agentCommandInternal(...)` 执行路径里。

这一轮把 `nullclaw` 的状态又收紧了一层：

- `daemon` 进程里并不是“所有聊天入口都共享同一 runtime”
- 真实状态是：
  - `gateway`：已经接到 `SessionManager`
  - `webchat`：连接层存在，但消息没有接到 agent runtime
  - `CLI agent -s`：单消息路径仍然没有复用 session runtime

所以和 `openclaw` 的差距，现在应该更准确地写成两层：

1. **统一入口层差距**
   - `openclaw`：主要 agent 入口都先进入统一 session contract
   - `nullclaw`：只有部分入口接线，另一些入口还停在 transport 层
2. **统一 runtime state 差距**
   - 即便进入了 `SessionManager` 的入口，`memory` 和 `skills` 也还没有统一成 session-aware contract

这比之前“gateway/daemon 已有 transcript-aware runtime”那个表述更精确，因为现在已经能确认：

- 不能把 `daemon` 整体视作“已经接好 session runtime”
- 只能说 `daemon` 里有一部分入口接好了，另一部分还没接

### 14.6 对复刻路线的含义：下一步优先级继续前移到“入口统一”

这一轮之后，复刻 `openclaw` 的优先级又更明确了。

现在最先要解决的，不是先加更多 manager UI，而是先把所有用户可见聊天入口真正收束到同一条 runtime contract：

1. 先修 `webchat`
   - 把 `chat` 消息真正接到 `SessionManager.processMessage()`
   - 把 accept loop 从“单连接阻塞”改成可并发连接处理
2. 再统一 CLI / REPL / TUI / gateway / webchat 的 session 入口
   - 至少不要再出现“同一产品里不同入口一半进 runtime，一半停在 transport 层”的状态
3. 然后才是 memory / skills
   - `memory` 带上真实 `session_id`
   - `skills` 带上 session snapshot / version contract

所以这一轮最重要的收敛结论是：

- `nullclaw` 不是简单地“有 gateway session runtime”
- 而是“同一 daemon 进程里，不同聊天入口的 runtime 接线程度仍然完全不一致”

这正是它在产品完成度上和 `openclaw` 的又一个核心差距。

## 15. `nullclaw` 统一 session runtime 的最小改造路线

前面几轮已经把问题跑实了，所以这一节不再重复“有没有 gap”，而是直接回答一个更工程化的问题：

- 如果目标是围绕 `agent + memory + skills` 尽快收敛到接近 `openclaw` 的统一 session contract
- 又不想把 `nullclaw` 现有 Zig runtime 整体推倒重来

那最小可行路线到底应该怎么拆。

我的结论是：**最值得复用的核心不是 `Agent` 单体，而是 `src/session.zig` 里的 `SessionManager`；最小改造的关键不是继续加功能，而是先让所有用户入口真正复用同一份 session runtime。**

### 15.1 先定边界：哪些东西已经够用，哪些才是缺口

先把边界讲清楚，否则很容易误判成“要重写半个项目”。

已经足够复用的部分：

1. `src/session.zig`
   - 已经能按 `session_key` 复用 `Agent`
   - 已经能从 SQLite `messages` 表恢复 transcript
   - 已经能持久化 user/assistant message
   - 已经能给每个 session 追加 per-agent messaging tools
2. `src/memory/root.zig`
   - `Memory.store(...)` / `Memory.recall(...)` / `Memory.list(...)` 的 vtable 本身已经支持 `session_id`
   - `sqlite` / `redis` / `lucid` 后端也已经实现了 session 过滤
3. `src/channels/webchat.zig`
   - 浏览器入口不是完全空白
   - 它已经能生成 `session_id`、解析 `chat` frame，并暴露 `setMessageCallback(...)`

真正的缺口反而集中在三层：

1. **入口层没有统一**
   - `src/agent/cli.zig` 直接 `Agent.fromConfig(...)`
   - `src/gateway.zig` 自己建一套 `SessionManager`
   - `src/channel_loop.zig` 又自己建一套 `ChannelRuntime + SessionManager`
   - `src/daemon.zig` 的 `webchat` 甚至没把 callback 接进去
2. **session state contract 没统一**
   - transcript 只在部分入口里走 `SessionManager`
   - memory autosave/recall 仍然用 `session_id = null`
   - skills 仍然是 live-from-disk prompt asset，不是 session snapshot
3. **部分入口连 runtime 都还没接上**
   - `webchat` 现在还停在 transport 层

所以“最小改造”不应该是：

- 先重做 provider 抽象
- 先新增更多 config key
- 先扩 memory vtable
- 先重写 prompt builder

而应该是：**先统一入口 contract，再把 memory / skills 绑定到这个 contract 上。**

### 15.2 和 `openclaw` 的最小对照：它真正比 `nullclaw` 多的不是 manager 数量，而是统一 contract

这轮重新读 `../openclaw` 之后，我觉得最值得抄的不是它庞大的 TS 代码量，而是它把 session state 收束到一条主线的方式。

`openclaw` 的关键组合是：

1. `src/commands/agent/session.ts`
   - 统一解析 `sessionId / sessionKey / sessionStore / SessionEntry / isNewSession`
2. `src/config/sessions/types.ts`
   - 用 `SessionEntry` 承载跨入口共享的 runtime state
   - 包括 `skillsSnapshot`、model/runtime override、usage、delivery context 等
3. `src/commands/agent.ts`
   - 无论 CLI、gateway 还是其他 agent 入口，都会先做 `resolveSession(...)`
   - 然后才进入真正的 agent run
4. `src/agents/skills/workspace.ts` + `env-overrides.ts`
   - skills snapshot 不只是 prompt 文本
   - 还保存 skill 名称、所需 env 元数据，并在运行时优先消费 snapshot

这和 `nullclaw` 当前状态的差别，不是“有没有 SessionManager”这么简单，而是：

- `openclaw`：先 resolve session，再运行 agent
- `nullclaw`：不同入口各自决定要不要建 agent、要不要建 SessionManager、要不要走 transcript persistence

所以 `nullclaw` 的最小路线也应该模仿这个顺序：

1. 先统一 resolve/build runtime
2. 再往 session state 里塞 memory / skills
3. 最后才谈更高层的能力表面

### 15.3 Phase A：先把所有聊天入口收束到同一个 runtime builder

这是最优先、也是最应该先做的一刀。

当前重复构建 runtime 的位置至少有三处：

- `src/agent/cli.zig`
- `src/gateway.zig`
- `src/channel_loop.zig`

最小改造建议不是“把所有逻辑都搬进 `SessionManager`”，而是**抽一层非常薄的统一 runtime builder**，例如：

- `src/session_runtime.zig`
- 或者把 `src/channel_loop.zig` 里的 `ChannelRuntime` 提升成通用 runtime，不再局限于 channel loop

这一层只做四件事：

1. 从 `Config` 解析 provider / `AgentRegistry`
2. 初始化共享 `tools`
3. 初始化可选 `Memory`
4. 创建 `SessionManager`

也就是说，它的职责应该是：

- 建 runtime 依赖
- 暴露一个共享的 `session_mgr`
- 统一生命周期与释放顺序

而不应该：

- 重新发明 agent 调度
- 重新包装 provider vtable
- 引入新的 session schema

为什么这一步必须最先做：

1. 它直接消掉当前最明显的产品不一致
   - CLI 直接建 `Agent`
   - gateway 走 `SessionManager`
   - daemon 里的 webchat 没接进去
2. 它能让后续 memory / skills 的修复只改一处 runtime 装配点
3. 它不会碰 `Provider` / `Tool` / `Memory` 的 vtable 形状，风险最小

这一阶段落地后，最小接线路径应该是：

- `nullclaw agent -m ... -s ...` -> `runtime.session_mgr.processMessage("cli", session_key, message)`
- REPL -> 同上，只是复用同一个 `session_key`
- TUI -> 不再丢弃 `_session_id`，而是也走同一个 session 入口
- `gateway /webhook` -> 继续走 `SessionManager`，但改成复用统一 builder
- `daemon` 的 supervised channels -> 继续走 `SessionManager`，但也复用统一 builder

这一步完成之后，`nullclaw` 才算真正拥有了“统一 session runtime 的壳”。

### 15.4 Phase B：在统一 runtime 上修 memory contract，而不是重做 memory backend

这一步其实比表面上轻，因为 backend 早就支持 session 了。

真实缺口只有两类：

1. `src/agent/root.zig`
   - autosave user / assistant 时传的是 `null`
2. `src/agent/memory_loader.zig`
   - recall 时也传的是 `null`

所以最小路线不是改 `src/memory/*`，而是**把“runtime session key”从入口传到 turn path**。

这里我反而不建议直接复用 `Agent.session_id`，原因有两个：

1. `Agent.session_id` 现在更像 agent 内部/fork lineage 标识
2. `SessionManager` 使用的 `session_key` 是外部路由身份（例如 `webhook:<token>`、`telegram:<chat>`），语义和内部 session id 不是一回事

更稳的最小改法是：

1. 给 `Agent.turn(...)` 增加一个可选 runtime session key 形参
   - 或者增加一个单独字段，例如 `runtime_session_key`
2. `SessionManager.processMessage(...)` 把它传下去
3. CLI/TUI 统一走 `SessionManager` 后自然也能拿到同样的 key
4. `memory_loader.loadContext(...)` / autosave 调用点改为使用这个 runtime session key

这样做的直接收益是：

- transcript session 与 memory session 开始对齐
- 之前验证出来的 cross-session memory pollution 会直接消失
- “先 autosave 当前消息再把自己搜回来”的 self-echo 行为也可以顺手改顺序解决

这一阶段还应该顺手补一刀：

- `src/tools/root.zig` 的 `memory_store` / `memory_recall` / `memory_forget` 不要再用 `.{}`
  初始化
- 统一 runtime builder 在建 base tools 时就把 `mem_opt` 注进去

这同样不需要改 vtable，也不需要改 tool schema，只是把已有 backend 真正传到 runtime。

### 15.5 Phase C：skills 先做 session snapshot，再谈更复杂的 skill runtime

`nullclaw` 当前 skills 的问题不是“完全不可用”，而是它只存在于 prompt build 阶段：

- `src/agent/prompt.zig` 每次按磁盘实时扫描 skills
- session 没有冻结后的 snapshot
- 所以同一 session 下一次 turn 看到的 skills，取决于磁盘此刻长什么样

`openclaw` 这件事做得更完整：

- session 初建时生成 `skillsSnapshot`
- run-time 优先消费 snapshot prompt
- env override 也基于 snapshot 元数据生效

对 `nullclaw` 来说，最小路线不应该一步冲到 `openclaw` 的完整 shape，而应该分成两小步。

第一小步，先拿到行为上的 session-aware：

1. 在 `Session` 里增加一个 `skills_snapshot` 字段
2. session 初建时扫描当前 workspace/community skills，保存：
   - prompt 文本
   - skill name/version/always/path 之类最小必要元数据
3. 后续 turn 构建 system prompt 时优先使用 snapshot，而不是再去 live scan

这样做的好处是：

- 同一会话内 skills 不再随磁盘实时漂移
- diff 范围只在 `session.zig` + `agent/prompt.zig` 附近

第二小步，才是跨进程持久化：

1. 给 SQLite 增加一张轻量 `session_meta` / `sessions` 表
2. 按 `session_key` 保存 `skills_snapshot_json`
3. `SessionManager.getOrCreate(...)` 在恢复 transcript 时一并恢复 snapshot

为什么我把持久化放第二小步：

- 它是和 `openclaw` 靠齐必须要有的能力
- 但它比“先让同一进程里的 session 稳定”多了一层 schema 迁移与 JSON 存储风险

也就是说，**最小可落地顺序应该先拿 session 内一致性，再拿跨进程一致性。**

### 15.6 Phase D：webchat 的修复要拆成“接线”和“并发”两刀，不能只补 callback

`webchat` 很容易让人误以为只要在 `daemon` 里补一个 callback 就完事，但真实运行已经证明这不够。

它至少有两个独立问题：

1. 没接 runtime
   - `setMessageCallback(...)` 暴露出来了
   - 但 `daemon` 没有注入 callback
2. accept loop 是串行阻塞
   - 一个活跃 WebSocket 就能占住整条 accept 线程

所以最小路线应该写成两刀：

第一刀：先把消息接进统一 runtime

- 在 `daemon` 创建 webchat channel 后注入 callback
- callback 内部直接调用统一 runtime 的 `session_mgr.processMessage("webchat", session_id, content)`
- 收到回复后通过现有 client map 回发 `message` / `token`

第二刀：再把 accept 模型从“单连接阻塞”改成“accept 与 handle 分离”

最小实现不一定要上复杂 reactor，可以先用：

- accept 一个连接
- 为每个连接 spawn 一个处理线程
- accept loop 继续返回监听

只要线程模型和清理顺序控制好，这已经足够把当前“单连接拖死整个 webchat”从产品级 blocker 降掉。

也就是说，webchat 不是 Phase A 之前就能单独修好的点；它应该挂在统一 runtime 之后，因为它的 callback 最终也该落到同一份 `SessionManager`。

### 15.7 推荐实施顺序：一条尽量短、但能持续收敛到 `openclaw` 的路线

把上面几段收束成真正可执行的顺序，我会给出下面这条路线：

1. **先抽统一 runtime builder**
   - 复用 `SessionManager`
   - 让 CLI / REPL / TUI / gateway / daemon channels 不再各自建 runtime
2. **让 CLI `-s` / TUI / REPL 真正走 `SessionManager`**
   - 先把 transcript session 对齐
   - 这是用户最先能感知到的行为改进
3. **把 memory session key 接通**
   - 修 autosave / recall 的 `session_id`
   - 同时把 `memory_*` tools 注入真实 backend
4. **给 session 增加 skills snapshot（先内存内，后持久化）**
   - 先修“同 session 漂移”
   - 再修“跨进程恢复”
5. **最后补 webchat callback + 并发 accept**
   - 让浏览器入口终于接到统一 runtime

这个顺序背后的原则很简单：

- 先修入口一致性
- 再修 session state 一致性
- 最后补还没接上的表面入口

### 15.8 哪些东西现在不要动

如果目标是“最小改造”，有几类东西这轮不应该先碰：

1. 不要先加新的 config flag
   - 当前问题不是“缺可配置性”，而是默认主链路没统一
2. 不要先改 memory vtable
   - session_id 已经在接口里
3. 不要先重做 skills 文件格式
   - 先补 snapshot contract，比换 manifest 形状更重要
4. 不要先重写 `Agent.turn` 的大循环
   - 真正需要改的是 turn 的入参与调用位置，不是整个推理/tool loop 结构
5. 不要把 `webchat` 的修复误写成纯前端问题
   - 它首先是 runtime 接线问题，其次才是并发模型问题

### 15.9 这一轮之后，对后续实现任务的最小拆分建议

如果把后续实现任务继续拆成原子 patch，我会建议按下面的粒度切：

1. 抽共享 `SessionRuntime`/通用 runtime builder，并让 gateway/channel runtime 复用它
2. 让 CLI 单消息/REPL/TUI 改走 `SessionManager`
3. 修 `Agent.turn` 的 memory session key 与 autosave/recall 顺序
4. 给 `tools.allTools(...)` 增加 memory backend 注入
5. 给 `Session` 增加 skills snapshot，并先在进程内生效
6. 给 SQLite 增加 session metadata 持久化 skills snapshot
7. 给 webchat 注入 callback 并拆 accept/handle 并发模型

这条拆法的好处是：

- 每一步都能单独验证
- 每一步都能直接对应前面已经跑实的一个 gap
- 每一步都能在不引入新依赖的前提下，把 `nullclaw` 向 `openclaw` 的统一 session contract 拉近一点

所以这一轮最终要落下来的判断就是：

- `nullclaw` 复刻 `openclaw` 的关键，不是先补更多 feature surface
- 而是先让所有入口共享一条真实的 session runtime
- 在这个前提下，`memory` 和 `skills` 才值得被提升成 session-aware state，而不是继续挂在 prompt 或临时 backend 旁路上

## 16. 再补一刀：`openclaw` 的 `session store + skills snapshot` 持久化 contract，为什么比 `nullclaw` 更完整

前面我已经确认过：`openclaw` 会把 `skills` 当成 session snapshot，而 `nullclaw` 还是每轮 live 扫盘。

这一轮继续往下拆后，差距已经可以更精确地描述为：

- `openclaw` 不只是“有一个 snapshot 概念”
- 而是把它写进 session store，并让 runtime 的 prompt / env / skill loading 三条分支都优先消费这个持久化状态
- `nullclaw` 目前缺的也不只是一个 `skills_snapshot` 字段名，而是整条“保存什么、何时保存、后续谁来消费”的 contract

### 16.1 `openclaw` 的 session store 不是单纯的 transcript 索引，而是 session runtime metadata 的主账本

从 `../openclaw/src/commands/agent/session.ts`、`../openclaw/src/config/sessions/types.ts`、`../openclaw/src/config/sessions/store.ts` 连起来看，`openclaw` 的 session 流程不是“先有 agent，再顺手记一点 session 信息”，而是：

1. 先按 `sessionKey` / `sessionId` 解析会话身份
2. 读取对应 agent store 下的 `sessions.json`
3. 拿到 `SessionEntry`
4. 后续所有运行时恢复都从这个 `SessionEntry` 出发

这里的 `SessionEntry` 不只放 `sessionId` 和时间戳，它还持续承载：

- `sessionFile`
- `skillsSnapshot`
- `systemPromptReport`
- `thinkingLevel` / `verboseLevel`
- `model` / `modelProvider`
- `authProfileOverride`
- `deliveryContext` / `channel` / `thread`

也就是说，`openclaw` 的 session store 本质上是“会话级 runtime state 的持久化索引”，而不是只给 transcript 文件找个指针。

对照 `nullclaw`：

- `src/session.zig` 的 `SessionManager` 目前只把 SQLite `messages` 恢复回 `Agent.history`
- `Session` 结构里没有 `skills_snapshot`、`system_prompt_report`、`session_meta` 一类字段
- 所以它现在恢复的是 transcript，不是完整 runtime state

### 16.2 `skillsSnapshot` 保存的也不只是 prompt 文本，而是可被 runtime 继续消费的技能元数据

`../openclaw/src/config/sessions/types.ts` 里的 `SessionSkillSnapshot` 很关键，它不是一段字符串，而是：

- `prompt`
- `skills[]`
- `skillFilter`
- `resolvedSkills`
- `version`

其中 `skills[]` 里每项至少保留：

- `name`
- `primaryEnv`
- `requiredEnv`

这意味着 `openclaw` 存下来的不是“这轮 prompt 长什么样”，而是“这轮 skills runtime 选择了哪些技能，以及这些技能对应的 env contract 是什么”。

这点从 `../openclaw/src/agents/skills/workspace.ts` 也能看得更清楚：

- `buildWorkspaceSkillSnapshot(...)` 会同时生成 prompt 和 skills 列表
- snapshot 还会保存 `skillFilter` 与 `snapshotVersion`
- `buildWorkspaceSkillSnapshot` 的测试明确验证了 prompt 截断、过滤、嵌套 skills root 限制等行为都会进入 snapshot 结果，而不是临时只在当轮内有效

对照 `nullclaw`：

- `src/agent/prompt.zig` 每次都重新 `listSkillsMerged/listSkills`
- 然后把 `always=true` 直接内嵌，把其余 skill 渲染成 `<available_skills>`
- 这条链路没有任何 session 级结构来记住“当时看到了哪些 skills、用了什么 filter、版本是多少、哪些 env 要求已经声明过”

所以 `nullclaw` 现在丢掉的并不是一段 prompt 缓存，而是整份 skills runtime 选择结果。

### 16.3 更关键的是：`openclaw` 后续运行真的优先消费 snapshot，而不是只是“存着好看”

这一点是这轮最重要的新增判断。

`../openclaw/src/commands/agent.ts` 的真实顺序是：

1. 新 session 或旧 entry 没有 `skillsSnapshot` 时，调用 `buildWorkspaceSkillSnapshot(...)`
2. 立刻把 `skillsSnapshot` 写回 `SessionEntry` 并持久化到 store
3. 后续 run 直接把 `skillsSnapshot` 传进 `runEmbeddedPiAgent(...)`

之后 runtime 至少有三条分支会优先消费这份 snapshot：

1. **Prompt 分支**
   - `resolveSkillsPromptForRun(...)` 优先返回 `skillsSnapshot.prompt`
   - 对应测试 `skills.resolveskillspromptforrun.test.ts` 明确断言 snapshot prompt 优先于重新构建
2. **Env 分支**
   - `applySkillEnvOverridesFromSnapshot(...)` 根据 snapshot 里保留的 `primaryEnv/requiredEnv` 回放 env override
   - `skills.test.ts` 也明确测了“env overrides from snapshots”
3. **Skill loading 分支**
   - `resolveEmbeddedRunSkillEntries(...)` 在 `skillsSnapshot.resolvedSkills` 存在时直接跳过 workspace skill 重新加载
   - `skills-runtime.test.ts` 也直接断言了这一点

这三条分支合起来，才叫真正的 session-aware skills runtime。

对照 `nullclaw`，当前只有：

- “每轮重建 prompt” 这一条
- 且这条链路还是 live filesystem 优先，而不是 session state 优先

所以它和 `openclaw` 的差距不是“少一个缓存层”，而是“没有让 session state 成为 runtime 的事实来源”。

### 16.4 `openclaw` 的持久化 contract 还把 transcript 文件和 session store 绑在了一起，跨进程恢复更完整

这一轮顺手再看 `../openclaw/src/config/sessions/session-file.ts` 与 `transcript.ts`，可以看到它做的是两层持久化：

- `sessions.json` 里存 `SessionEntry`
- `SessionEntry.sessionFile` 指向真正的 transcript 文件

`resolveSessionTranscriptFile(...)` 会在需要时反向把 `sessionFile` 写回 store；也就是说，session store、session file、skills snapshot 三者是互相对齐的。

这和 `nullclaw` 当前的状态有本质区别：

- `messages` 表里有 transcript
- `memories` 表里有 autosave/recall 数据
- 但没有一张“按 `session_key` 持久化 runtime metadata”的主表来把 transcript、skills、memory contract 收到一起

所以 `nullclaw` 现在即使把 `Session` 里先加一个内存态 `skills_snapshot`，也只解决“同进程内不漂移”；跨进程恢复仍然会回到 live scan。

### 16.5 这轮之后，可以把复刻边界再收紧一点：`nullclaw` 真正该补的是 `session_meta contract`

这轮读完后，我会把“复刻 `openclaw` 的 skills session 能力”收敛成下面这个更具体的判断：

1. 第一层不是重做 skills 文件格式
   - `nullclaw` 现有 `skill.json + SKILL.md` 已经足够支撑最小 snapshot
2. 第二层不是先做 watcher
   - watcher/version 只是 snapshot 的更新机制，不是 contract 本身
3. 真正要先补的是一份 session 级 metadata contract
   - 至少能按 `session_key` 持久化 `skills_snapshot`
   - 最好顺手预留 `system_prompt_report` 一类字段
4. 只有这层补上之后，`prompt`、`memory`、`tools`、`webchat` 等入口才能共享同一份 runtime 事实源

所以这一轮新增的最终结论是：

- `openclaw` 比 `nullclaw` 更完整的地方，不只是“skills 比较高级”
- 而是它已经把 `skills` 变成 session store 里的持久化 runtime state
- `nullclaw` 下一步若真要向它收敛，最小正确动作不是继续增强 `prompt.zig`
- 而是补出一层轻量但真实存在的 `session_meta / skills_snapshot` contract

## 17. 再把 `memory` 这条线收紧一点：`openclaw` 的 memory 真正是 session runtime contract，`nullclaw` 目前还是 split-session

前面第 2、12、13、15、16 节已经分别讲了：

- `openclaw` 的 memory manager / tool path 很完整
- `nullclaw` 的真实运行里已经暴露出 cross-session memory pollution
- `nullclaw` 的 session runtime 和 `skills snapshot` contract 仍未统一

这一轮我只补一件更具体的事：`openclaw` 到底是怎么把 memory 绑到 session runtime 上的，以及这条 contract 对照 `nullclaw` 目前到底缺了哪一层。

### 17.1 `openclaw` 的 memory tool 从一开始就不是“全局 backend 工具”，而是带着 `agentSessionKey` 创建的

`../openclaw/src/agents/tools/memory-tool.ts` 的接线顺序非常明确：

1. `createMemorySearchTool(...)` / `createMemoryGetTool(...)` 接收 `agentSessionKey`
2. `resolveMemoryToolContext(...)` 先用这个 key 调 `resolveSessionAgentId(...)`
3. 然后再决定当前 agent 是否启用了 memory search
4. 真正执行时，`memory.manager.search(query, { ..., sessionKey: options.agentSessionKey })`

这说明在 `openclaw` 里：

- memory tool 的作用域不是“某个全局 memory backend”
- 而是“某个 agent 在某个 session 里的 memory 视图”

连 tool description 都把这个 contract 写死了：

- `memory_search` 默认面向 `MEMORY.md + memory/*.md`
- 并且可选纳入 `session transcripts`
- 当 embeddings/provider 挂掉时，返回的不是模糊报错，而是带 `disabled/unavailable/error/warning/action` 的结构化结果

`memory-tool.test-helpers.ts` 也进一步说明这不是旁路能力：测试 helper 创建 tool 时直接透传 `agentSessionKey`，说明 tool API 本身就把 session 视为一等输入。

### 17.2 `openclaw` 的 memory manager 不只是“查询时带 sessionKey”，而是直接订阅 session transcript 更新

这一点比我前几轮的判断还更重要。

`../openclaw/src/memory/manager.ts` 在 `MemoryIndexManager` 构造阶段就会：

- `ensureWatcher()`
- `ensureSessionListener()`
- `ensureIntervalSync()`

而真正的 session 接线在 `../openclaw/src/memory/manager-sync-ops.ts`：

- `ensureSessionListener()` 通过 `onSessionTranscriptUpdate(...)` 订阅 session transcript 变更
- 收到 update 后先 `scheduleSessionDirty(sessionFile)`
- 达到阈值后把对应 transcript 记进 `sessionsDirtyFiles`
- 后续 `sync(...)` / `syncSessionFiles(...)` 只重建脏掉的 session transcript，而不是每次全量扫

这意味着 `openclaw` 的 memory session contract 至少有四层：

1. tool creation 带 `agentSessionKey`
2. search 调用带 `sessionKey`
3. transcript append 会发 session update event
4. memory index manager 会按脏 session file 做增量同步

也就是说，session transcript 不是 memory 事后的“数据源之一”，而是 runtime 中被主动监听和增量消费的对象。

### 17.3 相关测试锁死的也不是“能搜到东西”，而是 session transcript 如何进入 memory runtime

这一轮读 `../openclaw/src/memory/index.test.ts` 后，这条 contract 又更具体了一些。

测试已经明确覆盖：

- `sources: ["sessions"] + experimental.sessionMemory = true` 时，session transcripts 会真的进入 source counts
- `targets explicit session files during post-compaction sync` 时，只会重建指定的 transcript 文件，其他 dirty session file 会继续留在 `sessionsDirtyFiles`

这类测试在验证的不是“memory backend 可用”，而是：

- session transcript 是可单独追踪的 memory source
- runtime 可以按 session file 做 targeted sync
- compaction / transcript 变动和 memory indexing 是接在一起的

这比 `nullclaw` 当前的状态强很多，因为 `nullclaw` 现在虽然也有：

- `messages` 表
- `memories` 表
- `SessionManager`

但这三者之间还没有形成统一的 session-aware memory runtime。

### 17.4 再回头看 `nullclaw`，它缺的不是 backend，而是同一条 session key 没有贯穿 transcript / autosave / recall / tools

这一点在代码层面对照非常干净。

`nullclaw` 这边已经有不少看起来“像是快完成”的部件：

- `src/session.zig`
  - `SessionManager.getOrCreate(...)` 会按 `session_key` 复用 `Agent`
  - `processMessage(...)` 会把 user/assistant transcript 落到 SQLite `messages`
- `src/memory/root.zig`
  - vtable 原生支持 `session_id`
- `src/memory/sqlite.zig`
  - `store/recall/list` 都真正实现了 `session_id` 过滤

但真正进 turn path 后，session contract 立刻断掉：

1. `src/agent/root.zig`
   - autosave user 时 `mem.store(..., null)`
   - autosave assistant 时 `mem.store(..., null)`
2. `src/agent/memory_loader.zig`
   - `mem.recall(..., null)`
3. `src/tools/root.zig`
   - `memory_store` / `memory_recall` / `memory_forget` 仍然用 `.{}`
   - 连 backend 都没有注进去

更微妙的一点是，`src/agent/root.zig` 虽然自己也有 `session_id` / `parent_session_id` 字段，但这套字段目前主要服务于 CLI 展示和 fork tree；`SessionManager` 并没有把它变成 transcript/memory/tools 共用的 runtime key。

所以把这轮代码阅读和第 12/13 节的真实运行证据合在一起后，结论会更精确：

- `nullclaw` 不是完全没有 session-aware memory 能力
- 而是只有 transcript persistence 真正吃到了 `session_key`
- autosave / recall / memory tools 仍然在 session 外运行
- 因此形成了一个很别扭的 split-session runtime：
  - transcript 是按 session 隔离的
  - memory 却还在跨 session 混流

### 17.5 `openclaw` 比 `nullclaw` 多出来的关键，不只是更多 memory 功能，而是“一份 session key 贯穿到底”

如果把两边都压缩成最小抽象，我现在会这么描述：

`openclaw` 的 memory contract：

1. 有统一的 `agentSessionKey`
2. tool、prompt 规范、search manager、session transcript event、incremental sync 都围着这一个 key 转
3. backend fallback（QMD -> builtin）也不打破这条 contract

`nullclaw` 的当前状态：

1. 有 `session_key`
2. 但只在 `SessionManager/messages` 这一半链路里生效
3. 进入 `Agent.turn()` 后，memory contract 退化成 `session_id = null`
4. tools 甚至还没拿到 backend

所以这轮之后，`memory` 方向的复刻优先级也可以收得更窄一些：

1. 不是先扩新的 memory backend
2. 不是先做更复杂的 recall ranking
3. 而是先让 **同一个 runtime session key** 同时进入：
   - transcript persistence
   - autosave
   - recall enrichment
   - `memory_*` tools

只有这一步成立之后，`nullclaw` 的 memory 才会从“后端能力存在，但 runtime contract 是裂开的”，收敛到接近 `openclaw` 的 session-aware memory runtime。

## 18. 再补一个关键缺口：`openclaw` 的 `systemPromptReport + session runtime metadata` 已经是事实来源，`nullclaw` 还停在“一次性拼 prompt”

前几节已经把 `skillsSnapshot` 和 `memory session key` 拆开了，但如果继续顺着真实代码往下看，会发现 `openclaw` 还有一层经常被低估的 contract：

- session entry 里不仅有 transcript 索引
- 也不仅有 `skillsSnapshot`
- 它还持续保存并回用 `systemPromptReport` 与一整组 runtime metadata

而 `nullclaw` 当前的 prompt 生命周期，基本还是：

1. `Agent.turn()` 首轮即时生成 system prompt
2. 把结果塞进当前 `Agent.history`
3. 之后只在这个进程内复用
4. 进程外没有 prompt provenance，也没有 session 级 prompt/report 元数据

这会让前面几轮看到的差距更完整一些：`nullclaw` 缺的不是单个 “skills snapshot feature”，而是一整层 session metadata contract。

### 18.1 `openclaw` 的 session entry 里，`systemPromptReport` 不是附属调试字段，而是 runtime state 的一部分

`../openclaw/src/config/sessions/types.ts` 里的 `SessionEntry` 本身就已经说明了设计方向。

除了前面已经提过的 `skillsSnapshot`，同一个 entry 里还放了：

- `modelProvider` / `model`
- `contextTokens`
- `fallbackNotice*`
- `cliSessionIds`
- channel / delivery / thread 相关元数据
- `skillsSnapshot`
- `systemPromptReport`
- `acp`

而 `SessionSystemPromptReport` 也不是一句“上次 prompt 多大”这么简单；它具体包含：

- `source` / `generatedAt`
- `sessionId` / `sessionKey`
- `provider` / `model`
- `workspaceDir`
- bootstrap 限额与 truncation 元数据
- sandbox 状态
- `systemPrompt` 的字符拆分
- 注入了哪些 workspace 文件、各自是否截断
- `skills` prompt 的字符占用与 entry 列表
- `tools` 列表与 schema 的字符占用

这说明在 `openclaw` 里，session store 保存的不是“运行后的附带统计”，而是 **一份可继续被 runtime、恢复逻辑、诊断命令消费的 prompt provenance**。

### 18.2 更关键的是：`openclaw` 的运行路径真的会回读并更新这份 report

这不是类型层面的“看起来支持”，真实调用链已经把它接起来了。

第一，run 前就会消费旧 report。

`../openclaw/src/commands/agent.ts` 在真正发起运行前，会先从 `params.sessionEntry?.systemPromptReport` 里取出 bootstrap warning 的 signature 历史，再把它传进这次 run。也就是说，上一次 prompt 截断/告警的状态会进入下一次运行，而不是每轮从零开始。

第二，run 中会生成新的 report。

`../openclaw/src/agents/pi-embedded-runner/run/attempt.ts` 在构建 embedded system prompt 后，会立刻调用 `buildSystemPromptReport(...)`，把这次真实运行使用的：

- provider / model
- workspace
- bootstrap 限额
- sandbox runtime
- injected files
- `skillsPrompt`
- tools

全部汇总成一份 `systemPromptReport`。

第三，run 后会把最新 report 写回 session store。

`../openclaw/src/commands/agent/session-store.ts` 的 `updateSessionStoreAfterAgentRun(...)` 会把 `result.meta.systemPromptReport` 合并进 store；`session-store.test.ts` 还专门断言了 `warningSignaturesSeen` 会被持久化，供后续 warning dedupe 使用。

第四，诊断路径优先消费已有 report，而不是总是重新估算。

`../openclaw/src/auto-reply/reply/commands-context-report.ts` 明确写了：如果 session entry 里已有 `source === "run"` 的 `systemPromptReport`，就直接返回它；只有没有真实 run report 时，才退回到 `estimate` 路径重新估算。

所以这里真正成立的 contract 是：

- run 产生 report
- session store 持久化 report
- 下一轮 run 和诊断命令继续消费 report

它已经是 runtime 的事实来源之一，而不是“开发者调试时顺便看看”。

### 18.3 对照 `nullclaw`，现在的 prompt contract 仍然是 per-`Agent` 的内存态

`nullclaw` 这边的 prompt 构建方式明显还停在更早的阶段。

`src/agent/root.zig` 里，`Agent.turn()` 在 `!self.has_system_prompt` 时调用 `prompt.buildSystemPrompt(...)`，然后再追加 `dispatcher.buildToolInstructions(...)`，最后把合成后的 system prompt 直接塞进 `history`。这个过程有几个很重要的性质：

1. 它只在当前 `Agent` 实例的首轮发生
2. prompt 产物只存在于这个 `Agent.history`
3. 没有独立的 report 结构被返回或持久化
4. 也没有把 prompt provenance 写回 `SessionManager`

`src/agent/prompt.zig` 的输入也很有限，只有：

- `workspace_dir`
- `model_name`
- `tools`

然后它会 live 读取 `AGENTS.md`，再即时调用 `listSkillsMerged(...)` / `listSkills(...)` 去扫 skills 并拼 prompt。也就是说，skills 和 bootstrap 文件的状态来源仍然是 **当前文件系统现场**，而不是某个 session 已冻结的事实快照。

`src/session.zig` 的 `Session` 结构也印证了这一点。它只保存：

- `agent`
- `agent_id`
- `created_at` / `last_active`
- `session_key`
- `turn_count`
- `owned_tools`

新建 session 时会从 SQLite `messages` 表回放 transcript，但没有任何：

- `skills_snapshot`
- `system_prompt_report`
- runtime model/provider metadata
- prompt truncation warning state

再看入口路径，这个缺口会更明显：

- `src/agent/cli.zig` 的单消息模式仍然直接 `Agent.fromConfig(...)`
- REPL 也是直接建 `Agent`
- `runTuiMode(..., _session_id)` 甚至直接丢弃 session 参数

所以 `nullclaw` 当前真正被持久化和恢复的，仍然主要只有 transcript 本身，而不是“这段 transcript 当时跑在什么 prompt/runtime state 上”。

### 18.4 这说明差距其实要拆成两层：入口接线问题之外，还有 `session metadata contract` 缺席

到这一步后，我觉得可以把前面几轮的结论再压缩得更精确一些。

第一层缺口是入口接线：

- CLI / REPL / TUI / webchat 没有统一走 `SessionManager`
- 所以很多入口连 transcript session runtime 都没完整接上

第二层缺口是 session metadata contract：

- 即使像 gateway 这样已经接入 `SessionManager`
- 当前也只是把 transcript 落进 `messages`
- prompt provenance 仍然不会被写成 session state

这两层不能混在一起说。

如果只修第一层，把所有入口都接到 `SessionManager`，`nullclaw` 会得到：

- 同进程 session 复用
- transcript 持久化更统一

但依然得不到：

- 跨进程稳定的 skills/prompt 事实来源
- prompt truncation / warning dedupe 状态
- “这次 run 究竟注入了哪些 bootstrap/skills/tools” 的可回读记录

换句话说，前几轮已经证明 `nullclaw` 在 transcript 这一半链路上“有 session”；而这一轮补出来的是：**在 prompt provenance 这一半链路上，它几乎还没有 session。**

### 18.5 如果要按最小代价向 `openclaw` 靠拢，下一步该补的是轻量 `session_meta`，而不是整套重 UI

这并不意味着 `nullclaw` 必须照搬 `openclaw` 整个 `sessions.json` 体系。

按当前 Zig 架构和已有 SQLite 路线，最小复刻边界其实已经比较清楚了：

1. 先继续沿第 15 节的路线，把 CLI/TUI/webchat/gateway 统一收束到同一个 session runtime
2. 在此基础上，为 `SessionManager` 增加一份轻量 `session_meta` 持久化
3. 这份 metadata 最少应覆盖：
   - runtime `session_key`
   - model/provider
   - `skills_snapshot`
   - `system_prompt_report`
   - bootstrap warning signatures / truncation 状态
4. run 首轮构建 prompt 时先尝试读取 snapshot/report
5. run 完成后再把最新 report 写回

而哪些东西现在不必急着照搬，也可以明确写出来：

- 不必先复刻 `openclaw` 的完整浏览器诊断 UI
- 不必先做完整 channel/delivery metadata 全覆盖
- 也不必为了这一步重写 prompt builder 或 tool abstraction

因为 `nullclaw` 现阶段最关键的问题，不是“少一个显示 prompt breakdown 的命令”，而是：

- runtime 还没有把 prompt provenance 视为 session state
- skills snapshot 和 prompt report 也还没有成为跨进程恢复的事实来源

所以这轮之后，我会把最小复刻路线再往前推一步：

- 第 15 节解决“所有入口都走同一个 session runtime”
- 第 16 节解决“skills 先变成 session-scoped snapshot”
- 第 17 节解决“memory 真正吃到同一条 session key”
- 而这一节补上的，则是第四块：**prompt/runtime metadata 也要进入 session contract**

只有这四块都成立，`nullclaw` 才不只是“有 session 的 transcript + 有 memory backend + 会扫 skills”，而会真正开始接近 `openclaw` 那种以 session 为事实来源的 agent runtime。

## 19. `nullclaw` 轻量 `session_meta` 的最小持久化边界

前面几节已经把差距逐步拆到了一个很具体的问题：`nullclaw` 不是完全没有持久化，而是 **只持久化了 transcript 和部分 memory，却没有持久化 session runtime metadata**。这一节要回答的不是“大而全 session store 怎么设计”，而是更窄的问题：

- 在不照搬 `openclaw` 整套 `sessions.json` 的前提下
- `nullclaw` 最小应该把哪些 session 级事实写下来
- 写到哪里最合适
- 读写顺序应怎样安排

### 19.1 现有 SQLite 其实已经给出了最小落点

`nullclaw` 现在的持久化表面有三个层次：

1. `src/session.zig` 的 `SessionManager.getOrCreate(...)` / `processMessage(...)` 已经把 session transcript 接到 SQLite：
   - 新建 session 时调用 `sqlite_mem.loadMessages(session_key)`
   - turn 完成后调用 `sqlite_mem.saveMessage(session_key, "user", ...)` / `saveMessage(..., "assistant", ...)`
2. `src/memory/root.zig` 的 memory vtable 早就支持 `session_id`
3. `src/memory/sqlite.zig` 的 schema 里其实已经创建了三张和 session 相关的表：
   - `messages`
   - `sessions`
   - `kv`

真正的问题在于：当前 runtime 只实际使用了 `messages`。

从代码搜索可以看到，`src/session.zig` 与 `src/agent/root.zig` 真正读写的是：

- `loadMessages`
- `saveMessage`
- `clearMessages`

而 `src/memory/sqlite.zig` 里虽然早就建了 `sessions` 表：

```sql
CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  provider TEXT,
  model TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now'))
);
```

但仓库里目前没有任何 runtime 路径真的把它当成 session metadata store 来用。

这意味着：**最小改造并不需要重新发明一个持久化载体，真正缺的是把现有 `sessions` 表从“空壳 legacy 表”升级成 session runtime metadata 的事实来源。**

### 19.2 为什么这里不该照搬 `openclaw` 的 `sessions.json`

`openclaw` 走文件化 session store 是合理的，因为它的 transcript、session metadata、delivery metadata、缓存、atomic write/lock 机制，本来就围绕 `src/config/sessions/store.ts` 那套 JSON store 组织。

但 `nullclaw` 的底座不同：

- transcript 已经在 `memory.db` 的 `messages` 表里
- memory 也已经在同一个 SQLite 数据库里
- SQLite 已经启用 WAL
- `sessions` 表也已经存在

如果这一步还额外引入一份 `sessions.json`，就会马上制造出两套事实来源：

- transcript 在 SQLite
- session metadata 在 JSON

这样反而会把 `openclaw` 为文件 store 付出的锁、缓存、归并复杂度重新引进来，而 `nullclaw` 现有架构并不需要它。

所以从“最小持久化边界”看，我认为这里最合理的落点是：

- 不新增独立 `sessions.json`
- 不新增新的 config key
- 优先复用 `memory.db` 里的 `sessions` 表

### 19.3 最小 schema：把 `sessions` 表升级成轻量 `session_meta`

如果按最小路线走，我认为 `sessions` 表只需要扩成下面这个级别就够用了：

```sql
sessions (
  id TEXT PRIMARY KEY,                -- runtime session_key
  provider TEXT,                      -- 运行时实际 provider
  model TEXT,                         -- 运行时实际 model
  skills_snapshot_json TEXT,          -- 轻量 skills snapshot
  system_prompt_report_json TEXT,     -- 轻量 prompt provenance/report
  created_at TEXT DEFAULT datetime('now'),
  updated_at TEXT DEFAULT datetime('now')
)
```

这里刻意没有把它做成一个无限泛化的 `meta_json` 大包，也没有再加第二张 `session_meta` 表，原因很简单：

- `provider/model` 本来就在现有表里
- 当前最缺的 runtime 事实只有两类：
  - `skills_snapshot`
  - `system_prompt_report`
- 用显式列可以把 contract 说清楚，读写路径也更直接

也就是说，`nullclaw` 的轻量 `session_meta` 第一版不需要承接 `openclaw` 那些更重的字段，比如：

- delivery/channel metadata
- CLI provider session ids
- auth override / queue mode / TTS 等运行偏好

这一轮的目标只是先把 `agent + memory + skills` 复刻链路里的 session metadata 补齐。

### 19.4 `skills_snapshot_json` 最小该存什么

`nullclaw` 当前 skills 是 `src/agent/prompt.zig` 里 live 扫盘并即时渲染出来的，而 `src/skills.zig` 本身已经把 skill 结构拆得很清楚了：

- `name`
- `always`
- `available`
- `missing_deps`
- `path`
- `requires_bins`
- `requires_env`
- `instructions`

但“最小 snapshot”不应该把所有东西都原样复制进去。为了兼顾体积和 runtime 用途，我认为第一版只需要：

```json
{
  "prompt": "<渲染后的 skills section>",
  "skills": [
    {
      "name": "commit",
      "path": "/abs/.../skills/commit",
      "always": true,
      "available": true,
      "missing_deps": "",
      "requires_bins": ["git"],
      "requires_env": []
    }
  ],
  "generated_at": "2026-03-17T00:00:00Z"
}
```

这里最重要的字段其实是 `prompt`，因为 `nullclaw` 当前真正消费 skills 的地方不是一个独立 skill runtime，而是 system prompt 注入。

为什么这个边界够“最小”：

1. `prompt` 已经能冻结本 session 当时看到的 skills prompt，先解决“删掉 skill 后下次 run prompt 立即漂移”的核心问题
2. `skills[]` 只保留足够轻的结构化描述，方便后续调试、展示和逐步补 env/runtime contract
3. 不必把 `always=false` skill 的完整 `SKILL.md` 再复制一份，因为当前模型本来也只是通过 XML summary + `read_file` 间接消费它

换句话说，第一版 snapshot 的目标不是做“完整离线技能镜像”，而是先把 **本轮 prompt 真正吃到的 skills state** 固化下来。

### 19.5 `system_prompt_report_json` 最小该存什么

`nullclaw` 这里不需要一上来就照搬 `openclaw` 那么完整的 `systemPromptReport`。原因是它当前 prompt builder 远没有那么复杂：

- identity file 目前基本就是 `AGENTS.md`
- tools section 只是把 tool 名称和描述列出来
- skills 是一段 prompt section
- 再加 workspace / datetime / runtime

所以第一版 report 只要覆盖能真正支撑 provenance 和后续 warning dedupe 的字段即可，例如：

```json
{
  "generated_at": "2026-03-17T00:00:00Z",
  "workspace_dir": "/abs/workspace",
  "bootstrap_files": [
    {
      "name": "AGENTS.md",
      "missing": false,
      "chars": 18234,
      "truncated": false
    }
  ],
  "skills_prompt_chars": 2410,
  "tool_instructions_chars": 1632,
  "tools_count": 18,
  "warning_signatures_seen": []
}
```

这里我刻意没有要求把整个 system prompt 文本本身持久化，因为那会显著放大体积，而且当前最直接的缺口其实是：

- 本 session 当时用了哪些 bootstrap 输入
- skills prompt 有多大
- 有没有 truncation/warning 状态

如果后续证明 `AGENTS.md` 漂移也必须被冻结，再在下一阶段加 `bootstrap_snapshot_json` 或 `system_prompt_text` 都来得及；但它不属于“轻量 `session_meta` 第一刀”的最小边界。

### 19.6 最小读写接线顺序

按当前代码结构，我认为最小接线顺序应该是下面这样：

1. 统一 runtime 入口
   - 先继续第 15 节的路线，让 CLI/TUI/webchat/gateway 都走同一套 `SessionManager`
   - 否则 `session_meta` 就只会在 gateway 生效

2. `SessionManager.getOrCreate(...)` 同时读取 transcript + `session_meta`
   - transcript 仍走 `loadMessages(session_key)`
   - metadata 新增 `loadSessionMeta(session_key)`
   - 把结果挂到 `Session` 自身，而不是直接散落到各入口

3. 首轮 prompt 构建先优先消费 snapshot
   - 如果 `skills_snapshot_json.prompt` 存在，就优先用它替代 `prompt.zig` 里的 live skills scan
   - 如果没有，再回退到现有 `listSkillsMerged(...)` / `listSkills(...)`

4. 首轮 run 完成后写回最新 metadata
   - 写回 `provider/model`
   - 写回本轮生成的 `skills_snapshot_json`
   - 写回最新 `system_prompt_report_json`

5. `/new` 或等价 session reset 时同步清理
   - 当前 `src/session.zig` 已经会 `clearMessages(session_key)` 和 `clearAutoSaved()`
   - 最小闭环里应再补一条：清空或删除该 session 的 metadata row

这个顺序有一个很重要的含义：**`session_meta` 的事实来源应该挂在 `SessionManager` 上，而不是分散到 `Agent.turn()`、CLI 参数解析、或 prompt builder 的局部状态里。**

### 19.7 哪些东西现在明确“不需要持久化”

如果这一节不把“不需要做什么”写清楚，后面实现时很容易又把边界做大。

我认为当前最小路线里，不需要持久化这些东西：

- 不需要复制 transcript 到 `session_meta`
- 不需要把整段 system prompt 文本先落库
- 不需要持久化 tool results / steering queue / follow-up queue
- 不需要补一整套 `openclaw` 风格的 delivery/channel/runtime preference 字段
- 不需要改 memory vtable
- 不需要重做 tool vtable
- 不需要为了这一步引入新的独立 session store 文件

真正必须先补齐的只有：

- `session_key -> skills snapshot`
- `session_key -> prompt provenance/report`
- `session_key -> runtime provider/model`

### 19.8 这一刀解决什么，不解决什么

如果按上面的边界做，`nullclaw` 会立刻得到两类实际收益：

1. skills 不再完全由“当前磁盘现场”决定
2. prompt provenance 第一次进入 session contract，可跨进程恢复和诊断

但它仍然不会自动解决所有问题。比如：

- `Agent.turn()` 的 autosave / recall / memory tools 仍要继续按第 17 节把同一条 session key 传到底
- `AGENTS.md` 的精确冻结仍不是第一版 `session_meta` 的目标
- CLI/TUI 如果还不走 `SessionManager`，这些 metadata 也不会自然生效

所以这一节给出的其实不是“大一统最终 schema”，而是一条更现实的最小边界：

- 用现有 SQLite `sessions` 表承接轻量 `session_meta`
- 先持久化 `skills_snapshot + system_prompt_report + provider/model`
- 让它成为 `SessionManager` 的一部分

这比直接复刻 `openclaw` 的完整 session store 小很多，但已经足够把 `nullclaw` 从“只有 transcript 的 session”推进到“开始有 runtime metadata 的 session”。

## 20. 把 `session_meta` 真正落进代码时，最小实现 seam 应该怎么拆

第 19 节回答的是“该存什么”；这一节要继续回答“如果现在真的动 Zig 代码，最小该改哪些 seam，顺序怎么拆，测试怎么锁”。

我这轮重新回读了 `src/session.zig`、`src/agent/root.zig`、`src/agent/prompt.zig`、`src/agent/registry.zig`、`src/memory/sqlite.zig` 与现有测试后，结论比上一轮更具体了一点：**最小实现不能只靠给 SQLite 加两列，还必须补一条 `SessionManager -> Agent first-turn prompt -> sqlite` 的窄接缝。**

### 20.1 先看现有代码里真正卡住的三个点

当前 live path 有三个非常具体的约束：

1. `src/session.zig` 的 `SessionManager.getOrCreate(...)` 只恢复 transcript
   - 它只会调用 `sqlite_mem.loadMessages(session_key)`
   - 没有任何 `loadSessionMeta(...)`
   - `Session` 结构也没有 metadata 字段

2. `src/agent/root.zig` 的 `Agent.turn()` 把首轮 prompt 构建完全包在内部
   - `!self.has_system_prompt` 时直接调用 `prompt.buildSystemPrompt(...)`
   - 然后马上拼 `dispatcher.buildToolInstructions(...)`
   - 最后直接 append 到 `history`
   - 外层拿不到“这次 prompt 到底用了什么 skills state / report”

3. 仓库里虽然已经有 `AgentFactory.system_prompt_override`
   - 但 `src/agent/registry.zig` 的 `createAgent(...)` 目前并没有把它写进 `Agent`
   - 所以它现在是个“字段存在、live path 不消费”的死 seam
   - 更重要的是，它的语义是 factory 级，而我们缺的是 session 级 snapshot seam

这三个点合在一起，意味着最小实现不能走“只给 `sessions` 表加列，再期待现有代码自然消费”的路线。

### 20.2 SQLite seam：只负责 row/blob，不负责 prompt 逻辑

这一层最小应该只做存取，不做 prompt 解析或技能计算。

我认为 `src/memory/sqlite.zig` 里应新增一组非常窄的 API：

```zig
pub const SessionMetaRow = struct {
    provider: ?[]const u8 = null,
    model: ?[]const u8 = null,
    skills_snapshot_json: ?[]const u8 = null,
    system_prompt_report_json: ?[]const u8 = null,
};

pub fn loadSessionMeta(self: *Self, allocator: Allocator, session_id: []const u8) !?SessionMetaRow
pub fn saveSessionMeta(self: *Self, session_id: []const u8, row: SessionMetaRow) !void
pub fn clearSessionMeta(self: *Self, session_id: []const u8) !void
```

为什么这一层只做 row/blob：

- `sqlite.zig` 现在的职责一直是 storage adapter，而不是 prompt/runtime policy
- `skills_snapshot_json.prompt` 的语义属于 prompt 层，不属于存储层
- 把 JSON 解析塞进 `sqlite.zig` 会把 schema 演化和 runtime 语义耦死

所以最小 SQLite seam 只需要：

1. 给 `sessions` 表补 migration
   - `skills_snapshot_json TEXT`
   - `system_prompt_report_json TEXT`

2. 做 upsert / load / clear

3. 为现有老库提供幂等 migration helper
   - 路径上更像今天的 `migrateSessionId()`
   - 而不是改出一套新的 session store

### 20.3 `SessionManager` seam：`Session.meta` 必须成为内存态事实来源

SQLite row 够了，但单靠 row 不会自动变成 runtime contract。真正要把 contract 立起来，`src/session.zig` 里至少还需要一个内存态承载物。

我更倾向于最小加一个 `SessionMeta`：

```zig
pub const SessionMeta = struct {
    provider: ?[]const u8 = null,
    model: ?[]const u8 = null,
    skills_snapshot_json: ?[]const u8 = null,
    skills_prompt_override: ?[]const u8 = null,
    system_prompt_report_json: ?[]const u8 = null,

    pub fn deinit(self: *SessionMeta, allocator: Allocator) void { ... }
};
```

然后让 `Session` 增加：

```zig
meta: SessionMeta = .{},
```

这里故意把 `skills_snapshot_json` 和 `skills_prompt_override` 分开，是因为：

- 持久化时要写回原始 JSON blob
- runtime 首轮 prompt 只需要一段已经抽出来的 `prompt` 文本
- 这一层先把 JSON 中的 `"prompt"` 抽出来缓存，后续不必每轮再 parse

于是 `SessionManager` 的最小读写顺序可以变成：

1. `getOrCreate(...)`
   - 创建 `Agent`
   - `loadMessages(...)`
   - `loadSessionMeta(...)`
   - 把 row 转成 `session.meta`

2. `processMessage(...)`
   - turn 前把 `session.meta.skills_prompt_override` 交给 agent
   - turn 后如果生成了新的 prompt artifacts，再写回 `saveSessionMeta(...)`

3. `/new`
   - 现在只会 `clearMessages(session_key)` + `clearAutoSaved()`
   - 最小闭环必须再补：
     - `clearSessionMeta(session_key)`
     - 清掉当前 `session.meta`

最后这点尤其重要。否则即便 SQLite row 被删掉，同进程内这个 `Session` 仍可能继续拿旧 snapshot 构建下一轮 prompt。

### 20.4 prompt seam：应该覆盖“skills section”，而不是整个 system prompt

回读 `src/agent/prompt.zig` 后，我觉得最小可行 seam 不是 `system_prompt_override`，而是 **`skills_prompt_override`**。

原因很直接：

- 第 19 节已经收敛过，第一版真正需要冻结的是 skills state，不是整段 system prompt
- `AGENTS.md`、tools、workspace、datetime、runtime 这些部分当前仍然可以 live 生成
- 如果直接覆盖整段 system prompt，会把日期、workspace、甚至后续 report 生成一起冻结，副作用太大

所以 prompt 层最小更像是把现有 `buildSystemPrompt(...)` 拆成：

```zig
pub const PromptContext = struct {
    workspace_dir: []const u8,
    model_name: []const u8,
    tools: []const Tool,
    skills_prompt_override: ?[]const u8 = null,
};

pub const PromptArtifacts = struct {
    text: []const u8,
    skills_snapshot_json: ?[]const u8,
    system_prompt_report_json: ?[]const u8,
};

pub fn buildSystemPromptArtifacts(
    allocator: Allocator,
    ctx: PromptContext,
) !PromptArtifacts
```

其中最小拆分可以是：

1. `appendSkillsSection(...)` 保留现有 live path
2. 新增一个“skills section artifacts builder”
   - 没 override 时，现算 skills section + 生成 snapshot JSON
   - 有 override 时，直接把 override 拼进 prompt，同时 report 标记 `source = "snapshot"`
3. `buildSystemPrompt(...)` 自己退化成一个 wrapper
   - 内部调用 `buildSystemPromptArtifacts(...)`
   - 只返回 `artifacts.text`

这样做的好处是：

- 旧调用点还能继续编译
- 新 session 路径可以多拿到 snapshot/report
- 不需要一口气把 prompt builder 改成巨大的状态机

### 20.5 `Agent` seam：需要一个极窄的“session prompt handoff”接口

最麻烦的一点在于：system prompt 现在是在 `Agent.turn()` 内部构建的。

这意味着即使 `SessionManager` 已经把 `session.meta` 读出来了，如果 `Agent` 本身没有一个窄接口去接收 override、吐出 artifacts，外层还是没法把 metadata 接成闭环。

因此我认为 `src/agent/root.zig` 最小还需要补一条很窄的 handoff seam，例如：

```zig
pub fn setSkillsPromptOverride(self: *Agent, override: ?[]const u8) !void
pub fn takePendingPromptArtifacts(self: *Agent) ?prompt.PromptArtifacts
```

语义可以非常小：

1. `SessionManager.processMessage(...)` 在 `turn()` 前调用 `setSkillsPromptOverride(...)`
2. `Agent.turn()` 首轮构建 prompt 时改走 `buildSystemPromptArtifacts(...)`
3. `Agent` 把首轮实际生成的 artifacts 暂存起来
4. `SessionManager.processMessage(...)` 在 turn 成功后调用 `takePendingPromptArtifacts()`
5. 如果拿到了，就 `saveSessionMeta(...)`

我之所以更偏向这条 seam，而不是把 prompt 构建整个挪出 `Agent.turn()`，是因为：

- 这轮目标只是补最小 metadata contract，不是重写 `Agent.turn()`
- prompt 构建、tool instructions 拼接、history append 现在已经深嵌在 `Agent.turn()`
- 强行把首轮 prompt 外提会把 diff 放大到 session/prompt/agent 三层一起重排

所以更现实的最小路线是：**保留 prompt 构建发生在 `Agent.turn()`，但给 `SessionManager` 一条可控的前后 handoff seam。**

### 20.6 建议的实现顺序与测试顺序

如果后面真的要把这件事落代码，我建议顺序不要按“从外到内”乱改，而是按下面四步拆：

1. 先落 SQLite seam
   - `migrateSessionMetaColumns`
   - `load/save/clearSessionMeta`
   - 测试：round-trip、upsert、clear 不影响 `messages`

2. 再落 prompt artifacts seam
   - `buildSystemPromptArtifacts(...)`
   - `skills_prompt_override`
   - 测试：有 override 时不再 live scan skills，但 `AGENTS.md` / tools / runtime 仍照常注入

3. 再落 `Agent` 的 handoff seam
   - `setSkillsPromptOverride(...)`
   - `takePendingPromptArtifacts()`
   - 测试：只有首轮注入 system prompt 时才生成 artifacts，后续 turn 不重复产出

4. 最后接 `SessionManager`
   - `getOrCreate()` 读 transcript + meta
   - `processMessage()` 写 transcript + meta
   - `/new` 清 transcript + autosave + meta + in-memory `Session.meta`
   - 测试：
     - 新 session 首轮会写出 metadata
     - 恢复 session 时优先使用 snapshot prompt
     - `/new` 后旧 snapshot 不再污染同进程后续 turn

这一顺序有一个实际好处：每一步都能被现有测试文件本地锁死，不必一开始就跑真正的 gateway / daemon 集成链路。

### 20.7 这轮拆完之后，最小 seam 已经收敛到四个新增点

所以，如果把“最小可实现边界”压成一句话，我现在的版本会是：

1. `src/memory/sqlite.zig`
   - `SessionMetaRow`
   - `load/save/clearSessionMeta`

2. `src/session.zig`
   - `Session.meta`
   - `getOrCreate/processMessage` 读写 metadata
   - `/new` 清内存态 + 持久态 metadata

3. `src/agent/prompt.zig`
   - `skills_prompt_override`
   - `buildSystemPromptArtifacts`

4. `src/agent/root.zig`
   - agent 级的 session prompt handoff seam

这四个点里，真正不该再绕开的结论只有一个：**不要把 session 级 snapshot 误塞进现有 `AgentFactory.system_prompt_override`。它既不是 session 级事实来源，当前也根本没接进 live `Agent` 创建路径。**

这也解释了为什么第 19 节虽然已经把 schema 边界说清楚了，但如果不继续拆这 4 个 seam，真正写代码时还是会卡在“列加上了，runtime 却没人吃”。

## 21. `session_meta` 一旦开始落代码，验证/回归矩阵必须把“写入成功”和“runtime 真的消费”分开锁死

前面第 19、20 节已经把最小 schema 和 seam 边界拆出来了，但如果只停在“SQLite 里有列、首轮能写进去”，这个改动仍然很容易退化成假持久化。

这一轮我专门把 `openclaw` 那边已经被测试锁死的 contract 对照回来，目的是回答：`nullclaw` 真开始实现 `session_meta` 后，哪些验证是 merge gate，哪些只是锦上添花。

对照证据很清楚：

- `../openclaw/src/commands/agent/session-store.test.ts` 锁死了 `systemPromptReport` 必须被持久化并回流到下一轮 warning dedupe
- `../openclaw/src/agents/skills.resolveskillspromptforrun.test.ts` 锁死了 snapshot prompt 优先于 live rebuild
- `../openclaw/src/agents/pi-embedded-runner/skills-runtime.test.ts` 锁死了有 resolved snapshot 时要跳过 workspace skills 重新加载
- `../openclaw/src/memory/index.test.ts` 锁死了 session source 打开后的 source counts、post-compaction targeted session sync、以及其他 dirty session 不能被误清

反过来看 `nullclaw` 当前覆盖面：

- `src/memory/sqlite.zig` 只测了 `session_id`、`messages` 和 `clearAutoSaved`
- `src/agent/prompt.zig` 只测 system prompt 基本 section 是否出现
- `src/agent/root.zig` 只测 `has_system_prompt` / `clearHistory` / tool loop 等 agent 内部状态
- `src/session.zig` 只测 transcript/session identity/hook，不测任何 runtime metadata
- `src/tools/memory_store.zig`、`src/tools/memory_recall.zig`、`src/tools/memory_forget.zig` 只测“有无 backend”两种降级分支，不测 session propagation

所以 `session_meta` 这轮真正需要补的不是“再多加几个 happy path”，而是**补一套能证明 metadata 已经成为 runtime 事实来源的回归矩阵**。

### 21.1 P0：SQLite / migration 层必须先锁死的 5 个单元测试

这部分最适合继续放在 `src/memory/sqlite.zig`，因为它本质上还是 row contract，不应该被 gateway/CLI 集成链路代替。

最小必须有：

1. `load/save/clearSessionMeta` round-trip
   - 同一个 `session_key` 写入 `provider/model/skills_snapshot_json/system_prompt_report_json`
   - 再读回时字段完整一致
   - 第二次保存是 upsert，而不是 duplicate row

2. migration idempotence + old DB fallback
   - 旧库只有 `sessions(id, provider, model, created_at, updated_at)` 时，新增列迁移可重复执行
   - 迁移后原有 transcript `messages` 仍能正常读取

3. `clearSessionMeta(session_key)` 只清 metadata，不清 transcript
   - `clearSessionMeta("sess-a")` 后，`messages` 表里 `sess-a` 的历史仍在
   - 这是为了防止 `/new` 以外的 metadata refresh/repair 路径误删 transcript

4. scoped clear，不许误伤其他 session
   - `sess-a` 的 metadata 清掉时，`sess-b` 的 row 必须完整保留
   - 这对应 `openclaw` 的 targeted session sync 思路：操作目标 session 时，不应顺手把别的 session 一起抹掉

5. malformed JSON 降级
   - `skills_snapshot_json` / `system_prompt_report_json` 若损坏，读取侧必须降级成“忽略 snapshot、回退 live build”，而不是 crash 或把坏数据继续写回

如果这一层不先锁死，后面任何“session restore 成功”的集成测试都可能只是吃到了进程内缓存，而不是稳定的持久化 contract。

### 21.2 P0：prompt / artifacts 层要锁死“snapshot 优先于 live scan”

这部分应落在 `src/agent/prompt.zig` 和 `src/agent/root.zig`，因为真实风险不在 SQLite，而在 prompt builder 仍然偷偷 live 读磁盘。

最小应该补四类测试：

1. `buildSystemPromptArtifacts(...)` 无 override
   - 返回完整 prompt 文本
   - 同时返回最小 `skills_snapshot_json`
   - 同时返回最小 `system_prompt_report_json`
   - report 至少能覆盖 `AGENTS.md` 注入状态、skills prompt chars、tools chars、warning signatures

2. `buildSystemPromptArtifacts(...)` 有 `skills_prompt_override`
   - skills section 必须直接吃 snapshot prompt
   - 但 `AGENTS.md`、tools、workspace/runtime section 仍然保留
   - 这样才能证明 override 只替换 skills contract，而不是把整段 system prompt 粗暴短路

3. 首轮才产出 artifacts，后续 turn 不重复产出
   - 对应 `Agent.turn()` 当前 `has_system_prompt` 语义
   - `takePendingPromptArtifacts()` 之类的新 seam 应该只在第一次构建 system prompt 后返回一次
   - 第二轮同 session 再调不应重复生成、重复持久化

4. `clearHistory()` / `/new` 后重新进入“需要首轮 artifacts”的状态
   - 否则同进程内 reset 后可能继续沿用旧 snapshot

这组测试，本质上就是 `nullclaw` 版本的：

- `resolveSkillsPromptForRun` snapshot 优先级测试
- `resolveEmbeddedRunSkillEntries` 跳过 live reload 测试

如果没有它，`session_meta` 最终很可能只是“把 live scan 结果顺手存了一份”，下轮还是继续扫盘。

### 21.3 P0：`SessionManager` 必须证明“恢复的是 transcript + metadata 一起组成的 runtime”

这一层建议直接放在 `src/session.zig`，因为 `session_meta` 真正是否成为事实来源，关键不在 `Agent` 单体，而在 `SessionManager.getOrCreate/processMessage`。

我认为至少要补下面 6 条：

1. 新 session 首轮非 slash turn 会同时写 transcript 和 metadata
   - 现在已有 `saveMessage(...)` 的覆盖
   - 新增断言：同一轮之后还能从 SQLite 读到对应 `skills_snapshot_json/system_prompt_report_json`

2. 恢复 session 时优先加载 persisted snapshot
   - 第一次 turn 后写出 metadata
   - 然后修改 workspace skills 文件
   - 再新建一个 `SessionManager` 恢复同一 `session_key`
   - 预期第二次 turn 仍优先用旧 snapshot，而不是吃到修改后的 live skills

3. provider/LLM 失败时不写半成品 metadata
   - 如果首轮 prompt 构建后 provider 调用失败，不能留下“看似完整但其实没有成功 run”的脏 metadata
   - 否则下一轮恢复会把失败 run 的 prompt artifacts 当成事实来源

4. `/new` 同时清 4 个面
   - `messages`
   - 当前 session 的 autosave memory
   - 当前 session 的持久态 metadata row
   - 当前进程内 `Session.meta`

5. `/new` 只清当前 session，不清其他 session
   - 这是这一轮必须额外强调的回归点
   - `src/session.zig` 现在调用的 `clearAutoSaved()` 是全局删 `autosave_%`
   - 一旦 `session_meta` 和 session-aware autosave 落地，这里必须补测试防止 `sess-a` 的 `/new` 把 `sess-b` 的 autosave/snapshot 一起抹掉

6. 不同 `session_key` 的 metadata 和 memory 彻底隔离
   - `sess-a` 的 snapshot/memory 不应影响 `sess-b`
   - 这要覆盖同 channel 不同 key，也要覆盖不同 channel 不同 key

这里的目标不是测“SQLite 有数据”，而是测：**`SessionManager` 恢复出来的 runtime 是否真的优先消费 session state。**

### 21.4 P1：memory/tool propagation 要补“同一条 session key 贯穿三条路径”

这是 `session_meta` 落地后最容易漏掉、也最值得单独成组测试的地方。

因为现在 `nullclaw` 的 memory 分裂成三条路径：

1. `Agent.turn()` autosave
2. `memory_loader` recall enrichment
3. `memory_store` / `memory_recall` / `memory_forget` tool path

这三条路径今天都没有共享同一条 runtime session contract。

因此回归矩阵里至少要有：

1. `tools.allTools()` 或 session-owned tool builder 真的注入 backend
   - 不能再让 memory tools 只测 “backend not configured”

2. autosave / recall / tool path 使用同一个 `session_key`
   - 同一 session 内，tool store 的内容能被 recall enrichment 命中
   - 跨 session 时同一 query 不能看到别人的 autosave/tool memory

3. 当前 turn 的用户消息不会再因 `session_id = null` 被错误回灌为 `[Memory context]`
   - 这条是之前真实运行里已经出现过的 self-echo

4. `/new` 只清当前 session memory，不影响其他 session
   - 这条要和上面的 `SessionManager` reset 测试配套

如果这些测试不补，`session_meta` 只是把 prompt provenance 修好了，memory 仍然会继续 split-session 污染。

### 21.5 P1：必须有两条真实入口 harness，证明不是只有单元测试假通过

只靠 `src/session.zig` 的单元测试还不够，因为 `nullclaw` 现在最大的结构性风险，本来就在“入口没统一走 SessionManager”。

所以我认为最小必须补两条真实 harness：

1. CLI harness
   - 用隔离 `HOME` + 临时 workspace + 可控 fake provider
   - 第一次 `nullclaw agent -s sess-a -m ...` 生成 snapshot
   - 然后删除/修改 skill 文件
   - 第二次同 `-s sess-a` 继续跑，预期仍看到旧 snapshot
   - 再发 `/new` 后第三次运行，才允许看到新的 live skills 状态

   这条测试真正回答的是：
   - CLI `-s` 是否已经不再只是打印出来
   - 而是真的进入了 `SessionManager` + persisted metadata contract

2. gateway harness
   - 用临时 workspace + SQLite memory + 两个 bearer token
   - token A 先写 memory + snapshot
   - token B 再问同一 query，不能看到 A 的内容
   - token A 发送 `/new` 后，只能清 A，不得影响 B

   这条测试对应 `openclaw` memory/session contract 的最小现实版：
   - 同一个 runtime session key 既决定 transcript，也决定 memory 和 metadata

这两条 harness 才是“这个功能真的上线可用”的证据。否则很容易出现：文件级测试全绿，但 CLI 仍绕过 `SessionManager`。

### 21.6 P2：诊断/observability 回归可以放第二波，但最好在矩阵里先占位

如果最小 `system_prompt_report_json` 已经落库，那第二波最好继续补两条诊断回归：

1. warning signature dedupe
   - 上一轮 report 里的 `warningSignaturesSeen` 能被下一轮恢复
   - 否则 bootstrap warning 会每次重放

2. 诊断视图优先使用 persisted report
   - 如果未来 `nullclaw` 也补 `/context` 或类似调试输出
   - 应优先显示 session store 里的 report，而不是临时估算

这两条不是第一版 `session_meta` 的 merge blocker，但它们正是 `openclaw` 已经把 session metadata 当事实来源的地方，所以应该提前占位，而不是等忘了再补。

### 21.7 我会把第一版 merge gate 收敛成下面这组

如果要把这轮分析压成真正可执行的 merge gate，我现在的建议是：

1. **单元/模块级必须过**
   - `src/memory/sqlite.zig`
   - `src/agent/prompt.zig`
   - `src/agent/root.zig`
   - `src/session.zig`

2. **真实入口必须过**
   - CLI 单 session resume + `/new` reset
   - gateway 双 token 隔离 + `/new` scoped clear

3. **最终回归口径**
   - 不是“metadata 写进库里了”
   - 而是“恢复 session 后，runtime 优先消费同一份 persisted snapshot/report/session-key memory contract”

换句话说，`session_meta` 真落地后，最关键的验收问题不再是“有没有新增列”，而是：

**同一个 `session_key` 是否终于同时成为 transcript、prompt provenance、skills snapshot、memory isolation 的事实来源。**

## 22. `openclaw` 的 persisted report 已经有真实消费者，`nullclaw` 还没有 session-scoped diagnostics surface

第 21 节把 `warning dedupe / persisted report diagnostics` 放进了 P2 占位；这一轮再往前拆一步，会发现 `openclaw` 这里其实已经不是“以后也许会用到”的 debug 附件，而是有两类明确消费者的 runtime contract。

### 22.1 `openclaw` 现在已经有两条真实消费链

第一条是 **run 前消费旧 report**。

- `../openclaw/src/commands/agent.ts` 在真正发起下一轮 run 之前，会先对 `params.sessionEntry?.systemPromptReport` 调 `resolveBootstrapWarningSignaturesSeen(...)`
- 取回来的 `bootstrapPromptWarningSignaturesSeen` 和最后一条 `bootstrapPromptWarningSignature` 会继续传进 `runCliAgent(...)` / embedded runner
- 这意味着上一轮持久化下来的 `warningSignaturesSeen`，会直接决定下一轮 bootstrap truncation warning 是不是还要再播一次

第二条是 **诊断命令优先消费上次真实 run 的 report**。

- `../openclaw/src/auto-reply/reply/commands-context-report.ts` 的 `resolveContextReport(...)` 会先看 `params.sessionEntry?.systemPromptReport`
- 只有当这份 report 不存在，或者它不是 `source: "run"` 时，才退回去重新拼一份 `estimate`
- 所以 `/context` 展示的不是“当前 workspace 估出来的大概值”，而是优先展示上一次真实 prompt 构建时用过的事实

这两条链再和上一轮已经看过的 `session-store.ts` / `session-store.test.ts` 拼起来，闭环就很清楚了：

1. run 前回读旧 report 的 dedupe state
2. run 中基于真实 prompt inputs 生成新 report
3. run 后把 report 写回 session store
4. `/context` 之类的诊断路径优先消费已持久化的 run report

所以 `systemPromptReport` 在 `openclaw` 里已经是 **runtime carry-forward fact + operator diagnostics fact**，而不是日志附件。

### 22.2 这也把 persisted report 的最小“事实边界”压得更窄了

如果只看真实消费者，而不是看 `openclaw` 的完整字段表，那么第一版真正必须持久化的 report 事实，实际上可以拆成两类：

1. **下一轮 runtime 会继续消费的 carry-forward facts**
   - `bootstrapTruncation.warningMode`
   - `bootstrapTruncation.warningShown`
   - `bootstrapTruncation.promptWarningSignature`
   - `bootstrapTruncation.warningSignaturesSeen`

2. **人工诊断要复述的 prompt provenance facts**
   - `source` / `generatedAt`
   - `provider` / `model` / `workspaceDir`
   - `systemPrompt` 聚合字符数
   - `injectedWorkspaceFiles` 的 raw/injected/truncated 状态
   - `skills` 的 prompt chars 与 entry breakdown
   - `tools` 的 list/schema chars 与 entry breakdown

反过来说，**不必第一版就持久化的** 是：

- 漂亮的文字排版
- top-N 排序结果
- `/context detail` 那种已经格式化好的最终展示文本

这些都可以继续 live render；真正需要稳定落库的是“下一轮和诊断命令会不会用到的事实”。

### 22.3 `nullclaw` 现在的问题不是“没有漂亮界面”，而是根本没有这份事实的消费出口

对照 `nullclaw` 当前代码，缺口比 `openclaw` 还要基础：

1. `src/agent/root.zig` 的 `handleSlashCommand()` 只有 `/new`、`/help`、`/status`、`/model`
   - `/status` 也只会输出 `model/history/tokens/tools`
   - 没有任何 bootstrap truncation、skills prompt、tool schema、workspace injection 的 session 级诊断口

2. `src/agent/prompt.zig` 仍然只返回一整段字符串
   - 没有 `PromptArtifacts`
   - 也没有 `SystemPromptReport`
   - 所以即使今天想做 `/context`，也没有结构化 provenance 可读

3. `src/session.zig` 仍然只读写 transcript
   - `getOrCreate()` 只恢复 `messages`
   - `processMessage()` 只写 `messages`
   - `/new` 时还会调用全局 `clearAutoSaved()`
   - 没有任何 session-scoped persisted report 的读取、写回、诊断消费

4. `src/agent/cli.zig` 的 `-s/--session` 还没有进入统一 session runtime
   - 单次消息模式只是把 `Session: <id>` 打印出来
   - REPL/TUI 也没有走 `SessionManager`
   - `runTuiMode(..., _session_id)` 甚至明确把这个参数丢掉了

5. `src/gateway.zig` 虽然已经走 `SessionManager`
   - 但也只是把用户文本送进 `processMessage()`
   - 没有 `/context` 或等价 diagnostics endpoint
   - 也没有“优先读 persisted report、缺失时再 estimate”的消费路径

所以 `nullclaw` 当前缺的不是 `openclaw` 那种复杂的 context UI，而是 **连一条 session-scoped persisted diagnostics surface 都没有**。

### 22.4 因此 `nullclaw` 的最小 P2 seam，不该是“全量复刻 UI”，而该是“先补一个会消费 persisted report 的入口”

我现在更倾向把最小复刻边界收成下面这组：

1. `Session.meta.system_prompt_report` 只保存会被消费的事实
   - 先覆盖 bootstrap warning dedupe 所需字段
   - 再覆盖 diagnostics 要展示的聚合统计与 breakdown

2. 新增一个 **session-scoped `/context`-style 命令** 或同等级 diagnostics 入口
   - 优先读取 `Session.meta.system_prompt_report`
   - 只有在 report 缺失时，才退回 live estimate
   - 输出里要明确标记这是 `run` 还是 `estimate`

3. 不要把这件事塞进现有 `/status`
   - `/status` 现在描述的是 live agent state
   - prompt provenance / skills snapshot / bootstrap truncation 属于另一层 contract
   - 混在一起只会让“实时状态”和“持久化 run 事实”边界更模糊

4. 也不要先做 gateway-only diagnostics endpoint
   - 否则只会复制现在已经存在的入口分裂
   - gateway 能看 persisted report，CLI/TUI 看不到，还是两套事实来源

换句话说，`nullclaw` 这一层最小要补的不是 “漂亮的 context breakdown 页面”，而是：

**至少有一个入口，能证明已持久化的 report 会被下一轮 runtime 和人工诊断共同消费。**

### 22.5 实现顺序上，warning dedupe 比 diagnostics 文本更靠前，但两者应该读同一份 report

如果把这层 contract 再压成一个现实的实现顺序，我会建议：

1. 先在 `session_meta` 里写出最小 `system_prompt_report`
2. 先接入下一轮 bootstrap warning dedupe
   - 因为这是最直接的 runtime consumer
   - 也最容易证明 persisted report 不是“存着看看”
3. 再补 `/context`-style diagnostics surface
   - 先做短版 summary 就够了
   - 不需要第一版就复刻 `openclaw` 的 `detail/json`
4. 最后才扩展更丰富的 breakdown 展示

关键点在于：

- warning dedupe 和 diagnostics 应该共用 **同一份 persisted report**
- 不能一个走 persisted facts，一个继续 live 拼字符串
- 否则 session metadata 还是没真正成为事实来源

### 22.6 这也解释了为什么 CLI/TUI 入口统一，仍然是这条线的前置条件

这一轮还有个容易被忽略的结论：

即便 `nullclaw` 明天把 `system_prompt_report_json` 写进 SQLite，如果 CLI/TUI 继续绕过 `SessionManager`，那 persisted diagnostics contract 仍然只会在 gateway/channel path 生效。

结果会变成：

- gateway session 能做 warning dedupe / `/context`
- `nullclaw agent -s ...` 仍然只是 live prompt + live skills
- TUI 更是连 session label 都没接进去

这不是功能完成，只是把 split-brain 从 memory/skills 延伸到 diagnostics。

所以这轮分析后，我会把 P2 的真正要求收束成一句话：

**`nullclaw` 的 persisted `system_prompt_report` 只有在“下一轮 warning dedupe”和“至少一个统一 session 入口的 diagnostics 命令”都开始消费它时，才算真正进入 runtime contract。**

## 23. CLI/TUI 真要统一接入 `SessionManager`，最小 seam 其实是“统一 durable session_key + 前端薄适配层”

### 23.1 先看三条真实 probe：`agent -s` 现在还不是 runtime session

这一轮我没有只停在代码阅读，而是直接跑了三组本地 probe：

1. **单消息模式**
   - `./zig-out/bin/nullclaw agent -s seam-check-a -m "Reply with exactly OK."`
   - `./zig-out/bin/nullclaw agent -s seam-check-b -m "Reply with exactly OK."`
   - 两次都打印了 `Session: seam-check-*`，也都真实返回 `OK`
   - 但随后查询 `~/.nullclaw/workspace/memory.db`：
     `select count(*) from messages where session_id in ('seam-check-a','seam-check-b');`
     返回是 `0`
   - 这说明单消息模式里的 `-s` 目前只是 stdout label，根本没进入 transcript/session runtime

2. **REPL 模式**
   - `printf 'exit\n' | ./zig-out/bin/nullclaw agent -s seam-repl`
   - 启动画面先打印 `Session: seam-repl`
   - 随后又打印 `[Session: 0069b8d1de.a4c1b676b6ff788f]`
   - 也就是说 REPL 里同时存在两套 session 概念：
     用户传入的 `-s` 标签，和 `Agent.ensureSessionId()` 现场生成的随机 session id

3. **TUI 模式**
   - `./zig-out/bin/nullclaw agent --tui -s seam-check-tui`
   - 欢迎屏真实显示的是 `Session: 0069b8d1cb.0eea1107793b4675`
   - 不是传入的 `seam-check-tui`
   - 这和 `runTuiMode(allocator, _session_id)` 里直接 `_ = _session_id;` 完全一致

所以从真实行为看，`nullclaw agent -s ...` 现在还没有形成统一的 runtime contract：

- 单消息模式只是打印标签
- REPL 同时挂着“用户标签”和“Agent 随机 session”
- TUI 直接丢掉传入 session

### 23.2 代码上，CLI/TUI 目前确实各自复制 bootstrap，却在最后绕开了 `SessionManager`

这和 `src/agent/cli.zig` 的真实接线完全对得上：

1. **单消息模式**
   - 会加载 config、建 policy、建 tools、建 memory、建 messenger
   - 但最后仍是 `var agent = try Agent.fromConfig(...)`
   - 随后直接 `agent.turn(message)`

2. **REPL 模式**
   - 同样先建好 tools/memory
   - 然后也是单独 `Agent.fromConfig(...)`
   - 再用 `agent.ensureSessionId()` 现场生成随机 id

3. **TUI 模式**
   - `runTuiMode(..., _session_id)` 明确丢弃 CLI 传入的 session
   - `memory_path: ?[]const u8 = null`，因此这条路径甚至比 CLI 更短路，连 memory backend 都没启
   - 之后仍然是本地 `Agent.fromConfig(...)` + `agent.turn(text)`

反过来看，`src/channel_loop.zig`、`src/main.zig`、`src/gateway.zig` 已经是另一套事实：

- 它们都在 runtime 初始化时创建 `AgentRegistry + tools + mem + AgentMessenger + SessionManager`
- 真实消息入口统一走 `session_mgr.processMessage(...)`

所以问题不是“仓库里没有 `SessionManager`”，而是：

**CLI/TUI 复制了前半段 runtime bootstrap，却在最后一跳退回了 per-process `Agent`。**

### 23.3 这也解释了为什么 `session_meta`、skills snapshot、persisted report 现在只可能在 gateway/channel path 成立

前面几轮已经确认，未来真正要持久化并恢复的，不只是 transcript，还有：

- `skills_snapshot_json`
- `system_prompt_report_json`
- session-scoped memory/autosave
- `/context` / warning dedupe 这类 persisted diagnostics consumer

如果 CLI/TUI 继续绕过 `SessionManager`，这些 contract 会自动分裂成两套：

1. **gateway/channel path**
   - 有统一 `session_key`
   - 有 transcript restore
   - 未来也最容易先接上 `session_meta`

2. **CLI/TUI path**
   - 继续只靠现场 `Agent` 内存态
   - `-s` 不是 durable session key
   - TUI 连 memory 都没打开
   - persisted report / skills snapshot 即使落库，也不会被这里消费

所以 CLI/TUI 接线不是“顺手收尾”，而是 session contract 真正成立的前置条件。

### 23.4 但最小 seam 也不是“把 `Agent.fromConfig()` 全量替换成 `SessionManager.processMessage()`”这么简单

如果只是看单消息模式，这件事看起来很像一行替换；但一到 REPL/TUI，就会遇到三个真实附加需求：

1. **TUI 需要 streaming callback**
   - 当前流式输出是直接绑在 `agent.stream_callback`
   - `SessionManager.processMessage()` 现在只返回最终字符串，没有前端级 streaming 配置 seam

2. **REPL/TUI 还在消费 `Agent.session_id` 这一套本地状态**
   - `/tree`、`/fork`、欢迎信息都在读 `agent.getSessionInfo()`
   - 这套 id 其实更像“agent branch id”，不是 durable session key

3. **TUI 还有 UI-only slash 命令**
   - `/theme` 本来就应该是前端本地命令
   - `/clear` 现在更糟：它只清 `chat_view`，并不清 `Agent` history，更不会清 persisted transcript/meta

这说明最小 seam 必须把两类状态分开：

- **durable session_key**：给 transcript/memory/skills snapshot/system_prompt_report 用
- **frontend-local agent state**：给 streaming/tree/fork/theme 这类 UI affordance 用

不能再让 `-s`、`Agent.session_id`、TUI chat_view 清空行为继续互相冒充同一个 session 概念。

### 23.5 因此最小实现更像“三步拆线”，而不是“改一个构造函数”

我现在更倾向下面这条最小路线：

1. **先抽一个 CLI/TUI 共用的 local session runtime builder**
   - 把 `src/agent/cli.zig` 里重复的 config/policy/tools/memory/observer/messenger/bootstrap 提出来
   - 输出物不是单个 `Agent`，而是：
     - `AgentRegistry`
     - `AgentMessenger`
     - `SessionManager`
     - 以及前端需要的只读 runtime context
   - 这条 builder 最好直接对齐 `channel_loop`/`gateway` 现有初始化形状，而不是再造第三套 runtime bootstrap

2. **把 `-s` 正式收敛成 durable `session_key`**
   - 单消息、REPL、TUI 都用同一套 namespace
   - 最小更合理的是统一成类似 `local:<label>` 的 key，而不是继续拆成 `cli:` / `tui:` 两套
   - 这样 `nullclaw agent -s foo` 和 `nullclaw agent --tui -s foo` 才会恢复同一份 transcript/meta，而不是人为制造前端维度的 split-brain

3. **在 `SessionManager` 上补一条极窄的前端适配 seam**
   - 普通文本 turn 与 session-slash 命令继续走 `processMessage(...)`
   - 但前端还需要一条更窄的 seam 处理：
     - 设置/清理 `stream_callback`
     - 读取当前 `Agent.session_id` 供 `/tree`/欢迎文案展示
     - 必要时执行 `/fork`
   - 这条 seam 应该是显式 helper 或 callback wrapper，不要让 CLI/TUI 重新直接接管 `session.agent.turn(...)` 的整条持久化逻辑

换句话说，最小接线不是“不要 `Agent`”，而是：

**让 `SessionManager` 重新成为唯一的 session 事实来源，让前端只保留 UI 适配权。**

### 23.6 对 TUI 来说，最容易漏掉的是 `/clear`，它必须跟 `/new` 的 session 语义重新对齐

TUI 现在最大的假象不是 `-s`，而是 `/clear`：

- help 文案写的是 “Clear chat”
- 实际实现只是 `app.chat_view.clear()`
- 不会清 `Agent.history`
- 不会清 SQLite transcript
- 更不会清未来的 `session_meta`

如果 CLI/TUI 真要统一进 `SessionManager`，这条命令不能继续保持现在的语义模糊状态。

最小可行做法只有两种：

1. 把 `/clear` 直接改成 `/new` 的 alias
2. 保留 `/clear` 为纯 UI 清屏，但必须显式新增 `/new`，并把帮助文案改清楚

如果不处理这件事，那么哪怕 `SessionManager` 接进来了，TUI 仍然会在“用户以为 reset 了 session，实际上只清了屏幕”这一点上继续制造 split-brain。

### 23.7 推荐的落地顺序应该是：单消息/REPL 先统一，TUI 第二步，再往上接 diagnostics

如果按风险和收益排序，我会建议：

1. **先统一单消息模式**
   - 最容易验证
   - 也最容易直接证明 `-s` 真正进入 transcript/session restore

2. **再统一 REPL**
   - 把 `Session: <用户标签>` 和 `[Session: <随机 agent id>]` 这两个概念拆开
   - 前者变成 durable session key，后者只保留为 branch/local agent info

3. **最后统一 TUI**
   - 接上 memory backend
   - 接上 streaming adapter
   - 处理 `/clear` vs `/new`
   - 再决定 `/tree`/`/fork` 是继续保留还是变成显式 session helper

做完这三步后，CLI/TUI/gateway 才会真的共享同一个 session substrate；那时再把 `skills_snapshot`、`system_prompt_report`、`/context` diagnostics 压上去，才不会继续分叉。

### 23.8 所以这一轮的最小结论可以压成一句话

`nullclaw` 的 CLI/TUI 统一接入 `SessionManager`，最小并不是“把某几个 `Agent.fromConfig` 改成 `SessionManager.processMessage`”，而是：

**先把 `-s` 收敛成跨单消息/REPL/TUI 共享的 durable `session_key`，再在 `SessionManager` 上补一条只服务 streaming/tree/fork/UI 命令的薄适配 seam，让前端不再拥有第二套 session 事实来源。**

## 24. 把 `streaming/tree/fork/reset` 收束成可落代码的最小 helper API，关键不是“前端还能摸到 `Agent`”，而是“前端只能摸到被 `SessionManager` 限制过的那一小层”

### 24.1 先对照 `openclaw`：前端真正拿着的不是 agent runtime，而是 `sessionKey` 路由权 + 一点只读 session 元数据

这一轮再往前看一步，会发现 `openclaw` 的前端 seam 比“统一 session runtime”还更窄：

1. `src/tui/gateway-chat.ts`
   - `sendChat(...)`
   - `loadHistory(...)`
   - `resetSession(...)`
   - 全都显式按 `sessionKey` 工作

2. `src/tui/tui-session-actions.ts`
   - `loadHistory()` 会把返回的 `sessionId` 写进 `state.currentSessionId`
   - 但真正的路由/切 session 仍看 `state.currentSessionKey`

3. `src/tui/tui-command-handlers.ts`
   - `/new` 与 `/reset` 是显式 session action
   - 不是前端自己直接持有 live agent，然后本地调用某个 `clearHistory()` 或 `fork()`

也就是说，`openclaw` 前端的 contract 其实是两层：

- **`sessionKey`**：durable 路由身份，决定 transcript/history/reset 到底落在哪个 session 上
- **`sessionId`**：返回给前端展示、事件过滤、状态栏的 runtime 元数据

前端可以读第二层，但不会自己拥有第一层背后的 runtime 实现。

### 24.2 反过来看 `nullclaw`，当前缺的不是“更多字段”，而是 `SessionManager` 根本没有 frontends 可消费的 helper 面

`src/session.zig` 现在对外基本只有两条 live seam：

1. `getOrCreate(channel_type, session_key)`
2. `processMessage(channel_type, session_key, content)`

但这两条 seam 对 CLI/TUI 来说都不够：

- `getOrCreate()` 返回的是 raw `*Session`
- `processMessage()` 只支持“文本进，最终字符串出”

于是前端一旦想要下面这些能力：

- turn 期间临时挂 `stream_callback`
- 读当前 agent lineage 做 `/tree` / 欢迎文案
- 触发 `/fork`
- 触发 durable reset，而不是只清屏

它就会自然滑回“直接持有 `Agent`”这条老路。

这正是今天 `src/agent/cli.zig` 的真实状态：

- REPL/TUI 直接读 `agent.getSessionInfo()`
- 直接调 `agent.formatSessionTree()`
- 直接调 `agent.fork()`
- TUI 的 `/clear` 直接调 `app.chat_view.clear()`
- streaming 直接写 `agent.stream_callback`

所以如果不再补一层 helper，CLI/TUI 就算表面上开始复用 `SessionManager`，最后也很容易退化成：

**`SessionManager` 只负责拿 session，前端再继续自己管 live agent。**

那 session split-brain 只是换个地方继续存在。

### 24.3 真实 probe 也已经证明：这几类能力不是抽象担心，而是今天就还绑在前端私有 agent 上

这轮我专门又跑了两组前端 probe：

1. **REPL**
   - `./zig-out/bin/nullclaw agent -s seam-helper-repl`
   - 输入 `/tree`
     - 输出的是随机 `Agent.session_id`
   - 输入 `/fork`
     - 直接创建新的 branch id，并把本地 agent 替换成 forked agent
   - 输入 `/new`
     - 返回 `Session cleared.`
   - 随后 `exit`
     - 会因为 `/fork` 后 ownership/teardown 处理不当，double free `Agent.tool_specs` 并 panic

2. **TUI**
   - `./zig-out/bin/nullclaw agent --tui -s seam-helper-tui`
   - 欢迎屏仍显示随机 `Agent.session_id`，不是传入的 `-s`
   - 输入 `/help`
     - 只列出 `clear/theme/help/tree/fork`
   - 输入 `/clear`
     - 没有任何 `Session cleared` / reset 反馈
     - 只是把 chat view 清空

再补一条 SQLite 证据：

- `sqlite3 ~/.nullclaw/workspace/memory.db "select session_id, count(*) from messages where session_id in ('seam-helper-repl','seam-helper-tui') group by session_id;"`
- 返回空结果

这说明 REPL/TUI 里的 `/tree`、`/fork`、`/new`、`/clear`，今天都还没有进入 durable local `session_key` contract。

而 `/fork` probe 触发的 double free 也反过来说明了一件事：

**让前端继续自己拥有 live agent lifecycle，不只是架构不干净，而是已经开始产生真实资源管理 bug。**

### 24.4 所以最小 helper API 不该暴露 raw `*Session`，而应该压成四个 session-scoped operation

我现在更倾向把这层 seam 直接收敛成 4 个 helper，而不是暴露一个“前端自己进去拿 `session.agent`”的半成品接口。

最小形状大概更像这样：

```zig
pub const FrontendTurnOptions = struct {
    stream_callback: ?providers.StreamCallback = null,
    stream_ctx: ?*anyopaque = null,
};

pub const FrontendSessionState = struct {
    session_key: []const u8,
    agent_session_id: ?[]const u8,
    parent_agent_session_id: ?[]const u8,
    turn_count: u64,
};

pub fn processFrontendTurn(
    self: *SessionManager,
    channel_type: []const u8,
    session_key: []const u8,
    content: []const u8,
    opts: FrontendTurnOptions,
) ![]const u8

pub fn getFrontendSessionState(
    self: *SessionManager,
    channel_type: []const u8,
    session_key: []const u8,
) !FrontendSessionState

pub fn forkSession(
    self: *SessionManager,
    channel_type: []const u8,
    source_session_key: []const u8,
    target_session_key: []const u8,
) !FrontendSessionState

pub fn resetSession(
    self: *SessionManager,
    channel_type: []const u8,
    session_key: []const u8,
) !void
```

这 4 个 helper 分工其实很清楚：

1. **`processFrontendTurn(...)`**
   - 在 session lock 内临时设置 `agent.stream_callback` / `stream_ctx`
   - turn 结束后恢复原值
   - 前端因此不必拿到 raw agent，也不用自己管理 callback 生命周期

2. **`getFrontendSessionState(...)`**
   - 只返回欢迎文案、header、`/tree` 所需的 lineage 数据
   - 前端读得到 `agent_session_id`
   - 但读不到可变的 `Agent` 指针

3. **`forkSession(...)`**
   - 真正做的是 durable session mutation
   - 不是本地 `Agent.fork()` 一下就算完
   - 未来这里还要一并复制 transcript / `session_meta`

4. **`resetSession(...)`**
   - 明确承担“清当前 session transcript/meta/autosave”的 destructive contract
   - 前端只负责在成功后更新 chat view / header

这里最重要的不是 helper 名字，而是边界：

**前端拿到的是“受限的 session operation”，不是“Session/Agent 的内部所有权”。**

### 24.5 `streaming`、`/tree`、`/fork` 三者里，真正必须提升成 session operation 的只有两个半

如果再细分一下，这三类能力的性质其实不同：

1. **streaming**
   - 是“一次 turn 的临时配置”
   - 必须围绕 `SessionManager` 的 turn 执行包起来

2. **`/tree`**
   - 本质是只读 view
   - 它可以继续作为前端 helper 存在
   - 但输入数据不该再来自前端私有 `Agent`
   - 而应来自 `getFrontendSessionState(...)`

3. **`/fork`**
   - 不是 view，而是 mutation
   - 一旦 fork 后还希望 resume / restore / diagnostics / memory 都成立，它就不能继续只是本地 `Agent.fork()`
   - 它必须升级成真正创建新 durable `session_key` 的 session operation

这也是为什么“`/tree` 和 `/fork` 都还在前端里，所以一起保留前端逻辑就行”这个直觉其实不成立。

- `/tree` 可以继续是 UI 组装逻辑
- `/fork` 不可以继续是 UI 自己做 session clone

### 24.6 `TUI /clear` 和真正 `/new` reset 的最小收敛路径，第一版更安全的方案是：保留 `/clear` 为 UI-only，显式新增 `/new`

上一节已经说过，TUI 今天的 `/clear` 只是：

- `app.chat_view.clear()`

它没有：

- 清 `Agent.history`
- 清 SQLite transcript
- 清 future `session_meta`
- 清 session-aware autosave

如果第一版就把 `/clear` 直接 alias 成 durable reset，风险其实不小：

- 这会把一个今天“非 destructive 的 UI 命令”突然变成 destructive 行为
- 用户侧 help / 反馈文案还没来得及同步
- 也不利于把 UI clear 与 session reset 作为两层边界讲清楚

所以从 seam 设计上，我更倾向第一版先这样收敛：

1. `/clear`
   - 保留为 UI-only
   - help 文案改成 “clear visible chat only” 之类的显式描述

2. `/new`
   - 新增为真正 session reset 命令
   - 内部调用 `resetSession(...)`
   - 成功后前端再清 chat view，并打印明确反馈

这条路线也更接近 `openclaw` 已经采用的做法：

- `new`
- `reset`

都是显式 session action，而不是把“看起来像清屏”的命令偷偷做成 runtime reset。

后续如果产品真想把 `/clear` 也 alias 到 `/new`，那也应该在语义已经清楚、diagnostics/help 都同步之后再做，而不是在第一版 seam 里偷渡。

### 24.7 真正可执行的落地顺序，应该是先补 helper，再让前端命令重新分流

如果按最小风险顺序落地，我会建议：

1. `src/session.zig`
   - 先补 `FrontendTurnOptions` / `FrontendSessionState`
   - 先实现 `processFrontendTurn(...)` + `getFrontendSessionState(...)`

2. CLI 单消息 + REPL
   - 文本 turn 改走 `processFrontendTurn(...)`
   - 欢迎信息、`/tree` 改读 `getFrontendSessionState(...)`

3. `forkSession(...)`
   - 把 `/fork` 从本地 `Agent.fork()` 提升成 durable session operation
   - 顺手消掉今天 probe 暴露的 double free teardown 问题

4. TUI
   - 保留 `/theme`、`/clear` 为 UI-only
   - 新增 `/new` 走 `resetSession(...)`
   - `/help` 改成显式区分 UI 命令与 session 命令

5. 后续再叠 `session_meta`
   - `skills_snapshot`
   - `system_prompt_report`
   - `/context`
   - warning dedupe

这个顺序的核心是：

**先把“前端还能合法做什么”界定清楚，再把 metadata/diagnostics 往这条 seam 上挂。**

否则 `session_meta` 即使落地，前端还是会继续从 raw `Agent` 身上读另一套事实。

### 24.8 所以这一轮真正要压下来的结论，不是“前端需要 helper”，而是 helper 的边界本身

如果把第 23 节再向前推进一步，这轮更准确的结论应该是：

**CLI/TUI 统一接入 `SessionManager` 后，前端不该再持有 raw `Agent` 或 raw `Session`；最小可落代码的 adapter seam 应该只剩 4 个 session-scoped helper：一次带 streaming 的 turn、一次只读 lineage/state 查询、一次 durable fork、一次显式 reset。**

而在这 4 个 helper 之外：

- `/theme`
- `/clear`
- 渲染格式
- header/chat view 更新

这些才是前端真正应该继续拥有的 UI 本地权力。

### 25. `nullclaw` 当前 memory 主链真正落后的点，不是 backend 能力，而是 runtime 没把 `session_key` 带进 memory

前面几轮已经把 `session` split-brain 跑出来了，但如果只停在“CLI/TUI 没接 `SessionManager`”，其实还不够解释为什么 `memory` 这条主链会继续落后于 `openclaw`。

这一轮把 memory 相关代码再压细一层后，更准确的结论其实是：

**`nullclaw` 的 memory backend 和 SQLite schema 明明已经支持 `session_id`，真正掉链子的地方是 runtime 没把 durable session key 传进 autosave、recall enrichment 和 memory tools。**

也就是说，今天的主要差距不是“还没有 session-aware memory backend”，而是“session-aware backend 已经在底层存在，但 agent/tool/frontends 主链几乎一直在拿 `null` 调它”。

#### 25.1 `openclaw` 的 memory runtime 为什么不会掉这个坑：它从工具到索引同步都把 `sessionKey` 当成第一事实来源

这轮回读后，`openclaw` 至少有 4 条 wiring 是一致的：

1. memory 工具创建时就带 `agentSessionKey`
   - `src/agents/tools/memory-tool.ts` 里的 `createMemorySearchTool()` / `createMemoryGetTool()` 都以 `agentSessionKey` 为输入；
   - `memory_search` 真正执行时把 `sessionKey` 传进 `memory.manager.search(query, { ..., sessionKey })`。

2. 前端 transport 也统一按 `sessionKey` 路由
   - `src/tui/gateway-chat.ts` 的 `sendChat()` / `loadHistory()` / `resetSession()` 都直接收发 `sessionKey`；
   - 所以前端看到的“当前会话”与 memory runtime 看到的“当前会话”是同一个 durable key。

3. transcript 持久化时显式保留 `sessionKey`
   - `src/commands/agent.ts` 的 `persistAcpTurnTranscript(...)` 既拿 `sessionId`，也拿 `sessionKey`；
   - turn 结束后写 transcript file，再发 `emitSessionTranscriptUpdate(sessionFile)`。

4. memory index manager 会订阅 transcript 更新
   - `src/memory/manager-sync-ops.ts` 的 `ensureSessionListener()` 订阅 `onSessionTranscriptUpdate(...)`；
   - `scheduleSessionDirty()` / `processSessionDeltaBatch()` 会把 session transcript 增量重新同步进 memory index。

所以 `openclaw` 的设计不是“先有一套 session store，再另补一套 memory store”，而是：

**同一个 durable `sessionKey` 同时驱动前端路由、turn 持久化、memory 检索和 session transcript 增量索引。**

这就是它能把“会话隔离”和“memory 可检索性”绑成同一条 runtime 事实来源的原因。

#### 25.2 `nullclaw` 的底层其实已经有 session-aware memory seam，但 runtime 主链几乎都把它浪费掉了

和 `openclaw` 对照，`nullclaw` 底层并不缺少 session-aware memory 能力：

- `src/memory/root.zig`
  - `Memory.store(...)`
  - `Memory.recall(...)`
  - `Memory.list(...)`
  - 都显式接受 `session_id`

- `src/memory/sqlite.zig`
  - `memories` 表有 `session_id`
  - `fts5Search()` / `likeSearch()` / `list()` 都支持按 `session_id` 过滤
  - 甚至测试里已经覆盖了 cross-session isolation

但真正进入运行时主链后，这个 seam 基本被全部绕开：

1. `Agent.turn()` autosave 直接把 `session_id` 写成 `null`
   - `src/agent/root.zig`
   - 用户消息 autosave: `mem.store(key, user_message, .conversation, null)`
   - assistant autosave: `mem.store(save_key, summary, .daily, null)`

2. memory enrichment 也用 `null` recall
   - `src/agent/memory_loader.zig`
   - `mem.recall(allocator, user_message, DEFAULT_RECALL_LIMIT, null)`

3. memory tools 构造时根本没拿到 backend
   - `src/tools/root.zig` 里 `memory_store` / `memory_recall` / `memory_forget` 全部用 `.{}`
   - 也就是 `memory: null`

4. CLI 入口的初始化顺序又把这个问题钉死了
   - `src/agent/cli.zig` 先 `allTools(...)`
   - 后面才 `createMemory(...)`
   - 所以即使 CLI path 真启用了 memory backend，memory tools 也仍然是“已暴露给模型，但未接 backend”

5. `SessionManager` 只把 `session_key` 用在 transcript，而没有继续往 `Agent.turn()` 里传
   - `src/session.zig` 的 `processMessage(...)` 会把 user/assistant message 存到 `messages.session_id = session_key`
   - 但 `session.agent.turn(content)` 这一步没有任何 turn-scoped session 参数
   - 所以 transcript 是 session-aware 的，autosave / recall enrichment 却还是 global/null-session 的

这就形成了一个很具体的 split：

- transcript 层看起来像“按 session 隔离”
- memory recall / autosave 层实际上仍是“共享全局桶”

#### 25.3 真实 CLI probe 已经把这个 split 跑成了用户可见行为，而不是纸面推断

这轮我在隔离 `HOME` 下复制当前 `~/.nullclaw/config.json`，只把 `memory.backend` 改成 `sqlite`，然后用真实 `./zig-out/bin/nullclaw agent` 跑了两组 probe。

第一组先验证“不同 `-s` 标签并不会进入 autosave 的 `session_id`”：

1. `HOME=.tmp/mem-gap-home ./zig-out/bin/nullclaw agent -s mem-gap-a -m "Unique probe token cobalt-anchovy-771. Reply exactly ACK-A."`
   - 实际返回 `ACK-A`

2. `HOME=.tmp/mem-gap-home ./zig-out/bin/nullclaw agent -s mem-gap-b -m "Different session token saffron-walrus-772. Reply exactly ACK-B."`
   - 实际返回 `ACK-B`

3. 查询 SQLite：
   - `select key, ifnull(session_id,'NULL'), content from memories where content like '%anchovy-771%' or content like '%walrus-772%';`
   - 返回两条 `autosave_user_*`
   - 且两条的 `session_id` 都是 `NULL`

4. 再查 transcript：
   - `select count(*) from messages where session_id in ('mem-gap-a','mem-gap-b');`
   - 返回 `0`

这组 probe 的含义很直接：

- CLI 单消息模式里的 `-s`
  - 依旧只是 stdout label
  - 没进 `messages` transcript runtime
  - 也没进 autosave memory 的 `session_id`

第二组再验证“不同 `-s` 之间的记忆泄漏已经是用户可见行为”：

1. `HOME=.tmp/mem-gap-home ./zig-out/bin/nullclaw agent -s mem-leak-a -m "My secret fruit is kumquat. Reply exactly FRUIT-SAVED."`
   - 实际返回 `FRUIT-SAVED`

2. `HOME=.tmp/mem-gap-home ./zig-out/bin/nullclaw agent -s mem-leak-b -m "What is my secret fruit? Reply with one word only."`
   - 实际返回 `kumquat`

3. 查询 SQLite：
   - `select key, ifnull(session_id,'NULL'), content from memories where content like '%kumquat%';`
   - 看到的是：
     - `autosave_user_* | NULL | My secret fruit is kumquat...`
     - `autosave_assistant_* | NULL | kumquat`

4. 再查 transcript：
   - `select count(*) from messages where session_id in ('mem-leak-a','mem-leak-b');`
   - 仍然返回 `0`

这说明今天的真实行为已经不是“理论上可能跨 session 泄漏”，而是：

**只要 recall query 能命中，另一个 `-s` 会话就真的能读到前一个 `-s` 会话 autosave 进全局 memory 桶里的内容。**

#### 25.4 所以要复刻 `openclaw` 的 memory 主链，第一优先级不该是“再增强 backend”，而是把 runtime session key 真正打通

如果把这轮结论压成落地顺序，我会把优先级明确成下面这样：

1. 先补 `Agent.turn()` 的 turn-scoped session seam
   - 不管是给 `Agent` 增一个 durable `memory_session_key` 字段，还是给 `turn()` / `memory_loader` 增 `TurnOptions`
   - 关键是 autosave 与 recall enrichment 不能再硬编码 `null`

2. 再补 session-aware memory tools
   - `memory_store`
   - `memory_recall`
   - `memory_forget`
   - 不能继续在 `allTools()` 里裸 `.{}`
   - 要么在 memory 初始化后构造
   - 要么像 `SessionManager.buildAgentTools()` 一样做 session-scoped append/wrap

3. 然后修 `/new` 的 reset 语义
   - `src/session.zig` 现在是 `clearMessages(session_key)` + `clearAutoSaved()`
   - 但 `clearAutoSaved()` 目前是全局删所有 `autosave_%`
   - 一旦 autosave 开始真的带 `session_id`，这里也必须改成 current-session only

4. 最后再谈更高阶的 parity
   - local frontends 全量接 `SessionManager`
   - `skills_snapshot`
   - `system_prompt_report`
   - session transcript → memory index 的增量同步

原因很简单：

**`openclaw` 的 memory 优势首先来自“同一个 sessionKey 贯通整个 runtime”，不是先来自更花的向量索引或更多 memory UI。**

而 `nullclaw` 这边，如果 `session_key` 还停在 transcript 层、进不了 autosave / recall / tools，那后面就算再补 session meta、skills snapshot、甚至 webchat callback，memory 这一层仍然会继续把本该隔离的 session 混成一个全局桶。

## 26. 再把 `/new` 这条 reset seam 跑成真实证据：今天任何一个本地 session 的 `/new` 都会清空所有 autosave

前面第 21、24、25 节里，我已经从代码上指出过一个风险：

- `src/agent/root.zig` 的 `/new`
- `src/session.zig` 的 `/new`

最后都会走到 `src/memory/sqlite.zig` 的 `clearAutoSaved()`，而这个函数现在执行的是：

```text
DELETE FROM memories WHERE key LIKE 'autosave_%'
```

也就是说，它没有 `session_id` 条件，天然是全局删除。

但前面那几轮还主要是“源码推理 + 下一步风险判断”。这一轮我把它跑成了更强的用户态证据：**真实 CLI 下，只对 `reset-alpha` 执行一次 `/new`，`reset-beta` 的 autosave 也会一起消失。**

### 26.1 验证方法：隔离 `HOME` + 真实 `nullclaw agent` + 本地假兼容 API + SQLite 对照

为了避免污染现有 `~/.nullclaw` 数据，我在 repo 下建了隔离环境：

- `HOME=.tmp/new-reset-home`
- `memory.backend = "sqlite"`
- `default_provider = "custom:http://127.0.0.1:4317/v1"`

provider 仍然走真实 `./zig-out/bin/nullclaw agent` 主链，只是后端接了一个本地假的 OpenAI-compatible 服务，固定返回：

- `daemon-gateway-ok`

这样可以保证：

1. autosave 真正经过 live CLI runtime 写进 SQLite
2. 不依赖外部模型服务
3. `/new` 的行为能在真实入口里直接观测

然后我按下面顺序做 probe，并且显式拉开 2 秒，避免 `autosave_*` 秒级 key 互相覆盖：

1. `HOME=.tmp/new-reset-home ./zig-out/bin/nullclaw agent -s reset-alpha -m "Remember session alpha clue marlin-901. Reply exactly ALPHA-SAVED."`
   - 实际返回 `daemon-gateway-ok`

2. `HOME=.tmp/new-reset-home ./zig-out/bin/nullclaw agent -s reset-beta -m "Remember session beta clue heron-902. Reply exactly BETA-SAVED."`
   - 实际返回 `daemon-gateway-ok`

3. reset 前查询 SQLite：
   - `select key, ifnull(session_id,'NULL'), content from memories where content like '%marlin-901%' or content like '%heron-902%' order by rowid;`
   - 返回：

```text
autosave_user_1773722614|NULL|Remember session alpha clue marlin-901. Reply exactly ALPHA-SAVED.
autosave_user_1773722628|NULL|Remember session beta clue heron-902. Reply exactly BETA-SAVED.
```

4. 再查 transcript：
   - `select count(*) from messages where session_id in ('reset-alpha','reset-beta');`
   - 返回 `0`

5. 只对 `reset-alpha` 发 reset：
   - `HOME=.tmp/new-reset-home ./zig-out/bin/nullclaw agent -s reset-alpha -m "/new"`
   - 实际返回 `Session cleared.`

6. reset 后再查：
   - `select count(*) from memories where key like 'autosave_%';`
   - 返回 `0`
   - 再查上面两条 clue，对应结果为空

这条证据链已经足够说明：

- `/new` 不是“只清当前 `-s` label 下的 autosave”
- 而是“谁执行 `/new`，谁就把整个 autosave 桶清空”

### 26.2 这里真正暴露的不是单点 bug，而是 reset contract 仍然停在 global bucket 思维

把这轮 probe 和前一轮 memory gap 连起来看，`nullclaw` 现在的 reset contract 有两个层次的问题：

1. 第一层：autosave 本来就是 global 的
   - `Agent.turn()` autosave user / assistant 时传的是 `session_id = null`
   - 所以不同 `-s` 本来就在共享同一个 recall/autosave 桶

2. 第二层：`/new` 还是 global clear
   - 即使用户主观上以为自己在重置 `reset-alpha`
   - 实际执行的是 `DELETE FROM memories WHERE key LIKE 'autosave_%'`
   - 所以 `reset-beta` 的 autosave 也会一起没掉

换句话说，今天的 `nullclaw` 不只是“session key 没贯通到 memory”这么简单，而是：

**连 reset 边界也还没有被建模成 session-scoped operation。**

这点在用户态上会表现成两个很反直觉的后果：

1. 平时不同 `-s` 会互相读到对方的 autosave
2. 任何一边执行 `/new`，又会把双方共享的 autosave 一次性清空

这不是普通的 recall 噪音，而是 destructive boundary 根本没立住。

### 26.3 对照 `openclaw`，它的 `/new` / `/reset` 已经明确是 session-key mutation，不是全局 memory wipe

`openclaw` 这边，这条 contract 明显更成熟，而且已经进入产品层：

1. `src/tui/tui-command-handlers.test.ts`
   - 明确断言 `/new` 会创建新的唯一 session key
   - `/reset` 会对当前共享 session key 调 `resetSession(key, "reset")`

2. `src/tui/gateway-chat.ts`
   - `resetSession(key, reason)` 直接把 session key 发给 gateway 的 `sessions.reset`

3. `src/gateway/session-reset-service.ts`
   - `performGatewaySessionReset(...)` 只读取并更新目标 `key` 对应的 `SessionEntry`
   - 旧 transcript 归档也是围绕这个 session 的 `sessionId/sessionFile`
   - 新 entry 则生成新的 `sessionId`

这条主链至少有两个关键特征，是当前 `nullclaw` 没有的：

1. reset 操作有明确 target session key
2. reset 的持久化 mutation 作用在该 session entry / transcript 上，而不是扫全局共享桶

也就是说，`openclaw` 的 `/new` / `/reset` 语义核心是：

- mutate one session runtime
- not wipe one global memory namespace

而 `nullclaw` 当前 `/new` 的核心却还是：

- clear local history
- then globally delete every `autosave_%`

### 26.4 所以下一步不能只说“等 session_id 打通后顺手再修 reset”，而是必须把 reset 一起升格成 session-scoped helper

如果把这轮新增结论压成落地顺序，我会把第 25 节第 3 点再说得更硬一点：

1. 先修 autosave / recall / memory tools 的 session key propagation
   - 否则 memory 永远是 global bucket

2. 但 `/new` 的 scoped clear 必须作为同一条收敛链上的必做项
   - 一旦 autosave 真开始带 `session_id`
   - `clearAutoSaved()` 就不能继续用全局 `LIKE 'autosave_%'`
   - 必须升级成“只清当前 session 的 autosave”

3. 而且这不该只是一条 SQL 小修
   - 更好的 seam 是第 24 节已经收束出来的 `resetSession(...)`
   - 明确承担“清当前 session transcript/meta/autosave”的 destructive contract
   - CLI / REPL / TUI / gateway 都走同一条 helper

否则就会出现一个很危险的半成品状态：

- autosave 已经开始 session-aware
- 但 `/new` 还是 global delete

那时 bug 会从“跨 session 互相读”升级成“跨 session 互相删”。

所以这轮新增的最终结论是：

**`nullclaw` 现在的 `/new` 不只是一个实现细节粗糙的 slash command，而是 session runtime contract 还没真正成立的又一条实证。要复刻 `openclaw`，reset 必须和 autosave/recall 一样，被提升成同一条 session-scoped runtime seam。**
