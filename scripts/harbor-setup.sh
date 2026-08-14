#!/usr/bin/env bash
#
# One-time setup against an already-running Harbor (issue #2): creates
# the private "whatisgoing" project and a robot account scoped to
# push+pull on it, for Drone's build-and-push steps. Harbor has no
# Helm-values-level way to do this — it's a runtime API call against the
# running instance, not something ArgoCD can declare.
#
# Safe to re-run: skips creating the project/robot account if they
# already exist (a robot account's secret can't be re-read from Harbor
# after creation, so this won't silently invalidate Drone's existing
# creds — delete the robot account in Harbor's UI first if you need a
# fresh one).
#
# Usage:
#   HARBOR_URL=https://harbor.internal.whatisgoing.com \
#   HARBOR_ADMIN_PASSWORD=... \
#     ./scripts/harbor-setup.sh
#
# HARBOR_ADMIN_PASSWORD is whatever you put in the harbor-admin-password
# secret (see SECRETS.md) — admin username is fixed at "admin" by Harbor.
# The resulting robot account credentials print once at the end; put
# them straight into Drone's secret store (harbor_registry/
# harbor_username/harbor_password in SECRETS.md) — Harbor will not show
# the secret again.

set -euo pipefail

HARBOR_URL="${HARBOR_URL:?set HARBOR_URL, e.g. https://harbor.internal.whatisgoing.com}"
HARBOR_ADMIN_PASSWORD="${HARBOR_ADMIN_PASSWORD:?set HARBOR_ADMIN_PASSWORD}"
PROJECT_NAME="${PROJECT_NAME:-whatisgoing}"
ROBOT_NAME="${ROBOT_NAME:-drone-push}"
# Harbor's self-signed cert (expose.tls.certSource: auto) won't validate
# against a public CA — set HARBOR_INSECURE=false once a real cert is in
# place.
HARBOR_INSECURE="${HARBOR_INSECURE:-true}"

curl_args=(-sS -u "admin:${HARBOR_ADMIN_PASSWORD}" -H "Content-Type: application/json")
[[ "$HARBOR_INSECURE" == "true" ]] && curl_args+=(-k)

log() { printf '\n\033[1;32m==>\033[0m %s\n' "$1"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$1" >&2; exit 1; }

command -v curl >/dev/null || die "curl is required"
command -v jq >/dev/null || die "jq is required"

api="${HARBOR_URL%/}/api/v2.0"

log "checking for existing project '$PROJECT_NAME'"
project_status=$(curl "${curl_args[@]}" -o /dev/null -w '%{http_code}' "$api/projects?project_name=$PROJECT_NAME")
if [[ "$project_status" == "200" ]] && [[ "$(curl "${curl_args[@]}" "$api/projects?project_name=$PROJECT_NAME" | jq 'length')" -gt 0 ]]; then
	log "project '$PROJECT_NAME' already exists, skipping creation"
else
	log "creating private project '$PROJECT_NAME'"
	curl "${curl_args[@]}" -X POST "$api/projects" \
		-d "{\"project_name\": \"$PROJECT_NAME\", \"metadata\": {\"public\": \"false\"}}"
fi

log "checking for existing robot account '$ROBOT_NAME'"
existing_robot=$(curl "${curl_args[@]}" "$api/robots?q=name%3D$ROBOT_NAME" | jq 'length')
if [[ "$existing_robot" -gt 0 ]]; then
	log "robot account '$ROBOT_NAME' already exists — its secret can't be re-read; delete it in Harbor's UI first if you need a new one"
	exit 0
fi

log "creating robot account '$ROBOT_NAME' (push+pull scoped to '$PROJECT_NAME')"
response=$(curl "${curl_args[@]}" -X POST "$api/robots" -d "$(cat <<EOF
{
  "name": "$ROBOT_NAME",
  "duration": -1,
  "level": "project",
  "permissions": [
    {
      "kind": "project",
      "namespace": "$PROJECT_NAME",
      "access": [
        {"resource": "repository", "action": "push"},
        {"resource": "repository", "action": "pull"}
      ]
    }
  ]
}
EOF
)")

robot_name=$(echo "$response" | jq -r '.name')
robot_secret=$(echo "$response" | jq -r '.secret')
[[ "$robot_name" != "null" && -n "$robot_secret" ]] || die "unexpected response from Harbor: $response"

cat <<EOF

Robot account created — Harbor will not show this secret again.
Put these into Drone's secret store (see SECRETS.md):
  harbor_registry = ${HARBOR_URL#https://}
  harbor_username = $robot_name
  harbor_password = $robot_secret
EOF
