# k8s-lab

Ephemeral 3-node Kubernetes cluster.

**Nodes:** 1 control plane + 2 workers, pre-configured with k3s via the base image.

---

## Quickstart

### 1. Create VMs

```bash
.ee/manage.sh init
```

### 2. Connect VPN + SSH keys

```bash
.ee/manage.sh vpn
```

### 3. Export kubeconfig locally

```bash
.ee/kube.sh setup
export KUBECONFIG=$(pwd)/.ee/kubeconfig.yaml
```

### 4. Use cluster

```bash
kubectl get nodes
kubectl get pods -A
```

### 5. Install ArgoCD + Gitea + Zot (optional)

```bash
./argocd.sh install
```

Installs ArgoCD, Gitea (Git), and Zot (OCI registry) and connects them together.
Access URLs are printed at the end.

---

## SSH access

```bash
.ee/manage.sh ssh                    # connect to node-1
.ee/manage.sh ssh k8s-node-2        # connect to node-2
.ee/manage.sh ssh k8s-node-1 "cmd"  # run command on node-1
```

## Cleanup

```bash
.ee/manage.sh cleanup
```
