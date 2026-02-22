# 提供商

NullClaw 通过统一接口支持 22+ 个 AI 提供商。本文档介绍提供商配置、认证、功能和使用模式。

## 概述

所有提供商都实现相同的基于 vtable 的 `Provider` 接口，允许在无需修改代码的情况下无缝切换提供商。系统自动处理：

- **API 密钥解析** — 从配置或环境变量获取
- **请求格式化** — 适配每个提供商的 API 格式
- **响应解析** — 包括工具调用和流式响应
- **错误处理** — 自动重试和故障转移

## 支持的提供商

### 主要提供商

| 提供商 | 标识键 | API 密钥前缀 | 基础 URL |
|--------|--------|--------------|----------|
| **OpenRouter** | `openrouter` | `sk-or-` | `https://openrouter.ai/api/v1` |
| **Anthropic** | `anthropic` | `sk-ant-` | `https://api.anthropic.com` |
| **OpenAI** | `openai` | `sk-` | `https://api.openai.com/v1` |
| **Google Gemini** | `gemini` | `AIza` | `https://generativelanguage.googleapis.com` |
| **Ollama** | `ollama` | — | `http://localhost:11434` |

### OpenAI 兼容提供商

这些提供商使用 OpenAI chat completions API 格式：

| 提供商 | 标识键 | 基础 URL |
|--------|--------|----------|
| **Groq** | `groq` | `https://api.groq.com/openai` |
| **Mistral** | `mistral` | `https://api.mistral.ai` |
| **xAI / Grok** | `xai`, `grok` | `https://api.x.ai` |
| **DeepSeek** | `deepseek` | `https://api.deepseek.com` |
| **Together AI** | `together`, `together-ai` | `https://api.together.xyz` |
| **Fireworks AI** | `fireworks`, `fireworks-ai` | `https://api.fireworks.ai/inference/v1` |
| **Perplexity** | `perplexity` | `https://api.perplexity.ai` |
| **Cohere** | `cohere` | `https://api.cohere.com/compatibility` |
| **GitHub Copilot** | `copilot`, `github-copilot` | `https://api.githubcopilot.com` |
| **LM Studio** | `lmstudio`, `lm-studio` | `http://localhost:1234/v1` |
| **NVIDIA NIM** | `nvidia`, `nvidia-nim` | `https://integrate.api.nvidia.com/v1` |
| **Poe** | `poe` | `https://api.poe.com/v1` |
| **Astrai** | `astrai` | `https://as-trai.com/v1` |

### 中国提供商

| 提供商 | 标识键 | 基础 URL |
|--------|--------|----------|
| **Moonshot / Kimi** | `moonshot`, `kimi` | `https://api.moonshot.cn` |
| **Z.AI / GLM** | `zai`, `z.ai`, `glm`, `zhipu` | `https://api.z.ai/api/paas/v4` |
| **MiniMax** | `minimax` | `https://api.minimaxi.com/v1` |
| **Qwen / DashScope** | `qwen`, `dashscope` | `https://dashscope.aliyuncs.com/compatible-mode/v1` |
| **Qianfan / Baidu** | `qianfan`, `baidu` | `https://aip.baidubce.com` |

### 云服务/网关

| 提供商 | 标识键 | 基础 URL |
|--------|--------|----------|
| **Venice** | `venice` | `https://api.venice.ai` |
| **Vercel AI Gateway** | `vercel`, `vercel-ai` | `https://api.vercel.ai` |
| **Cloudflare AI Gateway** | `cloudflare`, `cloudflare-ai` | `https://gateway.ai.cloudflare.com/v1` |
| **Amazon Bedrock** | `bedrock`, `aws-bedrock` | `https://bedrock-runtime.us-east-1.amazonaws.com` |

### 自定义端点

对于未列出的提供商，使用 `custom:` 前缀：

```json
{
  "default_provider": "custom:https://your-api.com/v1"
}
```

对于 Anthropic 兼容的自定义端点：

```json
{
  "default_provider": "anthropic-custom:https://your-anthropic-proxy.com"
}
```

## 配置

### 基本设置

在 `~/.nullclaw/config.json` 中配置提供商：

```json
{
  "default_provider": "openrouter",
  "default_model": "anthropic/claude-sonnet-4",
  "models": {
    "providers": {
      "openrouter": {
        "api_key": "sk-or-v1-xxx"
      },
      "anthropic": {
        "api_key": "sk-ant-xxx"
      },
      "groq": {
        "api_key": "gsk_xxx"
      }
    }
  }
}
```

### 环境变量

可以通过环境变量设置 API 密钥（无需配置文件）：

```bash
# 提供商特定（最高优先级）
export OPENROUTER_API_KEY="sk-or-v1-xxx"
export ANTHROPIC_API_KEY="sk-ant-xxx"
export OPENAI_API_KEY="sk-xxx"
export GEMINI_API_KEY="AIza..."
export GROQ_API_KEY="gsk_xxx"
export DEEPSEEK_API_KEY="sk-xxx"
export XAI_API_KEY="xai-xxx"
export MISTRAL_API_KEY="..."
export TOGETHER_API_KEY="..."
export FIREWORKS_API_KEY="..."
export PERPLEXITY_API_KEY="pplx-xxx"
export COHERE_API_KEY="..."
export MOONSHOT_API_KEY="..."
export NVIDIA_API_KEY="..."
export ASTRAI_API_KEY="..."
export POE_API_KEY="..."

# 通用回退
export NULLCLAW_API_KEY="xxx"
export API_KEY="xxx"
```

### API 密钥解析顺序

1. **显式配置**: `models.providers[name].api_key`
2. **提供商特定环境变量**: `OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY` 等
3. **通用回退**: `NULLCLAW_API_KEY`, `API_KEY`

### 自定义基础 URL

覆盖默认的 API 端点：

```json
{
  "models": {
    "providers": {
      "anthropic": {
        "api_key": "sk-ant-xxx",
        "base_url": "https://anthropic-proxy.example.com"
      }
    }
  }
}
```

## 提供商功能

### 功能矩阵

| 提供商 | 对话 | 流式 | 工具 | 多模态 | 备注 |
|--------|------|------|------|--------|------|
| OpenRouter | ✅ | ✅ | ✅ | ✅ | 聚合所有提供商 |
| Anthropic | ✅ | ✅ | ✅ | ✅ | 支持扩展思考 |
| OpenAI | ✅ | ✅ | ✅ | ✅ | 推理模型 (o1, o3) |
| Gemini | ✅ | ✅ | ✅ | ✅ | 支持 CLI OAuth 令牌 |
| Ollama | ✅ | — | ✅ | ✅ | 本地模型，无需 API 密钥 |
| Groq | ✅ | ✅ | ✅ | — | 超快推理 |
| DeepSeek | ✅ | ✅ | ✅ | — | 推理模型 |
| xAI | ✅ | ✅ | ✅ | ✅ | Grok 模型 |

### 原生工具支持

具有原生工具调用功能 (`supportsNativeTools: true`) 的提供商：

- **Anthropic**: Claude 工具使用格式
- **OpenAI**: 函数调用格式
- **OpenRouter**: 透传到底层提供商
- **Ollama**: 原生工具格式（带兼容性处理）
- **Gemini**: 函数声明
- **所有 OpenAI 兼容提供商**: 函数调用格式

### 流式支持

支持流式响应 (`supportsStreaming: true`) 的提供商：

- 除 Ollama 外的所有主要提供商
- 大多数 OpenAI 兼容提供商

## 模型选择

### 默认模型

在配置中设置默认模型：

```json
{
  "default_provider": "anthropic",
  "default_model": "claude-sonnet-4-20250514"
}
```

### 模型路由

将特定任务路由到不同的模型：

```json
{
  "models": {
    "routes": [
      {
        "hint": "code",
        "provider": "anthropic",
        "model": "claude-sonnet-4"
      },
      {
        "hint": "reasoning",
        "provider": "openai",
        "model": "o3-mini"
      }
    ]
  }
}
```

### 推理模型

对于 OpenAI 推理模型（o1, o3, gpt-5），需要特殊处理：

- 省略 `temperature`（模型不支持）
- 使用 `max_completion_tokens` 而非 `max_tokens`
- `reasoning_effort` 参数: `"low"`, `"medium"`, `"high"`

```json
{
  "default_model": "o3-mini",
  "reasoning_effort": "medium"
}
```

### 模型回退

配置自动模型回退：

```json
{
  "reliability": {
    "model_fallbacks": [
      {
        "model": "claude-opus-4",
        "fallbacks": ["claude-sonnet-4", "gpt-4o"]
      }
    ]
  }
}
```

## 认证

### 标准 API 密钥

大多数提供商使用 Bearer 令牌认证：

```
Authorization: Bearer sk-xxx
```

### Anthropic 认证

Anthropic 支持两种认证方式：

1. **标准 API 密钥** (`sk-ant-api03-...`):
   ```
   x-api-key: sk-ant-api03-xxx
   anthropic-version: 2023-06-01
   ```

2. **OAuth/设置令牌** (`sk-ant-oat01-...`):
   ```
   Authorization: Bearer sk-ant-oat01-xxx
   anthropic-version: 2023-06-01
   anthropic-beta: oauth-2025-04-20
   ```

### Gemini 认证

Gemini 支持多种凭据来源：

1. **API 密钥**: `GEMINI_API_KEY` 或 `GOOGLE_API_KEY`
2. **CLI OAuth 令牌**: 自动从 `~/.gemini/oauth_creds.json` 加载

### API 密钥检测

NullClaw 可以根据 API 密钥前缀自动检测提供商：

| 前缀 | 检测到的提供商 |
|------|----------------|
| `sk-or-` | OpenRouter |
| `sk-ant-` | Anthropic |
| `sk-` | OpenAI |
| `gsk_` | Groq (兼容) |
| `xai-` | xAI (兼容) |
| `pplx-` | Perplexity (兼容) |
| `AIza` | Gemini |
| `AKIA` | AWS/Bedrock (兼容) |

## 提供商接口

### VTable 方法

所有提供商都实现 `Provider` 接口：

```zig
pub const Provider = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        chatWithSystem: *const fn (...) anyerror![]const u8,
        chat: *const fn (...) anyerror!ChatResponse,
        supportsNativeTools: *const fn () bool,
        getName: *const fn () []const u8,
        deinit: *const fn () void,

        // 可选方法
        warmup: ?*const fn () void = null,
        chat_with_tools: ?*const fn (...) anyerror!ChatResponse = null,
        supports_streaming: ?*const fn () bool = null,
        stream_chat: ?*const fn (...) anyerror!StreamChatResult = null,
    };
};
```

### ProviderHolder 联合类型

`ProviderHolder` 联合类型管理提供商生命周期：

```zig
pub const ProviderHolder = union(enum) {
    openrouter: openrouter.OpenRouterProvider,
    anthropic: anthropic.AnthropicProvider,
    openai: openai.OpenAiProvider,
    gemini: gemini.GeminiProvider,
    ollama: ollama.OllamaProvider,
    compatible: compatible.OpenAiCompatibleProvider,
    // ...

    pub fn fromConfig(
        allocator: std.mem.Allocator,
        provider_name: []const u8,
        api_key: ?[]const u8,
    ) ProviderHolder;
};
```

## 最佳实践

### 提供商选择

1. **OpenRouter**: 使用一个 API 密钥访问多个提供商的最佳选择
2. **Anthropic**: 使用 Claude 模型和扩展思考的最佳选择
3. **OpenAI**: 使用 GPT-5 和推理模型所必需
4. **Groq**: 超快推理的最佳选择
5. **Ollama**: 本地、私密推理的最佳选择

### 回退策略

配置多个提供商以提高可靠性：

```json
{
  "default_provider": "openrouter",
  "reliability": {
    "fallback_providers": ["anthropic", "openai"],
    "provider_retries": 2,
    "provider_backoff_ms": 500
  }
}
```

### 成本管理

启用成本跟踪和限制：

```json
{
  "cost": {
    "enabled": true,
    "daily_limit_usd": 10.0,
    "monthly_limit_usd": 100.0,
    "warn_at_percent": 80
  }
}
```

### 安全性

安全存储 API 密钥：

1. **环境变量**: 生产环境最安全
2. **加密配置**: NullClaw 使用 ChaCha20-Poly1305 加密密钥
3. **永不提交**: 将 `config.json` 添加到 `.gitignore`

## 故障排除

### 常见错误

| 错误 | 原因 | 解决方案 |
|------|------|----------|
| `CredentialsNotSet` | 未找到 API 密钥 | 设置环境变量或配置 |
| `AnthropicApiError` | 无效的 Anthropic 请求 | 检查模型名称、参数 |
| `OpenAiApiError` | 无效的 OpenAI 请求 | 检查模型可用性 |
| `NoResponseContent` | API 返回空响应 | 检查模型是否支持该请求 |

### 调试模式

启用详细日志：

```bash
NULLCLAW_LOG=debug nullclaw agent -m "test"
```

### 测试连接

验证提供商配置：

```bash
nullclaw test-provider openrouter
nullclaw test-provider anthropic --model claude-sonnet-4
```

## 另见

- [入门指南](./getting-started.md) — 初始设置指南
- [配置](./configuration.md) — 完整配置参考
- [API 参考](./api-reference.md) — 提供商 API 详情
- [开发](./development.md) — 添加自定义提供商
