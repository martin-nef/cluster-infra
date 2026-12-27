Manages the nodes (ansible/) and the k3s cluster (nefcloud/, reconciled by Flux from `main`). See README.md for the general layout.

Important! Do not `kubectl apply`. Everything under nefcloud/ is managed through Flux: commit + push to `main`, then `flux reconcile kustomization <name> --with-source` if you don't want to wait. The one exception is an app's `<name>-sops-age` secret: `flux.sh` or the ops broker makes it (see SOPS below).

## What goes where

This repo holds cluster-wide config only: the nodes, the services every app shares (`nefcloud/cluster/<service>/`: Traefik, Tailscale, observability and so on), Flux itself (`nefcloud/flux-system/`, whose path its bootstrap fixes), and, for each Flux app, only what Flux needs:

- `nefcloud/apps/<name>.yaml` (generated, see below) and its line in `flux-apps`. It also holds the app's namespace and its account: Flux applies the app as `app-<name>`, which may only change that namespace, with the kinds in `nefcloud/cluster/flux-app/role.yaml`. If Flux says an app is `forbidden` to apply something, that role is why. The apps marked `full` in `flux-apps` are applied as cluster admin instead, because they create cluster-wide objects, and keep their namespace in their own `deploy/`;
- the app's SOPS key for Flux (`<name>-sops-age`, see below).

`lib/<name>/` holds small platform tools that several apps use, each with its own Go module, image and workflow (`.github/workflows/<name>.yml`), for example `lib/agent-instructions/`.

Everything else of a Flux app goes in its own repo's `deploy/`, including its namespaced RBAC and NetworkPolicy. Keep cluster-wide delegation in `nefcloud/apps/<name>.yaml` (see `event-bus.yaml` and `codex-remote.yaml`). An app may manage only explicitly delegated cluster resources in its own repo. Changes to RBAC, NetworkPolicy, quotas and admission still wait for the owner (ops-broker `code-triggers.json`), so an agent can't widen its own app's limits alone.

## Adding a new Flux app

An app is its own GitHub repo under `martin-nef/` with its manifests in `deploy/`. Registering it here is one line plus CI. Do not hand-write `nefcloud/apps/<name>.yaml` for a new app, `flux.sh` generates it.

1. Make sure the app repo exists on GitHub (`martin-nef/<repo>`); `flux.sh` registers a deploy key on it. It does not need a `deploy/` yet, that comes in step 6. Its default branch must be protected before Flux deploys from it, since a push to `main` is a deploy: check `gh api repos/martin-nef/<repo>/branches/main --jq .protected`, and if it says `false`, file a `github-protect-branch` request with the ops broker (`opsctl request`; martin-nef/ops-broker `docs/verbs.md`) and wait for it to succeed.
2. Add one line to `flux-apps`: `name [repo] [branch] [path] [account]`. Use `-` to keep a default. Defaults: `repo=name`, `branch=main`, `path=./deploy`, `account=app`. Example: `playit playit-gg` for app `playit` in repo `playit-gg`.
3. Commit and push to `main`. Previous registrations were committed straight to `main` (e.g. `add project-zomboid app`).
4. The `Flux` workflow (`.github/workflows/flux.yml`, runs on push to `main`) pipes `flux.sh` over SSH to shitbox. For each app in `flux-apps` it:
   - opens a PR from branch `<name>-flux-bootstrap` adding `nefcloud/apps/<name>.yaml` (a `GitRepository`, a `Kustomization`, the namespace with Pod Security `baseline`, and the app's account) and appending it to `nefcloud/apps/kustomization.yaml`. It skips apps whose manifest is already on `main` or whose branch is already pushed.
   - creates a read-only deploy key `flux-<name>` on the app repo and the `<name>-auth` secret in `flux-system`, unless that secret already exists.
   - creates the app's SOPS key and its PR in the app repo (*SOPS*, below), unless they already exist.
5. Check that the workflow run was green (an app whose key is missing fails to apply), then review and merge the PR (`flux-check.yml` validates PRs that touch `nefcloud/**`). Flux picks the app up after the merge. Until step 6 is done its Kustomization shows `kustomization path not found`, which is expected.
6. After the PR is merged, stamp out the Kustomization in the app repo (skip if it already has one at the registered path):

   Create `deploy/kustomization.yaml` in the app repo containing:

   ```yaml
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization
   resources: []
   ```

   then, from the app repo root:

   ```bash
   kubectl kustomize deploy   # must build; empty output is fine
   git add deploy/kustomization.yaml
   git commit -m "chore: add empty Flux kustomization in deploy/" -- deploy/kustomization.yaml
   git push
   flux reconcile kustomization <name> -n flux-system --with-source
   ```

   Commit with the pathspec (`-- deploy/kustomization.yaml`) so nothing else that happens to be staged in the app repo goes along. Add the app's manifests to `resources:` later. Every object must be in the namespace `<name>`, and leave the Namespace itself out: it's in cluster-infra.

### Follow-ups the generated manifest does not cover

- **Secrets.** See *SOPS* below.
- **Non-HTTP ports (game servers).** Add an entrypoint per port to `nefcloud/cluster/traefik/helmchartconfig.yaml` (`port`, `expose.default: true`, `exposedPort`, `protocol: TCP|UDP`), and reference it from an `IngressRoute`/`IngressRouteUDP` in the app's `deploy/`. Entrypoint names are at most 15 characters.
- **HTTP.** A plain `Ingress` in the app's `deploy/` with host `<name>.nefcloud.top` is enough (see `smart-reviewer`).
- **Metrics.** Push OTLP to the collector in `observability`. `nefcloud/cluster/observability/README.md` (*Send metrics from an app*) lists the NetworkPolicy allows and env vars.
- **Image rollouts.** To let the event bus `image-rollout` subscriber (martin-nef/event-bus) restart an app's Deployment, add a `Role` and `RoleBinding` named `image-rollout` to `nefcloud/apps/<name>.yaml`, by hand. This platform opt-in is an exception to the rule that an app's namespaced RBAC goes in its `deploy/`. Copy them from `low-tide.yaml`, and set the namespace and `resourceNames` (the Deployment). Add the matching `ghcr.io/owner/image:latest=namespace/deployment` argument in `martin-nef/event-bus` under `deploy/image-rollout.yaml`. Use an explicit `:latest` tag and `imagePullPolicy: Always`. The subscriber runs as `event-bus/image-rollout` and changes a pod template annotation to start a rollout. RBAC cannot limit a `patch` to that field: the account can change the whole pod template, so it can run any image with any Secret or ServiceAccount of that namespace.

### SOPS

`flux.sh` sets it up for a new app: the `<name>-sops-age` secret with the app's own age key, the `decryption` block in `nefcloud/apps/<name>.yaml`, and a PR in the app repo whose `.sops.yaml` has the public key. Merge that PR before you add secrets. A second PR adds the key to ops-broker's `deploy/secret-keys.txt`, so the owner can type secrets on the ops page (`github-commit-secret`); a rotated key gets one too. (`smart-reviewer` uses the shared `flux-sops-age`; `scratchpad` has no secrets and no key.)

For an app registered without it, add the `decryption` block by hand (copy another app's) after the secret exists: an agent files a `create-sops-age-key` request for it with the ops broker (martin-nef/ops-broker `docs/verbs.md`).

To add secrets: in the app repo root run `sops deploy/secrets.yaml` (it opens an editor and encrypts on save), then add `secrets.yaml` to `resources:` in `deploy/kustomization.yaml`. Don't commit an empty placeholder `secrets.yaml`: sops refuses to encrypt an empty file, and `sops` won't open an unencrypted one.

Only Flux decrypts secrets: the private key is only in the `<name>-sops-age` secret, which agents can't read. Break-glass, for the owner only: decrypt locally, with the key fetched by an admin kubectl.

### Checking it worked

```bash
flux get sources git -n flux-system
flux get kustomizations -n flux-system
```

`<name>` should be `Ready` in both. A `path not found` error on the Kustomization means step 6 hasn't been done (no `deploy/`, or whatever `path` was set to, on the app repo's branch).
