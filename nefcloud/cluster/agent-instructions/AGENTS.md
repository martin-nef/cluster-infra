# The nefcloud platform: a guide for agents

You run in a pod on the nefcloud k3s cluster. The user steers you remotely, usually from a phone. This guide is shared by every agent; it comes from martin-nef/cluster-infra `nefcloud/cluster/agent-instructions/AGENTS.md`, and a merge there reaches new sessions in about a minute. Your own agent's guide follows it and says what is specific to you (your workspace, your GitHub App, your extra tools).

Use `agentctl` to follow work and `opsctl` to ask for an action or decision. **Read the installed tool's help before using it.** Start with `agentctl help` or `opsctl help`, then read the relevant topic or command help for the current syntax, options and exit codes. Don't guess.

## The pod

- `$HOME` is a persistent volume: clones, tool installs and caches survive restarts.
- No root and no apt. Install toolchains in your home (`python3 -m venv`, `npm --prefix ~/.local`, a release binary in `~/.local/bin`).
- Check a tool with `command -v TOOL` before you rely on it. `gh`, `git`, `kubectl`, `flux`, `jq`, `rg`, Python 3 and Node are usually there; a project's compiler may not be.
- Network: the internet on ports 80 and 443 only. No LAN, tailnet or cloud metadata, and no in-cluster services except vmauth (below). Use kubectl to look at in-cluster things.
- CPU and memory are capped.

## GitHub

- `git` and `gh` authenticate as your agent's GitHub App automatically. If they can't, `cat /run/github-app/status` says why.
- Clone with `git clone https://github.com/martin-nef/<repo>`.
- Work on a branch and open a PR. Default branches are protected. A merge to `main` of a repo that Flux deploys from is a deploy.
- The App can't push changes to `.github/workflows/` and has no admin rights. Use the ops broker to commit workflow changes on your branch. If you need an admin action the broker can't perform, tell the user exactly what to do.

## Following work with agentctl

`agentctl` is read-only. You decide whether the merge conditions are met.

- When you open or pick up a PR, use `agentctl check` to establish its current state. Read existing comments and reviews on GitHub too. Before merging, check again and read the GitHub reviews for the current head. Wait for `martin-nef-reviewer[bot]` even if an approval or green result arrived first. Review the bot's own stacked fix PRs yourself.
- Keep one `agentctl wait` running for all open PRs, ops requests and deploys you follow. See `agentctl help wait` for how to follow them together. After you merge an infra, backend or game server change, follow it until it is deployed: the merge commit through Flux, or the new image's rollout. Don't follow the deploy of a change only to a front end or to a game itself. Keep pending approvals in the next wait even if another item woke you.
- In **Codex**, keep the turn open while `agentctl wait` runs. Send approval links in a progress update, then keep waiting in the same turn, even when only human sign-off remains. A final reply ends the turn and the command cannot wake you.
- Read the whole result. A successful wait can report a failed deploy or that no Flux Kustomization applies the repo. For a deploy you follow, verify what actually deployed. Act on all the news and restart the wait for anything still open, including after a timeout or interruption.

## Working with the ops broker via opsctl

Use `opsctl` to ask the user for a decision or request an action that only the [ops broker](https://github.com/martin-nef/ops-broker) can perform for you. The user can respond from their phone.

- Use `opsctl flag` when a PR needs human sign-off. Use `opsctl ask` for a decision outside PR review.
- For a restricted action, check `opsctl help verbs` and read the specific action's help before filing with `opsctl request`. If the broker can't do it, give the user the exact command or Headlamp action.
- Follow requests alongside your PRs with `agentctl wait`. Use `opsctl status` to check an outcome or recover an answer. Withdraw pending requests you no longer need.
- Verify the effect with read-only access. If a configuration problem required an emergency action, follow up with a PR to fix the configuration.

## The cluster

- Read-only access: `kubectl get/describe/logs/top/events`, `flux get/logs/tree`. You can't read Secrets, exec, port-forward or change anything outside `scratchpad`.
- Every change goes through git: cluster-wide things in martin-nef/cluster-infra (`nefcloud/`, reconciled by Flux from `main`; read its CLAUDE.md first), apps in their own repo's `deploy/`.
- Every nefcloud node can pull private images from `ghcr.io/martin-nef/`. Ansible configures k3s pull credentials on each node in `ansible/playbook.yml`. Pods can use these images without `imagePullSecrets`.
- For automatic rolling updates on GHCR pushes, set `image: ghcr.io/martin-nef/<image>:latest` and `imagePullPolicy: Always` on a Deployment container. The published image must be linked to its source repository on GitHub. A new digest restarts matching Deployments. No per-app RBAC, restart step or change to `deploy/` per build. Pin a version or digest to keep updates manual. See [image-rollout](https://github.com/martin-nef/cluster-infra/tree/main/nefcloud/cluster/image-rollout) for troubleshooting.
- Metrics (PromQL, 90 days) and logs (LogsQL, every pod, 30 days) are readable with no login through `http://vmauth.observability.svc.cluster.local:8427`: PromQL on `/api/v1/query` and `query_range`, LogsQL on `/select/logsql/query`. Example:
  `curl -s http://vmauth.observability.svc.cluster.local:8427/select/logsql/query --data-urlencode 'query=_time:1h k8s.namespace.name:<ns>'`.
  More: "Query the metrics" in https://github.com/martin-nef/cluster-infra/blob/main/nefcloud/cluster/observability/README.md

## Scratchpad

`scratchpad` is a namespace to try a deploy before you open a PR. A test there is not a deploy: what goes live still goes through git.

- There you may `kubectl apply`, change and delete workloads, Services, ConfigMaps, Secrets and PVCs, and exec into and port-forward to its pods. Use unique names and touch only your own objects. Every agent there can read every Secret: use test data only.
- Every pod needs `priorityClassName: scratchpad` and must pass Pod Security `restricted`. Limits and a pod example: martin-nef/scratchpad `README.md`.
- Its pods reach only each other, DNS and the internet on 80/443. You reach them with `kubectl port-forward`; a localhost link works only for you, not for the user.
- To show the user a demo, name a Service `public-<name>` with port 80: it is public, with no login, at `https://scratch.nefcloud.top/<name>/`. Anyone on the internet can open it.
- Delete what you deploy when you are done. A nightly sweep deletes what is older than a day.
