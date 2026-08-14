# Secrets

None of these are stored in git. Apply manually on the cluster after each fresh provision (or via a personal password manager + script — your call, just never commit the values). Every manifest in this repo references these by name via `secretKeyRef`; ArgoCD will show the workload as unhealthy until the secret it depends on exists.

| Secret name | Namespace | Keys | Used by |
|---|---|---|---|
| `whatisgoing-postgres` | `whatisgoing` | `username`, `password`, `database-url` | postgres, core, backup |
| `whatisgoing-meilisearch` | `whatisgoing` | `master-key` | meilisearch, core |
| `whatisgoing-cloudflared` | `whatisgoing` | `tunnel-token` | cloudflared |
| `harbor-admin-password` | `harbor` | `HARBOR_ADMIN_PASSWORD` | harbor (referenced via `existingSecretAdminPassword` in `apps/harbor/values.yaml`) |
| Drone → Harbor push creds | Drone's own secret store, not k8s | `harbor_registry`, `harbor_username`, `harbor_password` (from a robot account — see below) | `.drone.yml` in the `whatisgoing` repo |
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

kubectl create namespace harbor
kubectl -n harbor create secret generic harbor-admin-password \
  --from-literal=HARBOR_ADMIN_PASSWORD='<generate one>'
```

## Harbor project + robot account

Unlike the secrets above, Harbor's project and CI robot account can't be declared in Helm values — they're created via a runtime API call against the running instance, once Harbor itself is up and synced:

```sh
HARBOR_URL=https://harbor.internal.whatisgoing.com \
HARBOR_ADMIN_PASSWORD='<the value you put in harbor-admin-password above>' \
  ./scripts/harbor-setup.sh
```

Creates the private `whatisgoing` project and a `drone-push` robot account scoped to push+pull on it, then prints the robot credentials **once** (Harbor won't show the secret again) — put those straight into `harbor_registry`/`harbor_username`/`harbor_password` in Drone's own secret store. Safe to re-run: skips anything that already exists.
