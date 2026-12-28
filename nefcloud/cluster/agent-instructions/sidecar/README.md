# agent-instructions

A small sidecar that builds an agent's instruction files from two sources:

- **platform**: the instructions that every agent shares (where it runs, its tools, and when to use each one). They come from one ConfigMap.
- **local**: the agent's own additions and its other config files (for example `managed-settings.json` or `config.toml`). They come from the agent repo's own ConfigMap.

## Why

The shared instructions were copied into each agent repo. The copies drifted apart, and each change needed a PR in each repo and a pod restart. With this sidecar, the shared text lives in one place. When that ConfigMap changes, Kubernetes updates the mounted files in about one minute (if the ConfigMap has no hash suffix and the mount is not a `subPath`). The sidecar then builds the files again. The next new agent session reads the new version. No pod restarts.

A sidecar is necessary because neither runtime can read the shared files directly:

- Claude Code does not follow `@` imports in the managed `/etc/claude-code/CLAUDE.md` (tested with Claude Code 2.1.312).
- Codex takes its developer instructions (the system-level layer) only as `developer_instructions` inside `config.toml`. The Codex app-server reads `config.toml` again for each new thread, so a new file is enough.

The image contains only the renderer, not the instructions.

## What it builds

There are two layers, in the same order as Codex's two layers:

| File | Contents | Claude Code | Codex |
|------|----------|-------------|-------|
| `developer.md` | the hard rules and the user's preferences | first part of `CLAUDE.md` | `developer_instructions` in `config.toml` |
| `AGENTS.md` | the guide | second part of `CLAUDE.md` | `AGENTS.md` |

The rules combine the platform's `developer.md`, the selected harness rules (`claude.md` or `codex.md`), then the agent's own `developer.md` if present. The guide combines the platform's `AGENTS.md` and the agent's optional `AGENTS.md`. All three selected platform files are required. The renderer copies every other file of the local directory as it is. For Codex, it adds `developer_instructions` to the start of the local `config.toml`, and it fails if that file already sets the key.

It writes each file by a rename, so a reader never sees half a file. It writes only the files that changed. If an update fails (for example, a file is missing for a moment), it logs the error and keeps the last good files. If the first render fails, it exits, so a broken setup stops the pod before the agent starts.

## Usage

```
agent-instructions [-watch INTERVAL] RUNTIME PLATFORM LOCAL OUT
agent-instructions ready OUT
```

`RUNTIME` is `claude` or `codex`. `ready` exits 0 when `OUT` has been rendered once. Use it as the startup probe.

Run it as a native sidecar (an init container with `restartPolicy: Always`). Kubernetes starts the agent container only after the startup probe passes, so the agent always starts with complete files:

```yaml
initContainers:
  - name: instructions
    image: ghcr.io/martin-nef/agent-instructions:0.2.0
    restartPolicy: Always
    args: ["-watch", "15s", "claude", "/platform", "/local", "/out"]
    startupProbe:
      exec:
        command: ["/agent-instructions", "ready", "/out"]
      periodSeconds: 1
      failureThreshold: 30
    resources:
      requests: {cpu: 5m, memory: 8Mi}
      limits: {memory: 32Mi}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: ["ALL"]}
    volumeMounts:
      - {name: platform-instructions, mountPath: /platform, readOnly: true}
      - {name: policy, mountPath: /local, readOnly: true}
      - {name: instructions, mountPath: /out}
containers:
  - name: claude
    volumeMounts:
      # Claude Code: the managed settings directory. Codex: /etc/codex.
      - {name: instructions, mountPath: /etc/claude-code, readOnly: true}
volumes:
  - name: platform-instructions
    configMap: {name: agent-platform-instructions}
  - name: policy
    configMap: {name: claude-policy}
  - name: instructions
    emptyDir: {}
```

For Codex, `AGENTS.md` must be in `$CODEX_HOME` (`~/.codex`). Make `~/.codex/AGENTS.md` a symlink to `/etc/codex/AGENTS.md`. Don't mount it with `subPath`: a `subPath` mount keeps the old file after a rename.

## Develop

```bash
go test ./...
golangci-lint run ./...
```

The `agent-instructions` workflow runs these checks and builds the image for amd64 and arm64. On `main` it pushes `ghcr.io/martin-nef/agent-instructions:<VERSION>`, and it never overwrites an existing version. Bump `VERSION` when you change the code: the PR check fails if you don't.
