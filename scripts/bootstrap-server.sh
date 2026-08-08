#!/usr/bin/env bash
#
# One-step bootstrap for a fresh Linux server: installs k3s, installs
# ArgoCD, creates the whatisgoing-postgres/whatisgoing-meilisearch
# secrets (generating random values if they don't already exist), then
# applies argocd/root-app.yaml so ArgoCD takes over syncing everything
# else in argocd/apps/.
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
# gaps"): Harbor admin password, Cloudflare Tunnel token, and Drone's own
# secret store are not touched here — those Applications will show
# unhealthy in ArgoCD until you apply them separately.

set -euo pipefail

ARGOCD_VERSION="${ARGOCD_VERSION:-v2.13.2}"
K3S_VERSION="${K3S_VERSION:-}" # empty = k3s installer's current stable
SECRETS_OUT_FILE="/root/whatisgoing-generated-secrets.txt"

log() { printf '\n\033[1;32m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$1" >&2; }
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

# --- 3. postgres/meilisearch secrets ---------------------------------------
# Only ever create these if missing — never overwrite, so re-running this
# script can't invalidate an already-running database.
if kubectl -n whatisgoing get secret whatisgoing-postgres >/dev/null 2>&1; then
	log "whatisgoing-postgres secret already exists, leaving it alone"
else
	log "generating whatisgoing-postgres secret"
	pg_password=$(openssl rand -hex 20)
	kubectl -n whatisgoing create secret generic whatisgoing-postgres \
		--from-literal=username=whatisgoing \
		--from-literal=password="$pg_password" \
		--from-literal=database-url="postgres://whatisgoing:${pg_password}@postgres:5432/whatisgoing?sslmode=disable"
	{
		echo "whatisgoing-postgres (generated $(date -u +%FT%TZ)):"
		echo "  username=whatisgoing"
		echo "  password=$pg_password"
		echo
	} >>"$SECRETS_OUT_FILE"
fi

if kubectl -n whatisgoing get secret whatisgoing-meilisearch >/dev/null 2>&1; then
	log "whatisgoing-meilisearch secret already exists, leaving it alone"
else
	log "generating whatisgoing-meilisearch secret"
	meili_key=$(openssl rand -hex 20)
	kubectl -n whatisgoing create secret generic whatisgoing-meilisearch \
		--from-literal=master-key="$meili_key"
	{
		echo "whatisgoing-meilisearch (generated $(date -u +%FT%TZ)):"
		echo "  master-key=$meili_key"
		echo
	} >>"$SECRETS_OUT_FILE"
fi

if [[ -f "$SECRETS_OUT_FILE" ]]; then
	chmod 600 "$SECRETS_OUT_FILE"
	warn "generated secret values were written to $SECRETS_OUT_FILE — copy them into your password manager and delete the file"
fi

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
  - postgres and meilisearch should go Healthy on their own. core, ui,
    ner-sentiment, harbor, cloudflared, and backup will stay Missing/
    Degraded until you've applied their remaining secrets/config — see
    SECRETS.md and this repo's README ("Known gaps").
EOF
