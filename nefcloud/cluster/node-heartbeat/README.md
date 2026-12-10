# node-heartbeat: know when a node is down

One small pod per node pings [healthchecks.io](https://healthchecks.io) every minute. When a node goes quiet, healthchecks.io alerts the owner's phone.

## Why it works this way

- **It watches from outside.** What runs on a node can't report that node dead.
- **It depends on nothing else here.** Grafana being down isn't a node being down, so Grafana has no part in it.
- **It is the dead-man's switch too.** If the whole cluster or the internet connection dies, every node goes quiet.

It can't see a node whose Kubernetes crashed while its containers and network still run: that node keeps pinging.

## How it works

When a pod starts, it sets up its node's check through healthchecks.io's API: period 1 minute, grace 15 minutes, every integration on. So a node is quiet for about 16 minutes before it alerts, and a normal reboot never does. Then it pings `https://hc-ping.com/<ping key>/<node name>`. So **a new node needs no set-up**, and a change to a check's timing in healthchecks.io lasts only until the pod restarts: change it in `daemonset.yaml`.

Two keys, both SOPS: the ping key (`secrets.yaml`) and a read-write API key (`api.secrets.yaml`).

## Look after it

- **How it reaches your phone:** healthchecks.io's **Integrations**. After adding one, restart the pods so every check gets it.
- **Before planned downtime of a node,** pause its check.
- **After removing a node for good,** delete its check.
- **To change a key,** edit its file with `sops`, then restart the pods: they read it at start.
