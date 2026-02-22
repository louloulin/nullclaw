# Development

This guide covers building NullClaw from source, setting up a development environment, testing, and contributing to the project.

## Prerequisites

### Required

| Dependency | Version | Purpose |
|------------|---------|---------|
| **Zig** | 0.15.2 | Compiler and build system |
| **libc** | Any | C runtime (system provided) |

### Optional

| Dependency | Purpose |
|------------|---------|
| **SQLite3** | Included as dependency; enabled for FTS5 |
| **Docker** | Containerized runtime testing |
| **strip** (macOS) | Binary size optimization |

## Building

### Quick Start

```bash
# Clone the repository
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw

# Development build (debug symbols, ~2 MB)
zig build

# Production build (smallest, 678 KB)
zig build -Doptimize=ReleaseSmall

# Production build (fastest, ~1.5 MB)
zig build -Doptimize=ReleaseFast

# Production build (safe, ~1 MB)
zig build -Doptimize=ReleaseSafe
```

### Build Output

```bash
# Binary location
zig-out/bin/nullclaw

# Run without global install
zig-out/bin/nullclaw --version
zig-out/bin/nullclaw status
```

### Build Modes

| Mode | Flag | Binary Size | Speed | Use Case |
|------|------|-------------|-------|----------|
| Debug | (default) | ~2 MB | Slow | Development |
| ReleaseSmall | `-Doptimize=ReleaseSmall` | 678 KB | Fast | Embedded/Production |
| ReleaseFast | `-Doptimize=ReleaseFast` | ~1.5 MB | Fastest | Benchmarking |
| ReleaseSafe | `-Doptimize=ReleaseSafe` | ~1 MB | Fast | Production (with safety checks) |

### Custom Version

```bash
# Embed custom version string
zig build -Dversion=2026.3.1-custom
```

### Cross-Compilation

```bash
# Linux ARM64 (for Termux, Raspberry Pi, etc.)
zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSmall

# Windows from Linux/macOS
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall

# Linux from macOS (static musl)
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSmall
```

### Build System

NullClaw uses Zig's built-in build system (`build.zig`). Key features:

- **SQLite3 dependency**: Automatically fetched and compiled with FTS5 enabled
- **Module system**: Library module (`nullclaw`) can be imported by other Zig projects
- **Version embedding**: Build-time version string injection
- **Post-build strip**: macOS binaries are stripped for minimal size

## Testing

NullClaw has **2,843 tests** covering all subsystems.

### Run All Tests

```bash
# Run full test suite with summary
zig build test --summary all

# Run with verbose output
zig build test --verbose
```

### Run Specific Tests

```bash
# Filter by test name pattern
zig build test --filter "memory"
zig build test --filter "provider"
zig build test --filter "channel"

# Run tests for specific module
zig build test --filter "sqlite"
zig build test --filter "sandbox"
```

### Test Categories

| Category | Coverage | Location |
|----------|----------|----------|
| **Providers** | API format, streaming, error handling | `src/providers/*.zig` |
| **Memory** | Store, recall, search, hygiene, snapshots | `src/memory/*.zig` |
| **Tools** | Argument parsing, execution, results | `src/tools/*.zig` |
| **Security** | Encryption, sandbox, audit, pairing | `src/security/*.zig` |
| **Agent** | Turn loop, compaction, tool dispatch | `src/agent/*.zig` |
| **Channels** | Message format, send/receive | `src/channels/*.zig` |
| **Gateway** | HTTP endpoints, rate limiting, WebSocket | `src/gateway.zig`, `src/websocket.zig` |
| **Config** | Parsing, validation, defaults | `src/config*.zig` |

### Test Patterns

Each module includes inline tests using Zig's `test` blocks:

```zig
test "memory store and recall" {
    const allocator = testing.allocator;
    var mem = try SQLiteMemory.init(allocator, ":memory:");
    defer mem.deinit();

    try mem.store("key1", "content here", null);
    const results = try mem.recall("content", 5);
    try testing.expect(results.len > 0);
}
```

## Project Structure

```
nullclaw/
├── build.zig              # Build configuration
├── src/
│   ├── main.zig           # CLI entry point, argument parsing
│   ├── root.zig           # Module hierarchy (public API)
│   ├── config.zig         # Config loader + 30 sub-structs
│   ├── config_types.zig   # Config type definitions
│   ├── config_parse.zig   # JSON parsing utilities
│   │
│   ├── agent.zig          # Agent core
│   ├── agent/
│   │   ├── cli.zig        # REPL and CLI interface
│   │   ├── compaction.zig # Context window management
│   │   ├── dispatcher.zig # Tool call routing
│   │   ├── memory_loader.zig
│   │   ├── prompt.zig     # System prompt construction
│   │   └── root.zig       # Agent struct, turn loop
│   │
│   ├── providers/         # AI provider implementations
│   │   ├── root.zig       # Provider interface
│   │   ├── factory.zig    # Provider creation
│   │   ├── openai.zig
│   │   ├── anthropic.zig
│   │   ├── gemini.zig
│   │   ├── ollama.zig
│   │   └── ...            # 22+ providers
│   │
│   ├── memory/            # Storage backends
│   │   ├── root.zig       # Memory interface
│   │   ├── sqlite.zig     # SQLite + FTS5 + vector
│   │   ├── markdown.zig   # MEMORY.md backend
│   │   ├── embeddings.zig # Embedding provider
│   │   ├── vector.zig     # Cosine similarity
│   │   ├── hygiene.zig    # Memory cleanup
│   │   └── snapshot.zig   # Export/import
│   │
│   ├── channels/          # Messaging platforms
│   │   ├── root.zig       # Channel interface
│   │   ├── dispatch.zig   # Channel routing
│   │   ├── telegram.zig
│   │   ├── discord.zig
│   │   ├── slack.zig
│   │   └── ...            # 13 channels
│   │
│   ├── tools/             # Tool implementations
│   │   ├── root.zig       # Tool interface
│   │   └── ...            # 18+ tools
│   │
│   ├── security/          # Security subsystem
│   │   ├── root.zig
│   │   ├── sandbox.zig    # Sandbox interface
│   │   ├── landlock.zig   # Linux LSM
│   │   ├── firejail.zig
│   │   ├── bubblewrap.zig
│   │   ├── docker.zig
│   │   ├── secrets.zig    # ChaCha20-Poly1305
│   │   ├── audit.zig
│   │   └── pairing.zig
│   │
│   ├── gateway.zig        # HTTP server
│   ├── websocket.zig      # WebSocket protocol
│   ├── daemon.zig         # Background runtime
│   ├── cron.zig           # Scheduler
│   ├── health.zig         # Health registry
│   ├── tunnel.zig         # Tunnel providers
│   ├── peripherals.zig    # Hardware interface
│   ├── runtime.zig        # Runtime adapter
│   ├── mcp.zig            # Model Context Protocol
│   └── ...                # More modules
│
├── docs/
│   ├── en/                # English documentation
│   └── zh/                # Chinese documentation
│
└── .github/
    ├── workflows/
    │   ├── ci.yml         # CI pipeline
    │   └── release.yml    # Release automation
    └── ISSUE_TEMPLATE/
```

## Code Style

### Zig Conventions

Follow the [Zig Style Guide](https://ziglang.org/documentation/0.15.0/#Style-Guide):

- **Indentation**: 4 spaces (no tabs)
- **Line length**: 100 characters max
- **Naming**:
  - `snake_case` for functions, variables
  - `PascalCase` for types
  - `camelCase` for methods (when wrapping OOP patterns)

### Project Patterns

#### VTable Interface Pattern

All major subsystems use vtable interfaces for runtime polymorphism:

```zig
pub const Provider = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: *const fn (ptr: *anyopaque) []const u8,
        complete: *const fn (ptr: *anyopaque, allocator: Allocator, messages: []Message) anyerror!Completion,
        deinit: *const fn (ptr: *anyopaque) void,
    };

    pub fn complete(self: Provider, allocator: Allocator, messages: []Message) !Completion {
        return self.vtable.complete(self.ptr, allocator, messages);
    }
};
```

#### Error Handling

Use Zig's error union pattern:

```zig
pub fn store(self: Memory, key: []const u8, content: []const u8) !void {
    if (key.len == 0) return error.EmptyKey;
    // Implementation
}
```

#### Allocator Pattern

All allocations are explicit:

```zig
pub fn recall(self: Memory, allocator: Allocator, query: []const u8, limit: usize) ![]MemoryEntry {
    var results = std.ArrayList(MemoryEntry).init(allocator);
    // Populate results
    return results.toOwnedSlice();
}
```

#### Testing Pattern

Each module includes inline tests:

```zig
test "provider complete returns valid response" {
    const allocator = testing.allocator;
    var provider = try TestProvider.init(allocator);
    defer provider.deinit();

    const messages = [_]Message{.{ .role = .user, .content = "Hello" }};
    const completion = try provider.complete(allocator, &messages);

    try testing.expect(completion.content.len > 0);
}
```

## Contributing

### Getting Started

1. Fork the repository
2. Create a feature branch: `git checkout -b feature/my-feature`
3. Make your changes
4. Run tests: `zig build test --summary all`
5. Build release: `zig build -Doptimize=ReleaseSmall`
6. Submit a pull request

### Extension Points

| Add | Location | Implementation |
|-----|----------|----------------|
| **New Provider** | `src/providers/myprovider.zig` | Implement `Provider` vtable, register in `factory.zig` |
| **New Channel** | `src/channels/mychannel.zig` | Implement `Channel` vtable, register in `dispatch.zig` |
| **New Tool** | `src/tools/my_tool.zig` | Implement `Tool` vtable, register in `root.zig` |
| **New Memory Backend** | `src/memory/mybackend.zig` | Implement `Memory` vtable, register in `root.zig` |
| **New Sandbox** | `src/security/mysandbox.zig` | Implement `Sandbox` vtable, register in `detect.zig` |
| **New Tunnel** | `src/tunnel.zig` | Add to `TunnelProvider` enum |
| **New Peripheral** | `src/peripherals.zig` | Implement `Peripheral` vtable |

### Pull Request Guidelines

1. **One logical change per PR**: Keep changes focused
2. **Tests required**: All new code must have tests
3. **Documentation**: Update docs for user-facing changes
4. **No breaking changes**: Maintain backward compatibility
5. **Run CI locally**: `zig build test --summary all`

### Commit Message Format

```
<type>: <description>

[optional body]

[optional footer]
```

**Types:**
- `feat`: New feature
- `fix`: Bug fix
- `docs`: Documentation
- `refactor`: Code restructuring
- `test`: Test additions/changes
- `chore`: Maintenance

**Example:**
```
feat: add support for Mistral provider

- Implement MistralProvider struct
- Add to provider factory
- Include streaming support
- Add tests for completion
```

## CI/CD

### Continuous Integration

The CI pipeline runs on every push and pull request:

| Platform | Target | Tests | Build |
|----------|--------|-------|-------|
| Ubuntu | linux-x86_64 | 2,843 tests | ReleaseSmall |
| macOS | macos-aarch64 | 2,843 tests | ReleaseSmall |
| Windows | windows-x86_64 | 2,843 tests | ReleaseSmall |
| Linux ARM | linux-aarch64 | Cross-compile only | ReleaseSmall |

### Release Process

Releases are triggered by version tags:

```bash
# Create a release
git tag v2026.2.22
git push origin v2026.2.22
```

The release workflow:
1. Builds binaries for all platforms
2. Creates GitHub release with binaries
3. Builds and pushes Docker image to ghcr.io

### Release Artifacts

| Artifact | Platform | Binary |
|----------|----------|--------|
| `nullclaw-linux-x86_64.bin` | Linux x64 | Static musl |
| `nullclaw-linux-aarch64.bin` | Linux ARM64 | Static musl |
| `nullclaw-macos-aarch64.bin` | macOS Apple Silicon | Universal |
| `nullclaw-windows-x86_64.exe` | Windows x64 | MinGW |

## Docker

### Build Docker Image

```bash
# Build locally
docker build -t nullclaw:latest .

# Run container
docker run -it nullclaw:latest nullclaw --version
```

### Available Images

Pre-built images are available at `ghcr.io/nullclaw/nullclaw`:

```bash
docker pull ghcr.io/nullclaw/nullclaw:latest
docker pull ghcr.io/nullclaw/nullclaw:v2026.2.22
```

## Debugging

### Debug Build

```bash
# Build with debug symbols
zig build

# Run with debugger
lldb zig-out/bin/nullclaw
(gdb) run agent -m "test"
```

### Logging

```bash
# Enable debug logging (if configured)
RUST_LOG=debug zig-out/bin/nullclaw daemon

# Or use Zig's built-in logging
zig build -Dlog-level=debug
```

### Memory Debugging

```bash
# Use General Purpose Allocator with safety
zig build -Doptimize=Debug

# The GPA will detect memory leaks and double-frees
```

## Performance

### Profiling

```bash
# Time execution
/usr/bin/time -l zig-out/bin/nullclaw status

# Profile with instruments (macOS)
instruments -t "Time Profiler" zig-out/bin/nullclaw agent -m "hello"
```

### Benchmarking

```bash
# Build fastest variant
zig build -Doptimize=ReleaseFast

# Measure startup time
time zig-out/bin/nullclaw --version

# Measure memory usage
/usr/bin/time -l zig-out/bin/nullclaw status 2>&1 | grep "maximum resident set size"
```

### Target Metrics

| Metric | Target | Measured |
|--------|--------|----------|
| Binary size | < 700 KB | 678 KB |
| Startup time | < 10 ms | < 2 ms (M1) |
| Peak RSS | < 2 MB | ~1 MB |
| Test coverage | > 2,500 tests | 2,843 tests |

## See Also

- [Architecture](./architecture.md) — System design and internals
- [Configuration](./configuration.md) — Configuration reference
- [API](./api.md) — Gateway API documentation
- [Tools](./tools.md) — Tool development guide
