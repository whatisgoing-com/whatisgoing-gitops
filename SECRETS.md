# Secrets

None of these are stored in git. Apply manually on the cluster after each fresh provision (or via a personal password manager + script — your call, just never commit the values). Every manifest in this repo references these by name via `secretKeyRef`; ArgoCD will show the workload as unhealthy until the secret it depends on exists.

| Secret name | Namespace | Keys | Used by |
|---|---|---|---|
| `whatisgoing-postgres` | `whatisgoing` | `username`, `password`, `database-url` | postgres, core, backup |
| `whatisgoing-meilisearch` | `whatisgoing` | `master-key` | meilisearch, core |
| `whatisgoing-cloudflared` | `whatisgoing` | `tunnel-token` | cloudflared |
| Harbor admin password | `harbor` | see Harbor chart docs (`harborAdminPassword` in `apps/harbor/values.yaml` is a placeholder — replace before first sync) | harbor |
| Drone → Harbor push creds | Drone's own secret store, not k8s | `harbor_registry`, `harbor_username`, `harbor_password` | `.drone.yml` in the `whatisgoing` repo |
| Drone → gitops repo write access | Drone's own secret store, not k8s | `gitops_repo_token` (PAT with write access to this repo) | `.drone.yml` bump-gitops-tag step |

Example commands (run against the target cluster/namespace):

```sh
kubectl create namespace whatisgoing

kubectl -n whatisgoing create secret generic whatisgoing-postgres \
  --from-literal=username=whatisgoing \
  --from-literal=password='<generate one>' \
  --from-literal=database-url='postgres://whatisgoing:<password>@postgres:5432/whatisgoing?sslmode=disable'

kubectl -n whatisgoing create secret generic whatisgoing-meilisearch \
  --from-literal=master-key='<generate one>'

kubectl -n whatisgoing create secret generic whatisgoing-cloudflared \
  --from-literal=tunnel-token='<from scripts/cloudflared-setup.sh, see below>'
```

## Cloudflare Tunnel setup

The tunnel itself, its routing config, and the DNS record for it aren't Helm values — they're created via a runtime call against Cloudflare's API, same reasoning as the Harbor project/robot account below. Run this *before* applying the `whatisgoing-cloudflared` secret above; it's what produces the `tunnel-token` value:

```sh
CF_API_TOKEN='<API token, Account:Cloudflare Tunnel:Edit + Zone:DNS:Edit>' \
CF_ACCOUNT_ID='<Cloudflare account ID>' \
CF_ZONE_ID='<zone ID for whatisgoing.com>' \
  ./scripts/cloudflared-setup.sh
```

Creates (or reuses) a tunnel named `whatisgoing`, points its ingress at `http://ui.whatisgoing.svc.cluster.local:8081`, creates/updates a proxied CNAME for `whatisgoing.com`, and prints the tunnel token once at the end — feed that straight into `whatisgoing-cloudflared` via `scripts/apply-secrets.sh`. Safe to re-run: reuses the existing tunnel/DNS record instead of duplicating them.
