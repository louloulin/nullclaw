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
