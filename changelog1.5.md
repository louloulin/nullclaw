## 2026-03-17

- Wired the live memory backend into `tools.allTools(...)` so `memory_store`, `memory_recall`, and `memory_forget` can use the configured backend instead of always degrading to "backend not configured".
- Updated CLI, TUI, gateway, channel runtime, and main agent bootstrap paths to create memory before tool construction and pass it into the shared tool builder.
- Added a focused regression test in [`src/tools/root.zig`](/Users/louloulin/Documents/linchong/claw/nullclaw/src/tools/root.zig) to lock that a provided backend reaches model-visible memory tools.
- Propagated the durable runtime session key into `Agent.turn()` autosave and recall paths so session-managed turns no longer store or search memory with `session_id = null`.
- Scoped `/new` autosave cleanup to the active session by adding `SqliteMemory.clearAutoSavedForSession(...)` and wiring session-managed resets to use it instead of globally deleting every `autosave_%` row.
- Added SQLite/session regressions for session-scoped autosave cleanup plus `SessionManager` coverage that locks session-aware recall enrichment, session-scoped autosave persistence, and per-session `/new` behavior.
- Propagated the same durable session key into model-visible memory tool calls by attaching a hidden per-call session arg in `Agent.executeTool()` and teaching `memory_store`, `memory_recall`, and `memory_forget` to honor it.
- Hardened `memory_forget` so session-scoped tool calls only delete keys visible in the active session, preventing one durable local session from erasing another session's memory by key.
- Added focused memory tool regressions for hidden session-key store/recall/forget behavior and verified the live CLI with a fake compatible API: `local:session-a` could store and recall `shared_fact`, while `local:session-b` could neither forget nor recall that key.
