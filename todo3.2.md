# TODO 3.2: Agent Implementation Optimization Plan

## 1. Current Agent Implementation Analysis

### 1.1 Core Components (src/agent/)

| Module | Lines | Purpose |
|--------|-------|---------|
| root.zig | 1640+ | Main Agent struct with turn loop, tool execution, history management |
| registry.zig | 470+ | Multi-agent routing with factory pattern |
| binding.zig | 894 | Agent binding system (4 types: peer/channel/account/role) |
| messaging.zig | 700+ | Agent间消息传递系统 |
| lifecycle.zig | ~300 | Lifecycle management hooks |
| state_machine.zig | ~250 | Agent状态机 |
| error_recovery.zig | ~200 | Error recovery strategy with exponential backoff |
| dispatcher.zig | ~400 | Tool call parsing and formatting |
| compaction.zig | ~350 | History compaction/trimming |
| subagent.zig | ~420 | Background task execution |

### 1.2 Existing Features

**Completed Phases:**
- ✅ Phase 2.3: Agent messaging system
- ✅ Phase 2.4: Dynamic plugin loading
- ✅ Phase 2.6: Lifecycle management
- ✅ Phase 2.7: Error recovery strategy
- ✅ Phase 2.8: Streaming optimization

### 1.3 Strengths

1. **Comprehensive architecture**: Full-featured agent with memory, tools, providers
2. **Multi-agent support**: Registry + binding for routing multiple agents
3. **Error handling**: Retry with exponential backoff, context compaction
4. **Observability**: Built-in event tracking
5. **Memory integration**: Multiple backends (SQLite, vector, etc.)
6. **Tool system**: 18+ tools with vtable interface

### 1.4 Areas for Optimization

1. **Complexity**: 10+ submodules vs pi-mono's 4-layer minimal design
2. **System prompt**: Likely >1000 tokens (pi-mono target)
3. **Tool set**: 18+ tools vs pi-mono's 4 primitives
4. **Session management**: Flat history vs pi-mono's tree structure

---

## 2. Pi-mono Architecture Reference

### 2.1 Four Core Tools (pi-mono)

```typescript
// Minimal tool set - everything else composes from these 4
read    // Read file content (text/images), line ranges
write   // Create/overwrite files, auto-create directories
edit    // Precise text replacement (exact oldText match)
bash    // Execute commands, stdout/stderr, timeout
```

### 2.2 Four-Layer Architecture

```
┌─────────────────────────────────────┐
│ pi-coding-agent (CLI Layer)         │  Session management, topics, context files
├─────────────────────────────────────┤
│ pi-tui (Terminal UI)               │  Differential rendering, components
├─────────────────────────────────────┤
│ pi-agent-core (Agent Logic)         │  Tool execution, event streams, validation
├─────────────────────────────────────┤
│ pi-ai (LLM Abstraction)            │  Multi-provider API, context switching
└─────────────────────────────────────┘
```

### 2.3 Design Principles ("Not To Do")

- ❌ No MCP support (CLI + README approach)
- ❌ No black-box sub-agents (use bash for transparency)
- ❌ No built-in planning mode (write to files instead)
- ❌ No built-in TODO system (use TODO.md file)

### 2.4 Session Tree Structure

- Parent-child session relationships
- JSONL storage format
- Branching via `/fork` command
- Viewable with `/tree` command

---

## 3. Optimization Recommendations

### 3.1 Short-term Optimizations (Phase 3.1)

| Priority | Item | Description | Impact |
|----------|------|-------------|--------|
| P0 | Simplify system prompt | Target <1000 tokens, remove redundant instructions | Token savings |
| P1 | Streamline tool instructions | Dynamic loading instead of static list | Token savings |
| P2 | Add session tree structure | Parent-child session relationships | Better context |
| P2 | Optimize history compaction | More aggressive summarization | Context efficiency |

### 3.2 Medium-term Improvements (Phase 3.2)

| Priority | Item | Description | Impact |
|----------|------|-------------|--------|
| P1 | Add minimal planning mode | Write plan to file instead of internal | Flexibility |
| P2 | Session branching | Support /fork and /tree commands | Multi-task |
| P3 | Reduce agent modules | Consolidate similar functionality | Maintainability |

### 3.3 Long-term Vision (Phase 3.3+)

| Priority | Item | Description | Impact |
|----------|------|-------------|--------|
| P2 | Core tool abstraction | Compose 4 primitives, specialize others | Minimalism |
| P3 | Optional MCP integration | On-demand, not default | Compatibility |

---

## 4. Implementation Plan

### 4.1 Phase 3.1: System Prompt Optimization

**Goal**: Reduce system prompt from ~2000+ to <1000 tokens

**Tasks**:
- [ ] 3.1.1: Analyze current system prompt size
- [ ] 3.1.2: Identify redundant instructions
- [ ] 3.1.3: Create minimal core instructions
- [ ] 3.1.4: Add dynamic tool reference (load from tool metadata)

**Files**:
- `src/agent/prompt.zig`

### 4.2 Phase 3.2: Session Tree Structure

**Goal**: Add parent-child session relationships

**Tasks**:
- [ ] 3.2.1: Add parent_session_id to OwnedMessage
- [ ] 3.2.2: Implement session branching in Agent
- [ ] 3.2.3: Add /fork slash command
- [ ] 3.2.4: Add /tree command to view session tree

**Files**:
- `src/agent/root.zig`
- `src/agent/cli.zig`

### 4.3 Phase 3.3: Minimal Planning Mode

**Goal**: Allow agent to write plans to files instead of internal state

**Tasks**:
- [ ] 3.3.1: Add "write plan" tool wrapper
- [ ] 3.3.2: Integrate with prompt system
- [ ] 3.3.3: Add /plan slash command

**Files**:
- `src/agent/prompt.zig`
- `src/agent/root.zig`

---

## 5. Design Principles for Optimization

1. **Minimalism first**: Only add what's necessary
2. **Backward compatibility**: Don't break existing functionality
3. **Token efficiency**: Every token must earn its place
4. **Composability**: Tools should compose, not duplicate
5. **Transparency**: Agent decisions should be traceable

---

## 6. Risks and Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Breaking existing tools | High | Keep tool vtable, add wrapper layer |
| Context loss | Medium | Maintain full history, add optional summarization |
| Performance regression | Low | Benchmark before/after |

---

## 7. Success Metrics

- System prompt <1000 tokens (currently estimated ~2000+)
- Token usage reduction: 20-30% for typical conversations
- Session tree operations: /fork, /tree working
- All existing tests pass

---

## 8. References

- Pi-mono architecture: https://github.com/badlogic/pi-mono
- OpenClaw (210k+ stars): https://github.com/badlogic/open-cli
- Analysis source: blog.csdn.net/u013970991/article/details/158379856

---

*Document Version: 1.0*
*Created: 2026-02-28*
*Objective: Analyze agent implementation, compare with pi-mono, create optimization plan*
