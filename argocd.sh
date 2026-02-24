#!/usr/bin/env bash
# Installs ArgoCD, Gitea, and Zot on the current k8s cluster and connects them.

set -eo pipefail

ARGOCD_NS=argocd
GITEA_NS=gitea
ZOT_NS=zot

GITEA_ADMIN=gitea
GITEA_PASS=gitea123
GITEA_EMAIL=admin@gitea.local

ARGOCD_PORT=30080
GITEA_PORT=30300
ZOT_PORT=30500

check_prereqs() {
    command -v kubectl &>/dev/null || { echo "❌ kubectl not found"; exit 1; }
    command -v helm &>/dev/null || { echo "❌ helm not found"; exit 1; }
    kubectl cluster-info &>/dev/null || { echo "❌ Cannot connect to cluster. Export KUBECONFIG first."; exit 1; }
}

install_argocd() {
    echo "📦 Installing ArgoCD..."
    helm repo add argo https://argoproj.github.io/argo-helm 2>/dev/null || true
    helm repo update argo
    helm upgrade --install argocd argo/argo-cd \
        -n "$ARGOCD_NS" --create-namespace --wait \
        --set server.service.type=NodePort \
        --set server.service.nodePortHttp=$ARGOCD_PORT \
        --set 'configs.params.server\.insecure=true'
    echo "✅ ArgoCD ready"
}

install_gitea() {
    echo "📦 Installing Gitea..."
    helm repo add gitea-charts https://dl.gitea.com/charts/ 2>/dev/null || true
    helm repo update gitea-charts
    helm upgrade --install gitea gitea-charts/gitea \
        -n "$GITEA_NS" --create-namespace --wait \
        --set service.http.type=NodePort \
        --set service.http.nodePort=$GITEA_PORT \
        --set gitea.admin.username="$GITEA_ADMIN" \
        --set gitea.admin.password="$GITEA_PASS" \
        --set gitea.admin.email="$GITEA_EMAIL" \
        --set persistence.enabled=false
    echo "✅ Gitea ready"
}

install_zot() {
    echo "📦 Installing Zot..."
    helm repo add project-zot http://zotregistry.dev/helm-charts 2>/dev/null || true
    helm repo update project-zot
    helm upgrade --install zot project-zot/zot \
        -n "$ZOT_NS" --create-namespace --wait \
        --set service.type=NodePort \
        --set service.nodePort=$ZOT_PORT
    echo "✅ Zot ready"
}

connect_argocd_gitea() {
    echo "🔗 Connecting ArgoCD → Gitea..."
    kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: gitea-connection
  namespace: $ARGOCD_NS
  labels:
    argocd.argoproj.io/secret-type: repository
type: Opaque
stringData:
  type: git
  url: http://gitea-http.$GITEA_NS.svc.cluster.local:3000
  username: $GITEA_ADMIN
  password: $GITEA_PASS
  insecure: "true"
EOF
    echo "✅ ArgoCD → Gitea connected"
}

connect_argocd_zot() {
    echo "🔗 Connecting ArgoCD → Zot..."
    kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: zot-connection
  namespace: $ARGOCD_NS
  labels:
    argocd.argoproj.io/secret-type: repository
type: Opaque
stringData:
  type: helm
  name: zot
  url: oci://zot.$ZOT_NS.svc.cluster.local:5000
  enableOCI: "true"
EOF
    echo "✅ ArgoCD → Zot connected"
}

get_node_ip() {
    kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null
}

print_summary() {
    local node_ip
    node_ip=$(get_node_ip)
    local argocd_pass
    argocd_pass=$(kubectl -n "$ARGOCD_NS" get secret argocd-initial-admin-secret \
        -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || echo "(already changed)")

    echo ""
    echo "  ArgoCD  http://$node_ip:$ARGOCD_PORT   admin / $argocd_pass"
    echo "  Gitea   http://$node_ip:$GITEA_PORT    $GITEA_ADMIN / $GITEA_PASS"
    echo "  Zot     http://$node_ip:$ZOT_PORT"
    echo ""
    echo "Or forward to localhost:"
    echo "  kubectl port-forward svc/argocd-server -n $ARGOCD_NS 8080:80"
    echo "  kubectl port-forward svc/gitea-http    -n $GITEA_NS  3000:3000"
    echo "  kubectl port-forward svc/zot           -n $ZOT_NS    5000:5000"
}

cmd_install() {
    check_prereqs
    install_argocd
    install_gitea
    install_zot
    connect_argocd_gitea
    connect_argocd_zot

    echo ""
    echo "✅ Done"
    print_summary
}

cmd_expose() {
    check_prereqs
    echo "🔌 Forwarding ports to localhost..."
    kubectl port-forward svc/argocd-server -n "$ARGOCD_NS" 8080:80  &>/dev/null &
    kubectl port-forward svc/gitea-http    -n "$GITEA_NS"  3000:3000 &>/dev/null &
    kubectl port-forward svc/zot           -n "$ZOT_NS"    5000:5000 &>/dev/null &
    echo "  ArgoCD  http://localhost:8080"
    echo "  Gitea   http://localhost:3000"
    echo "  Zot     http://localhost:5000"
    echo ""
    echo "Press Ctrl+C to stop"
    wait
}

cmd_status() {
    check_prereqs
    for ns in "$ARGOCD_NS" "$GITEA_NS" "$ZOT_NS"; do
        echo "[$ns]"
        kubectl get pods -n "$ns" --no-headers 2>/dev/null \
            | awk '{printf "  %-45s %s\n", $1, $3}' \
            || echo "  (not installed)"
    done
    print_summary
}

cmd_uninstall() {
    check_prereqs
    echo "🗑️  Uninstalling..."
    helm uninstall argocd -n "$ARGOCD_NS" 2>/dev/null || true
    helm uninstall gitea  -n "$GITEA_NS"  2>/dev/null || true
    helm uninstall zot    -n "$ZOT_NS"    2>/dev/null || true
    kubectl delete namespace "$ARGOCD_NS" "$GITEA_NS" "$ZOT_NS" 2>/dev/null || true
    echo "✅ Uninstalled"
}

cmd_help() {
    cat <<EOF
Usage: ./argocd.sh COMMAND

Commands:
  install     Install ArgoCD, Gitea, and Zot
  expose      Forward ports to localhost (foreground)
  status      Show pod status and URLs
  uninstall   Remove all services

Services:
  ArgoCD  GitOps delivery       NodePort $ARGOCD_PORT  → localhost:8080
  Gitea   Self-hosted Git       NodePort $GITEA_PORT   → localhost:3000
  Zot     OCI registry          NodePort $ZOT_PORT     → localhost:5000
EOF
}

case "${1:-}" in
    install)    cmd_install ;;
    expose)     cmd_expose ;;
    status)     cmd_status ;;
    uninstall)  cmd_uninstall ;;
    *)          cmd_help; [ -n "${1:-}" ] && exit 1 ;;
esac
