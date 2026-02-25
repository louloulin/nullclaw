# Kubernetes Deployment Manifests for NullClaw

This directory contains Kubernetes deployment manifests for NullClaw in production environments.

## Files

- `namespace.yaml` - Dedicated namespace for NullClaw
- `configmap.yaml` - Non-sensitive configuration
- `secret.yaml` - Sensitive data (API keys, tokens)
- `deployment.yaml` - NullClaw gateway deployment
- `service.yaml` - Service to expose the gateway
- `ingress.yaml` - External ingress configuration (requires ingress controller)
- `hpa.yaml` - Horizontal Pod Autoscaler for scaling
- `pvc.yaml` - Persistent volume claim for data

## Quick Start

### 1. Create Namespace
```bash
kubectl apply -f k8s/namespace.yaml
```

### 2. Create Secret (update values first)
```bash
kubectl create secret generic nullclaw-secret \
  --from-literal=api-key=YOUR_API_KEY \
  --from-literal=telegram-token=YOUR_TELEGRAM_TOKEN \
  -n nullclaw
```

### 3. Apply Configuration
```bash
kubectl apply -f k8s/configmap.yaml
kubectl apply -f k8s/deployment.yaml
kubectl apply -f k8s/service.yaml
```

### 4. (Optional) Enable Ingress and Auto-scaling
```bash
kubectl apply -f k8s/ingress.yaml
kubectl apply -f k8s/hpa.yaml
kubectl apply -f k8s/pvc.yaml
```

## Configuration

Edit `configmap.yaml` to customize:
- Default provider (openai, anthropic, openrouter, etc.)
- Default model
- Temperature settings
- Gateway port (default: 8080)
- Memory backend (sqlite, redis, markdown, lucid)

## Scaling

The deployment is configured for:
- **Initial replicas**: 2
- **Auto-scaling**: 1-10 pods based on CPU (70% target)
- **Resource limits**: 512Mi memory, 500m CPU

For higher traffic, adjust:
- `replicas` in deployment.yaml
- `minReplicas`/`maxReplicas` in hpa.yaml
- `resources.requests`/`limits` based on usage

## Persistence

For stateful deployments with SQLite memory backend:
- Enable PVC in deployment.yaml (volumeMounts section)
- Apply `pvc.yaml` with appropriate storage class

For distributed deployments with Redis memory backend:
- Configure Redis connection in configmap.yaml
- Use external Redis cluster or StatefulSet

## Monitoring

Health check endpoint: `http://<service>:8080/health`

Metrics are available at: `http://<service>:8080/metrics` (if configured)