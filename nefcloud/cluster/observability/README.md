# observability: metrics for the cluster's agents

This namespace stores metrics that apps push to it. The first sender is Claude Code in claude-remote: sessions, tokens, cost, lines changed and code-edit decisions. Later the automated agents add their outcomes (the harness's `HARNESS_OUTCOME` per task, pr-reviewer's Job results).

## Why it exists

The agents run unattended, and today nothing records what they did or what it cost. With these metrics you can:

- see token use and cost per day, per model and per agent;
- see how often the agents run, and how often they fail or hit a limit;
- alert on the few things the owner must know at once: a game server, nodes, Flux, ingress, the ops broker (roadmap step 4).

Nothing in the cluster collected metrics before this. Three options were on the table (roadmap item *Observability*, 2026-11-01): in-cluster, Grafana Cloud, or alerts only. The owner chose in-cluster, so usage data stays home. The cost is 224 MiB of RAM requested (896 MiB at most) beside the game servers.

## Architecture

```mermaid
flowchart LR
  subgraph senders["Other namespaces"]
    agents["agents: claude-remote,<br/>night-shift, pr-reviewer"]
    app["any other app<br/>(OTel SDK)"]
  end
  subgraph obs["namespace: observability"]
    col["otel-collector<br/>:4318 OTLP/HTTP"]
    auth["vmauth<br/>:8427 read-only"]
    vm["victoria-metrics<br/>:8428"]
    pvc[("PVC 5Gi<br/>local-path")]
    graf["Grafana<br/>:3000"]
    stats["kubelet-stats<br/>one per app node"]
    ksm["kube-state-metrics<br/>:8080"]
  end
  kubelet["node kubelet<br/>:10250"]
  stats -- "read /stats/summary" --> kubelet
  stats -- "OTLP/HTTP push" --> col
  vm -- "scrape" --> ksm
  agents -- "OTLP/HTTP push" --> col
  app -- "OTLP/HTTP push" --> col
  agents -- "PromQL" --> auth
  col -- "OTLP/HTTP<br/>/opentelemetry/v1/metrics" --> vm
  auth -- "query paths only" --> vm
  vm --- pvc
  owner(["owner"]) -- "grafana.nefcloud.top<br/>oauth2-proxy via Traefik" --> graf
  graf -- "PromQL" --> vm
```

1. A sender pushes metrics over OTLP/HTTP (OpenTelemetry Protocol) to the collector. The collector is the only endpoint a sender knows: `http://otel-collector.observability.svc.cluster.local:4318`.
2. The collector limits its memory (`memory_limiter`), batches the data (`batch`) and forwards it, gzipped, to VictoriaMetrics' OTLP endpoint.
3. VictoriaMetrics stores each series on its volume for 90 days. It renames OTel metrics to Prometheus names: `claude_code.token.usage` (unit `tokens`) becomes `claude_code_token_usage_tokens_total`.
4. You read the data with PromQL (Prometheus Query Language). Agents and apps send queries to vmauth: `http://vmauth.observability.svc.cluster.local:8427`. vmauth passes only the query paths on to VictoriaMetrics, so a query client cannot write or delete data. Grafana reads VictoriaMetrics directly (see *Grafana*).

Everything except the namespace, its NetworkPolicies, the PVC, the ClusterRoles and their binding, and the dashboards is an upstream Helm chart, pinned in `helm`, with its values in `values-<release>.yaml`.

| Part | File | What it is |
|---|---|---|
| Namespace | `namespace.yaml` | PodSecurity `restricted`. |
| NetworkPolicies | `networkpolicy.yaml` | Default deny. Allows DNS, pods in any namespace to the collector on 4318 and to vmauth on 8427, the collector, vmauth and Grafana to VictoriaMetrics on 8428, Traefik to Grafana on 3000, Grafana to the apiserver on 6443 and to vmauth on 8427, vmauth and the log shipper to VictoriaLogs on 9428, kubelet-stats to kubelets (tailnet range, port 10250) and to the collector, VictoriaMetrics to kube-state-metrics on 8080, and kube-state-metrics to the apiserver on 6443. Nothing else. |
| VictoriaMetrics | `values-victoria-metrics.yaml` | Chart `victoria-metrics-single` 0.53.0 (v1.158.0). One replica, a Deployment (`Recreate`) on the PVC in `pvc.yaml`, which keeps the data from before the chart. 50m/128Mi requests, 500m/512Mi limits. Also scrapes its own metrics every 30 s, and kube-state-metrics every 60 s. |
| OTel collector | `values-otel-collector.yaml` | Chart `opentelemetry-collector` 0.184.3, core distribution 0.166.0, metrics pipeline only. 20m/64Mi requests, 200m/256Mi limits. |
| vmauth | `values-vmauth.yaml` | Chart `victoria-metrics-auth` 0.48.0 (v1.158.0), VictoriaMetrics' proxy. Passes the read-only query paths only, PromQL and LogsQL. 10m/32Mi requests, 200m/128Mi limits. |
| VictoriaLogs | `values-victoria-logs.yaml` | Chart `victoria-logs-single` 0.13.14 (v1.55.0). One replica, a StatefulSet, 5Gi local-path. 30 days, or less once the logs take 4GiB. 20m/64Mi requests, 500m/512Mi limits. |
| kubelet-stats | `values-kubelet-stats.yaml` | Chart `opentelemetry-collector` 0.184.3, k8s distribution 0.166.0, a DaemonSet (see *Pod usage*). 10m/64Mi requests, 100m/128Mi limits per node. |
| kube-state-metrics | `values-kube-state-metrics.yaml` | Chart `kube-state-metrics` 9.2.0 from prometheus-community, nodes, pods and claims only: node capacity, pod requests and limits, and claim sizes (see *Pod usage*). 10m/32Mi requests, 100m/128Mi limits. |
| Grafana | `values-grafana.yaml` | Chart `grafana` 14.7.1 from grafana-community (Grafana 13.3.2), behind oauth2-proxy. 20m/128Mi requests, 500m/384Mi limits; its dashboard sidecar 5m/64Mi and 100m/128Mi. |
| Roles | `rbac.yaml` | `kubelet-stats`: `get` on `nodes/stats`, nothing else. |
| Sidecar's role | `rbac.yaml` | `grafana-read-configmaps`: read ConfigMaps in every namespace, for the dashboard sidecar. Handwritten because the chart's role also reads every Secret. |
| Dashboards | `dashboards/*.json` | The cluster's own dashboards, as ConfigMaps labelled `grafana_dashboard` (see *Add a dashboard*). |
| Egress allows | `deploy/networkpolicy.yaml` of claude-remote, agent-harness and pr-reviewer | `allow-observability`: the agents' pods may reach the collector and vmauth. |

Flux applies this directory from `main` through `nefcloud/cluster/kustomization.yaml`. It is not a Flux app with its own repo: nothing here is built, and it stays out of the agents' own repos.

The release names (`victoria-metrics`, `otel-collector`, `vmauth`) are the Service names that senders use, and the values keep the pod label `app.kubernetes.io/name` equal to them, which the NetworkPolicies select. Do not rename them.

### Change a chart or its values

1. Edit `helm` (chart version) or a `values-*.yaml` file.
2. Regenerate `helmrepo.yaml` and `helmrelease.yaml` with `flux-helm.sh` (repo README, *Add or update a Helm chart*). On `main`, the Flux Helm workflow also does this and opens a PR. To do it yourself, for example: `DRY_RUN=0 OPEN_PR=0 REPO_URL=<your checkout> BASE_BRANCH=<your branch> PR_BRANCH=<scratch branch> FLUX_VERSION=2.8.6 ./flux-helm.sh`. Then take the files from `<scratch branch>`.
3. Commit all of it in one PR.

## Design decisions

- **A collector in front of the database.** VictoriaMetrics' HTTP API has no authentication: anyone who reaches it can write or delete series. So senders never reach it; only the collector does. The collector also lets us change the backend, or add processing, without a change in any sender.
- **vmauth for queries.** Agents must run PromQL, but VictoriaMetrics serves queries, writes and deletes on the same port. vmauth is VictoriaMetrics' own proxy. Its config (`config` in `values-vmauth.yaml`) lists the query paths: `/api/v1/query`, `query_range`, `series`, `labels`, `label/<name>/values`, `metadata`, `status/tsdb` and `status/buildinfo`. It refuses every other path, for example `/api/v1/import`, `/opentelemetry/...`, `/api/v1/admin/tsdb/delete_series` and `/api/v1/export`. It also limits clients to 4 queries at a time. vmauth's own endpoints (`/-/reload`, `/flags`, `/metrics`) are on port 8426, and no NetworkPolicy opens it.
- **VictoriaMetrics, not Prometheus.** One small multi-arch binary with OTLP ingest, retention and a query UI built in. VictoriaMetrics' own benchmarks show it uses less RAM and disk than Prometheus for the same series. At our size (a few hundred series) both are small, so that is not the main reason. Both need cumulative counters from OTLP senders (see *Cumulative temporality*): Prometheus' OTLP receiver also cannot use delta sums without an experimental flag. So that limit does not favour either one.
- **Push first, scrape later.** Claude Code pushes OTLP, and pods with a short life (Jobs, the night-shift pod) finish before a scraper sees them. Scraping is not closed off: VictoriaMetrics can scrape Prometheus `/metrics` endpoints itself (`-promscrape.config`; it already scrapes itself). It also scrapes kube-state-metrics. To scrape an app, add a scrape config and an egress allow from VictoriaMetrics to the app.
- **local-path storage.** The data is useful but not critical, so it has no replicas. local-path pins the volume to the node where the pod first starts, so the pod prefers any node other than shitbox and its game servers.
- **Cumulative temporality.** *Temporality* is not "temporary". It is how an OTel counter reports its value. *Cumulative* sends the total since the process started (10, 15, 22). *Delta* sends only the change since the last export (10, 5, 7). PromQL's `increase()` and `rate()` expect cumulative totals, and handle a reset to zero when the process restarts. VictoriaMetrics stores delta values as they come, and then those functions give wrong results. The core collector cannot convert delta to cumulative, so each sender must send cumulative. This is a permanent setting, not a stopgap. We can drop it only if we change to the contrib collector, whose `deltatocumulative` processor does the conversion.

## Send metrics from an app

The collector accepts pods from every namespace, so the observability side needs no change. In the app's namespace you need one or two changes:

The Agent token usage dashboard combines Claude Code counters (`claude_code_*`) and Codex counters (`agent_*`). Codex exporter heartbeats populate the agent filter even before the first session. Models without a reported cost still appear in Tokens by model.

**1. Let the app out.** Only if the app's namespace has a default-deny egress policy. The agents' namespaces (claude-remote, night-shift, pr-reviewer, devbox, codex-remote) already have this allow, `allow-observability`. ops-broker has default-deny egress too, and has no allow yet. This change is a NetworkPolicy, so the ops broker holds `human-review` on it for the owner.

A policy in observability cannot open this. Egress is decided by the policies in the sender's own namespace, so each default-deny namespace needs its own allow. Add it next to its other NetworkPolicies:

```yaml
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-observability
  namespace: <app-ns>
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: observability
          podSelector:
            matchLabels:
              app.kubernetes.io/name: otel-collector
      ports:
        - {protocol: TCP, port: 4318}
    # Only if the app also queries metrics.
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: observability
          podSelector:
            matchLabels:
              app.kubernetes.io/name: vmauth
      ports:
        - {protocol: TCP, port: 8427}
```

**2. Configure the sender.** Set these environment variables on the app's container. Every OTel SDK reads them:

```yaml
env:
  - {name: OTEL_SERVICE_NAME, value: <app>}
  - {name: OTEL_METRICS_EXPORTER, value: otlp}
  - {name: OTEL_EXPORTER_OTLP_PROTOCOL, value: http/protobuf}
  - {name: OTEL_EXPORTER_OTLP_ENDPOINT, value: "http://otel-collector.observability.svc.cluster.local:4318"}
  # Required: VictoriaMetrics needs cumulative sums (see Design decisions).
  - {name: OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE, value: cumulative}
  # Only metrics have a pipeline here. Logs and traces have nowhere to go.
  - {name: OTEL_LOGS_EXPORTER, value: none}
  - {name: OTEL_TRACES_EXPORTER, value: none}
```

For Claude Code, also set `CLAUDE_CODE_ENABLE_TELEMETRY=1`. Its metrics are `claude_code.session.count`, `.token.usage`, `.cost.usage`, `.lines_of_code.count`, `.commit.count`, `.pull_request.count`, `.active_time.total` and `.code_edit_tool.decision`.

> [!WARNING]
> **Keep labels (attributes) low-cardinality.** Use a model name or an outcome. Never use a session ID, user ID, prompt, file path or timestamp. Each new label value makes a new series, and each series costs memory and disk for 90 days. A label with an unbounded set of values can fill the 5Gi volume and the 512Mi memory limit.
>
> The exception is a label that keeps processes apart. Two processes that send the same metric with the same labels share one series, and their cumulative counters mix. Claude Code adds `session.id` to every metric by default. Keep it (`OTEL_METRICS_INCLUDE_SESSION_ID=true`) where sessions run at once: claude-remote (Remote Control spawns one process per session) and pr-reviewer (two Jobs at once). That is a few dozen series per session. Set it to `false` where one session runs at a time: night-shift.

## Pod usage

The *Pod usage* dashboard (`dashboards/pod-usage.json`) shows each pod's memory, CPU and disk over time, kept 90 days like the other metrics. `kubelet-stats` runs on each node that runs apps, reads that node's kubelet once a minute and pushes three gauges per pod through the collector:

| Metric | Meaning |
|---|---|
| `k8s_pod_memory_working_set_bytes` | Memory that counts against the limit |
| `k8s_pod_cpu_usage` | CPU cores in use |
| `k8s_pod_filesystem_usage_bytes` | Ephemeral storage: writable layers, logs, emptyDir |

The dashboard also draws each pod's request and limit, which `kube-state-metrics` reports and VictoriaMetrics scrapes once a minute (`kube_pod_container_resource_requests` and `..._limits`). A pod's limit is shown only if every container has one.

The **Node** filter (All by default) keeps only the workloads and volumes on the selected nodes. The **Capacity** switch (off by default) draws those nodes' total capacity (`kube_node_status_capacity`) on each chart; with All, that includes nodes that run no app pods.

**PersistentVolumes** have their own chart. The kubelet can only report the node's whole disk for a local-path volume, so `../volume-usage/` measures each one (`local_volume_used_bytes`), and kube-state-metrics reports the size each claim asks for.

**Cost** (2026-12-23): two `kubelet-stats` pods of 33-37 MiB each (measured, 64 MiB requested) and, estimated, one `kube-state-metrics` pod of 20-40 MiB (32 MiB requested). Under 0.03 CPU together, and under 1 GB of the VictoriaMetrics volume for 90 days.

## Grafana

Open https://grafana.nefcloud.top. oauth2-proxy signs you in with Google, the same way as for Headlamp.

- **Sign-in.** Traefik's `oauth2-proxy-google` middleware asks oauth2-proxy, then sets `X-Auth-Request-Email` on the request and replaces any value the client sent. Grafana's auth proxy trusts that header and creates the user on the first visit, as the org's Admin. Only the addresses in oauth2-proxy's `admin-emails` can sign in. The login form and basic auth are off. The header is safe only because Traefik is the one pod that may reach Grafana (`allow-grafana-from-traefik`).
- **From git only.** The datasource is provisioned from `values-grafana.yaml`, dashboards from ConfigMaps (below). Grafana has no volume: its SQLite database is on an `emptyDir`, so anything you save in the UI is lost at the next restart.
- **The datasource.** `VictoriaMetrics` (uid `victoria-metrics`), type Prometheus, reads VictoriaMetrics on 8428 directly, not through vmauth. Why: dashboards send many queries at the same time, and vmauth allows 4. Grafana sends only queries; an Admin could still reach other API paths through Grafana's datasource proxy, and that is the owner.
- **No internet.** Update checks, analytics, the news feed and plugin downloads are off, and the default-deny policy blocks any other egress.
- **The chart.** `grafana/helm-charts` deprecated its `grafana` chart; it moved to `grafana-community/helm-charts`, which this uses.

### Add a dashboard

Grafana's sidecar (`grafana-sc-dashboard`) watches ConfigMaps labelled `grafana_dashboard` in every namespace and loads each JSON key as a dashboard. Grafana rescans within 30 s. Delete the ConfigMap and the dashboard goes.

- **Where.** An app's dashboard lives in that app's repo, next to its `deploy/`. Cluster-wide dashboards live in `dashboards/` here: `claude-code-usage.json` (Agent token usage, with costs and sessions by agent and costs and tokens by model) and `pod-usage.json` (Pod usage, see *Pod usage*).
- **How.** Build it in the UI, then use *Export → Save to file*, with the datasource set to uid `victoria-metrics`. Commit the JSON and add it to a `configMapGenerator` with the label, as `kustomization.yaml` does:

  ```yaml
  configMapGenerator:
    - name: dashboard-<app>
      files: [dashboards/<app>.json]
      options:
        labels: {grafana_dashboard: "1"}
        disableNameSuffixHash: true
  ```
- **Counters.** Use `increase_pure()` (MetricsQL), not `increase()`. Each Claude Code session starts its counters at 0, and a short session's first sample can be most of its total. `increase()` drops a first sample when it is large: over one night-shift run it showed 48 input tokens instead of 193,744.
- **Access.** The sidecar reads ConfigMaps in every namespace through `grafana-read-configmaps` (`rbac.yaml`). That role covers ConfigMaps only, read only. The chart's own role would also read every Secret. The token is also mounted in the Grafana container, so a Grafana Admin can read ConfigMaps too. Keep secrets out of ConfigMaps, as everywhere.

## Query the metrics

From any pod in the agents' namespaces (or any namespace without default-deny egress), send PromQL to vmauth. No kubectl and no port-forward:

```bash
Q=http://vmauth.observability.svc.cluster.local:8427/api/v1
# All metric names:
curl -s $Q/label/__name__/values
# Tokens per model over the last day:
curl -s $Q/query --data-urlencode \
  'query=sum by (model) (increase_pure(claude_code_token_usage_tokens_total[1d]))'
# Series count per metric: watch cardinality.
curl -s $Q/status/tsdb
```

Queries use the Prometheus HTTP API, so the answers are JSON. VictoriaMetrics shows a sample about 30 s after it arrives (`-search.latencyOffset`).

**Check that data arrives.** VictoriaMetrics counts the OTLP rows it stores. This must go up after a sender starts:

```bash
curl -s $Q/query --data-urlencode \
  'query=sum(increase(vm_rows_inserted_total{type="opentelemetry"}[1h]))'
```

If it stays at 0, the sender's own log shows why. A connection timeout means a NetworkPolicy blocks it (step 1). An HTTP error from the collector means the collector refused the data. The collector's log (`kubectl -n observability logs deploy/otel-collector`) shows the export errors.

## Logs

VictoriaLogs stores logs for 30 days, or less once they take 4GiB: then it drops the oldest days first. Like VictoriaMetrics, its HTTP API has no auth, so only vmauth may reach it.

**Pod logs come from the node log shipper** (`../log-shipper/`): one collector per node reads `/var/log/pods` and pushes to VictoriaLogs, so the logs of finished pods (night-shift, pr-reviewer Jobs) survive. It runs in its own `privileged` namespace because it needs `hostPath`, which `restricted` forbids here (owner's decision, 2026-12-09).

**Read logs** with LogsQL through vmauth, from the same pods that may query metrics:

```bash
L=http://vmauth.observability.svc.cluster.local:8427/select/logsql
# Lines with "error" in the last hour:
curl -s $L/query --data-urlencode 'query=_time:1h error'
# Which streams (label sets) exist:
curl -s $L/streams --data-urlencode 'query=*'
```

vmauth passes `query`, `hits`, `facets`, `stats_query`, `stats_query_range`, `streams`, `stream_ids`, `stream_field_names`, `stream_field_values`, `field_names` and `field_values`. It refuses `tail`, which streams until the client hangs up and would hold one of its 4 request slots. It also refuses inserts, deletes and the web UI.

**In Grafana:** *Explore*, data source *VictoriaLogs*, then LogsQL. For example `_time:1h k8s.namespace.name:night-shift`. There is no live tail, because vmauth refuses `tail`. The plugin comes from our own image, [martin-nef/grafana-plugins](https://github.com/martin-nef/grafana-plugins), which an init container copies in, so Grafana needs no internet.

## Limits

- **Claude Code's events.** Claude Code sends per-tool decisions as events (OTel logs), and only `code_edit_tool.decision` is a metric. VictoriaLogs could store the events, but the collector has no logs pipeline yet, and the agents send no logs (`OTEL_LOGS_EXPORTER=none`).
- **No pod state yet.** There is pod usage (above), but not pod state (phase, restarts): kube-state-metrics keeps only node capacity, requests, limits and claim sizes.
- **One replica each.** A collector restart drops the batch in memory; senders retry. A VictoriaMetrics restart pauses ingestion and queries for a few seconds. A vmauth restart pauses queries only.
- **The volume does not grow.** local-path cannot expand a PVC. 5Gi holds the Claude Code counters (a few hundred series) for 90 days many times over. More data means a new, larger PVC.
- **Any pod can push and query.** The collector and vmauth accept pods from every namespace. Some of those pods run code we did not write: game servers, and the tests that pr-reviewer runs. Such a pod can send junk series, which costs disk until retention removes them, and can read the agents' usage data. It cannot delete or change stored data. If this becomes a problem, limit the senders to a namespace label.

## Roadmap

1. VictoriaMetrics and the collector (this directory), from upstream Helm charts.
2. Grafana behind oauth2-proxy, with VictoriaMetrics as its datasource (this directory).
3. All the agents send their metrics: Claude Code in claude-remote, the night-shift workers and the pr-reviewer Jobs. Their egress allows are already in place, so this step sets the env vars of *Send metrics from an app*, step 2, in each agent's own repo.
4. Dashboards from git, through the sidecar. The first: Agent token usage (cost, sessions, tokens).
5. Logs: VictoriaLogs (this directory), then a collector that ships pod logs, so the logs of finished Jobs survive.
6. Alerts, only those the owner asks for. To start, two, each a phone push (ntfy): a node is down, and a dead-man's switch (an always-firing heartbeat to a free external check). No alerts on agents, crash loops or setup waits (owner, 2026-12-08).
