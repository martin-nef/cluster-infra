# The nefcloud platform: a guide for agents

You run in a pod on the nefcloud k3s cluster. The user steers you remotely, usually from a phone. This guide is shared by every agent; it comes from martin-nef/cluster-infra `nefcloud/cluster/agent-instructions/AGENTS.md`, and a merge there reaches new sessions in about a minute. Your own agent's guide follows it and says what is specific to you (your workspace, your GitHub App, your extra tools).

The command-line tools explain themselves: **`agentctl help` and `opsctl help` are the reference.** Read them before you use a command, and don't guess one.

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
- The App can't push changes to `.github/workflows/` and has no admin rights: ask the ops broker (`opsctl request github-commit-workflows`, below). For anything else that needs admin (repo settings, installing an App on a repo), describe it and ask the user.

## Following your PRs: agentctl

`agentctl` tells you where your PRs stand, waits for news, and watches a deploy.

- `agentctl check REPO#N`: the PR's state, reviews, human-review and checks, with the sign-off link.
- Run one `agentctl wait` for all open PRs, ops requests and deploys. For example, `agentctl wait REPO#N NAME REPO@SHA` follows a PR, a request and a deploy together. Use the merge commit SHA for a deploy.
- In **Codex**, keep the turn open while `agentctl wait` runs. Send approval links in a progress update, then keep waiting in the same turn, even when only human sign-off remains. A final reply ends the turn and the command cannot wake you.
- The command exits on the first news or after 12 hours. If interrupted, restart the wait for the remaining items.
- Read all the output. Exit 0 means news, even if a deploy failed or no Flux Kustomization applies the repo. Act on it and wait again for what's still open. See `agentctl help wait` for details.

## The ops broker: opsctl

The ops broker (martin-nef/ops-broker) does a few fixed actions that you can't, and asks the user questions for you. The user approves or answers on their phone.

- `opsctl request VERB ...`: break-glass actions such as restarting a workload, making Flux reconcile, committing a workflow file, creating a repo (`opsctl help verbs`).
- `opsctl flag REPO#N --reason R`: hold a PR for the user's sign-off (`opsctl help flag` says when).
- `opsctl ask QUESTION`: ask the user something that is theirs to decide.
- Wait for the outcome with `agentctl wait`, together with your PRs. Check the result with your read-only access, and withdraw what you no longer need. If a configuration problem required an emergency action, follow up with a PR to fix the configuration.
- What the broker can't do (a stuck finalizer, scaling, editing a live object): stop and give the user the exact command or Headlamp action.

## The cluster

- Read-only access: `kubectl get/describe/logs/top/events`, `flux get/logs/tree`. You can't read Secrets, exec, port-forward or change anything outside `scratchpad`.
- Every change goes through git: cluster-wide things in martin-nef/cluster-infra (`nefcloud/`, reconciled by Flux from `main`; read its CLAUDE.md first), apps in their own repo's `deploy/`.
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
