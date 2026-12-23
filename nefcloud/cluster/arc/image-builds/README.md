# Image builds

Builds Containerfiles (with `RUN` steps) on the cluster, for repos whose CI
can't use GitHub's runners. Static Go images don't need this: they build with
crane on an ordinary pool (`../pools/`, ops-broker `ci/image.sh`).

## Why it looks like this

Each runner pod has its own BuildKit daemon. BuildKit needs `privileged: true`,
so the pod runs in a user namespace (`hostUsers: false`): root and its
capabilities exist only there. The namespace's Pod Security is `privileged`,
and `admission.yaml` refuses pods without a user namespace, or with the node's
network, processes, ports or paths.

What is left: a privileged container has no seccomp or AppArmor profile, so a
workflow in these repos reaches more of the node's kernel than one in
`actions-runners` does. Builds run on the cluster's nodes, game servers and
control plane included, one per pool at a time.

## Use it from a workflow

`runs-on: <repo>-build-amd64` (or `-arm64`). `buildctl` is on the path and
`BUILDKIT_HOST` is set. The runner image has no `crane`: install it with
`imjasonh/setup-crane`. There is no emulation: build each architecture on its
own pool, push it as `TAG-ARCH`, then join them with `crane index append`.

```yaml
jobs:
  build:
    runs-on: claude-remote-build-amd64
    permissions:
      contents: read
      packages: write
    env:
      TOKEN: ${{ github.token }}
    steps:
      - uses: actions/checkout@v4
      - uses: imjasonh/setup-crane@v0.4
      - run: |
          crane auth login ghcr.io -u "$GITHUB_ACTOR" --password-stdin <<<"$TOKEN"
          buildctl build --frontend dockerfile.v0 \
            --local context=image --local dockerfile=image --opt filename=Containerfile \
            --output "type=image,name=ghcr.io/martin-nef/REPO:TAG-ARCH,push=true"
```

## Add a repo

1. Copy a pool file per architecture, change the repo, list them in
   `kustomization.yaml`.
2. Give the token in `builders-github` access to the repo (fine-grained,
   Administration read and write). It's one token for all builder repos.

## Token Secrets

Each pool's `githubConfigSecret` is an Opaque Secret with the key
`github_token`:

| Secret | Namespace | Used by |
| --- | --- | --- |
| `builders-github` | `image-builds` | the four builder pools |
| `agentctl-github` | `actions-runners` | `agentctl-linux` |

Both hold the same fine-grained token (Administration read and write for
`agentctl`, `claude-remote` and `codex-remote`). To add or rotate it, file a
`github-commit-secret` request with the ops broker; the owner types the token
on the ops page. The Secret is committed encrypted (SOPS) as a `*.secrets.yaml`
file in the pool's kustomization and listed in its `resources:`.
