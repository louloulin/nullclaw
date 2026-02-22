# Memory System

The Memory System is NullClaw's persistent knowledge storage layer, providing intelligent recall capabilities that enable the AI assistant to remember context across sessions and conversations.

## Overview

NullClaw's memory system is designed with three core principles:

1. **Pluggable Backends**: Multiple storage backends with a common vtable interface
2. **Hybrid Search**: Combines FTS5 keyword search with optional vector similarity
3. **Session Isolation**: Memory entries can be scoped to specific sessions

```
┌─────────────────────────────────────────────────────────────────┐
│                      Memory Interface                           │
│                  (store, recall, get, list, forget)             │
└─────────────────────────────────────────────────────────────────┘
                                │
        ┌───────────────────────┼───────────────────────┐
        ▼                       ▼                       ▼
┌───────────────┐     ┌─────────────────┐     ┌─────────────────┐
│    SQLite     │     │    Markdown     │     │     Lucid       │
│  (FTS5+Vec)   │     │   (Files)       │     │   (Sync)        │
└───────────────┘     └─────────────────┘     └─────────────────┘
        │                       │                       │
        └───────────────────────┼───────────────────────┘
                                ▼
┌─────────────────────────────────────────────────────────────────┐
│                    Supporting Components                         │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐           │
│  │Embeddings│ │ Vector   │ │ Hygiene  │ │ Chunker  │           │
│  │ Provider │ │ Search   │ │ (Cleanup)│ │ (Split)  │           │
│  └──────────┘ └──────────┘ └──────────┘ └──────────┘           │
└─────────────────────────────────────────────────────────────────┘
```

## Memory Backends

### SQLite Backend (Recommended)

The SQLite backend provides the most feature-rich storage with FTS5 full-text search and vector embedding support.

**Features:**
- **FTS5 Full-Text Search**: BM25 scoring for keyword relevance
- **Vector Embeddings**: Optional semantic similarity search
- **Session Isolation**: Filter memories by session ID
- **Upsert Semantics**: Automatic update on duplicate keys
- **WAL Mode**: Write-ahead logging for better concurrency

**Configuration:**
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

**Database Schema:**
```sql
-- Core memories table
CREATE TABLE memories (
  id         TEXT PRIMARY KEY,
  key        TEXT NOT NULL UNIQUE,
  content    TEXT NOT NULL,
  category   TEXT NOT NULL DEFAULT 'core',
  session_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- FTS5 virtual table for search
CREATE VIRTUAL TABLE memories_fts USING fts5(
  key, content, content=memories, content_rowid=rowid
);

-- Embedding storage for vector search
CREATE TABLE memory_embeddings (
  memory_key  TEXT PRIMARY KEY,
  embedding   BLOB NOT NULL,
  updated_at  TEXT NOT NULL DEFAULT (datetime('now'))
);
```

### Markdown Backend

File-based memory storage using markdown files. Simple, human-readable, and git-friendly.

**Features:**
- **Human-Readable**: Plain markdown files
- **Core Memory**: `MEMORY.md` for curated long-term memory
- **Daily Logs**: `memory/YYYY-MM-DD.md` for time-based entries
- **Append-Only**: `forget()` is a no-op to preserve audit trail

**File Layout:**
```
workspace/
├── MEMORY.md              # Core memories (curated)
└── memory/
    ├── 2024-01-15.md      # Daily log
    ├── 2024-01-16.md
    └── archive/           # Archived daily files
        ├── 2024-01-01.md
        └── ...
```

**Configuration:**
```json
{
  "memory": {
    "backend": "markdown",
    "workspace_dir": "~/.config/nullclaw"
  }
}
```

### Lucid Backend

SQLite-based backend with cross-project memory synchronization via the Lucid CLI.

**Features:**
- All SQLite backend features
- Cross-project memory sync
- Shared knowledge across workspaces

**Configuration:**
```json
{
  "memory": {
    "backend": "lucid",
    "db_path": "~/.config/nullclaw/memory.db"
  }
}
```

### None Backend

Disables persistent memory. Useful for stateless operation or testing.

**Configuration:**
```json
{
  "memory": {
    "backend": "none"
  }
}
```

## Memory Interface

All backends implement the common `Memory` vtable interface:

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

### Operations

| Method | Description |
|--------|-------------|
| `store(key, content, category, session_id)` | Store a memory entry (upsert on duplicate key) |
| `recall(query, limit, session_id)` | Search memories by query (hybrid FTS5 + vector) |
| `get(key)` | Retrieve a specific memory by key |
| `list(category, session_id)` | List all memories, optionally filtered |
| `forget(key)` | Delete a memory entry |
| `count()` | Get total memory count |
| `healthCheck()` | Verify backend is operational |

## Memory Categories

Memories are organized into categories for filtering and prioritization:

| Category | Purpose | Retention |
|----------|---------|-----------|
| `core` | Permanent facts about user/workspace | Permanent |
| `daily` | Time-based entries, logs | Archive after 7 days |
| `conversation` | Conversation context | Prune after 30 days |
| `custom` | User-defined categories | Configurable |

```zig
pub const MemoryCategory = union(enum) {
    core,
    daily,
    conversation,
    custom: []const u8,
};
```

## Memory Entry Structure

Each memory entry contains:

```zig
pub const MemoryEntry = struct {
    id: []const u8,           // Unique identifier
    key: []const u8,          // Lookup key (unique)
    content: []const u8,      // Memory content
    category: MemoryCategory, // Classification
    timestamp: []const u8,    // Creation timestamp
    session_id: ?[]const u8,  // Optional session scope
    score: ?f64,              // Search relevance score
};
```

## Hybrid Search

The SQLite backend supports hybrid search combining keyword and semantic similarity:

```
Query → ┬→ FTS5 (BM25 keyword scoring)
        └→ Vector (cosine similarity)
              ↓
         Weighted merge (configurable)
              ↓
         Ranked results
```

**Search Flow:**
1. **FTS5 Search**: BM25 algorithm scores keyword relevance
2. **Vector Search**: Cosine similarity on embedding vectors
3. **Hybrid Merge**: Weighted combination of scores
4. **Ranking**: Results sorted by final score

**Configuration:**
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

## Embedding Providers

Vector search requires an embedding provider to convert text to vectors.

### OpenAI Embeddings

```json
{
  "memory": {
    "embedding_provider": "openai",
    "embedding_model": "text-embedding-3-small",
    "embedding_dims": 1536
  }
}
```

### Custom Embedding Endpoints

```json
{
  "memory": {
    "embedding_provider": "custom:https://api.example.com/v1",
    "embedding_model": "custom-embedding",
    "embedding_dims": 768
  }
}
```

### No Embeddings (Keyword-Only)

```json
{
  "memory": {
    "embedding_provider": "none"
  }
}
```

## Memory Hygiene

Automatic cleanup of old memories to prevent unbounded growth:

| Operation | Default | Description |
|-----------|---------|-------------|
| Archive daily files | 7 days | Move old `.md` files to `archive/` |
| Purge archives | 30 days | Delete archived files beyond retention |
| Prune conversations | 30 days | Remove old conversation entries |

**Configuration:**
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

**Hygiene Report:**
```zig
pub const HygieneReport = struct {
    archived_memory_files: u64 = 0,
    purged_memory_archives: u64 = 0,
    pruned_conversation_rows: u64 = 0,
};
```

## Session Isolation

Memories can be scoped to specific sessions for multi-tenant or multi-conversation scenarios:

```zig
// Store session-scoped memory
try memory.store("pref_lang", "Prefers Zig", .core, "session-abc");

// Recall only session memories
const results = try memory.recall(allocator, "language", 10, "session-abc");

// List session memories
const entries = try memory.list(allocator, null, "session-abc");
```

**Use Cases:**
- Multi-user environments
- Project-specific context
- Conversation isolation
- Testing with temporary sessions

## Document Chunking

Large documents are automatically chunked for better search:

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

**Chunking Strategy:**
- Split on markdown headings (`#`, `##`, etc.)
- Respect paragraph boundaries
- Target chunk size: ~500 tokens
- Overlap for context continuity

## Memory Snapshot

Export and import memories for backup or migration:

```zig
// Export snapshot
const snapshot = try exportSnapshot(allocator, memory);

// Import to new backend
try hydrateFromSnapshot(allocator, new_memory, snapshot);

// Check if hydration needed
if (shouldHydrate(memory)) {
    try hydrateFromSnapshot(allocator, memory, snapshot);
}
```

## Response Cache

The memory system includes a response cache for LLM deduplication:

```zig
pub const ResponseCache = struct {
    pub fn get(self: *Self, prompt_hash: []const u8) ?[]const u8;
    pub fn set(self: *Self, prompt_hash: []const u8, response: []const u8) void;
    pub fn clear(self: *Self) void;
};
```

## Vector Operations

Core vector operations for semantic search:

### Cosine Similarity

```zig
/// Returns 0.0–1.0 for similarity (1.0 = identical)
pub fn cosineSimilarity(a: []const f32, b: []const f32) f32;
```

### Serialization

```zig
/// Convert vector to bytes for storage
pub fn vecToBytes(allocator: Allocator, v: []const f32) ![]u8;

/// Convert bytes back to vector
pub fn bytesToVec(allocator: Allocator, bytes: []const u8) ![]f32;
```

### Hybrid Merge

```zig
/// Combine vector and keyword results with weighted fusion
pub fn hybridMerge(
    allocator: Allocator,
    vector_results: []const IdScore,
    keyword_results: []const IdScore,
    vector_weight: f32,
    keyword_weight: f32,
    limit: usize,
) ![]ScoredResult;
```

## CLI Commands

### View Memories

```bash
# List all memories
nullclaw memory list

# Filter by category
nullclaw memory list --category core

# Search memories
nullclaw memory search "zig programming"
```

### Manage Memories

```bash
# Store a memory
nullclaw memory store "user_preference" "Prefers dark mode" --category core

# Get a specific memory
nullclaw memory get "user_preference"

# Delete a memory
nullclaw memory forget "old_preference"

# Clear auto-saved memories (for /new)
nullclaw memory clear-autosave
```

### Maintenance

```bash
# Run hygiene manually
nullclaw memory hygiene

# Rebuild FTS5 index
nullclaw memory reindex

# Export snapshot
nullclaw memory export snapshot.json

# Import snapshot
nullclaw memory import snapshot.json
```

## Configuration Reference

### Full Memory Configuration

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

## Best Practices

### Memory Categories

- Use `core` for permanent facts (user preferences, project context)
- Use `daily` for time-based logs and observations
- Use `conversation` for dialogue context (auto-pruned)
- Create custom categories for domain-specific grouping

### Key Naming

- Use descriptive, hierarchical keys: `project_nullclaw_lang`, `user_theme`
- Include timestamps for ephemeral data: `conv_1700000000_abc123`
- Prefix auto-saved entries: `autosave_user_1000`, `autosave_assistant_1001`

### Session Management

- Always provide `session_id` for isolated contexts
- Use null `session_id` for global, cross-session memories
- Clear auto-saved memories when starting fresh conversations

### Performance

- Run hygiene regularly to prevent unbounded growth
- Rebuild FTS5 index if search quality degrades
- Use embedding cache to avoid redundant API calls
- Consider markdown backend for git-tracked configurations

## See Also

- [Architecture](./architecture.md) — Overall system design
- [Configuration](./configuration.md) — Full configuration reference
- [Tools](./tools.md) — Memory-related tools (`memory_store`, `memory_recall`)
