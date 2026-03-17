## 2026-03-17

- Wired the live memory backend into `tools.allTools(...)` so `memory_store`, `memory_recall`, and `memory_forget` can use the configured backend instead of always degrading to "backend not configured".
- Updated CLI, TUI, gateway, channel runtime, and main agent bootstrap paths to create memory before tool construction and pass it into the shared tool builder.
- Added a focused regression test in [`src/tools/root.zig`](/Users/louloulin/Documents/linchong/claw/nullclaw/src/tools/root.zig) to lock that a provided backend reaches model-visible memory tools.
