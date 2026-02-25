#!/bin/bash
# NullClaw Kubernetes Deployment Script

set -e

NAMESPACE="nullclaw"
IMAGE="${IMAGE:-nullclaw:latest}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1"
    exit 1
}

# Check if kubectl is available
command -v kubectl >/dev/null 2>&1 || error "kubectl is required but not installed"

# Create namespace
create_namespace() {
    info "Creating namespace: $NAMESPACE"
    kubectl apply -f k8s/namespace.yaml
}

# Create secret (prompt for values)
create_secret() {
    info "Creating secret..."
    echo -n "Enter API Key for LLM provider: "
    read -s API_KEY
    echo

    if [ -z "$API_KEY" ]; then
        error "API Key is required"
    fi

    kubectl create secret generic nullclaw-secret \
        --from-literal=api-key="$API_KEY" \
        --namespace="$NAMESPACE" \
        --dry-run=client -o yaml | kubectl apply -f -

    info "Secret created successfully"
}

# Apply ConfigMap
apply_configmap() {
    info "Applying ConfigMap..."
    kubectl apply -f k8s/configmap.yaml
}

# Apply deployment
apply_deployment() {
    info "Applying deployment..."
    kubectl apply -f k8s/deployment.yaml
    info "Deployment applied"
}

# Apply service
apply_service() {
    info "Applying service..."
    kubectl apply -f k8s/service.yaml
    info "Service applied"
}

# Apply ingress (optional)
apply_ingress() {
    info "Applying ingress (if ingress.yaml exists)..."
    if [ -f "k8s/ingress.yaml" ]; then
        kubectl apply -f k8s/ingress.yaml
        info "Ingress applied"
    else
        warn "ingress.yaml not found, skipping"
    fi
}

# Apply HPA
apply_hpa() {
    info "Applying HPA..."
    kubectl apply -f k8s/hpa.yaml
    info "HPA applied"
}

# Apply PVC (optional)
apply_pvc() {
    info "Applying PVC (if pvc.yaml exists)..."
    if [ -f "k8s/pvc.yaml" ]; then
        kubectl apply -f k8s/pvc.yaml
        info "PVC applied"
    else
        warn "pvc.yaml not found, skipping"
    fi
}

# Deploy everything
deploy_all() {
    info "Deploying NullClaw to Kubernetes..."

    create_namespace
    apply_configmap
    create_secret
    apply_deployment
    apply_service
    apply_ingress
    apply_hpa
    apply_pvc

    info "Deployment complete!"
}

# Show status
show_status() {
    info "NullClaw deployment status:"
    echo ""
    kubectl get all -n "$NAMESPACE"
    echo ""
    info "Secrets:"
    kubectl get secrets -n "$NAMESPACE"
}

# Show logs
show_logs() {
    info "Showing logs for NullClaw gateway..."
    kubectl logs -n "$NAMESPACE" -l app=nullclaw,component=gateway --tail=100 -f
}

# Port forward
port_forward() {
    local local_port="${1:-8080}"
    info "Port forwarding localhost:$local_port to service:8080..."
    kubectl port-forward -n "$NAMESPACE" svc/nullclaw-service "$local_port":8080
}

# Delete deployment
delete_deployment() {
    warn "Deleting NullClaw deployment..."
    kubectl delete -f k8s/ --ignore-not-found=true
    info "Deployment deleted"
}

# Upgrade deployment
upgrade_deployment() {
    info "Upgrading NullClaw deployment with image: $IMAGE"
    kubectl set image deployment/nullclaw-gateway nullclaw="$IMAGE" -n "$NAMESPACE"
    kubectl rollout status deployment/nullclaw-gateway -n "$NAMESPACE"
    info "Upgrade complete!"
}

# Restart deployment
restart_deployment() {
    info "Restarting NullClaw deployment..."
    kubectl rollout restart deployment/nullclaw-gateway -n "$NAMESPACE"
    kubectl rollout status deployment/nullclaw-gateway -n "$NAMESPACE"
    info "Restart complete!"
}

# Show help
show_help() {
    cat << EOF
NullClaw Kubernetes Deployment Helper

Usage: $0 [command] [options]

Commands:
    deploy       Deploy all resources (default)
    status       Show deployment status
    logs         Show and follow logs
    port-forward [port]  Port forward to local port (default: 8080)
    upgrade      Upgrade deployment with new image
    restart      Restart the deployment
    delete       Delete all resources
    help         Show this help

Examples:
    $0 deploy                                    # Deploy everything
    $0 port-forward 9000                         # Forward to localhost:9000
    $0 upgrade --image nullclaw:v1.2.3           # Upgrade to specific version
    IMAGE=nullclaw:custom $0 deploy              # Deploy with custom image

Environment Variables:
    IMAGE          Docker image to use (default: nullclaw:latest)
    NAMESPACE      Kubernetes namespace (default: nullclaw)
EOF
}

# Main
case "${1:-deploy}" in
    deploy)
        deploy_all
        show_status
        ;;
    status)
        show_status
        ;;
    logs)
        show_logs
        ;;
    port-forward)
        port_forward "$2"
        ;;
    upgrade)
        upgrade_deployment
        ;;
    restart)
        restart_deployment
        ;;
    delete)
        delete_deployment
        ;;
    help|--help|-h)
        show_help
        ;;
    *)
        error "Unknown command: $1 (use 'help' to see available commands)"
        ;;
esac