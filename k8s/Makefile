# NullClaw Kubernetes Makefile

.PHONY: help deploy status logs port-forward delete restart upgrade

# Default target
.DEFAULT_GOAL := help

# Variables
NAMESPACE ?= nullclaw
IMAGE ?= nullclaw:latest
K8S_DIR := k8s

# Colors for terminal output
BLUE := \033[0;34m
GREEN := \033[0;32m
YELLOW := \033[1;33m
NC := \033[0m

## help: Show this help message
help:
	@echo "$(BLUE)NullClaw Kubernetes Deployment$(NC)"
	@echo ""
	@echo "$(GREEN)Usage:$(NC)"
	@echo "  make [target]"
	@echo ""
	@echo "$(GREEN)Targets:$(NC)"
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/^## /  /' | column -t -s ':'
	@echo ""
	@echo "$(GREEN)Variables:$(NC)"
	@echo "  NAMESPACE  Kubernetes namespace (default: nullclaw)"
	@echo "  IMAGE      Docker image (default: nullclaw:latest)"
	@echo ""
	@echo "$(GREEN)Examples:$(NC)"
	@echo "  make deploy"
	@echo "  make IMAGE=nullclaw:v1.2.3 deploy"
	@echo "  make port-forward LOCAL_PORT=9000"

## deploy: Deploy NullClaw to Kubernetes
deploy:
	@echo "$(BLUE)Deploying NullClaw to Kubernetes...$(NC)"
	@kubectl apply -f $(K8S_DIR)/namespace.yaml
	@echo "$(GREEN)✓ Namespace created$(NC)"
	@kubectl apply -f $(K8S_DIR)/configmap.yaml
	@echo "$(GREEN)✓ ConfigMap applied$(NC)"
	@if ! kubectl get secret nullclaw-secret -n $(NAMESPACE) >/dev/null 2>&1; then \
		echo "$(YELLOW)⚠ Secret not found. Creating...$(NC)"; \
		read -p "Enter API Key: " API_KEY; \
		kubectl create secret generic nullclaw-secret \
			--from-literal=api-key="$$API_KEY" \
			--namespace=$(NAMESPACE); \
		echo "$(GREEN)✓ Secret created$(NC)"; \
	else \
		echo "$(GREEN)✓ Secret exists$(NC)"; \
	fi
	@kubectl apply -f $(K8S_DIR)/deployment.yaml
	@echo "$(GREEN)✓ Deployment applied$(NC)"
	@kubectl apply -f $(K8S_DIR)/service.yaml
	@echo "$(GREEN)✓ Service applied$(NC)"
	@if [ -f "$(K8S_DIR)/ingress.yaml" ]; then \
		kubectl apply -f $(K8S_DIR)/ingress.yaml; \
		echo "$(GREEN)✓ Ingress applied$(NC)"; \
	fi
	@if [ -f "$(K8S_DIR)/hpa.yaml" ]; then \
		kubectl apply -f $(K8S_DIR)/hpa.yaml; \
		echo "$(GREEN)✓ HPA applied$(NC)"; \
	fi
	@if [ -f "$(K8S_DIR)/pvc.yaml" ]; then \
		kubectl apply -f $(K8S_DIR)/pvc.yaml; \
		echo "$(GREEN)✓ PVC applied$(NC)"; \
	fi
	@echo "$(BLUE)Waiting for rollout to complete...$(NC)"
	@kubectl rollout status deployment/nullclaw-gateway -n $(NAMESPACE)
	@echo "$(GREEN)✓ Deployment complete!$(NC)"
	@make status

## status: Show deployment status
status:
	@echo "$(BLUE)NullClaw Deployment Status:$(NC)"
	@echo ""
	@kubectl get all -n $(NAMESPACE)
	@echo ""
	@echo "$(BLUE)Secrets:$(NC)"
	@kubectl get secrets -n $(NAMESPACE)
	@echo ""
	@echo "$(BLUE)ConfigMaps:$(NC)"
	@kubectl get configmaps -n $(NAMESPACE)

## logs: Show and follow logs
logs:
	@kubectl logs -n $(NAMESPACE) -l app=nullclaw,component=gateway --tail=100 -f

## logs-all: Show logs from all pods
logs-all:
	@kubectl logs -n $(NAMESPACE) -l app=nullclaw,component=gateway --all-containers=true --tail=100 -f

## shell: Open shell in pod
shell:
	@kubectl exec -it -n $(NAMESPACE) $$(kubectl get pod -n $(NAMESPACE) -l app=nullclaw,component=gateway -o jsonpath='{.items[0].metadata.name}') -- sh

## port-forward: Port forward service to localhost (default: 8080)
port-forward:
	@echo "$(BLUE)Port forwarding localhost:8080 to service:8080...$(NC)"
	@echo "$(YELLOW)Press Ctrl+C to stop$(NC)"
	@kubectl port-forward -n $(NAMESPACE) svc/nullclaw-service 8080:8080

## port-forward-custom: Port forward to custom port
port-forward-custom:
	@echo "$(BLUE)Port forwarding localhost:$(LOCAL_PORT) to service:8080...$(NC)"
	@echo "$(YELLOW)Press Ctrl+C to stop$(NC)"
	@kubectl port-forward -n $(NAMESPACE) svc/nullclaw-service $(LOCAL_PORT):8080

## delete: Delete all resources
delete:
	@echo "$(YELLOW)Deleting NullClaw deployment...$(NC)"
	@kubectl delete -f $(K8S_DIR)/ --ignore-not-found=true
	@echo "$(GREEN)✓ Deployment deleted$(NC)"

## restart: Restart the deployment
restart:
	@echo "$(BLUE)Restarting deployment...$(NC)"
	@kubectl rollout restart deployment/nullclaw-gateway -n $(NAMESPACE)
	@kubectl rollout status deployment/nullclaw-gateway -n $(NAMESPACE)
	@echo "$(GREEN)✓ Restart complete!$(NC)"

## upgrade: Upgrade deployment with new image
upgrade:
	@echo "$(BLUE)Upgrading deployment to $(IMAGE)...$(NC)"
	@kubectl set image deployment/nullclaw-gateway nullclaw=$(IMAGE) -n $(NAMESPACE)
	@kubectl rollout status deployment/nullclaw-gateway -n $(NAMESPACE)
	@echo "$(GREEN)✓ Upgrade complete!$(NC)"

## scale: Scale deployment to specific replica count
scale:
	@if [ -z "$(REPLICAS)" ]; then \
		echo "$(YELLOW)Usage: make scale REPLICAS=3$(NC)"; \
		exit 1; \
	fi
	@kubectl scale deployment/nullclaw-gateway -n $(NAMESPACE) --replicas=$(REPLICAS)
	@echo "$(GREEN)✓ Scaled to $(REPLICAS) replicas$(NC)"

## describe: Describe deployment for debugging
describe:
	@kubectl describe deployment nullclaw-gateway -n $(NAMESPACE)

## events: Show events in namespace
events:
	@kubectl get events -n $(NAMESPACE) --sort-by='.lastTimestamp'

## test: Test deployment health
test:
	@echo "$(BLUE)Testing deployment health...$(NC)"
	@kubectl wait --for=condition=ready pod -l app=nullclaw,component=gateway -n $(NAMESPACE) --timeout=60s
	@echo "$(GREEN)✓ Pods are ready$(NC)"
	@echo "$(BLUE)Testing /health endpoint...$(NC)"
	@kubectl port-forward -n $(NAMESPACE) svc/nullclaw-service 9999:8080 >/dev/null 2>&1 & \
		PID=$$!; \
		sleep 2; \
		curl -s http://localhost:9999/health && echo " $(GREEN)✓ Health check passed$(NC)" || echo " $(YELLOW)⚠ Health check failed$(NC)"; \
		kill $$PID 2>/dev/null || true

## config-edit: Edit ConfigMap in place
config-edit:
	@kubectl edit configmap nullclaw-config -n $(NAMESPACE)

## secret-edit: Edit Secret in place
secret-edit:
	@kubectl edit secret nullclaw-secret -n $(NAMESPACE)

## build: Build Docker image
build:
	docker build -t $(IMAGE) .

## build-push: Build and push Docker image
build-push: build
	docker push $(IMAGE)

## deploy-full: Build, push, and deploy
deploy-full: build-push deploy