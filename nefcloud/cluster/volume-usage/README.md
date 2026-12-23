# volume-usage: how full each persistent volume is

The *Pod usage* dashboard's *Persistent volumes* chart reads `local_volume_used_bytes`, which this DaemonSet pushes to the OTel collector (`../observability/`) every 15 minutes.

## Why it exists

Every volume in the cluster is a local-path directory on its node's disk. The kubelet can only report that whole disk for such a volume, so the only way to get one volume's size is to add up its files.

## How it works

One busybox pod per app node runs `volume-usage.sh`: `du` over `/var/lib/rancher/k3s/storage/pvc-<uid>_<namespace>_<claim>`, at the lowest CPU priority, then one OTLP/JSON push. The namespace and claim come from the directory name, so it needs no API access.

## What it may do

It can read every file in every volume, so changes here need the owner's sign-off. It is kept narrow:

- the volumes are mounted read-only;
- root with only `DAC_OVERRIDE`, a read-only root filesystem, no ServiceAccount token, no host network. Do not change it to `DAC_READ_SEARCH`: that also allows `open_by_handle_at`, which can read files outside the mount, anywhere on the same disk;
- egress to DNS and the collector only, no ingress.

Its namespace is `privileged` because of the `hostPath` mount. Don't put anything else in it.

## Limits

- A claim's requested size is not enforced by local-path: a volume can grow past it until the node's disk is full.
- Cost (estimated): under 30 MiB of RAM per node, plus reclaimable file cache during a scan.
