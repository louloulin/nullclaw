# Deployment

This guide covers deploying NullClaw in production environments using binaries, Docker, or systemd services.

## Quick Start

The fastest way to deploy NullClaw:

```bash
# Download pre-built binary (Linux/macOS/Windows)
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
./nullclaw gateway

# Or use Docker
docker run -d -p 3000:3000 -e OPENROUTER_API_KEY=sk-or-xxx ghcr.io/nullclaw/nullclaw:latest
```

## Binary Deployment

### Pre-built Binaries

Download binaries from [GitHub Releases](https://github.com/nullclaw/nullclaw/releases):

| Platform | Binary | Size |
|----------|--------|------|
| Linux x86_64 | `nullclaw-linux-x86_64.bin` | 678 KB |
| Linux ARM64 | `nullclaw-linux-aarch64.bin` | 660 KB |
| macOS ARM | `nullclaw-macos-aarch64.bin` | 700 KB |
| Windows x86_64 | `nullclaw-windows-x86_64.exe` | 720 KB |

### Installation

**Linux/macOS:**
```bash
# Download and install
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
sudo mv nullclaw /usr/local/bin/

# Verify
nullclaw --version
```

**Windows (PowerShell):**
```powershell
# Download
Invoke-WebRequest -Uri "https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-windows-x86_64.exe" -OutFile "nullclaw.exe"

# Add to PATH or move to a directory in PATH
```

### Build from Source

For custom builds or development versions:

```bash
# Clone and build
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw
zig build -Doptimize=ReleaseSmall

# Binary location
./zig-out/bin/nullclaw --version
```

See [Development](./development.md) for detailed build instructions.

### Cross-Compilation

Build for any platform from any host:

```bash
# Linux ARM64 (Raspberry Pi, Termux)
zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSmall

# Linux x86_64 (static musl)
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSmall

# Windows from Linux/macOS
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall

# macOS from Linux (limited support)
zig build -Dtarget=aarch64-macos -Doptimize=ReleaseSmall
```

## Docker Deployment

### Pre-built Images

Official images are available at `ghcr.io/nullclaw/nullclaw`:

```bash
# Latest version
docker pull ghcr.io/nullclaw/nullclaw:latest

# Specific version
docker pull ghcr.io/nullclaw/nullclaw:v2026.2.22
```

### Basic Docker Run

```bash
# Run gateway with environment variables
docker run -d \
  --name nullclaw \
  -p 3000:3000 \
  -e OPENROUTER_API_KEY=sk-or-xxx \
  -v nullclaw-data:/root/.nullclaw \
  ghcr.io/nullclaw/nullclaw:latest

# Check logs
docker logs -f nullclaw

# Health check
curl http://localhost:3000/health
```

### Docker Compose

NullClaw includes a `docker-compose.yml` with two profiles:

**Gateway Mode:**
```bash
# Create .env file with your API key
echo "OPENROUTER_API_KEY=sk-or-xxx" > .env

# Start gateway
docker compose --profile gateway up -d

# Check status
docker compose logs -f gateway
```

**Agent Mode (Interactive):**
```bash
# Start interactive agent
docker compose --profile agent run agent

# Or with TTY attached
docker compose --profile agent up -d
docker attach nullclaw-agent-1
```

### Docker Compose Configuration

```yaml
services:
  agent:
    build: .
    image: nullclaw:latest
    profiles: ["agent"]
    stdin_open: true
    tty: true
    env_file:
      - path: .env
        required: false
    volumes:
      - nullclaw-data:/root/.nullclaw
    restart: unless-stopped

  gateway:
    build: .
    image: nullclaw:latest
    profiles: ["gateway"]
    ports:
      - "8080:8080"
    env_file:
      - path: .env
        required: false
    volumes:
      - nullclaw-data:/root/.nullclaw
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:8080/health"]
      interval: 30s
      timeout: 5s
      retries: 3

volumes:
  nullclaw-data:
```

### Build Custom Image

```bash
# Build from source
docker build -t nullclaw:custom .

# Build with specific version
docker build --build-arg VERSION=2026.3.1 -t nullclaw:v2026.3.1 .
```

### Environment Variables

Configure NullClaw via environment variables:

| Variable | Description | Example |
|----------|-------------|---------|
| `OPENROUTER_API_KEY` | OpenRouter API key | `sk-or-v1-xxx` |
| `ANTHROPIC_API_KEY` | Anthropic API key | `sk-ant-xxx` |
| `OPENAI_API_KEY` | OpenAI API key | `sk-xxx` |
| `NULLCLAW_GATEWAY_PORT` | Gateway port | `3000` |
| `NULLCLAW_GATEWAY_HOST` | Gateway bind address | `0.0.0.0` |
| `NULLCLAW_WORKSPACE` | Workspace directory | `/workspace` |

## Systemd Service (Linux)

Create a systemd service for automatic startup and management.

### Service Unit File

Create `/etc/systemd/system/nullclaw.service`:

```ini
[Unit]
Description=NullClaw AI Agent Gateway
After=network.target

[Service]
Type=simple
User=nullclaw
Group=nullclaw
WorkingDirectory=/opt/nullclaw
ExecStart=/usr/local/bin/nullclaw gateway --port 3000 --host 127.0.0.1
Restart=always
RestartSec=5

# Environment
Environment=OPENROUTER_API_KEY=sk-or-xxx
Environment=NULLCLAW_WORKSPACE=/opt/nullclaw/workspace

# Security hardening
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/opt/nullclaw
ReadOnlyPaths=/etc/ssl/certs

# Resource limits
LimitNOFILE=65536
MemoryMax=512M

[Install]
WantedBy=multi-user.target
```

### Service Management

```bash
# Create user
sudo useradd -r -s /bin/false nullclaw
sudo mkdir -p /opt/nullclaw/workspace
sudo chown nullclaw:nullclaw /opt/nullclaw

# Install binary
sudo cp nullclaw /usr/local/bin/
sudo chmod +x /usr/local/bin/nullclaw

# Enable and start
sudo systemctl daemon-reload
sudo systemctl enable nullclaw
sudo systemctl start nullclaw

# Check status
sudo systemctl status nullclaw

# View logs
sudo journalctl -u nullclaw -f
```

### Configuration via Environment

Store sensitive configuration in a separate file:

**`/etc/nullclaw/config.env`:**
```bash
OPENROUTER_API_KEY=sk-or-xxx
ANTHROPIC_API_KEY=sk-ant-xxx
NULLCLAW_GATEWAY_PORT=3000
NULLCLAW_GATEWAY_HOST=127.0.0.1
```

**Update service file:**
```ini
[Service]
EnvironmentFile=/etc/nullclaw/config.env
```

## Production Setup

### Reverse Proxy (Nginx)

Place Nginx in front of NullClaw for TLS termination and load balancing:

**`/etc/nginx/sites-available/nullclaw`:**
```nginx
upstream nullclaw {
    server 127.0.0.1:3000;
    keepalive 32;
}

server {
    listen 80;
    server_name api.example.com;
    return 301 https://$server_name$request_uri;
}

server {
    listen 443 ssl http2;
    server_name api.example.com;

    # TLS configuration
    ssl_certificate /etc/letsencrypt/live/api.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/api.example.com/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256;
    ssl_prefer_server_ciphers off;

    # Security headers
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;

    # Proxy to NullClaw
    location / {
        proxy_pass http://nullclaw;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";

        # Timeouts
        proxy_connect_timeout 60s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;

        # Buffer settings
        proxy_buffering off;
    }

    # WebSocket support
    location /ws {
        proxy_pass http://nullclaw;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_read_timeout 86400s;
    }
}
```

**Enable site:**
```bash
sudo ln -s /etc/nginx/sites-available/nullclaw /etc/nginx/sites-enabled/
sudo nginx -t
sudo systemctl reload nginx
```

### TLS/SSL with Let's Encrypt

```bash
# Install certbot
sudo apt install certbot python3-certbot-nginx

# Obtain certificate
sudo certbot --nginx -d api.example.com

# Auto-renewal
sudo systemctl enable certbot.timer
```

### Health Monitoring

NullClaw provides health endpoints for monitoring:

```bash
# Basic health check
curl http://localhost:3000/health
# Response: {"status": "ok"}

# Detailed readiness check
curl http://localhost:3000/ready
# Response: {"status": "ready", "checks": [...]}
```

**Prometheus/Grafana Integration:**
```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'nullclaw'
    static_configs:
      - targets: ['localhost:3000']
    metrics_path: /metrics
```

### Logging

Configure structured logging for production:

**JSON logging to file:**
```bash
# Redirect stdout/stderr to log file
./nullclaw gateway >> /var/log/nullclaw/gateway.log 2>&1
```

**Log rotation with logrotate:**

**`/etc/logrotate.d/nullclaw`:**
```
/var/log/nullclaw/*.log {
    daily
    missingok
    rotate 14
    compress
    delaycompress
    notifempty
    create 0640 nullclaw nullclaw
    sharedscripts
    postrotate
        systemctl reload nullclaw > /dev/null 2>&1 || true
    endscript
}
```

### Resource Limits

Configure resource limits in production:

**Systemd resource limits:**
```ini
[Service]
# Memory limit
MemoryMax=512M
MemoryHigh=400M

# CPU limit (50% of one core)
CPUQuota=50%

# File descriptors
LimitNOFILE=65536

# Process limit
LimitNPROC=256
```

**Docker resource limits:**
```bash
docker run -d \
  --memory=512m \
  --memory-swap=512m \
  --cpus=0.5 \
  --pids-limit=256 \
  ghcr.io/nullclaw/nullclaw:latest
```

## Security Considerations

### Gateway Security

1. **Enable Pairing**: Always require authentication
   ```json
   {
     "gateway": {
       "require_pairing": true,
       "allow_public_bind": false
     }
   }
   ```

2. **Bind to Localhost**: Default binds to `127.0.0.1`
   ```bash
   nullclaw gateway --host 127.0.0.1 --port 3000
   ```

3. **Use Reverse Proxy**: Place behind Nginx with TLS for public access

4. **Rotate Tokens**: Periodically review and rotate paired tokens
   ```bash
   # View paired tokens
   nullclaw status

   # Remove old tokens from config
   ```

### Sandbox Isolation

Enable sandboxing for command execution:

```json
{
  "security": {
    "sandbox": {
      "backend": "auto"
    }
  }
}
```

See [Security](./security.md) for complete security configuration.

### Secrets Management

API keys are encrypted at rest by default:

```json
{
  "secrets": {
    "encrypt": true
  }
}
```

Never commit plaintext API keys to version control.

## Upgrading

### Binary Upgrade

```bash
# Stop service
sudo systemctl stop nullclaw

# Backup
sudo cp /usr/local/bin/nullclaw /usr/local/bin/nullclaw.backup

# Download new version
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
sudo mv nullclaw /usr/local/bin/

# Start service
sudo systemctl start nullclaw

# Verify
nullclaw --version
```

### Docker Upgrade

```bash
# Pull latest image
docker pull ghcr.io/nullclaw/nullclaw:latest

# Stop and remove container
docker stop nullclaw
docker rm nullclaw

# Start with new image
docker run -d \
  --name nullclaw \
  -p 3000:3000 \
  -v nullclaw-data:/root/.nullclaw \
  ghcr.io/nullclaw/nullclaw:latest
```

### Configuration Migration

NullClaw maintains backward compatibility. Check release notes for breaking changes:

```bash
# Check configuration
nullclaw status

# Validate configuration
nullclaw config --validate
```

## Troubleshooting

### Common Issues

**Port Already in Use:**
```bash
# Find process using port
sudo lsof -i :3000

# Kill process
sudo kill -9 <PID>
```

**Permission Denied:**
```bash
# Check file permissions
ls -la ~/.nullclaw/

# Fix permissions
chmod 700 ~/.nullclaw
chmod 600 ~/.nullclaw/config.json
```

**API Key Not Found:**
```bash
# Verify environment variable
echo $OPENROUTER_API_KEY

# Check configuration
nullclaw status
```

**Health Check Failing:**
```bash
# Check gateway is running
curl http://localhost:3000/health

# Check logs
sudo journalctl -u nullclaw -n 100
```

### Debug Mode

Run with verbose logging:

```bash
# Enable debug output
RUST_LOG=debug nullclaw gateway

# Or use Zig's built-in logging
zig build -Doptimize=Debug
./zig-out/bin/nullclaw gateway
```

## See Also

- [Configuration](./configuration.md) — Full configuration reference
- [Development](./development.md) — Building from source
- [Security](./security.md) — Security best practices
- [API](./api.md) — Gateway API documentation
