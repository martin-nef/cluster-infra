Manages the nodes (ansible/) and the k3s cluster (nefcloud/, reconciled by Flux from `main`). See README.md for the general layout.

Important! Do not `kubectl apply`. Everything under nefcloud/ is managed through Flux: commit + push to `main`, then `flux reconcile kustomization <name> --with-source` if you don't want to wait. The one exception is an app's `<name>-sops-age` secret: the ops broker makes it (`create-sops-age-key`), or you create it with kubectl (see SOPS below).

## What goes where

This repo holds cluster-wide config only: the nodes, cluster services every app shares (Flux, Traefik, Tailscale, the ops broker), and, for each Flux app, only what Flux needs plus a quota where one makes sense:

- `nefcloud/apps/<name>.yaml` (generated, see below) and its line in `flux-apps`;
- the app's SOPS key for Flux (`<name>-sops-age`, see below);
- the deployer, for an agent's app (claude-remote, night-shift, pr-reviewer today): the ServiceAccount Flux impersonates to apply the app repo (`serviceAccountName` in `nefcloud/apps/<name>.yaml`) and its Role and RoleBinding in the app's namespace. This is the ceiling on what the app repo can do: Kubernetes refuses a Role or RoleBinding that grants more than its creator holds, and the deployer has nothing cluster-wide, so an app can't give itself cluster-wide rights. Never give a deployer `escalate`, `bind` or `impersonate`. An app without a deployer is applied as Flux itself (cluster-admin), and only the owner's review of its repo limits it;
- a ResourceQuota and LimitRange, only where use can get out of control (a Job per event, agents' test workloads: today pr-reviewer and scratchpad). Make them generous: they cap the total and stop runaway pod counts, so adding a pod shouldn't need a quota change.

Everything else of a Flux app goes in its own repo's `deploy/`: the namespace, NetworkPolicy, Ingress, the app's own RBAC, Deployments, Services, PVCs, ConfigMaps, PodDisruptionBudgets, Leases, Jobs, CRs. Changes there to RBAC, NetworkPolicy, quotas, admission and namespaces still wait for the owner (ops-broker `code-triggers.json`). Mark a namespace, and a PVC that holds data, `kustomize.toolkit.fluxcd.io/prune: disabled`, so a file removed from `deploy/` never deletes them. If the app's deployer can't manage a kind yet, widen its RBAC here and put the object there: two PRs, this one first. Don't put the object here because the RBAC is easier.

Apps registered before this rule still have a `nefcloud/<name>/` with their namespace, RBAC and NetworkPolicy (and `nefcloud/pr-reviewer/service.yaml`, `nefcloud/night-shift/pvc.yaml`); change those here until they move. A new app gets a `nefcloud/<name>/` only for a deployer or a quota.

### Moving an object from here to an app repo

Flux deletes what leaves a Kustomization, so a careless move deletes the object (a namespace takes its PVCs and game worlds with it). One object per series of PRs:

1. Here: let the deployer manage it, and add the annotation `kustomize.toolkit.fluxcd.io/prune: disabled` to the object.
2. The app repo: add the same object, same spec (compare the rendered objects, not the files).
3. After Flux applied step 2, check that the live object has the label `kustomize.toolkit.fluxcd.io/name: <app>`. Then delete the file here.

Flux's pruning skips both an object marked `prune: disabled` and one whose labels name another Kustomization, so either guard alone keeps it.

## Adding a new Flux app

An app is its own GitHub repo under `martin-nef/` with its manifests in `deploy/`. Registering it here is one line plus CI. Do not hand-write `nefcloud/apps/<name>.yaml` for a new app, `flux.sh` generates it.

1. Make sure the app repo exists on GitHub (`martin-nef/<repo>`); `flux.sh` registers a deploy key on it. It does not need a `deploy/` yet, that comes in step 6. Its default branch must be protected before Flux deploys from it, since a push to `main` is a deploy: check `gh api repos/martin-nef/<repo>/branches/main --jq .protected`, and if it says `false`, file a `github-protect-branch` request with the ops broker (`agent-pr request`; martin-nef/ops-broker `docs/verbs.md`) and wait for it to succeed.
2. Add one line to `flux-apps`: `name [repo] [branch] [path]`. Use `-` to keep a default. Defaults: `repo=name`, `branch=main`, `path=./deploy`. Example: `playit playit-gg` for app `playit` in repo `playit-gg`.
3. Commit and push to `main`. Previous registrations were committed straight to `main` (e.g. `add project-zomboid app`).
4. The `Flux` workflow (`.github/workflows/flux.yml`, runs on push to `main`) pipes `flux.sh` over SSH to shitbox. For each app in `flux-apps` it:
   - opens a draft PR from branch `<name>-flux-bootstrap` adding `nefcloud/apps/<name>.yaml` (a `GitRepository` plus a `Kustomization`) and appending it to `nefcloud/apps/kustomization.yaml`. It skips apps whose manifest is already on `main` or whose branch is already pushed.
   - creates a read-only deploy key `flux-<name>` on the app repo and the `<name>-auth` secret in `flux-system`, unless that secret already exists.
5. Review and merge the draft PR (`flux-check.yml` validates PRs that touch `nefcloud/**`). Flux picks the app up after the merge. Until step 6 is done its Kustomization shows `kustomization path not found`, which is expected.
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

   Commit with the pathspec (`-- deploy/kustomization.yaml`) so nothing else that happens to be staged in the app repo goes along. Add the app's manifests to `resources:` later.

### Follow-ups the generated manifest does not cover

- **Secrets.** See *SOPS for a new app* below.
- **Non-HTTP ports (game servers).** Add an entrypoint per port to `nefcloud/traefik/helmchartconfig.yaml` (`port`, `expose.default: true`, `exposedPort`, `protocol: TCP|UDP`), and reference it from an `IngressRoute`/`IngressRouteUDP` in the app's `deploy/`. Entrypoint names are at most 15 characters.
- **HTTP.** A plain `Ingress` in the app's `deploy/` with host `<name>.nefcloud.top` is enough (see `smart-reviewer`).
- **Metrics.** Push OTLP to the collector in `observability`. `nefcloud/observability/README.md` (*Send metrics from an app*) lists the NetworkPolicy allows and env vars.

### SOPS for a new app

Do this after the Flux PR is merged and step 6 is done. Each app has its own age key (`smart-reviewer` is the exception, it uses the shared `flux-sops-age`).

1. In the app repo, git-ignore the key **before** generating it:

   ```bash
   cd ../<repo>
   echo age.agekey >> .gitignore
   git check-ignore -q age.agekey && age-keygen -o age.agekey
   ```

2. Write `.sops.yaml` with the public key (`age-keygen -y age.agekey`):

   ```yaml
   creation_rules:
     - path_regex: .*secrets?.*\.ya?ml$
       encrypted_regex: ^(data|stringData)$
       age: <public key>
   ```

3. Give Flux the private key. The data key must end in `.agekey`. Or skip steps 1 and 3: an agent files a `create-sops-age-key` request for `flux-system/<name>-sops-age` (martin-nef/ops-broker `docs/verbs.md`, SOPS keys), and its status gives the public key for step 2. The private key then never leaves the cluster.

   ```bash
   kubectl -n flux-system create secret generic <name>-sops-age --from-file=age.agekey=age.agekey
   ```

4. Commit only those two files (`git add .gitignore .sops.yaml && git commit -m "..." -- .gitignore .sops.yaml`), check `git show --stat HEAD` has no `age.agekey`, push.
5. Back in `cluster-infra`, add a `decryption` block to the app's `Kustomization` in `nefcloud/apps/<name>.yaml`, then commit and push. Do this after step 3, or the Kustomization fails on the missing secret:

   ```yaml
   spec:
     decryption:
       provider: sops
       secretRef:
         name: <name>-sops-age
   ```

6. `flux reconcile kustomization flux-system -n flux-system --with-source`, then check `<name>` is `Ready` (below).

Adding secrets later: in the app repo root run `sops deploy/secrets.yaml` (it opens an editor and encrypts on save), then add `secrets.yaml` to `resources:` in `deploy/kustomization.yaml`. Don't commit an empty placeholder `secrets.yaml`: sops refuses to encrypt an empty file, and `sops` won't open an unencrypted one.

`age.agekey` exists only in the local checkout and the `<name>-sops-age` secret. To restore it: `kubectl -n flux-system get secret <name>-sops-age -o jsonpath='{.data.age\.agekey}' | base64 -d > age.agekey`.

### Checking it worked

```bash
flux get sources git -n flux-system
flux get kustomizations -n flux-system
```

`<name>` should be `Ready` in both. A `path not found` error on the Kustomization means step 6 hasn't been done (no `deploy/`, or whatever `path` was set to, on the app repo's branch).
