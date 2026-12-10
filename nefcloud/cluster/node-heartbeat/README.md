# node-heartbeat: know when a node is down

One small pod per node pings [healthchecks.io](https://healthchecks.io) every minute. When a node goes quiet, healthchecks.io alerts the owner's phone.

## Why it works this way

- **It watches from outside.** What runs on a node can't report that node dead.
- **It depends on nothing else here.** Grafana being down isn't a node being down, so Grafana has no part in it.
- **It is the dead-man's switch too.** If the whole cluster or the internet connection dies, every node goes quiet.

It can't see a node whose Kubernetes crashed while its containers and network still run: that node keeps pinging.

## How it works

Each pod pings `https://hc-ping.com/<ping key>/<node name>`, so each node is its own check. A node's first ping creates its check. The ping key is in `secrets.yaml` (SOPS).

## Set up

In healthchecks.io, for each new check: **Period** 1 minute, **Grace** 5 minutes (it starts at 1 day and 1 hour). Under **Integrations**, add what should reach your phone.

- **Before planned downtime of a node,** pause its check.
- **After removing a node for good,** delete its check.
- **To change the ping key,** edit it with `sops nefcloud/cluster/node-heartbeat/secrets.yaml`, then restart the pods: they read it at start.
