# Secrets

None of these are stored in git. Every manifest in this repo references them by name via `secretKeyRef`; ArgoCD will show the workload as unhealthy until the secret it depends on exists.

## Applying them

`scripts/apply-secrets.sh` is the one-step way to apply all of these on a cluster (fresh or already running — every secret is check-before-create, so re-running it never overwrites or invalidates one that already exists):

```sh
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml   # or wherever your kubeconfig for this cluster lives
./scripts/apply-secrets.sh
```

- `whatisgoing-postgres`, `whatisgoing-meilisearch`, and `harbor-admin-password` need no input — it generates random values and prints them once to `~/whatisgoing-generated-secrets.txt` (or `/root/...` when run via `bootstrap-server.sh` as root), with a reminder to move them into a password manager and delete the file.
- `whatisgoing-cloudflared` and `whatisgoing-backup` need a real external value (a Cloudflare Tunnel token, Backblaze B2 credentials) — the script prompts for them interactively, or reads `CLOUDFLARE_TUNNEL_TOKEN` / `B2_BUCKET` / `B2_KEY_ID` / `B2_APPLICATION_KEY` from the environment if you'd rather script it. Pass `--auto-only` to skip these two entirely (what `bootstrap-server.sh` does, so an unattended bootstrap run never blocks on a prompt).

## Reference

| Secret name | Namespace | Keys | Used by |
|---|---|---|---|
| `whatisgoing-postgres` | `whatisgoing` | `username`, `password`, `database-url` | postgres, core, backup |
| `whatisgoing-meilisearch` | `whatisgoing` | `master-key` | meilisearch, core |
| `whatisgoing-cloudflared` | `whatisgoing` | `tunnel-token` | cloudflared |
| `whatisgoing-backup` | `whatisgoing` | `bucket`, `b2-key-id`, `b2-application-key` | backup (nightly `pg_dump` → Backblaze B2, see `scripts/postgres-restore.sh` to restore) |
| Harbor admin password | `harbor` | see Harbor chart docs (`harborAdminPassword` in `apps/harbor/values.yaml` is a placeholder — replace before first sync) | harbor |
| Drone → Harbor push creds | Drone's own secret store, not k8s | `harbor_registry`, `harbor_username`, `harbor_password` | `.drone.yml` in the `whatisgoing` repo |
| `harbor-admin-password` | `harbor` | `HARBOR_ADMIN_PASSWORD` | harbor (referenced via `existingSecretAdminPassword` in `apps/harbor/values.yaml`) |
| Drone → Harbor push creds | Drone's own secret store, not k8s | `harbor_registry`, `harbor_username`, `harbor_password` (from a robot account — see below) | `.drone.yml` in the `whatisgoing` repo |
| Drone → gitops repo write access | Drone's own secret store, not k8s | `gitops_repo_token` (PAT with write access to this repo) | `.drone.yml` bump-gitops-tag step |

Manual fallback, if you'd rather apply one by hand instead of via the script (run against the target cluster/namespace):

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
  --from-literal=tunnel-token='<from the Cloudflare Zero Trust dashboard>'

kubectl -n whatisgoing create secret generic whatisgoing-backup \
  --from-literal=bucket='<Backblaze B2 bucket name>' \
  --from-literal=b2-key-id='<B2 application key ID>' \
  --from-literal=b2-application-key='<B2 application key>'

kubectl create namespace harbor
kubectl -n harbor create secret generic harbor-admin-password \
  --from-literal=HARBOR_ADMIN_PASSWORD='<generate one>'
```

## Restoring a Postgres backup

`scripts/postgres-restore.sh` pulls the most recent (or a named) backup
from B2 and restores it into a target Postgres via `psql`. Needs `rclone`
and `psql` on the machine you run it from, and network access to both B2
and the target database (`kubectl port-forward svc/postgres 5432:5432`
if restoring from outside the cluster). It prompts for confirmation
before overwriting the target database — see the script's header for the
full env var list.

## Harbor project + robot account

Unlike the secrets above, Harbor's project and CI robot account can't be declared in Helm values — they're created via a runtime API call against the running instance, once Harbor itself is up and synced:

```sh
HARBOR_URL=https://harbor.internal.whatisgoing.com \
HARBOR_ADMIN_PASSWORD='<the value generated into harbor-admin-password above>' \
HARBOR_ADMIN_PASSWORD='<the value you put in harbor-admin-password above>' \
  ./scripts/harbor-setup.sh
```

Creates the private `whatisgoing` project and a `drone-push` robot account scoped to push+pull on it, then prints the robot credentials **once** (Harbor won't show the secret again) — put those straight into `harbor_registry`/`harbor_username`/`harbor_password` in Drone's own secret store. Safe to re-run: skips anything that already exists.

## Confirming nothing secret is committed

Neither repo (`whatisgoing`, `whatisgoing-gitops`) should ever have a real secret value in a tracked file or git history — everything above is applied directly to the cluster, never written to a file in either checkout. To double check after any change here:

```sh
git log -p -- SECRETS.md apps/ manifests/ | grep -iE 'password|token|secret|key' 
```

should only turn up placeholder text (`<generate one>`, key *names* like `password=`, comments) — no actual credential values.
