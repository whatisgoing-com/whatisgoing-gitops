# whatisgoing-gitops

GitOps manifests for whatisgoing.com, synced to a single-node k3s cluster by ArgoCD. Kept deliberately separate from the [application monorepo](https://github.com/whatisgoing-com/whatisgoing) so cluster state and app code stay decoupled.

## Layout

- `argocd/root-app.yaml` — the one Application applied manually to bootstrap everything else (app-of-apps).
- `argocd/apps/*.yaml` — one Application per workload.
- `charts/app/` — generic Helm chart shared by the three stateless services (core, ui, ner-sentiment).
- `apps/<service>/values.yaml` — per-service Helm values, including `image.tag`. **Drone bumps `tag` here** (see `scripts/bump-gitops-tag.sh` in the app repo) after every successful build — that commit is what triggers ArgoCD to roll out a new version.
- `manifests/postgres/`, `manifests/meilisearch/`, `manifests/cloudflared/`, `manifests/backup/` — plain Kubernetes manifests, no Helm/operator, since v1 doesn't need HA.
- `apps/harbor/values.yaml` — values for Harbor's official Helm chart (`https://helm.goharbor.io`).
- `scripts/cloudflared-setup.sh` — creates the Cloudflare Tunnel + DNS record that expose the UI service publicly (see [`SECRETS.md`](./SECRETS.md)).
- `scripts/apply-secrets.sh` — applies every secret this repo's manifests need (see [`SECRETS.md`](./SECRETS.md)); `scripts/bootstrap-server.sh` calls it for the ones that don't need an external value.

## Bootstrap (once, on a fresh server)

`scripts/bootstrap-server.sh` does this in one step: installs k3s, installs ArgoCD, applies the secrets that don't need an external value (`whatisgoing-postgres`, `whatisgoing-meilisearch`, `harbor-admin-password` — generated if they don't already exist, via `scripts/apply-secrets.sh --auto-only`), and applies `argocd/root-app.yaml`.

```sh
git clone https://github.com/whatisgoing-com/whatisgoing-gitops.git
cd whatisgoing-gitops
sudo ./scripts/bootstrap-server.sh
```

Meant for a single-node box dedicated to whatisgoing.com, not a shared/already-provisioned cluster. Read the script's header comment before running it. After it finishes, `postgres`/`meilisearch`/`harbor` should go Healthy in ArgoCD on their own; `core`/`ui`/`ner-sentiment`/`cloudflared`/`backup` stay Missing/Degraded until their remaining secrets/config are applied — run `scripts/apply-secrets.sh` again (without `--auto-only`) once you have a Cloudflare Tunnel token and Backblaze B2 credentials, see [`SECRETS.md`](./SECRETS.md) and "Known gaps" below.

Equivalent manual steps, if you'd rather run them by hand or the script doesn't fit your setup:

1. Install k3s, then install ArgoCD itself (not managed by this repo — platform bootstrap is a manual/scripted step, same as ArgoCD's own docs recommend).
2. Apply the secrets in [`SECRETS.md`](./SECRETS.md).
3. `kubectl apply -f argocd/root-app.yaml`
4. ArgoCD takes it from there — every `Application` in `argocd/apps/` gets created and synced automatically.

## Known gaps (tracked as separate issues on the board)

- `manifests/backup/cronjob.yaml` ships nightly `pg_dump` output straight to Backblaze B2 via `rclone rcat` (no local PVC — see `SECRETS.md` for the `whatisgoing-backup` secret it needs) and prunes objects older than 14 days. `scripts/postgres-restore.sh` restores from it, but has never been run against a real B2 bucket — issue #6's "tested at least once" restore criterion is still open until that happens for real.
- `apps/harbor/values.yaml` is a starting point, not verified against Harbor's current chart schema — check `https://helm.goharbor.io`'s README before the first real sync.
- Image repository hostnames (`harbor.internal.whatisgoing.com/...`) are placeholders — update once Harbor's actual address is known.
- `scripts/cloudflared-setup.sh` (Cloudflare Tunnel + DNS) has never been run against a real Cloudflare account — the API calls it makes were verified against a stubbed API only, not for real.
- `manifests/backup/cronjob.yaml` currently dumps to a local PVC only (14-day retention) — shipping the dump off-node (Backblaze B2 / rclone) is the next increment once a destination is chosen.
- `apps/harbor/values.yaml` is pinned to chart `1.19.2` and verified against that version's actual values schema (`existingSecretAdminPassword`, ingress-based `expose`, etc.) — but has never synced against a real cluster. `harbor.internal.whatisgoing.com` needs a real LAN DNS entry pointing at the k3s node once that's set up; see `scripts/harbor-setup.sh` and `SECRETS.md` for the project/robot-account setup that has to happen after Harbor is actually running.
- Harbor's `expose.tls.certSource: auto` means a self-signed cert — every client pulling/pushing (Drone, k3s's containerd) needs to trust it or be configured with an insecure-registry exception until this is swapped for a real cert.
