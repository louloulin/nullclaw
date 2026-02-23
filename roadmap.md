# NullClaw Development Roadmap

> Gap Analysis & Future Development Plan
> Generated: 2026-02-22
> Comparison Target: OpenClaw (v2026.x, 195K+ GitHub stars)

**[中文版本 (Chinese Version)](roadmap.zh.md)**

## Executive Summary

This roadmap identifies gaps between NullClaw and OpenClaw, prioritizing features that would provide the most value to users while maintaining NullClaw's core principles of minimal footprint, zero dependencies, and hardware-first design.

### Key Findings
- **NullClaw Advantages**: Broader provider support, more channels (especially Chinese market), advanced memory system, flexible sandboxing, hardware integration
- **OpenClaw Advantages**: OAuth flows, companion apps, Canvas/A2UI, Tailscale integration, voice wake, managed skill registry

---

## Phase 1: Critical Parity (Q2 2026)

### P0 - Must Have

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| WebChat Channel | M | High | Built-in web interface for browser access ✅ DONE |
| Canvas/A2UI | L | High | Agent-driven visual workspace ✅ DONE |
| OpenAI OAuth | M | High | ChatGPT Plus/Pro subscription authentication |
| ~~Anthropic OAuth~~ | - | - | ⚠️ **NOT SUPPORTED** - Anthropic restricts OAuth to claude-code-only scope (Jan 2025). Third-party tools cannot use Claude Pro/Max subscriptions. API keys only. |

### P1 - Should Have

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Signal Channel | S | Medium | Privacy-focused messaging via signal-cli |
| Camera Integration | M | Medium | Camera snap/video tools |
| Screen Recording | M | Medium | Screen capture capabilities |

---

## Phase 2: Enhanced Capabilities (Q3 2026)

### P1 - User Experience

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Voice Wake | L | High | Always-on speech detection |
| Talk Mode | M | High | Continuous conversation overlay |
| TTS Integration | S | Medium | Text-to-speech support (ElevenLabs) |
| Whisper Integration | M | Medium | Speech-to-text transcription |

### P2 - Integration

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Tailscale Native | M | Medium | Built-in Tailscale Serve/Funnel |
| Google Chat | M | Medium | Enterprise Google Workspace integration |
| Microsoft Teams | M | Medium | Enterprise Office 365 integration |
| Gmail Pub-Sub | M | Medium | Email-triggered automation |

---

## Phase 3: Ecosystem Growth (Q4 2026)

### P1 - Platform

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Skill Registry | L | High | Managed skill discovery (ClawHub-style) |
| Companion App (macOS) | L | Medium | Menu bar app with voice wake |
| iOS Node | XL | Medium | Canvas, voice, camera node |
| Android Node | XL | Medium | Canvas, voice, camera node |

### P2 - Advanced Features

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Multi-agent Routing | M | High | Channel-to-agent mapping |
| Model Profile Rotation | S | Medium | Automatic model switching |
| Location Services | M | Low | GPS/location tool |

---

## Phase 4: Enterprise & Scale (2027)

### P1 - Enterprise

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Kubernetes Deployment | L | High | K8s operators and manifests |
| High Availability | L | High | Multi-instance deployment |
| Enterprise SSO | M | High | SAML/OIDC integration |
| Audit Logging | M | Medium | Enterprise audit requirements |

### P2 - Scale

| Feature | Effort | Impact | Description |
|---------|--------|--------|-------------|
| Horizontal Scaling | L | High | Load balancing, session distribution |
| Redis Backend | M | Medium | Alternative memory/cache backend |
| PostgreSQL Backend | M | Medium | Alternative memory backend |
| Metrics & Observability | M | High | Prometheus, Grafana dashboards |

---

## Effort Legend

| Size | Lines of Code | Time Estimate | Complexity |
|------|--------------|---------------|------------|
| **S** | <500 | Days | Single module |
| **M** | 500-2000 | Weeks | Multiple modules |
| **L** | 2000-5000 | Months | Major subsystem |
| **XL** | >5000 | Quarters | Platform-scale |

---

## Detailed Gap Analysis

### Where NullClaw Leads

| Category | NullClaw Advantage | Recommendation |
|----------|-------------------|----------------|
| **Providers** | 8+ providers (OpenRouter, Gemini, Ollama, CLI) | Maintain lead, add OAuth |
| **Channels** | 14 channels, Chinese market focus | Document advantage |
| **Memory** | SQLite+FTS5, Vector, RAG integration | Maintain lead |
| **Sandbox** | 4+ backends, auto-detect | Maintain lead |
| **Hardware** | I2C, SPI, peripherals vtable | Expand IoT use cases |
| **Size** | 678KB binary, <2ms startup | Maintain minimal footprint |
| **Security** | Encrypted secrets, audit trail | Document advantage |

### Where OpenClaw Leads

| Category | OpenClaw Advantage | Priority | Recommendation |
|----------|-------------------|----------|----------------|
| **OAuth** | Subscription auth flow | P0 | Implement in Phase 1 |
| **WebChat** | Built-in web interface | P0 | Implement in Phase 1 |
| **Canvas** | A2UI visual workspace | P0 | Implement in Phase 1 |
| **Voice** | Voice Wake, Talk Mode | P1 | Implement in Phase 2 |
| **Tailscale** | Native integration | P1 | Implement in Phase 2 |
| **Companions** | macOS/iOS/Android apps | P2 | Consider in Phase 3 |
| **Registry** | ClawHub skill discovery | P2 | Implement in Phase 3 |

---

## Channel Roadmap

### Current State (14 channels)
CLI, Telegram, Discord, Slack, IRC, Matrix, WhatsApp, iMessage, Lark, DingTalk, QQ, LINE, Email, MaixCam

### Planned Additions

| Channel | Phase | Effort | Notes |
|---------|-------|--------|-------|
| WebChat | 1 | M | Built-in WebSocket web interface |
| Signal | 1 | S | signal-cli integration |
| Google Chat | 2 | M | Enterprise integration |
| Teams | 2 | M | Enterprise integration |

---

## Provider Roadmap

### Current State (8+ providers)
Anthropic, OpenAI, OpenRouter, Gemini, Ollama, Compatible, Claude CLI, Codex CLI

### Planned Additions

| Feature | Phase | Effort | Notes |
|---------|-------|--------|-------|
| OAuth (Anthropic) | 1 | M | Claude Pro/Max subscription |
| OAuth (OpenAI) | 1 | M | ChatGPT Plus/Pro subscription |
| Profile Rotation | 2 | S | Automatic model switching |

---

## Tool Roadmap

### Current State (35+ tools)
File ops, Memory, Web, Shell, Hardware, Cron, Git, Integrations

### Planned Additions

| Tool | Phase | Effort | Notes |
|------|-------|--------|-------|
| Canvas/A2UI | 1 | L | Visual workspace |
| Camera Snap | 1 | M | Camera capture |
| Screen Record | 1 | M | Screen recording |
| Location | 2 | M | GPS services |
| Voice Wake | 2 | L | Always-on speech |

---

## Architecture Decisions

### Maintain
- ✅ Zig language (performance, safety, zero dependencies)
- ✅ VTable interfaces (swappable backends)
- ✅ Minimal footprint (<1MB)
- ✅ Hardware-first design
- ✅ Chinese market channels

### Add
- 🆕 OAuth authentication flows
- 🆕 Web-based interfaces
- 🆕 Voice/audio capabilities
- 🆕 Visual workspace (Canvas)
- 🆕 Companion app architecture

### Avoid
- ❌ Heavy runtime dependencies
- ❌ JavaScript/Node.js bridge
- ❌ Large binary bloat
- ❌ Complex configuration

---

## Success Metrics

### Phase 1 Targets
- [ ] WebChat functional with <10ms latency
- [ ] OAuth flows working for Anthropic/OpenAI
- [ ] Canvas/A2UI basic functionality

### Phase 2 Targets
- [ ] Voice wake with <500ms response
- [ ] Tailscale integration operational
- [ ] 2+ enterprise channels added

### Phase 3 Targets
- [ ] Skill registry with 10+ skills
- [ ] macOS companion app released
- [ ] Multi-agent routing functional

### Phase 4 Targets
- [ ] K8s deployment ready
- [ ] Enterprise SSO integrated
- [ ] Horizontal scaling validated

---

## Risk Assessment

| Risk | Probability | Impact | Mitigation |
|------|-------------|--------|------------|
| OAuth complexity | Medium | High | Start with one provider |
| Voice latency | Medium | Medium | Use WebRTC patterns |
| Companion app effort | High | Medium | Consider cross-platform (Flutter) |
| Canvas complexity | Medium | High | Start with basic A2UI |

---

## Embedded & Low-Power Features

NullClaw's core advantage is its lightweight design (678KB binary, <2ms startup). This section details how to leverage this for embedded and edge device applications.

### Target Platforms

| Platform | CPU | Memory | Storage | Use Case |
|----------|-----|--------|---------|----------|
| **Raspberry Pi 5** | ARM Cortex-A76 | 4-8GB | 32GB+ | Edge Gateway |
| **LicheeRV-Nano** | RISC-V SG2002 | 256MB | 16MB | Ultra-low-cost node |
| **ESP32-S3** | Xtensa LX7 | 512KB SRAM | 8MB Flash | Microcontroller |
| **STM32H7** | ARM Cortex-M7 | 1MB SRAM | 2MB Flash | Industrial control |
| **MaixCAM** | RISC-V K210 | 8MB | 16MB | AIoT device |

### Local LLM Inference

| Framework | Features | Use Case |
|-----------|----------|----------|
| **llama.cpp** | Pure C/C++, ARM64 optimized, low memory | Embedded-first choice |
| **Ollama** | One-click model pull, user-friendly | Rapid prototyping |
| **whisper.cpp** | Efficient local STT | On-device speech recognition |

### TinyML Voice Wake Word

| Solution | Memory | Model Size | Latency |
|----------|--------|------------|---------|
| **TensorFlow Lite Micro** | 10-100KB | 18-50KB | <200ms |
| **microWakeWord** | <50KB | ~20KB | <100ms |
| **Porcupine** | ~100KB | Custom | <50ms |
| **Vosk** | ~50MB | 20-100MB | <500ms |

### Zig GUI Frameworks

| Framework | Language | Dependencies | Best For |
|-----------|----------|--------------|----------|
| **Nuklear** | ANSI C | Zero | Embedding, Zig native |
| **Dear ImGui** | C++ | Minimal | Feature-rich UI |
| **LVGL** | C | Minimal | MCU graphics |

### Embedded Deployment Targets

| Stage | Target | Memory | Startup |
|-------|--------|--------|---------|
| **Current** | 678KB binary | ~1MB RSS | <2ms |
| **Target 1** | Full + local inference | ~200MB (w/ model) | <5s |
| **Target 2** | Lite + TinyML | ~10MB | <500ms |
| **Target 3** | MCU version | ~2MB Flash, 256KB RAM | <100ms |

---

## WebAssembly (WASM) Integration

NullClaw can extend its deployment scenarios through WebAssembly technology.

### Zig to WASM Compilation

```bash
# Compile to standalone WASM module
zig build-lib nullclaw.zig -target wasm32-freestanding -dynamic

# Compile to WASI application
zig build-exe nullclaw.zig -target wasm32-wasi -O ReleaseSmall

# Optimized build
zig build-exe nullclaw.zig -target wasm32-wasi -O ReleaseSmall -s STRIP_ALL=1
```

### WasmEdge Integration

[WasmEdge](https://wasmedge.org/) is a lightweight, high-performance WebAssembly runtime ideal for edge computing and AI scenarios.

| Feature | Description |
|---------|-------------|
| **Edge AI** | TensorFlow, PyTorch, ONNX inference support |
| **K8s Integration** | Container runtime alternative to Docker |
| **WASI Support** | Full WASI system interface |
| **Performance** | Near-native execution speed |
| **Resource Usage** | Low memory, fast startup |

### shadcn/ui + WASM Integration

[shadcn/ui](https://ui.shadcn.com/) (78k stars) can be combined with NullClaw WASM for modern web interfaces.

```
┌─────────────────────────────────────────────────────────────┐
│              shadcn/ui + WASM Stack                          │
├─────────────────────────────────────────────────────────────┤
│  Frontend (React/TypeScript)                                │
│  ├── shadcn/ui components                                   │
│  ├── Tailwind CSS                                           │
│  └── State management (Zustand/Jotai)                       │
├─────────────────────────────────────────────────────────────┤
│  WASM Integration                                           │
│  ├── Web Workers (background processing)                    │
│  ├── SharedArrayBuffer (multi-threading)                    │
│  └── IndexedDB/OPFS (local storage)                         │
├─────────────────────────────────────────────────────────────┤
│  NullClaw WASM Core                                         │
│  ├── Agent processing                                       │
│  ├── Provider HTTP calls                                    │
│  └── Memory management                                      │
└─────────────────────────────────────────────────────────────┘
```

### WASM Feature Matrix

| Feature | Browser | WasmEdge | Wasmer |
|---------|---------|----------|--------|
| **Agent Core** | ✅ | ✅ | ✅ |
| **Provider HTTP** | fetch | socket | socket |
| **Local Storage** | IndexedDB | SQLite | SQLite |
| **AI Inference** | ❌ | ✅ TFLite | ❌ |
| **Multi-threading** | ✅ | ✅ | ✅ |
| **SIMD** | ✅ | ✅ | ✅ |

### WASM Roadmap

| Milestone | Feature | Effort |
|-----------|---------|--------|
| **M1: Basic WASM** | Zig → wasm32-wasi | Medium |
| **M2: Browser Version** | fetch API, IndexedDB | Medium |
| **M3: WasmEdge Integration** | AI plugins, edge deploy | Large |
| **M4: shadcn/ui WebChat** | React interface | Medium |

---

## Conclusion

NullClaw has strong architectural foundations and several areas of leadership (providers, channels, memory, security). The roadmap focuses on achieving parity in user-facing features (WebChat, OAuth, Canvas, Voice) while maintaining NullClaw's core advantages of minimal footprint and hardware integration.

**Differentiation:**
- **vs OpenClaw**: Lightweight, embedded-friendly, Chinese market focus
- **vs PicoClaw**: Richer features, Zig native, stronger provider support

**Next Steps:**
1. Begin Phase 1 with WebChat implementation
2. Research OAuth flow requirements
3. Design Canvas/A2UI architecture
4. Establish quarterly review cadence
5. Research local LLM Provider integration (llama.cpp)
6. Evaluate TinyML voice wake word solutions

---

## Resources

### Open Source Projects

| Project | Stars | Description | Link |
|---------|-------|-------------|------|
| **Open WebUI** | 104k | LLM Web UI reference | [open-webui/open-webui](https://github.com/open-webui/open-webui) |
| **Dify** | 109k | LLM application platform | [langgenius/dify](https://github.com/langgenius/dify) |
| **LobeChat** | 60k+ | Next.js chat UI | [lobehub/lobe-chat](https://github.com/lobehub/lobe-chat) |
| **shadcn/ui** | 78k+ | Modern React components | [shadcn-ui/ui](https://github.com/shadcn-ui/ui) |
| **llama.cpp** | 70k+ | Local LLM inference | [ggerganov/llama.cpp](https://github.com/ggerganov/llama.cpp) |
| **whisper.cpp** | 35k+ | Local STT | [ggerganov/whisper.cpp](https://github.com/ggerganov/whisper.cpp) |
| **WasmEdge** | 8k+ | Edge WASM runtime | [WasmEdge/WasmEdge](https://github.com/WasmEdge/WasmEdge) |
| **LVGL** | 20k+ | Embedded GUI | [lvgl/lvgl](https://github.com/lvgl/lvgl) |
| **Nuklear** | 9k+ | Immediate mode GUI | [Immediate-Mode-UI/Nuklear](https://github.com/Immediate-Mode-UI/Nuklear) |
| **Chatterbox TTS** | - | Open source TTS | [resemble-ai/chatterbox](https://github.com/resemble-ai/chatterbox) |

### Claw Family Comparison

| Project | Language | Binary Size | Memory | Focus |
|---------|----------|-------------|--------|-------|
| **NullClaw** | Zig | 678KB | ~1MB | Embedded, lightweight |
| **ZeroClaw** | Rust | ~3.4MB | <5MB | Performance, security |
| **OpenClaw** | TypeScript | ~28MB | >1GB | Full-featured, enterprise |
| **PicoClaw** | Go | ~8MB | <10MB | Edge AI, low cost |
| **Nanobot** | Python | ~4k lines | >100MB | Educational, minimal |

---

*Document Version: 2026-02-22 (v4 - WASM & UI Enhanced)*
