#!/usr/bin/env bash
#
# One-step bootstrap for a fresh Linux server: installs k3s, installs
# ArgoCD, applies every secret that doesn't need an external value
# (whatisgoing-postgres, whatisgoing-meilisearch, harbor-admin-password —
# via scripts/apply-secrets.sh --auto-only, generating random values if
# they don't already exist), then applies argocd/root-app.yaml so ArgoCD
# takes over syncing everything else in argocd/apps/.
#
# Intended for a single-node k3s box dedicated to whatisgoing.com — not
# for a shared or already-provisioned cluster. Run as root (or via sudo)
# from the root of a checkout of this repo:
#
#   git clone https://github.com/whatisgoing-com/whatisgoing-gitops.git
#   cd whatisgoing-gitops
#   sudo ./scripts/bootstrap-server.sh
#
# Safe to re-run: every step is idempotent (checks before creating), and
# it will never regenerate/overwrite a secret that already exists.
#
# What this script does NOT do (see SECRETS.md and README.md "Known
# gaps"): Cloudflare Tunnel token and Backblaze B2 credentials need a
# real external account, so they're not touched here — run
# scripts/apply-secrets.sh again without --auto-only once you have them.
# Drone's own secret store is separate from this cluster entirely.

set -euo pipefail

ARGOCD_VERSION="${ARGOCD_VERSION:-v2.13.2}"
K3S_VERSION="${K3S_VERSION:-}" # empty = k3s installer's current stable
SECRETS_OUT_FILE="/root/whatisgoing-generated-secrets.txt"

log() { printf '\n\033[1;32m==>\033[0m %s\n' "$1"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$1" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo ./scripts/bootstrap-server.sh)"
[[ -f "$(dirname "$0")/../argocd/root-app.yaml" ]] || die "run this from a checkout of whatisgoing-gitops (argocd/root-app.yaml not found relative to this script)"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

command -v curl >/dev/null || die "curl is required"

# --- 1. k3s -------------------------------------------------------------
if command -v k3s >/dev/null; then
	log "k3s already installed, skipping install (version: $(k3s --version | head -1))"
else
	log "installing k3s${K3S_VERSION:+ ($K3S_VERSION)}"
	curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -
fi

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

log "waiting for the node to be Ready"
for _ in $(seq 1 60); do
	if kubectl get nodes --no-headers 2>/dev/null | grep -q ' Ready'; then
		break
	fi
	sleep 5
done
kubectl get nodes --no-headers | grep -q ' Ready' || die "node never became Ready — check 'k3s-agent.service'/'k3s.service' logs"

# Make kubectl usable for whoever invoked sudo, not just root.
if [[ -n "${SUDO_USER:-}" ]]; then
	real_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
	mkdir -p "$real_home/.kube"
	cp /etc/rancher/k3s/k3s.yaml "$real_home/.kube/config"
	chown -R "$SUDO_USER:$(id -gn "$SUDO_USER")" "$real_home/.kube"
	chmod 600 "$real_home/.kube/config"
	log "kubeconfig copied to $real_home/.kube/config"
fi

# --- 2. namespaces --------------------------------------------------------
log "creating namespaces"
kubectl create namespace whatisgoing --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -

# --- 3. secrets -------------------------------------------------------------
# Delegates to apply-secrets.sh (SECRETS.md) for every secret this repo's
# manifests need. --auto-only limits it here to the ones that don't need
# an external value (postgres/meilisearch/harbor-admin-password) so an
# unattended bootstrap run never blocks on a prompt; run
# scripts/apply-secrets.sh again without the flag once you have a
# Cloudflare Tunnel token and Backblaze B2 credentials to hand.
SECRETS_OUT_FILE="$SECRETS_OUT_FILE" "$REPO_ROOT/scripts/apply-secrets.sh" --auto-only

# --- 4. ArgoCD ------------------------------------------------------------
log "installing ArgoCD $ARGOCD_VERSION"
kubectl apply -n argocd -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

log "waiting for argocd-server to be ready"
kubectl -n argocd rollout status deployment/argocd-server --timeout=300s

# --- 5. bootstrap the app-of-apps ------------------------------------------
log "applying argocd/root-app.yaml"
kubectl apply -f "$REPO_ROOT/argocd/root-app.yaml"

log "done"
cat <<EOF

Next steps:
  - ArgoCD initial admin password:
      kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
  - Reach the ArgoCD UI (no ingress configured yet):
      kubectl -n argocd port-forward svc/argocd-server 8080:443
  - Check sync status of everything:
      kubectl -n argocd get applications
  - postgres, meilisearch, and harbor should go Healthy on their own.
    core, ui, ner-sentiment, cloudflared, and backup will stay Missing/
    Degraded until you've applied their remaining secrets/config (image
    tags, Cloudflare Tunnel token, B2 credentials) — see
    scripts/apply-secrets.sh, SECRETS.md, and this repo's README
    ("Known gaps").
EOF
