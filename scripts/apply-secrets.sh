#!/usr/bin/env bash
#
# Applies every Secret this repo's manifests reference (see SECRETS.md),
# creating namespaces as needed. Safe to re-run: every secret is
# check-before-create, so this never overwrites or invalidates a secret
# that's already in the cluster.
#
# Secrets fall into two groups:
#   - auto-generated (whatisgoing-postgres, whatisgoing-meilisearch,
#     harbor-admin-password): random values, no input needed.
#   - externally-sourced (whatisgoing-cloudflared, whatisgoing-backup):
#     values that come from an external account (Cloudflare Zero Trust,
#     Backblaze B2) and can't be generated. Supply them either via env
#     vars (see below, useful for scripting/CI) or you'll be prompted
#     interactively. Run with --auto-only to skip these entirely — e.g.
#     bootstrap-server.sh uses that so it never blocks on a prompt.
#
# Env vars for the externally-sourced secrets (skip the prompt if set):
#   CLOUDFLARE_TUNNEL_TOKEN
#   B2_BUCKET, B2_KEY_ID, B2_APPLICATION_KEY
#
#   KUBECONFIG must already point at the target cluster (bootstrap-server.sh
#   sets this up; running standalone against a remote box, export it
#   yourself first).
set -euo pipefail

AUTO_ONLY=0
[[ "${1:-}" == "--auto-only" ]] && AUTO_ONLY=1

SECRETS_OUT_FILE="${SECRETS_OUT_FILE:-/root/whatisgoing-generated-secrets.txt}"
# fall back to a location writable without root, e.g. run standalone as a
# normal user against a remote cluster via KUBECONFIG.
[[ -w "$(dirname "$SECRETS_OUT_FILE")" ]] || SECRETS_OUT_FILE="$HOME/whatisgoing-generated-secrets.txt"

log() { printf '\n\033[1;32m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$1" >&2; }

command -v kubectl >/dev/null || { echo "kubectl is required" >&2; exit 1; }

ensure_ns() {
	kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

# record_generated name key=value [key=value ...]
record_generated() {
	local name="$1"; shift
	{
		echo "$name (generated $(date -u +%FT%TZ)):"
		for kv in "$@"; do echo "  $kv"; done
		echo
	} >>"$SECRETS_OUT_FILE"
}

# --- auto-generated secrets -------------------------------------------------

ensure_ns whatisgoing

if kubectl -n whatisgoing get secret whatisgoing-postgres >/dev/null 2>&1; then
	log "whatisgoing-postgres already exists, leaving it alone"
else
	log "generating whatisgoing-postgres"
	pg_password=$(openssl rand -hex 20)
	kubectl -n whatisgoing create secret generic whatisgoing-postgres \
		--from-literal=username=whatisgoing \
		--from-literal=password="$pg_password" \
		--from-literal=database-url="postgres://whatisgoing:${pg_password}@postgres:5432/whatisgoing?sslmode=disable"
	record_generated whatisgoing-postgres "username=whatisgoing" "password=$pg_password"
fi

if kubectl -n whatisgoing get secret whatisgoing-meilisearch >/dev/null 2>&1; then
	log "whatisgoing-meilisearch already exists, leaving it alone"
else
	log "generating whatisgoing-meilisearch"
	meili_key=$(openssl rand -hex 20)
	kubectl -n whatisgoing create secret generic whatisgoing-meilisearch \
		--from-literal=master-key="$meili_key"
	record_generated whatisgoing-meilisearch "master-key=$meili_key"
fi

ensure_ns harbor

if kubectl -n harbor get secret harbor-admin-password >/dev/null 2>&1; then
	log "harbor-admin-password already exists, leaving it alone"
else
	log "generating harbor-admin-password"
	harbor_password=$(openssl rand -hex 20)
	kubectl -n harbor create secret generic harbor-admin-password \
		--from-literal=HARBOR_ADMIN_PASSWORD="$harbor_password"
	record_generated harbor-admin-password "HARBOR_ADMIN_PASSWORD=$harbor_password"
fi

if grep -q '(generated ' "$SECRETS_OUT_FILE" 2>/dev/null; then
	chmod 600 "$SECRETS_OUT_FILE"
	warn "generated secret values were written to $SECRETS_OUT_FILE — copy them into your password manager and delete the file"
fi

# --- externally-sourced secrets ---------------------------------------------

if [[ $AUTO_ONLY -eq 1 ]]; then
	log "--auto-only set, skipping whatisgoing-cloudflared/whatisgoing-backup — run this script again without the flag once you have those values"
	exit 0
fi

prompt_secret() {
	# prompt_secret VAR_NAME "prompt text"
	local __var="$1" prompt="$2" value
	if [[ -n "${!__var:-}" ]]; then
		return
	fi
	if [[ ! -t 0 ]]; then
		warn "$__var not set and not running interactively — skipping secrets that need it"
		return 1
	fi
	read -r -s -p "$prompt: " value
	echo >&2
	printf -v "$__var" '%s' "$value"
}

if kubectl -n whatisgoing get secret whatisgoing-cloudflared >/dev/null 2>&1; then
	log "whatisgoing-cloudflared already exists, leaving it alone"
elif prompt_secret CLOUDFLARE_TUNNEL_TOKEN "Cloudflare Tunnel token (from the Zero Trust dashboard)"; then
	kubectl -n whatisgoing create secret generic whatisgoing-cloudflared \
		--from-literal=tunnel-token="$CLOUDFLARE_TUNNEL_TOKEN"
	log "whatisgoing-cloudflared created"
else
	warn "whatisgoing-cloudflared not created — set CLOUDFLARE_TUNNEL_TOKEN or re-run interactively"
fi

if kubectl -n whatisgoing get secret whatisgoing-backup >/dev/null 2>&1; then
	log "whatisgoing-backup already exists, leaving it alone"
else
	ok=1
	prompt_secret B2_BUCKET "Backblaze B2 bucket name" || ok=0
	prompt_secret B2_KEY_ID "Backblaze B2 application key ID" || ok=0
	prompt_secret B2_APPLICATION_KEY "Backblaze B2 application key" || ok=0
	if [[ $ok -eq 1 ]]; then
		kubectl -n whatisgoing create secret generic whatisgoing-backup \
			--from-literal=bucket="$B2_BUCKET" \
			--from-literal=b2-key-id="$B2_KEY_ID" \
			--from-literal=b2-application-key="$B2_APPLICATION_KEY"
		log "whatisgoing-backup created"
	else
		warn "whatisgoing-backup not created — set B2_BUCKET/B2_KEY_ID/B2_APPLICATION_KEY or re-run interactively"
	fi
fi

log "done — kubectl -n whatisgoing get secrets / kubectl -n harbor get secrets to confirm"
