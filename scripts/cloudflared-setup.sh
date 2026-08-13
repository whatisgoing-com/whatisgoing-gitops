#!/usr/bin/env bash
#
# Creates (or reuses) a Cloudflare Tunnel, points it at the in-cluster UI
# service, and creates the DNS record for it — the three things that
# can't be expressed as a k8s manifest (same reasoning as
# scripts/harbor-setup.sh for Harbor's project/robot account: this is a
# runtime call against Cloudflare's API, not a Helm value).
#
# manifests/cloudflared/deployment.yaml runs `cloudflared tunnel run`
# with only a TUNNEL_TOKEN env var — that's a "remotely-managed" tunnel,
# meaning its ingress routing lives on Cloudflare's side (set here via
# the API) rather than a local config file the Pod would need mounted.
#
# Run this BEFORE applying the whatisgoing-cloudflared secret — it's the
# thing that produces the tunnel-token value that secret needs (see
# SECRETS.md / scripts/apply-secrets.sh).
#
# Required env vars:
#   CF_API_TOKEN   Cloudflare API token with Account:Cloudflare Tunnel:Edit
#                  and Zone:DNS:Edit permissions on the target zone
#   CF_ACCOUNT_ID  Cloudflare account ID
#   CF_ZONE_ID     zone ID for the domain TUNNEL_HOSTNAME belongs to
#
# Optional:
#   TUNNEL_NAME        default: whatisgoing
#   TUNNEL_HOSTNAME     default: whatisgoing.com
#   INTERNAL_SERVICE   default: http://ui.whatisgoing.svc.cluster.local:8081
#
# Note: the public hostname var is named TUNNEL_HOSTNAME, not HOSTNAME —
# bash sets HOSTNAME itself (to the local machine's name), so
# `${HOSTNAME:-whatisgoing.com}` would silently pick up that instead of
# the intended default.
set -euo pipefail

: "${CF_API_TOKEN:?set CF_API_TOKEN}"
: "${CF_ACCOUNT_ID:?set CF_ACCOUNT_ID}"
: "${CF_ZONE_ID:?set CF_ZONE_ID}"
TUNNEL_NAME="${TUNNEL_NAME:-whatisgoing}"
TUNNEL_HOSTNAME="${TUNNEL_HOSTNAME:-whatisgoing.com}"
INTERNAL_SERVICE="${INTERNAL_SERVICE:-http://ui.whatisgoing.svc.cluster.local:8081}"

API="https://api.cloudflare.com/client/v4"
command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

log() { printf '\n\033[1;32m==>\033[0m %s\n' "$1"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$1" >&2; exit 1; }

cf() {
	# cf METHOD path [json-body]
	local method="$1" path="$2" body="${3:-}"
	local args=(-sS -X "$method" "$API$path" -H "Authorization: Bearer $CF_API_TOKEN" -H "Content-Type: application/json")
	[[ -n "$body" ]] && args+=(-d "$body")
	local resp
	resp=$(curl "${args[@]}")
	if [[ "$(echo "$resp" | jq -r .success)" != "true" ]]; then
		die "Cloudflare API call $method $path failed: $(echo "$resp" | jq -c .errors)"
	fi
	echo "$resp"
}

# --- 1. tunnel: reuse if it already exists, else create --------------------
existing=$(cf GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel?name=$TUNNEL_NAME&is_deleted=false")
tunnel_id=$(echo "$existing" | jq -r '.result[0].id // empty')

if [[ -n "$tunnel_id" ]]; then
	log "tunnel '$TUNNEL_NAME' already exists ($tunnel_id), reusing it"
else
	log "creating tunnel '$TUNNEL_NAME'"
	created=$(cf POST "/accounts/$CF_ACCOUNT_ID/cfd_tunnel" "$(jq -n --arg name "$TUNNEL_NAME" '{name: $name, config_src: "cloudflare"}')")
	tunnel_id=$(echo "$created" | jq -r '.result.id')
fi

# --- 2. ingress config: route TUNNEL_HOSTNAME to the in-cluster UI service --
log "setting ingress config: $TUNNEL_HOSTNAME -> $INTERNAL_SERVICE"
cf PUT "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$tunnel_id/configurations" \
	"$(jq -n --arg host "$TUNNEL_HOSTNAME" --arg svc "$INTERNAL_SERVICE" \
		'{config: {ingress: [{hostname: $host, service: $svc}, {service: "http_status:404"}]}}')" \
	>/dev/null

# --- 3. DNS: CNAME TUNNEL_HOSTNAME -> <tunnel_id>.cfargotunnel.com, proxied -
target="${tunnel_id}.cfargotunnel.com"
existing_dns=$(cf GET "/zones/$CF_ZONE_ID/dns_records?type=CNAME&name=$TUNNEL_HOSTNAME")
dns_id=$(echo "$existing_dns" | jq -r '.result[0].id // empty')

dns_body=$(jq -n --arg host "$TUNNEL_HOSTNAME" --arg target "$target" \
	'{type: "CNAME", name: $host, content: $target, proxied: true}')

if [[ -n "$dns_id" ]]; then
	log "DNS record for $TUNNEL_HOSTNAME already exists, updating it to point at this tunnel"
	cf PUT "/zones/$CF_ZONE_ID/dns_records/$dns_id" "$dns_body" >/dev/null
else
	log "creating DNS record: $TUNNEL_HOSTNAME -> $target"
	cf POST "/zones/$CF_ZONE_ID/dns_records" "$dns_body" >/dev/null
fi

# --- 4. tunnel token, for the whatisgoing-cloudflared secret ---------------
token=$(cf GET "/accounts/$CF_ACCOUNT_ID/cfd_tunnel/$tunnel_id/token" | jq -r '.result')

log "done"
cat <<EOF

Tunnel '$TUNNEL_NAME' ($tunnel_id) routes $TUNNEL_HOSTNAME -> $INTERNAL_SERVICE.

Tunnel token (put this straight into the whatisgoing-cloudflared secret —
Cloudflare won't show it again via this endpoint's normal response, so
copy it now):

  CLOUDFLARE_TUNNEL_TOKEN='$token' ./scripts/apply-secrets.sh

DNS propagation + the cloudflared Pod picking up the secret can take a
minute or two before $TUNNEL_HOSTNAME actually resolves through the tunnel.
EOF
