# agent-instructions

The platform instructions that every nefcloud agent shares, in one place:

- `developer.md`: the hard rules (safety, PR ownership, merging). Codex gets them as `developer_instructions`, its system-level layer; Claude Code gets them at the start of its managed `CLAUDE.md`.
- `AGENTS.md`: the guide (the pod, GitHub, agentctl, opsctl, the cluster, scratchpad, how to write).

`kustomization.yaml` puts both in a ConfigMap named `agent-platform-instructions`, with no name hash, in each agent's namespace. Each agent pod mounts it as a directory, and its [agent-instructions sidecar](../../../lib/agent-instructions/README.md) combines it with the agent's own additions. Kubernetes updates the mounted files about a minute after Flux applies a change, and the sidecar rebuilds the agent's files, so the next new session reads the new version. Nothing restarts.

## Change the instructions

Edit the two files here and open a PR. Keep agent-specific facts (a workspace path, a GitHub App, extra tools) in the agent's own repo, not here. Point to `agentctl help` and `opsctl help` for how-to; don't copy their text.

## Add an agent

1. Add an entry for its namespace to `configMapGenerator` in `kustomization.yaml`.
2. In the agent's repo, add the sidecar and the mounts (see the sidecar's README).
