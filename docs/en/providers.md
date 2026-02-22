# Providers

NullClaw supports 22+ AI providers through a unified interface. This document covers provider configuration, authentication, capabilities, and usage patterns.

## Overview

All providers implement the same vtable-based `Provider` interface, allowing seamless switching between providers without code changes. The system automatically handles:

- **API key resolution** from config or environment variables
- **Request formatting** for each provider's API format
- **Response parsing** including tool calls and streaming
- **Error handling** with automatic retry and fallback

## Supported Providers

### Primary Providers

| Provider | Key | API Key Prefix | Base URL |
|----------|-----|----------------|----------|
| **OpenRouter** | `openrouter` | `sk-or-` | `https://openrouter.ai/api/v1` |
| **Anthropic** | `anthropic` | `sk-ant-` | `https://api.anthropic.com` |
| **OpenAI** | `openai` | `sk-` | `https://api.openai.com/v1` |
| **Google Gemini** | `gemini` | `AIza` | `https://generativelanguage.googleapis.com` |
| **Ollama** | `ollama` | — | `http://localhost:11434` |

### OpenAI-Compatible Providers

These providers use the OpenAI chat completions API format:

| Provider | Key | Base URL |
|----------|-----|----------|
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

### Chinese Providers

| Provider | Key | Base URL |
|----------|-----|----------|
| **Moonshot / Kimi** | `moonshot`, `kimi` | `https://api.moonshot.cn` |
| **Z.AI / GLM** | `zai`, `z.ai`, `glm`, `zhipu` | `https://api.z.ai/api/paas/v4` |
| **MiniMax** | `minimax` | `https://api.minimaxi.com/v1` |
| **Qwen / DashScope** | `qwen`, `dashscope` | `https://dashscope.aliyuncs.com/compatible-mode/v1` |
| **Qianfan / Baidu** | `qianfan`, `baidu` | `https://aip.baidubce.com` |

### Cloud/Gateways

| Provider | Key | Base URL |
|----------|-----|----------|
| **Venice** | `venice` | `https://api.venice.ai` |
| **Vercel AI Gateway** | `vercel`, `vercel-ai` | `https://api.vercel.ai` |
| **Cloudflare AI Gateway** | `cloudflare`, `cloudflare-ai` | `https://gateway.ai.cloudflare.com/v1` |
| **Amazon Bedrock** | `bedrock`, `aws-bedrock` | `https://bedrock-runtime.us-east-1.amazonaws.com` |

### Custom Endpoints

For providers not listed above, use the `custom:` prefix:

```json
{
  "default_provider": "custom:https://your-api.com/v1"
}
```

For Anthropic-compatible custom endpoints:

```json
{
  "default_provider": "anthropic-custom:https://your-anthropic-proxy.com"
}
```

## Configuration

### Basic Setup

Configure providers in `~/.nullclaw/config.json`:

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

### Environment Variables

API keys can be set via environment variables (no config file needed):

```bash
# Provider-specific (highest priority)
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

# Generic fallback
export NULLCLAW_API_KEY="xxx"
export API_KEY="xxx"
```

### API Key Resolution Order

1. **Explicit config**: `models.providers[name].api_key`
2. **Provider-specific env**: `OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY`, etc.
3. **Generic fallback**: `NULLCLAW_API_KEY`, `API_KEY`

### Custom Base URL

Override the default API endpoint:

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

## Provider Capabilities

### Feature Matrix

| Provider | Chat | Streaming | Tools | Multimodal | Notes |
|----------|------|-----------|-------|------------|-------|
| OpenRouter | ✅ | ✅ | ✅ | ✅ | Aggregates all providers |
| Anthropic | ✅ | ✅ | ✅ | ✅ | Extended thinking support |
| OpenAI | ✅ | ✅ | ✅ | ✅ | Reasoning models (o1, o3) |
| Gemini | ✅ | ✅ | ✅ | ✅ | CLI OAuth token support |
| Ollama | ✅ | — | ✅ | ✅ | Local models, no API key |
| Groq | ✅ | ✅ | ✅ | — | Ultra-fast inference |
| DeepSeek | ✅ | ✅ | ✅ | — | Reasoning models |
| xAI | ✅ | ✅ | ✅ | ✅ | Grok models |

### Native Tool Support

Providers with native tool calling (`supportsNativeTools: true`):

- **Anthropic**: Claude tool use format
- **OpenAI**: Function calling format
- **OpenRouter**: Pass-through to underlying provider
- **Ollama**: Native tool format with quirk handling
- **Gemini**: Function declarations
- **All OpenAI-compatible**: Function calling format

### Streaming Support

Providers with streaming (`supportsStreaming: true`):

- All primary providers except Ollama
- Most OpenAI-compatible providers

## Model Selection

### Default Model

Set the default model in config:

```json
{
  "default_provider": "anthropic",
  "default_model": "claude-sonnet-4-20250514"
}
```

### Model Routing

Route specific tasks to different models:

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

### Reasoning Models

For OpenAI reasoning models (o1, o3, gpt-5), special handling applies:

- `temperature` is omitted (models don't support it)
- `max_completion_tokens` used instead of `max_tokens`
- `reasoning_effort` parameter: `"low"`, `"medium"`, `"high"`

```json
{
  "default_model": "o3-mini",
  "reasoning_effort": "medium"
}
```

### Model Fallbacks

Configure automatic model fallbacks:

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

## Authentication

### Standard API Keys

Most providers use Bearer token authentication:

```
Authorization: Bearer sk-xxx
```

### Anthropic Authentication

Anthropic supports two authentication methods:

1. **Standard API Key** (`sk-ant-api03-...`):
   ```
   x-api-key: sk-ant-api03-xxx
   anthropic-version: 2023-06-01
   ```

2. **OAuth/Setup Token** (`sk-ant-oat01-...`):
   ```
   Authorization: Bearer sk-ant-oat01-xxx
   anthropic-version: 2023-06-01
   anthropic-beta: oauth-2025-04-20
   ```

### Gemini Authentication

Gemini supports multiple credential sources:

1. **API Key**: `GEMINI_API_KEY` or `GOOGLE_API_KEY`
2. **CLI OAuth Token**: Automatically loaded from `~/.gemini/oauth_creds.json`

### API Key Detection

NullClaw can auto-detect the provider from an API key prefix:

| Prefix | Detected Provider |
|--------|-------------------|
| `sk-or-` | OpenRouter |
| `sk-ant-` | Anthropic |
| `sk-` | OpenAI |
| `gsk_` | Groq (compatible) |
| `xai-` | xAI (compatible) |
| `pplx-` | Perplexity (compatible) |
| `AIza` | Gemini |
| `AKIA` | AWS/Bedrock (compatible) |

## Provider Interface

### VTable Methods

All providers implement the `Provider` interface:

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

        // Optional methods
        warmup: ?*const fn () void = null,
        chat_with_tools: ?*const fn (...) anyerror!ChatResponse = null,
        supports_streaming: ?*const fn () bool = null,
        stream_chat: ?*const fn (...) anyerror!StreamChatResult = null,
    };
};
```

### Provider Holder

The `ProviderHolder` union manages provider lifecycle:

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

## Best Practices

### Provider Selection

1. **OpenRouter**: Best for accessing multiple providers with one API key
2. **Anthropic**: Best for Claude models with extended thinking
3. **OpenAI**: Required for GPT-5 and reasoning models
4. **Groq**: Best for ultra-fast inference
5. **Ollama**: Best for local, private inference

### Fallback Strategy

Configure multiple providers for reliability:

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

### Cost Management

Enable cost tracking and limits:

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

### Security

Store API keys securely:

1. **Environment variables**: Safest for production
2. **Encrypted config**: NullClaw encrypts secrets with ChaCha20-Poly1305
3. **Never commit**: Add `config.json` to `.gitignore`

## Troubleshooting

### Common Errors

| Error | Cause | Solution |
|-------|-------|----------|
| `CredentialsNotSet` | No API key found | Set env var or config |
| `AnthropicApiError` | Invalid Anthropic request | Check model name, parameters |
| `OpenAiApiError` | Invalid OpenAI request | Check model availability |
| `NoResponseContent` | Empty response from API | Check model supports the request |

### Debug Mode

Enable verbose logging:

```bash
NULLCLAW_LOG=debug nullclaw agent -m "test"
```

### Testing Connectivity

Verify provider setup:

```bash
nullclaw test-provider openrouter
nullclaw test-provider anthropic --model claude-sonnet-4
```

## See Also

- [Getting Started](./getting-started.md) — Initial setup guide
- [Configuration](./configuration.md) — Full configuration reference
- [API Reference](./api-reference.md) — Provider API details
- [Development](./development.md) — Adding custom providers
