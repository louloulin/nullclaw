# 记忆系统

记忆系统是 NullClaw 的持久化知识存储层，提供智能召回能力，使 AI 助手能够跨会话和对话记忆上下文。

## 概述

NullClaw 的记忆系统基于三个核心原则设计：

1. **可插拔后端**：通过统一的 vtable 接口支持多种存储后端
2. **混合搜索**：结合 FTS5 关键词搜索与可选的向量语义相似度
3. **会话隔离**：记忆条目可限定在特定会话范围内

```
┌─────────────────────────────────────────────────────────────────┐
│                      记忆接口 (Memory Interface)                 │
│                  (store, recall, get, list, forget)             │
└─────────────────────────────────────────────────────────────────┘
                                │
        ┌───────────────────────┼───────────────────────┐
        ▼                       ▼                       ▼
┌───────────────┐     ┌─────────────────┐     ┌─────────────────┐
│    SQLite     │     │    Markdown     │     │     Lucid       │
│  (FTS5+Vec)   │     │   (文件)        │     │   (同步)        │
└───────────────┘     └─────────────────┘     └─────────────────┘
        │                       │                       │
        └───────────────────────┼───────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                       支持组件                                   │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐           │
│  │ 嵌入服务 │ │ 向量搜索 │ │ 清理维护 │ │ 分块器   │           │
│  │Provider  │ │ Vector   │ │ Hygiene  │ │ Chunker  │           │
│  └──────────┘ └──────────┘ └──────────┘ └──────────┘           │
└─────────────────────────────────────────────────────────────────┘
```

## 记忆后端

### SQLite 后端（推荐）

SQLite 后端提供最丰富的功能，支持 FTS5 全文搜索和向量嵌入。

**特性：**
- **FTS5 全文搜索**：BM25 算法进行关键词相关性评分
- **向量嵌入**：可选的语义相似度搜索
- **会话隔离**：按会话 ID 过滤记忆
- **Upsert 语义**：重复键自动更新
- **WAL 模式**：预写日志提升并发性能

**配置：**
```json
{
  "memory": {
    "backend": "sqlite",
    "db_path": "~/.config/nullclaw/memory.db",
    "embedding_provider": "openai",
    "embedding_model": "text-embedding-3-small",
    "embedding_dims": 1536
  }
}
```

**数据库架构：**
```sql
-- 核心记忆表
CREATE TABLE memories (
  id         TEXT PRIMARY KEY,
  key        TEXT NOT NULL UNIQUE,
  content    TEXT NOT NULL,
  category   TEXT NOT NULL DEFAULT 'core',
  session_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- FTS5 虚拟表用于搜索
CREATE VIRTUAL TABLE memories_fts USING fts5(
  key, content, content=memories, content_rowid=rowid
);

-- 嵌入向量存储用于向量搜索
CREATE TABLE memory_embeddings (
  memory_key  TEXT PRIMARY KEY,
  embedding   BLOB NOT NULL,
  updated_at  TEXT NOT NULL DEFAULT (datetime('now'))
);
```

### Markdown 后端

基于文件的存储，使用 markdown 文件。简单、可读性强、支持 git 版本控制。

**特性：**
- **人类可读**：纯 markdown 文件
- **核心记忆**：`MEMORY.md` 用于精心维护的长期记忆
- **每日日志**：`memory/YYYY-MM-DD.md` 用于按时间记录
- **只增不改**：`forget()` 为空操作以保留审计记录

**文件布局：**
```
workspace/
├── MEMORY.md              # 核心记忆（精心维护）
└── memory/
    ├── 2024-01-15.md      # 每日日志
    ├── 2024-01-16.md
    └── archive/           # 归档的每日文件
        ├── 2024-01-01.md
        └── ...
```

**配置：**
```json
{
  "memory": {
    "backend": "markdown",
    "workspace_dir": "~/.config/nullclaw"
  }
}
```

### Lucid 后端

基于 SQLite 的后端，通过 Lucid CLI 实现跨项目记忆同步。

**特性：**
- 所有 SQLite 后端功能
- 跨项目记忆同步
- 工作区间共享知识

**配置：**
```json
{
  "memory": {
    "backend": "lucid",
    "db_path": "~/.config/nullclaw/memory.db"
  }
}
```

### None 后端

禁用持久化记忆。适用于无状态操作或测试场景。

**配置：**
```json
{
  "memory": {
    "backend": "none"
  }
}
```

## 记忆接口

所有后端实现统一的 `Memory` vtable 接口：

```zig
pub const Memory = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        store: *const fn (ptr: *anyopaque, key: []const u8, content: []const u8, category: MemoryCategory, session_id: ?[]const u8) anyerror!void,
        recall: *const fn (ptr: *anyopaque, allocator: Allocator, query: []const u8, limit: usize, session_id: ?[]const u8) anyerror![]MemoryEntry,
        get: *const fn (ptr: *anyopaque, allocator: Allocator, key: []const u8) anyerror!?MemoryEntry,
        list: *const fn (ptr: *anyopaque, allocator: Allocator, category: ?MemoryCategory, session_id: ?[]const u8) anyerror![]MemoryEntry,
        forget: *const fn (ptr: *anyopaque, key: []const u8) anyerror!bool,
        count: *const fn (ptr: *anyopaque) anyerror!usize,
        healthCheck: *const fn (ptr: *anyopaque) bool,
        deinit: *const fn (ptr: *anyopaque) void,
    };
};
```

### 操作

| 方法 | 描述 |
|------|------|
| `store(key, content, category, session_id)` | 存储记忆条目（重复键时更新） |
| `recall(query, limit, session_id)` | 按查询搜索记忆（混合 FTS5 + 向量） |
| `get(key)` | 按键获取特定记忆 |
| `list(category, session_id)` | 列出所有记忆，可选过滤 |
| `forget(key)` | 删除记忆条目 |
| `count()` | 获取记忆总数 |
| `healthCheck()` | 验证后端是否正常运行 |

## 记忆类别

记忆按类别组织，用于过滤和优先级排序：

| 类别 | 用途 | 保留策略 |
|------|------|----------|
| `core` | 关于用户/工作空间的永久性事实 | 永久保留 |
| `daily` | 基于时间的条目、日志 | 7 天后归档 |
| `conversation` | 对话上下文 | 30 天后清理 |
| `custom` | 用户自定义类别 | 可配置 |

```zig
pub const MemoryCategory = union(enum) {
    core,
    daily,
    conversation,
    custom: []const u8,
};
```

## 记忆条目结构

每条记忆包含：

```zig
pub const MemoryEntry = struct {
    id: []const u8,           // 唯一标识符
    key: []const u8,          // 查找键（唯一）
    content: []const u8,      // 记忆内容
    category: MemoryCategory, // 分类
    timestamp: []const u8,    // 创建时间戳
    session_id: ?[]const u8,  // 可选会话范围
    score: ?f64,              // 搜索相关性分数
};
```

## 混合搜索

SQLite 后端支持混合搜索，结合关键词和语义相似度：

```
查询 → ┬→ FTS5（BM25 关键词评分）
       └→ 向量（余弦相似度）
              ↓
         加权合并（可配置）
              ↓
         排序结果
```

**搜索流程：**
1. **FTS5 搜索**：BM25 算法评分关键词相关性
2. **向量搜索**：基于嵌入向量的余弦相似度
3. **混合合并**：加权组合分数
4. **排序**：按最终分数排列结果

**配置：**
```json
{
  "memory": {
    "hybrid_search": {
      "vector_weight": 0.7,
      "keyword_weight": 0.3
    }
  }
}
```

## 嵌入服务提供商

向量搜索需要嵌入服务将文本转换为向量。

### OpenAI 嵌入

```json
{
  "memory": {
    "embedding_provider": "openai",
    "embedding_model": "text-embedding-3-small",
    "embedding_dims": 1536
  }
}
```

### 自定义嵌入端点

```json
{
  "memory": {
    "embedding_provider": "custom:https://api.example.com/v1",
    "embedding_model": "custom-embedding",
    "embedding_dims": 768
  }
}
```

### 禁用嵌入（仅关键词）

```json
{
  "memory": {
    "embedding_provider": "none"
  }
}
```

## 记忆清理

自动清理旧记忆，防止无限增长：

| 操作 | 默认值 | 描述 |
|------|--------|------|
| 归档每日文件 | 7 天 | 将旧 `.md` 文件移至 `archive/` |
| 清除归档 | 30 天 | 删除超过保留期的归档文件 |
| 清理对话 | 30 天 | 移除旧的对话条目 |

**配置：**
```json
{
  "memory": {
    "hygiene_enabled": true,
    "archive_after_days": 7,
    "purge_after_days": 30,
    "conversation_retention_days": 30
  }
}
```

**清理报告：**
```zig
pub const HygieneReport = struct {
    archived_memory_files: u64 = 0,
    purged_memory_archives: u64 = 0,
    pruned_conversation_rows: u64 = 0,
};
```

## 会话隔离

记忆可限定在特定会话范围内，支持多租户或多对话场景：

```zig
// 存储会话范围内的记忆
try memory.store("pref_lang", "偏好 Zig", .core, "session-abc");

// 仅召回会话记忆
const results = try memory.recall(allocator, "语言", 10, "session-abc");

// 列出会话记忆
const entries = try memory.list(allocator, null, "session-abc");
```

**应用场景：**
- 多用户环境
- 项目特定上下文
- 对话隔离
- 使用临时会话进行测试

## 文档分块

大型文档自动分块以优化搜索：

```zig
pub const Chunk = struct {
    id: []const u8,
    source_path: []const u8,
    content: []const u8,
    start_line: usize,
    end_line: usize,
    token_count: usize,
};
```

**分块策略：**
- 按 markdown 标题分割（`#`、`##` 等）
- 尊重段落边界
- 目标分块大小：约 500 tokens
- 重叠以保持上下文连续性

## 记忆快照

导出和导入记忆用于备份或迁移：

```zig
// 导出快照
const snapshot = try exportSnapshot(allocator, memory);

// 导入到新后端
try hydrateFromSnapshot(allocator, new_memory, snapshot);

// 检查是否需要恢复
if (shouldHydrate(memory)) {
    try hydrateFromSnapshot(allocator, memory, snapshot);
}
```

## 响应缓存

记忆系统包含响应缓存用于 LLM 去重：

```zig
pub const ResponseCache = struct {
    pub fn get(self: *Self, prompt_hash: []const u8) ?[]const u8;
    pub fn set(self: *Self, prompt_hash: []const u8, response: []const u8) void;
    pub fn clear(self: *Self) void;
};
```

## 向量操作

语义搜索的核心向量操作：

### 余弦相似度

```zig
/// 返回 0.0-1.0 的相似度（1.0 = 完全相同）
pub fn cosineSimilarity(a: []const f32, b: []const f32) f32;
```

### 序列化

```zig
/// 将向量转换为字节用于存储
pub fn vecToBytes(allocator: Allocator, v: []const f32) ![]u8;

/// 将字节转换回向量
pub fn bytesToVec(allocator: Allocator, bytes: []const u8) ![]f32;
```

### 混合合并

```zig
/// 加权融合向量和关键词结果
pub fn hybridMerge(
    allocator: Allocator,
    vector_results: []const IdScore,
    keyword_results: []const IdScore,
    vector_weight: f32,
    keyword_weight: f32,
    limit: usize,
) ![]ScoredResult;
```

## CLI 命令

### 查看记忆

```bash
# 列出所有记忆
nullclaw memory list

# 按类别过滤
nullclaw memory list --category core

# 搜索记忆
nullclaw memory search "zig 编程"
```

### 管理记忆

```bash
# 存储记忆
nullclaw memory store "用户偏好" "偏好暗色模式" --category core

# 获取特定记忆
nullclaw memory get "用户偏好"

# 删除记忆
nullclaw memory forget "旧偏好"

# 清除自动保存的记忆（用于 /new）
nullclaw memory clear-autosave
```

### 维护

```bash
# 手动运行清理
nullclaw memory hygiene

# 重建 FTS5 索引
nullclaw memory reindex

# 导出快照
nullclaw memory export snapshot.json

# 导入快照
nullclaw memory import snapshot.json
```

## 配置参考

### 完整记忆配置

```json
{
  "memory": {
    "backend": "sqlite",
    "db_path": "~/.config/nullclaw/memory.db",
    "auto_save": true,
    "embedding_provider": "openai",
    "embedding_model": "text-embedding-3-small",
    "embedding_dims": 1536,
    "hygiene_enabled": true,
    "archive_after_days": 7,
    "purge_after_days": 30,
    "conversation_retention_days": 30,
    "hybrid_search": {
      "vector_weight": 0.7,
      "keyword_weight": 0.3
    },
    "chunking": {
      "enabled": true,
      "target_tokens": 500,
      "overlap_tokens": 50
    }
  }
}
```

## 最佳实践

### 记忆类别

- 使用 `core` 存储永久性事实（用户偏好、项目上下文）
- 使用 `daily` 记录基于时间的日志和观察
- 使用 `conversation` 存储对话上下文（自动清理）
- 创建自定义类别用于特定领域的分组

### 键命名

- 使用描述性的层次化键名：`project_nullclaw_lang`、`user_theme`
- 为临时数据包含时间戳：`conv_1700000000_abc123`
- 为自动保存条目添加前缀：`autosave_user_1000`、`autosave_assistant_1001`

### 会话管理

- 始终为隔离上下文提供 `session_id`
- 对全局、跨会话记忆使用 null `session_id`
- 开始新对话时清除自动保存的记忆

### 性能优化

- 定期运行清理以防止无限增长
- 如果搜索质量下降，重建 FTS5 索引
- 使用嵌入缓存避免重复 API 调用
- 对于 git 跟踪的配置，考虑使用 markdown 后端

## 相关内容

- [架构](./architecture.md) — 整体系统设计
- [配置](./configuration.md) — 完整配置参考
- [工具](./tools.md) — 记忆相关工具（`memory_store`、`memory_recall`）
