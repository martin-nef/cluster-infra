# log-shipper: pod logs into VictoriaLogs

One OTel collector per node (a DaemonSet) reads the container logs that node keeps in `/var/log/pods` and sends them to VictoriaLogs (`../observability/`). Without it, a pod's logs go when the pod goes: finished night-shift runs, pr-reviewer Jobs and old crash-looping containers. With it, they stay searchable for 30 days.

## How it works

- Every container's stdout and stderr is written by containerd to `/var/log/pods/<namespace>_<pod>_<uid>/<container>/<n>.log` on the node that runs it. `kubectl logs` reads these files through the kubelet, and the kubelet deletes them with the pod.
- The collector's `file_log` receiver tails those files (the chart's `logsCollection` preset), parses the containerd line format, and takes the namespace, pod and container names from the path. It needs no API access.
- It sends batches over OTLP/HTTP to `victoria-logs.observability:9428/insert/opentelemetry/v1/logs`. VictoriaLogs uses the resource attributes (namespace, pod, container) as the log stream.
- It runs only on the nodes without taints (oci-big-1, shitbox), which are the ones that run apps.

## Why a namespace of its own

Reading `/var/log/pods` needs a `hostPath` mount, which Pod Security `restricted` (the `observability` namespace) and `baseline` forbid. So the shipper has its own namespace at `privileged`, with nothing else in it. What it may do is still narrow:

- `hostPath` mounts read-only: `/var/log/pods` (and `/var/lib/docker/containers`, which the chart preset adds and which is empty under containerd).
- Root, because the log files are root's (0640), but no capabilities, no privilege escalation, a read-only root filesystem, no host network or PID.
- No ServiceAccount token, no ports that accept connections.

Changes here need the owner's sign-off (ops broker code triggers on `nefcloud/`). Don't put anything else in this namespace.

## Limits

- **No checkpoints.** Keeping read positions needs a writable `hostPath`. After a restart the shipper starts at the end of each file, so lines written while it was down are not shipped.
- **Logs can hold secrets.** Anything a pod prints lands in VictoriaLogs. The agents can already read pod logs (`kubectl logs`), so querying them through vmauth gives them nothing new.

## Read the logs

See `../observability/README.md`, *Logs*. For example, the last hour of the night shift:

```bash
curl -s http://vmauth.observability.svc.cluster.local:8427/select/logsql/query \
  --data-urlencode 'query=_time:1h k8s.namespace.name:night-shift'
```

## Change it

Edit `values.yaml` or `helm`, then regenerate the Flux files: `ROOT=nefcloud/cluster ./flux-helm.sh` (the README in `../observability/` has the local, DRY_RUN way).
