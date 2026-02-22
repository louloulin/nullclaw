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
| WebChat Channel | M | High | Built-in web interface for browser access |
| OAuth Flow | M | High | Anthropic/OpenAI subscription authentication |
| Canvas/A2UI | L | High | Agent-driven visual workspace |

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

## Conclusion

NullClaw has strong architectural foundations and several areas of leadership (providers, channels, memory, security). The roadmap focuses on achieving parity in user-facing features (WebChat, OAuth, Canvas, Voice) while maintaining NullClaw's core advantages of minimal footprint and hardware integration.

**Next Steps:**
1. Begin Phase 1 with WebChat implementation
2. Research OAuth flow requirements
3. Design Canvas/A2UI architecture
4. Establish quarterly review cadence
