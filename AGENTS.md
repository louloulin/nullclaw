# AGENTS.md — nullclaw Agent Engineering Protocol

This file defines the default working protocol for coding agents in this repository.

## 1) Project Overview

**nullclaw** is a Zig-first autonomous AI assistant runtime optimized for:
- Minimal binary size (target: < 1 MB ReleaseSmall)
- Minimal memory footprint (target: < 5 MB peak RSS)
- Zero dependencies beyond libc and optional SQLite
- Full feature parity with ZeroClaw (Rust reference)

**Core Architecture**: Vtable-driven and modular. All extensions implement vtable structs registered in factory functions.

**Extension Points**:
- `src/providers/root.zig` — AI model providers
- `src/channels/root.zig` — messaging channels
- `src/tools/root.zig` — tool execution
- `src/memory/root.zig` — memory backends
- `src/observability.zig` — observability hooks
- `src/runtime.zig` — execution environments
- `src/peripherals.zig` — hardware boards

**Build & Test**:
```bash
zig build                           # dev build
zig build -Doptimize=ReleaseSmall  # release build
zig build test --summary all        # run all tests
```

## 2) Architecture Constraints

**Critical Requirements**:

1. **Vtable Stability**:
   - Extension points use `ptr: *anyopaque` + `vtable: *const VTable`
   - Callers MUST own implementing struct (never return vtable pointing to temporary)
   - Features added via vtable implementation + factory registration

2. **Resource Limits**:
   - ReleaseSmall is the release target (every dependency has size cost)
   - Avoid libc calls, runtime allocations, large data tables without justification
   - MaxRSS during tests must stay under 50 MB

3. **Security-First Design**:
   - `src/gateway.zig`, `src/security/`, `src/tools/`, `src/runtime.zig` are critical surfaces
   - **Defaults**: Secure-by-default (pairing, HTTPS-only, allowlists, AEAD encryption)
   - **Required Rules**:
     - Deny-by-default for access/exposure boundaries
     - Never log secrets, tokens, or sensitive payloads
     - All outbound URLs must be HTTPS (HTTP rejected at tool layer)
     - Keep network/filesystem/shell scope minimal
     - Never silently weaken security policy

4. **Zig 0.15.2 API Baseline**:
   - HTTP: `std.http.Client.fetch()` with `std.Io.Writer.Allocating`
   - Child processes: `std.process.Child.init(argv, allocator)`, `.Pipe`
   - stdout: `std.fs.File.stdout().writer(&buf)` → `.interface` for print/flush
   - `std.io.getStdOut()` does NOT exist — use `std.fs.File.stdout()`
   - SQLite: linked via `/opt/homebrew/opt/sqlite/{lib,include}`
   - `ArrayListUnmanaged`: init with `.empty`, pass allocator to methods

5. **Test Requirements**:
   - All 1700+ tests must pass with zero leaks
   - Test suite uses `std.testing.allocator` (leak-detecting GPA)
   - `Config.load()` allocates — wrap in `std.heap.ArenaAllocator`
   - `ChaCha20Poly1305.decrypt` segfaults on tag failure with heap-allocated output on macOS — use stack buffer + `allocator.dupe()`
   - Tests must be deterministic (no real network, browsers, system state)
   - Use `builtin.is_test` to bypass side effects

## 3) Engineering Principles (Required)

### 3.1 KISS
- Prefer straightforward control flow over meta-programming
- Prefer explicit comptime branches over hidden dynamic behavior
- Keep error paths obvious and localized

### 3.2 YAGNI
- Do not add config keys, vtable methods, feature flags without concrete caller
- No speculative abstractions
- Keep unsupported paths explicit (`return error.NotSupported`)

### 3.3 DRY + Rule of Three
- Duplicate small local logic when it preserves clarity
- Extract shared helpers only after repeated, stable patterns (rule-of-three)
- Preserve module boundaries, avoid hidden coupling

### 3.4 Fail Fast + Explicit Errors
- Prefer explicit errors for unsupported/unsafe states
- Never silently broaden permissions/capabilities
- `builtin.is_test` guards acceptable to skip side effects (must be documented)

### 3.5 Secure by Default + Least Privilege
- Deny-by-default for access and exposure boundaries
- Never log secrets, raw tokens, or sensitive payloads
- All outbound URLs must be HTTPS (HTTP rejected at tool layer)
- Keep network/filesystem/shell scope minimal
- Never silently weaken security policy

### 3.6 Determinism + No Flaky Tests
- Tests must not spawn real network connections, open browsers, or depend on system state
- Use `builtin.is_test` to bypass side effects
- Tests must be reproducible across macOS and Linux

## 4) Repository Structure

```
src/
  main.zig              CLI entrypoint and command routing
  root.zig              module exports (lib root)
  agent.zig             orchestration loop
  config.zig            schema + config loading (~/.nullclaw/config.json)
  gateway.zig           webhook/HTTP gateway server
  onboard.zig           interactive setup wizard
  health.zig            component health registry
  runtime.zig           runtime adapters (native, docker, wasm, cloudflare)
  tunnel.zig            tunnel providers (cloudflared, ngrok, tailscale)
  skillforge.zig        skill discovery and integration
  migration.zig         memory migration
  hardware.zig          hardware discovery
  peripherals.zig       hardware peripherals (Arduino, STM32, RPi)
  security/             policy, pairing, secrets, sandbox
  memory/               SQLite + markdown backends, embeddings, vector
  providers/            22+ AI provider implementations
  channels/             11 channel implementations
  tools/                18 tool implementations
  agent/                agent loop, context, planner
```

**Risk Tiers**:
- **Low risk**: docs, comments, test additions, formatting
- **Medium risk**: most `src/**` behavior changes without boundary/security impact
- **High risk**: `src/security/**`, `src/gateway.zig`, `src/tools/**`, `src/runtime.zig`, config schema, vtable interfaces

## 5) Agent Workflow (Required)

1. **Read before write** — inspect existing module, vtable wiring, adjacent tests
2. **Define scope boundary** — one concern per change
3. **Implement minimal patch** — apply KISS/YAGNI/DRY rule-of-three
4. **Validate** — `zig build test --summary all` must show 0 failures, 0 leaks
5. **Document impact** — update comments/docs for behavior changes

### 5.1 Naming Contract

- Identifiers: `snake_case` (functions, variables, fields, modules, files)
- Types: `PascalCase` (structs, enums, unions)
- Constants: `SCREAMING_SNAKE_CASE` or `PascalCase` (context-dependent)
- Vtable implementers: `<Name>Provider`, `<Name>Channel`, `<Name>Tool`
- Factory keys: lowercase, stable, user-facing (`"openai"`, `"telegram"`)
- Tests: named by behavior (`subject_expected_behavior`)

### 5.2 Architecture Boundary Contract

- Extend via vtable implementations + factory wiring
- Dependency direction: inward to contracts (concrete implementations depend on vtable/config/util, not each other)
- Avoid cross-subsystem coupling
- Single-purpose modules: orchestration in `agent/`, transport in `channels/`, model I/O in `providers/`, policy in `security/`, execution in `tools/`

## 6) Change Playbooks

### 6.1 Adding a Provider
- Add `src/providers/<name>.zig` implementing `Provider.VTable` (`chatWithSystem`, `chat`, `supportsNativeTools`, `getName`, `deinit`)
- Register in `src/providers/root.zig` factory
- `chatImpl` extracts system/user from `request.messages`
- Add tests for vtable wiring, error paths, config parsing

### 6.2 Adding a Channel
- Add `src/channels/<name>.zig` implementing `Channel.VTable`
- Keep `send`, `listen`, `name`, `isConfigured` semantics consistent
- Cover auth/config/health behavior with tests

### 6.3 Adding a Tool
- Add `src/tools/<name>.zig` implementing `Tool.VTable` (`execute`, `name`, `description`, `parameters_json`)
- Validate and sanitize all inputs; return `ToolResult` (never panic)
- Add `builtin.is_test` guard for processes/network
- Register in `src/tools/root.zig`

### 6.4 Adding a Peripheral
- Implement `Peripheral` interface in `src/peripherals.zig`
- Expose `read`/`write` methods delegating to hardware I/O
- Use `probe-rs` CLI for STM32/Nucleo; serial JSON for Arduino
- Non-Linux platforms return `error.UnsupportedOperation`

### 6.5 Security/Runtime/Gateway Changes
- Include threat/risk notes in commit/PR
- Add/update tests for failure modes and boundaries
- Keep observability useful but non-sensitive (no secrets in logs)

## 7) Validation Matrix

**Required before commit**:
```bash
zig build test --summary all        # all tests pass, 0 leaks
```

**For release changes**:
```bash
zig build -Doptimize=ReleaseSmall  # compile clean
```

**By change type**:
- Docs/comments only: verify no broken code references
- Security/runtime/gateway/tools: include boundary/failure-mode test
- Provider additions: test vtable wiring + graceful failure without credentials

**Git Hooks** (activate once: `git config core.hooksPath .githooks`):
- `pre-commit`: `zig fmt --check src/` — blocks unformatted commits
- `pre-push`: `zig build test --summary all` — blocks failing tests

Bypass emergency: `git commit --no-verify` / `git push --no-verify`

## 8) Privacy and Sensitive Data

- Never commit real API keys, tokens, credentials, personal data, private URLs
- Use neutral placeholders in tests: `"test-key"`, `"example.com"`, `"user_a"`
- Test fixtures must be impersonal and system-focused
- Review `git diff --cached` before push for accidental sensitive strings

## 9) Anti-Patterns (Do Not)

- Do not add C dependencies or large Zig packages without justification (binary size)
- Do not return vtable interfaces pointing to temporaries (dangling pointer)
- Do not use `std.io.getStdOut()` (does not exist in Zig 0.15)
- Do not silently weaken security policy or access constraints
- Do not add speculative config/feature flags "just in case"
- Do not skip `defer allocator.free(...)` (every allocation must be freed)
- Do not use `ArrayListUnmanaged.writer()` as `?*Io.Writer` (incompatible types)
- Do not modify unrelated modules "while here"
- Do not include personal/sensitive information in tests, examples, docs, commits
- Do not use `SQLITE_TRANSIENT` in auto-translated C code (use `SQLITE_STATIC`)
- Do not use heap-allocated output buffers in `ChaCha20Poly1305.decrypt` (use stack + dupe)

## 10) Handoff Template

When handing off work, include:
1. What changed
2. What did not change
3. Validation run and results (`zig build test --summary all`)
4. Remaining risks/unknowns
5. Next recommended action

## 11) Vibe Coding Guardrails

Fast iterative mode:
- Keep each iteration reversible (small commits, clear rollback)
- Validate assumptions with code search before implementing
- Prefer deterministic behavior over clever shortcuts
- Do not "ship and hope" on security-sensitive paths
- If uncertain about Zig 0.15 API, check `src/` for existing patterns
- If uncertain about architecture, read vtable interface definition first
