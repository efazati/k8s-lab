#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"
cd "$SCRIPT_DIR"
ENV_FILE="$SCRIPT_DIR/.env"

set -eo pipefail

load_env() {
    [ -f "$ENV_FILE" ] || { echo "❌ .env not found. Run '.ee/manage.sh init' first"; exit 1; }
    set -a; source "$ENV_FILE"; set +a
}

check_kubectl() {
    [ -n "${KUBECONFIG:-}" ] || { echo "❌ KUBECONFIG not set"; exit 1; }
    kubectl cluster-info &>/dev/null || { echo "❌ Cannot connect to cluster"; exit 1; }
}

cmd_setup() {
    load_env
    local box=$(grep "^BOX_KUBECONFIG=" "$ENV_FILE" 2>/dev/null | cut -d= -f2)
    [ -z "$box" ] && { echo "❌ No kubeconfig box found"; exit 1; }

    echo "🔧 Exporting kubeconfig from control plane..."
    ee box ssh-copy-id "$WS" "$box" &>/dev/null
    local hostname=$(ee box hostname "$WS" "$box")

    ee box exec "$WS" "$box" "kubectl config view --raw" | \
        sed -E "s|server: https://[0-9.]+:|server: https://$hostname:|g" | \
        sed '/certificate-authority-data:/d' | \
        sed '/server:/a\    insecure-skip-tls-verify: true' > "$SCRIPT_DIR/kubeconfig.yaml"

    grep -q "^KUBECONFIG=" "$ENV_FILE" || echo "KUBECONFIG=$SCRIPT_DIR/kubeconfig.yaml" >> "$ENV_FILE"
    export KUBECONFIG="$SCRIPT_DIR/kubeconfig.yaml"

    echo "✅ Kubeconfig: $SCRIPT_DIR/kubeconfig.yaml"
    echo ""
    echo "Run: export KUBECONFIG=$SCRIPT_DIR/kubeconfig.yaml"
    echo ""
    kubectl get nodes 2>/dev/null || true
}

cmd_info() {
    load_env
    check_kubectl
    echo "📊 Kubernetes Cluster"
    echo ""
    kubectl get nodes -o wide
}

cmd_help() {
    cat <<EOF
Usage: .ee/kube.sh COMMAND

Commands:
  setup       Export kubeconfig from cluster
  info        Show cluster nodes

Examples:
  .ee/kube.sh setup
  export KUBECONFIG=$SCRIPT_DIR/kubeconfig.yaml
  kubectl get nodes
EOF
}

case "${1:-}" in
    setup)  cmd_setup ;;
    info)   cmd_info ;;
    *)      cmd_help; exit 1 ;;
esac
