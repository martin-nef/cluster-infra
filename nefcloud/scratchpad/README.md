# scratchpad

A namespace where agents (`claude-remote/claude-remote`, `night-shift/worker`) try a deploy before they open a PR. They may create, change and delete workloads here and nowhere else. pr-reviewer has no access.

## How it is limited

| Limit | File | Effect |
|---|---|---|
| Pod Security `restricted` | `namespace.yaml` | Non-root, no privilege escalation, no host access. |
| Quota + LimitRange | `quota.yaml` | 2 CPU / 4 Gi requests, 4 CPU / 8 Gi limits, 10 pods, 20 Gi PVCs, 3 Ingresses. No LoadBalancer or NodePort Services. |
| PriorityClass `scratchpad` (-100, never preempts) | `quota.yaml` | Game servers share the nodes. Scratch pods are evicted first. |
| NetworkPolicy | `networkpolicy.yaml` | Default deny. Allowed: pods in the namespace, DNS, public addresses on 80/443, and in from the tailnet proxies of scratchpad's own Ingresses. No API server, LAN, tailnet or other namespace. |
| ValidatingAdmissionPolicy `scratchpad-services` | `admission.yaml` | Services are ClusterIP only, with no `externalIPs` (they would capture traffic to those IPs cluster-wide) and no `tailscale.com/` annotations or labels (`tailscale.com/expose` would put them on the tailnet). |
| ValidatingAdmissionPolicy `scratchpad-ingresses` | `admission.yaml` | Ingresses are class `tailscale` only (tailnet, never public), with one TLS host `scratch-<name>`, no annotations (Funnel, tags, ProxyClass) and no rule hosts. |
| Namespace `scratchpad-sweep`, Role `sweep` | `sweep.yaml` | The nightly sweep's ServiceAccount may list and delete (metadata only) what agents can make here. Its CronJob and code are the scratchpad app's: [martin-nef/scratchpad](https://github.com/martin-nef/scratchpad). |
| Role `agent` | `rbac.yaml` | Workloads, config, Secrets, logs, exec, port-forward, Ingresses. No RBAC, NetworkPolicy, quota or ServiceAccount rights. |

## Use it

Every pod must set `priorityClassName: scratchpad`. A second quota (`other-priorities`) refuses pods without it. Every pod must also satisfy `restricted`: `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `seccompProfile.type: RuntimeDefault`.

```yaml
spec:
  priorityClassName: scratchpad
  securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: app
      image: ghcr.io/example/app:1
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
```

Reach a workload with `kubectl -n scratchpad port-forward deploy/<name> 8080:80`.

## Show it

To show the owner something running, put it on the tailnet with an Ingress of class `tailscale`. The Tailscale operator serves it at `https://scratch-<name>.<tailnet>.ts.net`, reachable from the owner's tailnet devices only: not public, and with no login cookie from `nefcloud.top`. It may take a minute for the proxy to join the tailnet and get its certificate; `kubectl -n scratchpad get ingress` shows the address when it is ready.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: demo
spec:
  ingressClassName: tailscale
  tls:
    - hosts: [scratch-demo]
  defaultBackend:
    service:
      name: demo
      port: {number: 80}
```

Each Ingress runs a proxy pod in the `tailscale` namespace and adds a device to the tailnet, so the quota allows 3; delete it when the owner has seen it. Traefik (`*.nefcloud.top`), Funnel and `tailscale.com/expose` Services are refused.

## Cleanup

Delete what you deploy when you are done. What you leave goes in the nightly sweep (05:30 London): every object older than 24 h is deleted. Pods, ReplicaSets and Jobs that have an owner go with their owner. Ingresses go too, once the sweep lists them (martin-nef/scratchpad).

To keep a test longer (up to 7 days), label each object you need: `scratchpad.nefcloud.top/keep: "true"`. That includes its Services, ConfigMaps, Secrets and PVCs. For a StatefulSet, put the label in `volumeClaimTemplates[].metadata.labels` too, so its PVCs get it.

The sweep, how to see what it would delete now, and its tests: [martin-nef/scratchpad](https://github.com/martin-nef/scratchpad).
