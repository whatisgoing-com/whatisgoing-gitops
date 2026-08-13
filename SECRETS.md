# Secrets

None of these are stored in git. Apply manually on the cluster after each fresh provision (or via a personal password manager + script — your call, just never commit the values). Every manifest in this repo references these by name via `secretKeyRef`; ArgoCD will show the workload as unhealthy until the secret it depends on exists.

| Secret name | Namespace | Keys | Used by |
|---|---|---|---|
| `whatisgoing-postgres` | `whatisgoing` | `username`, `password`, `database-url` | postgres, core, backup |
| `whatisgoing-meilisearch` | `whatisgoing` | `master-key` | meilisearch, core |
| `whatisgoing-cloudflared` | `whatisgoing` | `tunnel-token` | cloudflared |
| `whatisgoing-backup` | `whatisgoing` | `bucket`, `b2-key-id`, `b2-application-key` | backup (nightly `pg_dump` → Backblaze B2, see `scripts/postgres-restore.sh` to restore) |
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
  --from-literal=tunnel-token='<from the Cloudflare Zero Trust dashboard>'

kubectl -n whatisgoing create secret generic whatisgoing-backup \
  --from-literal=bucket='<Backblaze B2 bucket name>' \
  --from-literal=b2-key-id='<B2 application key ID>' \
  --from-literal=b2-application-key='<B2 application key>'
```

## Restoring a Postgres backup

`scripts/postgres-restore.sh` pulls the most recent (or a named) backup
from B2 and restores it into a target Postgres via `psql`. Needs `rclone`
and `psql` on the machine you run it from, and network access to both B2
and the target database (`kubectl port-forward svc/postgres 5432:5432`
if restoring from outside the cluster). It prompts for confirmation
before overwriting the target database — see the script's header for the
full env var list.
