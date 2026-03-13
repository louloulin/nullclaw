# Security

This document describes NullClaw's multi-layered security architecture, designed to provide defense-in-depth protection for autonomous AI operations.

## Security Philosophy

NullClaw implements a **defense-in-depth** approach with multiple independent security layers. Each layer can operate standalone, but together they provide comprehensive protection against both accidental misuse and malicious exploitation.

### Core Principles

1. **Secure by Default**: All security features enabled unless explicitly disabled
2. **Fail Safe**: Security failures default to deny, not allow
3. **Least Privilege**: Agents operate with minimal necessary permissions
4. **Auditability**: All security-relevant events are logged and traceable

## Security Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                      Security Layers                            │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 1: Gateway Pairing (Token Authentication)         │   │
│  │ • Bearer token authentication                           │   │
│  │ • One-time pairing codes                                │   │
│  │ • Brute-force protection (5 attempts → 5min lockout)    │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 2: Autonomy Controls (Behavior Policy)            │   │
│  │ • read_only / supervised / full autonomy levels         │   │
│  │ • Command allowlisting                                  │   │
│  │ • Risk-based approval gates                             │   │
│  │ • Rate limiting (actions per hour)                      │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 3: Command Filtering (Input Validation)           │   │
│  │ • Injection attack prevention                           │   │
│  │ • Dangerous pattern blocking                            │   │
│  │ • Maximum command length enforcement                    │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 4: Sandbox Isolation (OS-level Containment)       │   │
│  │ • Landlock (Linux native)                               │   │
│  │ • Firejail (Linux external)                             │   │
│  │ • Bubblewrap (Linux container)                          │   │
│  │ • Docker (cross-platform)                               │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 5: Secrets Encryption (Data Protection)           │   │
│  │ • ChaCha20-Poly1305 AEAD encryption                     │   │
│  │ • Per-installation random keys                          │   │
│  │ • Automatic encryption at rest                          │   │
│  └─────────────────────────────────────────────────────────┘   │
│                           │                                     │
│  ┌─────────────────────────────────────────────────────────┐   │
│  │ Layer 6: Audit Logging (Accountability)                 │   │
│  │ • Structured JSON event logging                         │   │
│  │ • Automatic log rotation                                │   │
│  │ • Security event tracking                               │   │
│  └─────────────────────────────────────────────────────────┘   │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

## Layer 1: Gateway Pairing

The HTTP gateway requires token-based authentication for all API requests. This prevents unauthorized access to the agent's HTTP endpoint.

### How Pairing Works

1. **First Start**: If `require_pairing` is enabled and no tokens exist, NullClaw generates a 10-digit pairing code
2. **Pairing Request**: Client sends the pairing code to `/pair` endpoint
3. **Token Generation**: Server generates a 256-bit bearer token (prefixed with `zc_`)
4. **Token Storage**: Token stored as SHA-256 hash (plaintext never saved)
5. **Subsequent Requests**: Client includes `Authorization: Bearer zc_...` header

### Configuration

```json
{
  "gateway": {
    "port": 3000,
    "host": "127.0.0.1",
    "require_pairing": true,
    "allow_public_bind": false,
    "pair_rate_limit_per_minute": 10,
    "webhook_rate_limit_per_minute": 60,
    "paired_tokens": []
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `require_pairing` | bool | `true` | Require authentication for gateway access |
| `allow_public_bind` | bool | `false` | Allow binding to non-localhost addresses |
| `pair_rate_limit_per_minute` | u32 | `10` | Max pairing attempts per minute |
| `webhook_rate_limit_per_minute` | u32 | `60` | Max webhook requests per minute |
| `paired_tokens` | []string | `[]` | Pre-configured bearer tokens (or their SHA-256 hashes) |

### Security Features

- **Brute-force Protection**: 5 failed attempts → 5-minute lockout
- **Constant-time Comparison**: Prevents timing attacks on pairing codes
- **Token Hashing**: Tokens stored as SHA-256 hashes, never plaintext
- **Cryptographic Randomness**: Pairing codes and tokens use secure random generation

### Binding Security

By default, the gateway only binds to `127.0.0.1` (localhost). To bind to a public interface:

```json
{
  "gateway": {
    "host": "0.0.0.0",
    "allow_public_bind": true
  }
}
```

The `allow_public_bind` flag is required to prevent accidental exposure.

## Layer 2: Autonomy Controls

The autonomy system controls what actions the agent can perform without human approval.

### Autonomy Levels

| Level | Description | Use Case |
|-------|-------------|----------|
| `read_only` | Can only observe, cannot execute commands | Monitoring, analysis |
| `supervised` | Executes allowed commands, requires approval for risky operations | Development, testing |
| `full` | Autonomous execution within policy bounds | Production, trusted environments |

### Configuration

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "max_actions_per_hour": 20,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true,
    "allowed_commands": ["git", "npm", "cargo", "ls", "cat", "grep"],
    "allowed_paths": []
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `level` | string | `"supervised"` | Autonomy level: `read_only`, `supervised`, or `full` |
| `workspace_only` | bool | `true` | Restrict file operations to workspace directory |
| `max_actions_per_hour` | u32 | `20` | Rate limit for autonomous actions |
| `require_approval_for_medium_risk` | bool | `true` | Require approval for medium-risk commands |
| `block_high_risk_commands` | bool | `true` | Block high-risk commands even with approval |
| `allowed_commands` | []string | see below | Whitelist of executable commands |
| `allowed_paths` | []string | `[]` | Additional directories the agent may access |

### Default Allowed Commands

```json
["git", "npm", "cargo", "ls", "cat", "grep", "find", "echo", "pwd", "wc", "head", "tail"]
```

## Layer 3: Command Filtering

Every shell command is analyzed for security risks before execution.

### Risk Classification

| Risk Level | Examples | Default Behavior |
|------------|----------|------------------|
| **Low** | `ls`, `cat`, `git status` | Allowed without approval |
| **Medium** | `git commit`, `npm install`, `touch` | Requires approval (if configured) |
| **High** | `rm`, `sudo`, `curl`, `dd` | Blocked by default |

### High-Risk Commands (Always Blocked by Default)

```
rm, mkfs, dd, shutdown, reboot, halt, poweroff, sudo, su, chown, chmod,
useradd, userdel, usermod, passwd, mount, umount, iptables, ufw,
firewall-cmd, curl, wget, nc, ncat, netcat, scp, ssh, ftp, telnet
```

### Injection Attack Prevention

NullClaw blocks commands containing:

| Pattern | Example | Reason |
|---------|---------|--------|
| Command substitution | `` `whoami` ``, `$(cmd)` | Arbitrary command execution |
| Environment expansion | `${VAR}` | Bypass path restrictions |
| Process substitution | `<(cmd)`, `>(cmd)` | Arbitrary file descriptor access |
| Output redirection | `>`, `>>` | Arbitrary file writes |
| Background execution | `cmd &` | Escape timeout controls |
| Shell chains (selective) | `cmd; rm -rf /` | Hidden destructive commands |
| Fork bombs | `:(){ :|:& };:` | Resource exhaustion |

### Dangerous Argument Detection

Some commands are allowed but with dangerous arguments blocked:

| Command | Blocked Arguments | Reason |
|---------|-------------------|--------|
| `find` | `-exec`, `-ok` | Arbitrary command execution |
| `git` | `config`, `alias`, `-c` | Configuration manipulation |
| `tee` | (entire command) | Bypasses redirect restrictions |

### Command Length Limits

Commands exceeding 16KB are rejected outright (never truncated) to prevent buffer overflow attacks and "tail bypass" exploits where malicious commands are hidden past analysis limits.

## Layer 4: Sandbox Isolation

Sandboxes provide OS-level isolation for command execution, limiting the blast radius of potential exploits.

### Available Sandbox Backends

| Backend | Platform | Description | Isolation Level |
|---------|----------|-------------|-----------------|
| **Landlock** | Linux | Native kernel sandboxing (5.13+) | High |
| **Firejail** | Linux | External sandbox program | High |
| **Bubblewrap** | Linux | Container-like isolation | High |
| **Docker** | Cross-platform | Container-based isolation | Very High |
| **None** | All | No additional isolation | Application-level only |

### Auto-Detection Priority

On Linux: `landlock` → `firejail` → `bubblewrap` → `docker` → `none`
On macOS: `docker` → `none`

### Configuration

```json
{
  "security": {
    "sandbox": {
      "enabled": null,
      "backend": "auto",
      "firejail_args": []
    }
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enabled` | bool? | `null` | Override auto-detection (null = auto) |
| `backend` | string | `"auto"` | Sandbox backend: `auto`, `none`, `landlock`, `firejail`, `bubblewrap`, `docker` |
| `firejail_args` | []string | `[]` | Additional Firejail arguments |

### Sandbox Backend Details

#### Landlock (Linux Recommended)

- **Requirements**: Linux kernel 5.13+, `landlock_create_ruleset` syscall
- **Isolation**: Filesystem access control, no network by default
- **Performance**: Minimal overhead (native kernel feature)
- **Best for**: Production Linux deployments

#### Firejail

- **Requirements**: `firejail` binary installed
- **Isolation**: Namespaces, seccomp, capabilities
- **Performance**: Low overhead
- **Best for**: Systems with Firejail pre-installed

#### Bubblewrap

- **Requirements**: `bwrap` binary installed
- **Isolation**: User namespaces, mount namespaces
- **Performance**: Very low overhead
- **Best for**: Container-like isolation without Docker

#### Docker

- **Requirements**: Docker installed and running
- **Isolation**: Full container isolation
- **Performance**: Moderate overhead
- **Best for**: Cross-platform consistency, maximum isolation

### Docker Sandbox Configuration

```json
{
  "runtime": {
    "kind": "docker",
    "docker": {
      "image": "alpine:3.20",
      "network": "none",
      "memory_limit_mb": 512,
      "cpu_limit": 1.0,
      "read_only_rootfs": true,
      "mount_workspace": true
    }
  }
}
```

## Layer 5: Secrets Encryption

API keys and sensitive configuration values are encrypted at rest using ChaCha20-Poly1305 AEAD encryption.

### How It Works

1. **Key Generation**: On first use, a 256-bit random key is generated
2. **Key Storage**: Key stored in `.secret_key` with 0600 permissions (owner-only)
3. **Encryption**: Secrets prefixed with `enc2:` when stored
4. **Decryption**: Automatic decryption when secrets are read

### Encrypted Secret Format

```
enc2:<hex(nonce || ciphertext || tag)>
```

- **Nonce**: 12 bytes (random per encryption)
- **Ciphertext**: Variable length
- **Tag**: 16 bytes (authentication)

### Configuration

```json
{
  "secrets": {
    "encrypt": true
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `encrypt` | bool | `true` | Enable encryption of API keys and secrets |

### Security Properties

- **Algorithm**: ChaCha20-Poly1305 (authenticated encryption)
- **Key Size**: 256 bits
- **Nonce Size**: 96 bits (random, never reused)
- **Integrity**: Poly1305 authentication tag prevents tampering
- **Key Isolation**: Each installation has a unique key

### Example

```json
{
  "models": {
    "providers": [
      {
        "name": "openai",
        "api_key": "enc2:3a7f8c...encrypted_hex...",
        "base_url": null
      }
    ]
  }
}
```

Plaintext API keys are automatically encrypted on first load. Pre-encrypted values can also be provided.

## Layer 6: Audit Logging

All security-relevant events are logged in structured JSON format for accountability and forensics.

### Audit Event Types

| Event Type | Description |
|------------|-------------|
| `command_execution` | Shell command executed |
| `file_access` | File read/write operation |
| `config_change` | Configuration modified |
| `auth_success` | Successful authentication |
| `auth_failure` | Failed authentication attempt |
| `policy_violation` | Security policy violated |
| `security_event` | General security event |

### Event Structure

```json
{
  "timestamp_s": 1709600000,
  "event_id": 42,
  "event_type": "command_execution",
  "actor": {
    "channel": "cli",
    "user_id": "user123",
    "username": "alice"
  },
  "action": {
    "command": "git status",
    "risk_level": "low",
    "approved": false,
    "allowed": true
  },
  "result": {
    "success": true,
    "exit_code": 0,
    "duration_ms": 15
  },
  "security": {
    "policy_violation": false,
    "sandbox_backend": "landlock"
  }
}
```

### Configuration

```json
{
  "security": {
    "audit": {
      "enabled": true,
      "log_file": null,
      "log_path": "audit.log",
      "retention_days": 90,
      "max_size_mb": 100,
      "sign_events": false
    }
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enabled` | bool | `true` | Enable audit logging |
| `log_file` | string? | `null` | Deprecated: use `log_path` |
| `log_path` | string | `"audit.log"` | Path to audit log file |
| `retention_days` | u32 | `90` | Log retention period |
| `max_size_mb` | u32 | `100` | Max log size before rotation |
| `sign_events` | bool | `false` | Cryptographically sign events (future) |

### Log Rotation

When the log exceeds `max_size_mb`, automatic rotation occurs:

1. Existing `.N.log` files shift: `.9.log` → `.10.log`, etc.
2. Current log renamed to `.1.log`
3. New empty log created

Maximum 10 rotated logs are retained.

## Resource Limits

In addition to security-focused controls, NullClaw enforces resource limits to prevent runaway operations.

### Configuration

```json
{
  "security": {
    "resources": {
      "max_memory_mb": 512,
      "max_cpu_percent": 80,
      "max_disk_mb": 1024,
      "max_cpu_time_seconds": 60,
      "max_subprocesses": 10,
      "memory_monitoring": true
    }
  }
}
```

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `max_memory_mb` | u32 | `512` | Maximum memory usage per operation |
| `max_cpu_percent` | u32 | `80` | Maximum CPU percentage |
| `max_disk_mb` | u32 | `1024` | Maximum disk usage |
| `max_cpu_time_seconds` | u64 | `60` | Maximum CPU time per command |
| `max_subprocesses` | u32 | `10` | Maximum concurrent subprocesses |
| `memory_monitoring` | bool | `true` | Enable memory usage monitoring |

## Best Practices

### Development Environment

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true
  },
  "security": {
    "sandbox": {
      "backend": "none"
    }
  }
}
```

### Production Environment

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true
  },
  "security": {
    "sandbox": {
      "backend": "auto"
    },
    "audit": {
      "enabled": true
    }
  },
  "gateway": {
    "require_pairing": true,
    "allow_public_bind": false
  }
}
```

### High-Security Environment

```json
{
  "autonomy": {
    "level": "supervised",
    "workspace_only": true,
    "max_actions_per_hour": 10,
    "require_approval_for_medium_risk": true,
    "block_high_risk_commands": true
  },
  "security": {
    "sandbox": {
      "backend": "docker"
    },
    "audit": {
      "enabled": true,
      "retention_days": 365
    },
    "resources": {
      "max_memory_mb": 256,
      "max_cpu_time_seconds": 30
    }
  },
  "runtime": {
    "kind": "docker",
    "docker": {
      "read_only_rootfs": true,
      "network": "none"
    }
  }
}
```

## Security Checklist

Before deploying NullClaw:

- [ ] Enable `require_pairing` for gateway access
- [ ] Set `allow_public_bind` to `false` unless explicitly needed
- [ ] Use `supervised` autonomy level for production
- [ ] Configure appropriate `allowed_commands` whitelist
- [ ] Enable sandboxing with `backend: "auto"` or a specific backend
- [ ] Enable audit logging
- [ ] Set appropriate resource limits
- [ ] Use Docker runtime for maximum isolation in untrusted environments
- [ ] Review and rotate `paired_tokens` periodically
- [ ] Set `secrets.encrypt: true` (default)

## See Also

- [Configuration](./configuration.md) - Full configuration reference
- [Architecture](./architecture.md) - System architecture overview
- [Getting Started](./getting-started.md) - Initial setup guide
