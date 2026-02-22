# 部署

本指南介绍如何在生产环境中使用二进制文件、Docker 或 systemd 服务部署 NullClaw。

## 快速开始

部署 NullClaw 的最快方式：

```bash
# 下载预编译二进制文件 (Linux/macOS/Windows)
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
./nullclaw gateway

# 或使用 Docker
docker run -d -p 3000:3000 -e OPENROUTER_API_KEY=sk-or-xxx ghcr.io/nullclaw/nullclaw:latest
```

## 二进制部署

### 预编译二进制文件

从 [GitHub Releases](https://github.com/nullclaw/nullclaw/releases) 下载二进制文件：

| 平台 | 二进制文件 | 大小 |
|------|-----------|------|
| Linux x86_64 | `nullclaw-linux-x86_64.bin` | 678 KB |
| Linux ARM64 | `nullclaw-linux-aarch64.bin` | 660 KB |
| macOS ARM | `nullclaw-macos-aarch64.bin` | 700 KB |
| Windows x86_64 | `nullclaw-windows-x86_64.exe` | 720 KB |

### 安装

**Linux/macOS:**
```bash
# 下载并安装
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
sudo mv nullclaw /usr/local/bin/

# 验证
nullclaw --version
```

**Windows (PowerShell):**
```powershell
# 下载
Invoke-WebRequest -Uri "https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-windows-x86_64.exe" -OutFile "nullclaw.exe"

# 添加到 PATH 或移动到 PATH 中的目录
```

### 从源码构建

自定义构建或开发版本：

```bash
# 克隆并构建
git clone https://github.com/nullclaw/nullclaw.git
cd nullclaw
zig build -Doptimize=ReleaseSmall

# 二进制文件位置
./zig-out/bin/nullclaw --version
```

详细构建说明请参阅 [开发指南](./development.md)。

### 交叉编译

从任意主机为任意平台构建：

```bash
# Linux ARM64 (树莓派, Termux)
zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSmall

# Linux x86_64 (静态 musl)
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSmall

# 从 Linux/macOS 构建 Windows 版本
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall

# 从 Linux 构建 macOS 版本 (支持有限)
zig build -Dtarget=aarch64-macos -Doptimize=ReleaseSmall
```

## Docker 部署

### 预构建镜像

官方镜像位于 `ghcr.io/nullclaw/nullclaw`：

```bash
# 最新版本
docker pull ghcr.io/nullclaw/nullclaw:latest

# 特定版本
docker pull ghcr.io/nullclaw/nullclaw:v2026.2.22
```

### 基本运行

```bash
# 使用环境变量运行网关
docker run -d \
  --name nullclaw \
  -p 3000:3000 \
  -e OPENROUTER_API_KEY=sk-or-xxx \
  -v nullclaw-data:/root/.nullclaw \
  ghcr.io/nullclaw/nullclaw:latest

# 查看日志
docker logs -f nullclaw

# 健康检查
curl http://localhost:3000/health
```

### Docker Compose

NullClaw 包含一个 `docker-compose.yml`，提供两种配置模式：

**网关模式:**
```bash
# 创建包含 API 密钥的 .env 文件
echo "OPENROUTER_API_KEY=sk-or-xxx" > .env

# 启动网关
docker compose --profile gateway up -d

# 查看状态
docker compose logs -f gateway
```

**代理模式 (交互式):**
```bash
# 启动交互式代理
docker compose --profile agent run agent

# 或附加 TTY
docker compose --profile agent up -d
docker attach nullclaw-agent-1
```

### Docker Compose 配置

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

### 构建自定义镜像

```bash
# 从源码构建
docker build -t nullclaw:custom .

# 构建特定版本
docker build --build-arg VERSION=2026.3.1 -t nullclaw:v2026.3.1 .
```

### 环境变量

通过环境变量配置 NullClaw：

| 变量 | 描述 | 示例 |
|------|------|------|
| `OPENROUTER_API_KEY` | OpenRouter API 密钥 | `sk-or-v1-xxx` |
| `ANTHROPIC_API_KEY` | Anthropic API 密钥 | `sk-ant-xxx` |
| `OPENAI_API_KEY` | OpenAI API 密钥 | `sk-xxx` |
| `NULLCLAW_GATEWAY_PORT` | 网关端口 | `3000` |
| `NULLCLAW_GATEWAY_HOST` | 网关绑定地址 | `0.0.0.0` |
| `NULLCLAW_WORKSPACE` | 工作空间目录 | `/workspace` |

## Systemd 服务 (Linux)

创建 systemd 服务以实现自动启动和管理。

### 服务单元文件

创建 `/etc/systemd/system/nullclaw.service`：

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

# 环境变量
Environment=OPENROUTER_API_KEY=sk-or-xxx
Environment=NULLCLAW_WORKSPACE=/opt/nullclaw/workspace

# 安全加固
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/opt/nullclaw
ReadOnlyPaths=/etc/ssl/certs

# 资源限制
LimitNOFILE=65536
MemoryMax=512M

[Install]
WantedBy=multi-user.target
```

### 服务管理

```bash
# 创建用户
sudo useradd -r -s /bin/false nullclaw
sudo mkdir -p /opt/nullclaw/workspace
sudo chown nullclaw:nullclaw /opt/nullclaw

# 安装二进制文件
sudo cp nullclaw /usr/local/bin/
sudo chmod +x /usr/local/bin/nullclaw

# 启用并启动
sudo systemctl daemon-reload
sudo systemctl enable nullclaw
sudo systemctl start nullclaw

# 检查状态
sudo systemctl status nullclaw

# 查看日志
sudo journalctl -u nullclaw -f
```

### 通过环境文件配置

将敏感配置存储在单独的文件中：

**`/etc/nullclaw/config.env`:**
```bash
OPENROUTER_API_KEY=sk-or-xxx
ANTHROPIC_API_KEY=sk-ant-xxx
NULLCLAW_GATEWAY_PORT=3000
NULLCLAW_GATEWAY_HOST=127.0.0.1
```

**更新服务文件:**
```ini
[Service]
EnvironmentFile=/etc/nullclaw/config.env
```

## 生产环境配置

### 反向代理 (Nginx)

在 NullClaw 前放置 Nginx 用于 TLS 终止和负载均衡：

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

    # TLS 配置
    ssl_certificate /etc/letsencrypt/live/api.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/api.example.com/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256;
    ssl_prefer_server_ciphers off;

    # 安全头
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;

    # 代理到 NullClaw
    location / {
        proxy_pass http://nullclaw;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";

        # 超时设置
        proxy_connect_timeout 60s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;

        # 缓冲设置
        proxy_buffering off;
    }

    # WebSocket 支持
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

**启用站点:**
```bash
sudo ln -s /etc/nginx/sites-available/nullclaw /etc/nginx/sites-enabled/
sudo nginx -t
sudo systemctl reload nginx
```

### TLS/SSL 与 Let's Encrypt

```bash
# 安装 certbot
sudo apt install certbot python3-certbot-nginx

# 获取证书
sudo certbot --nginx -d api.example.com

# 自动续期
sudo systemctl enable certbot.timer
```

### 健康监控

NullClaw 提供健康检查端点用于监控：

```bash
# 基本健康检查
curl http://localhost:3000/health
# 响应: {"status": "ok"}

# 详细就绪检查
curl http://localhost:3000/ready
# 响应: {"status": "ready", "checks": [...]}
```

**Prometheus/Grafana 集成:**
```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'nullclaw'
    static_configs:
      - targets: ['localhost:3000']
    metrics_path: /metrics
```

### 日志

为生产环境配置结构化日志：

**JSON 日志输出到文件:**
```bash
# 重定向 stdout/stderr 到日志文件
./nullclaw gateway >> /var/log/nullclaw/gateway.log 2>&1
```

**使用 logrotate 进行日志轮转:**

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

### 资源限制

在生产环境中配置资源限制：

**Systemd 资源限制:**
```ini
[Service]
# 内存限制
MemoryMax=512M
MemoryHigh=400M

# CPU 限制 (单核的 50%)
CPUQuota=50%

# 文件描述符
LimitNOFILE=65536

# 进程限制
LimitNPROC=256
```

**Docker 资源限制:**
```bash
docker run -d \
  --memory=512m \
  --memory-swap=512m \
  --cpus=0.5 \
  --pids-limit=256 \
  ghcr.io/nullclaw/nullclaw:latest
```

## 安全注意事项

### 网关安全

1. **启用配对**: 始终要求身份验证
   ```json
   {
     "gateway": {
       "require_pairing": true,
       "allow_public_bind": false
     }
   }
   ```

2. **绑定到本地地址**: 默认绑定到 `127.0.0.1`
   ```bash
   nullclaw gateway --host 127.0.0.1 --port 3000
   ```

3. **使用反向代理**: 通过 Nginx 和 TLS 进行公共访问

4. **轮换令牌**: 定期检查和轮换配对令牌
   ```bash
   # 查看配对令牌
   nullclaw status

   # 从配置中删除旧令牌
   ```

### 沙箱隔离

启用命令执行的沙箱功能：

```json
{
  "security": {
    "sandbox": {
      "backend": "auto"
    }
  }
}
```

完整安全配置请参阅 [安全指南](./security.md)。

### 密钥管理

API 密钥默认在静态存储时加密：

```json
{
  "secrets": {
    "encrypt": true
  }
}
```

切勿将明文 API 密钥提交到版本控制系统。

## 升级

### 二进制升级

```bash
# 停止服务
sudo systemctl stop nullclaw

# 备份
sudo cp /usr/local/bin/nullclaw /usr/local/bin/nullclaw.backup

# 下载新版本
curl -sSL https://github.com/nullclaw/nullclaw/releases/latest/download/nullclaw-linux-x86_64.bin -o nullclaw
chmod +x nullclaw
sudo mv nullclaw /usr/local/bin/

# 启动服务
sudo systemctl start nullclaw

# 验证
nullclaw --version
```

### Docker 升级

```bash
# 拉取最新镜像
docker pull ghcr.io/nullclaw/nullclaw:latest

# 停止并删除容器
docker stop nullclaw
docker rm nullclaw

# 使用新镜像启动
docker run -d \
  --name nullclaw \
  -p 3000:3000 \
  -v nullclaw-data:/root/.nullclaw \
  ghcr.io/nullclaw/nullclaw:latest
```

### 配置迁移

NullClaw 保持向后兼容性。请查看发布说明了解重大变更：

```bash
# 检查配置
nullclaw status

# 验证配置
nullclaw config --validate
```

## 故障排除

### 常见问题

**端口已被占用:**
```bash
# 查找占用端口的进程
sudo lsof -i :3000

# 终止进程
sudo kill -9 <PID>
```

**权限被拒绝:**
```bash
# 检查文件权限
ls -la ~/.nullclaw/

# 修复权限
chmod 700 ~/.nullclaw
chmod 600 ~/.nullclaw/config.json
```

**API 密钥未找到:**
```bash
# 验证环境变量
echo $OPENROUTER_API_KEY

# 检查配置
nullclaw status
```

**健康检查失败:**
```bash
# 检查网关是否运行
curl http://localhost:3000/health

# 查看日志
sudo journalctl -u nullclaw -n 100
```

### 调试模式

启用详细日志运行：

```bash
# 启用调试输出
RUST_LOG=debug nullclaw gateway

# 或使用 Zig 内置日志
zig build -Doptimize=Debug
./zig-out/bin/nullclaw gateway
```

## 相关文档

- [配置](./configuration.md) — 完整配置参考
- [开发指南](./development.md) — 从源码构建
- [安全](./security.md) — 安全最佳实践
- [API](./api.md) — 网关 API 文档
