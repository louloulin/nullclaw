# NullClaw 后续开发路线图

> 生成日期：2026-02-26
> 版本：v1.0
> 对标项目：OpenClaw (TS, ~28MB, >1GB RAM)

---

## 总体进度摘要

### 当前完成度

| 阶段 | 完成度 | 状态 |
|------|--------|------|
| **Phase 1** (基础功能) | 100% | ✅ 完成 |
| **Phase 2** (用户体验) | 100% | ✅ 完成 |
| **Phase 3** (平台建设) | 21% | 🔄 进行中 |
| **Phase 4** (企业功能) | 25% | 🔄 进行中 |
| **总体** | ~60% | 🚧 可用但未完成 |

### 核心指标对比

| 指标 | NullClaw (Zig) | OpenClaw (TS) | 优势 |
|------|---------------|--------------|------|
| **二进制大小** | 678KB | ~28MB | 40x 更小 |
| **内存占用** | ~1MB | >1GB | 1000x 更低 |
| **启动时间** | <8ms | >5s | 600x 更快 |
| **部署依赖** | 静态二进制 | Node.js ≥22 | 零依赖 |
| **渠道支持** | 22 (86% 完成) | 13 | +70% |
| **提供商支持** | 24+ | 8+ | 3x |
| **工具数量** | 46+ | 35+ | +31% |

---

## PROMPT.md 实现状态

### Phase 1 - 基础功能 (100% ✅)

#### P0 - 必须实现 (3/3)
- ✅ **WebChat 渠道**: src/channels/webchat.zig (29KB)
- ✅ **OAuth 认证**: OpenAI OAuth with PKCE
- ✅ **Canvas/A2UI**: webchat/src/CanvasView.tsx + src/tools/canvas.zig

#### P1 - 应该实现 (3/3)
- ✅ **Signal 渠道**: src/channels/signal.zig (~320行)
- ✅ **摄像头集成**: src/tools/camera.zig (~200行)
- ✅ **屏幕录制**: src/tools/screen_record.zig (~250行)

### Phase 2 - 用户体验 (100% ✅)

#### P1 - 语音体验 (4/4)
- ✅ **语音唤醒**: src/tools/wake_word.zig (~730行)
- ✅ **对话模式**: src/tools/talk_mode.zig (~844行)
- ✅ **TTS (ElevenLabs)**: src/tools/tts.zig (~330行)
- ✅ **Whisper STT**: src/tools/whisper.zig (~400行)

#### P2 - 集成能力 (4/4)
- ✅ **Tailscale 支持**: src/tools/tailscale.zig
- ✅ **Google Chat**: src/channels/google_chat.zig
- ✅ **Microsoft Teams**: src/channels/teams.zig (~500行)
- ✅ **Gmail Pub-Sub**: src/channels/gmail.zig (~775行)

### Phase 3 - 平台建设 (21% 🔄)

#### P1 - 平台应用 (0/4)
- ❌ 技能注册中心 (ClawHub 托管技能发现)
- ❌ macOS 配套应用 (菜单栏 + 语音唤醒 + WebSocket)
- ❌ iOS 节点 (Canvas + 语音 + 摄像头)
- ❌ Android 节点 (Canvas + 语音 + 摄像头)

#### P2 - 高级功能 (1/3)
- ✅ 多智能体路由
- ❌ 模型配置轮换
- ✅ 位置服务

### Phase 4 - 企业功能 (25% 🔄)

#### P1 - 企业级 (1/4)
- ❌ Kubernetes 部署
- ❌ 高可用性
- ❌ 企业 SSO
- ✅ 审计日志 (部分完成: src/security/audit.zig)

#### P2 - 规模化 (1/4)
- ❌ 水平扩展
- ✅ Redis 后端
- ❌ PostgreSQL 后端
- ❌ 指标与可观测性

---

## OpenClaw 差距分析

### 关键差距（Critical）- 必须实现

#### 1. WebSocket Gateway 架构

| 维度 | OpenClaw | NullClaw | 状态 |
|------|----------|----------|------|
| **端口** | 18789 | 8080 | 🔶 需适配 |
| **协议** | WebSocket | WebSocket | ✅ 兼容 |
| **实时通信** | 双向推送 | 双向推送 | ✅ 兼容 |
| **会话管理** | 集中式 Gateway | 分散式 Channels | 🔶 需重构 |

**影响**: 客户端连接不兼容，需协议适配层
**实施建议**: Phase 3.1 创建 src/gateway.zig 网关模块

#### 2. Platform Apps (原生应用)

| 平台 | OpenClaw | NullClaw | 状态 |
|------|----------|----------|------|
| **macOS** | 菜单栏应用 | ❌ 无 | 🔴 缺失 |
| **iOS** | Canvas + Voice + Camera | ❌ 无 | 🔴 缺失 |
| **Android** | Canvas + Talk Mode | ❌ 无 | 🔴 缺失 |

**影响**: 移动端体验完全缺失
**实施建议**: Phase 3.2-3.4 分别开发各平台应用

#### 3. Skills System (技能生态)

| 功能 | OpenClaw | NullClaw | 状态 |
|------|----------|----------|------|
| **ClawHub** | 托管注册中心 | ❌ 无 | 🔴 缺失 |
| **SKILL.md** | 声明式定义 | ✅ 支持 | ✅ 兼容 |
| **技能发现** | 在线搜索 | ❌ 无 | 🔴 缺失 |
| **一键安装** | npm install | ❌ 无 | 🔴 缺失 |

**影响**: 生态扩展能力不足
**实施建议**: Phase 3.1 开发技能注册中心

#### 4. Advanced Session Model (多用户隔离)

| 功能 | OpenClaw | NullClaw | 状态 |
|------|----------|----------|------|
| **会话列表** | sessions_list | ❌ 无 | 🔴 缺失 |
| **会话历史** | sessions_history | ✅ 记忆 | 🟡 部分 |
| **会话生成** | sessions_spawn | ❌ 无 | 🔴 缺失 |
| **会话发送** | sessions_send | ❌ 无 | 🔴 缺失 |

**影响**: 多用户协作能力缺失
**实施建议**: Phase 3.2 实现会话管理工具

### 重要差距（Important）- 应该考虑

#### 5. Tool Profiles (提供商策略)
- **模型轮换**: Profile 自动切换 (❌ 无)
- **提供商优先级**: 配置驱动 (❌ 无)
- **故障转移**: 自动降级 (❌ 无)
**实施建议**: Phase 3.2 添加模型轮换逻辑

#### 6. Canvas Visual Workspace
- **A2UI**: 完整实现 (✅ MVP, 🟡 部分完成)
- **可视化组件**: 丰富组件库 (🟡 基础组件)
- **实时渲染**: WebSocket 实时 (✅ 兼容)
**实施建议**: Phase 2.3 扩展 Canvas 组件库

#### 7. Voice Features
- **ElevenLabs TTS**: ✅ 兼容
- **Voice Wake**: ✅ 兼容
- **Talk Mode**: ✅ 兼容
- **PTT (按键说话)**: 🔶 缺失
**实施建议**: Phase 2.3 添加 PTT 模式

#### 8. 额外 Channels
- **Signal**: ✅ 兼容
- **Google Chat**: ✅ 兼容
- **Microsoft Teams**: ✅ 兼容
- **LINE**: ✅ 已实现
- **Mattermost**: ⏳ 计划
- **Nostr**: 🔄 进行中
- **Zalo**: 🔶 缺失

---

## 优先级实施计划

### P0 - 立即实施（Q2 2026）

#### Task 1: WebSocket Gateway 重构

**目标**: 实现 OpenClaw 兼容的 Gateway 架构

**子任务**:
1. 创建 src/gateway.zig 网关模块
2. 实现会话管理 (sessions_list/history/spawn/send)
3. 实现 18789 端口监听
4. 实现工具注册和发现机制
5. 实现配置热更新

**预估工作量**: 4-6 周
**依赖**: 无
**产出**: 兼容 OpenClaw 的 Gateway 架构

---

#### Task 2: 技能注册中心

**目标**: 实现 ClawHub 托管技能发现

**子任务**:
1. 创建 src/skills/registry.zig 注册中心
2. 实现 SKILL.md 解析器
3. 实现本地技能安装/卸载
4. 实现技能搜索和发布
5. 实现技能安全沙箱

**预估工作量**: 4-5 周
**依赖**: Gateway 模块
**产出**: 完整的技能生态系统

---

#### Task 3: macOS 配套应用

**目标**: 开发菜单栏应用

**技术栈**: Swift + SwiftUI

**子任务**:
1. 菜单栏图标和状态显示
2. WebSocket 连接到 Gateway (18789)
3. 语音唤醒集成 (Porcupine)
4. PTT 覆盖层
5. 系统通知支持

**预估工作量**: 3-4 周
**依赖**: Gateway 模块
**产出**: macOS menu bar app

---

### P1 - 高优先级（Q3 2026）

#### Task 4: 模型配置轮换

**目标**: 实现自动模型切换

**子任务**:
1. 设计 Profile 配置结构
2. 实现提供商优先级逻辑
3. 实现故障转移机制
4. 实现负载均衡
5. 添加成本优化策略

**预估工作量**: 2 周
**依赖**: 无
**产出**: 智能模型轮换

---

#### Task 5: iOS 节点 MVP

**目标**: 移动端 Canvas + 语音支持

**技术栈**: SwiftUI + Combine

**子任务**:
1. WebSocket 连接到 Gateway
2. Canvas 渲染引擎 (Konva 移植或原生)
3. 语音唤醒 (本地模型)
4. 摄像头集成
5. 屏幕录制

**预估工作量**: 8-10 周
**依赖**: Gateway 模块
**产出**: iOS Node MVP

---

#### Task 6: Android 节点 MVP

**目标**: 移动端 Canvas + Talk Mode

**技术栈**: Kotlin + Jetpack Compose

**子任务**:
1. WebSocket 连接到 Gateway
2. Canvas 渲染引擎
3. Talk Mode 实现
4. 摄像头集成
5. 屏幕录制

**预估工作量**: 8-10 周
**依赖**: Gateway 模块
**产出**: Android Node MVP

---

#### Task 7: Kubernetes 部署清单

**目标**: 生产就绪的 K8s 部署

**子任务**:
1. 创建 Deployment 清单
2. 创建 Service 和 Ingress
3. 创建 ConfigMap 和 Secret
4. 创建 HPA 配置
5. 添加监控和日志

**预估工作量**: 2-3 周
**依赖**: 无
**产出**: 完整的 K8s 部署

---

### P2 - 中优先级（Q4 2026）

#### Task 8: 水平扩展支持

**目标**: 多实例负载均衡

**子任务**:
1. 实现会话分片
2. 实现消息广播
3. 实现状态同步
4. 实现会话迁移

**预估工作量**: 4-6 周
**依赖**: K8s 部署
**产出**: 水平扩展能力

---

#### Task 9: 企业 SSO 集成

**目标**: SAML/OIDC 单点登录

**子任务**:
1. 实现 SAML 2.0
2. 实现 OIDC
3. 集成 Azure AD/Okta
4. 实现用户角色映射

**预估工作量**: 3-4 周
**依赖**: 无
**产出**: 企业 SSO 支持

---

#### Task 10: 指标与可观测性

**目标**: Prometheus + Grafana

**子任务**:
1. 暴露 Prometheus 指标
2. 创建 Grafana 仪表板
3. 添加分布式追踪 (OpenTelemetry)
4. 添加日志聚合

**预估工作量**: 2-3 周
**依赖**: K8s 部署
**产出**: 完整可观测性

---

### P3 - 低优先级（2027 H1+）

#### Task 11: WASM 浏览器版本

**目标**: wasm32-freestanding 编译

**子任务**:
1. 适配浏览器 fetch API
2. 实现 IndexedDB 存储
3. 适配 WebRTC 音频
4. 优化 WASM 二进制

**预估工作量**: 3-4 周
**依赖**: 无
**产出**: 浏览器 WASM 版本

---

#### Task 12: WasmEdge 边缘部署

**目标**: wasm32-wasi 边缘运行时

**子任务**:
1. 适配 WASI 接口
2. 实现边缘 TFLite 推理
3. 集成 K8s 边缘节点
4. 性能优化

**预估工作量**: 3-4 周
**依赖**: WASM 浏览器版本
**产出**: 边缘 AI 能力

---

#### Task 13: 高可用性部署

**目标**: 多实例热备

**子任务**:
1. 实现主备切换
2. 实现数据复制
3. 实现故障检测
4. 实现自动恢复

**预估工作量**: 6-8 周
**依赖**: 水平扩展
**产出**: 99.9% 可用性

---

#### Task 14: 额外 Channels

| 渠道 | 预估工作量 | 优先级 |
|------|-----------|--------|
| **Mattermost** | 2 周 | P3 |
| **Nostr** | 2 周 | P3 |
| **Nextcloud Talk** | 2 周 | P3 |
| **Zalo** | 2 周 | P3 |

---

## 里程碑时间表

### 2026 Q2 (4-6月)

**主题: 核心架构完善**

```
Week 1-2:  WebSocket Gateway 基础
          ├─ 会话管理 API
          ├─ 18789 端口监听
          └─ 基础工具注册

Week 3-4:  技能注册中心 MVP
          ├─ SKILL.md 解析
          ├─ 本地安装/卸载
          └─ 基础安全沙箱

Week 5-6:  macOS 配套应用
          ├─ 菜单栏应用
          ├─ WebSocket 连接
          └─ 语音唤醒集成

Week 7-8:  模型轮换 + 测试
          ├─ Profile 配置
          ├─ 故障转移
          └─ E2E 测试

Week 9-10: 集成测试 + 文档
          ├─ 端到端测试
          ├─ 性能测试
          └─ 用户文档
```

**里程碑**:
- ✅ M1: WebSocket Gateway 完成
- ✅ M2: 技能注册中心 MVP
- ✅ M3: macOS 配套应用 MVP
- ✅ M4: 模型轮换功能

---

### 2026 Q3 (7-9月)

**主题: 移动端支持**

```
Week 1-5:  iOS 节点 MVP
          ├─ WebSocket 连接
          ├─ Canvas 渲染
          ├─ 语音唤醒
          ├─ 摄像头集成
          └─ 屏幕录制

Week 6-10: Android 节点 MVP
          ├─ WebSocket 连接
          ├─ Canvas 渲染
          ├─ Talk Mode
          ├─ 摄像头集成
          └─ 屏幕录制

Week 11-12: K8s 部署清单
          ├─ Deployment/Service
          ├─ ConfigMap/Secret
          └─ HPA 配置
```

**里程碑**:
- ✅ M5: iOS 节点 MVP
- ✅ M6: Android 节点 MVP
- ✅ M7: K8s 部署完成

---

### 2026 Q4 (10-12月)

**主题: 企业级功能**

```
Week 1-2:  企业 SSO
          ├─ SAML 2.0
          ├─ OIDC
          └─ Azure AD 集成

Week 3-5:  水平扩展
          ├─ 会话分片
          ├─ 消息广播
          └─ 状态同步

Week 6-8:  可观测性
          ├─ Prometheus 指标
          ├─ Grafana 仪表板
          └─ 分布式追踪

Week 9-12: 额外 Channels
          ├─ Mattermost
          ├─ Nostr
          └─ Nextcloud Talk
```

**里程碑**:
- ✅ M8: 企业 SSO 完成
- ✅ M9: 水平扩展支持
- ✅ M10: 完整可观测性

---

### 2027 H1 (1-6月)

**主题: 跨平台与边缘**

```
Week 1-4:  WASM 浏览器版本
          ├─ wasm32-freestanding
          ├─ IndexedDB 适配
          └─ WebRTC 音频

Week 5-8:  WasmEdge 边缘部署
          ├─ wasm32-wasi
          ├─ TFLite 推理
          └─ K8s 边缘集成

Week 9-16: 高可用性
          ├─ 主备切换
          ├─ 数据复制
          ├─ 故障检测
          └─ 自动恢复
```

**里程碑**:
- ✅ M11: WASM 浏览器版本
- ✅ M12: WasmEdge 边缘部署
- ✅ M13: 99.9% 可用性

---

## 总结

### 核心成就

NullClaw 已实现 PROMPT.md Phase 1-2 (100%)，包括：
- ✅ 22 个渠道 (86% 完成)
- ✅ 24+ 提供商
- ✅ 46+ 工具
- ✅ 完整语音栈
- ✅ Canvas/A2UI
- ✅ WebChat 渠道
- ✅ 企业集成

### 核心差距

与 OpenClaw 的主要差距：
1. 🔴 **WebSocket Gateway**: 需统一控制平面
2. 🔴 **Platform Apps**: 缺少移动端原生应用
3. 🔴 **Skills System**: 缺少托管注册中心
4. 🔴 **Session Management**: 缺少多用户协作

### 优先行动

**Q2 2026 必须完成**:
1. WebSocket Gateway 重构
2. 技能注册中心
3. macOS 配套应用
4. 模型轮换功能

**Q3-Q4 2026 高优先级**:
1. iOS/Android 节点
2. K8s 部署
3. 企业 SSO
4. 水平扩展

---

*文档版本: v1.0*
*最后更新: 2026-02-26*
*维护者: NullClaw Team*