# nefcloud-linux

The base runner contains GitHub's Actions runner, Git, the GitHub CLI,
curl, jq, zip, unzip and zstd. Projects can extend it in their own
repositories. Pin the multi-platform index digest from the publish job
so containerd can select the right architecture.

## Building images

The native-image reusable workflow runs the Dockerfile once on native
x86-64 Ubuntu and once on native ARM64 Ubuntu. The two jobs can run
concurrently. The Dockerfile must test the installed tools and leave
the runner in its normal working directory. CI checks the architecture
and launches the runner with privileges dropped.

A push to main publishes each tested variant by a unique tag. The final
job combines their digests into one image tagged with the commit SHA.
PRs only build and test. The workflow uses hosted machines with Docker
so that a broken runner image can still be rebuilt. No QEMU is required.

The runner pods have the Docker CLI and Buildx. The two native pools
use [remote BuildKit](https://docs.docker.com/build/builders/drivers/remote/).
They support Dockerfile builds with registry or file output. There is no
local Docker daemon for `docker run`, Compose, service containers or
`buildx build --load`.

## Scheduling

An unpinned pool can use either Linux architecture. To force a specific
architecture for compilation or tests, configure two further ARC scale
sets with the same image and distinct names. Set the pod selector
`kubernetes.io/arch` to `amd64` on one and `arm64` on the other.
Once registered for a repository, the following matrix schedules two
native jobs. Each variant needs its own artifact name.

```yaml
jobs:
  native:
    strategy:
      matrix:
        arch: [amd64, arm64]
    runs-on: nefcloud-linux-${{ matrix.arch }}
    steps:
      - run: uname -m
```

Use `runs-on: nefcloud-linux` for a single architecture-independent job.
Scale sets are repository-scoped on personal accounts. Deploy only the
pools that the repository needs. Each pool has a listener even when idle.

## Storage and resource budgets

Each ARC job gets its own pod. Kubernetes deletes its `emptyDir` volumes
when the pod is removed, including after cancellation. There are no
persistent volume claims or host mounts. The shared filesystem still
holds container image layers under kubelet image garbage collection.

The runner requests one CPU and can use three. A two-CPU request would
exclude nodes with less than two CPUs available for scheduling. The
generic pods request 2 GiB and have a 6 GiB limit. The Low Tide image
requests 6 GiB with a 10 GiB limit for browser and SDK processes.
Requests are for scheduling. Limits apply to the entire container,
including writes to memory-backed volumes.

The workspace uses up to 14 GiB of local temporary storage when filling
it would leave at least 20% free at startup. Otherwise the runner uses a
2 GiB tmpfs. Home, /tmp and /dev/shm are always temporary RAM volumes.
The scheduler accounts for 14 GiB of ephemeral storage even on fallback.
The check is a snapshot, and kubelet enforces disk limits by eviction.
It runs after image pull and cannot protect a node from a cold image pull.

## Low Tide native builders

Only the explicit `nefcloud-linux-amd64` and `nefcloud-linux-arm64` pools
receive the BuildKit client certificate. Each selects the Buildx remote
builder named `native` at startup. The ClusterIP Service uses
`internalTrafficPolicy: Local`. A missing local worker fails the build.
No other node or emulator takes over.

For a build smoke test, run this step in the native matrix above.
It checks the architecture reported inside the build and the exported
file without publishing an image or needing registry credentials.

```yaml
      - name: Test native BuildKit
        run: |
          docker buildx inspect native --bootstrap
          mkdir context
          printf '%s\n' 'FROM alpine:3.23 AS build' 'RUN uname -m > /machine' \
            'FROM scratch' 'COPY --from=build /machine /machine' > context/Dockerfile
          docker buildx build --builder native --no-cache --output type=local,dest=result context
          test "$(cat result/machine)" = "$(uname -m)"
```

For a release, authenticate to the registry in each job, publish separate
tags for the two architectures with `docker buildx build --push`, then
combine their digests with `docker buildx imagetools create`. A local
worker only advertises its own architecture.

The rootless BuildKit DaemonSet runs continuously on eligible Linux
nodes. Its cache is separate from the single-job workspace. Each worker
has a pod-lifetime `emptyDir`, with 14 GiB disk or a 5 GiB RAM fallback.
BuildKit periodically reclaims unused data older than one hour and aims
for 1 GB of retained cache. Active layers can temporarily exceed that
target. Deleting the worker pod removes the entire local cache.

Treat build jobs on the same worker as one trust boundary. RootlessKit
needs unconfined AppArmor and seccomp and UID/GID mapping helpers.
The separate worker namespace therefore allows these settings. The
containers are non-privileged and have no host sockets, host volumes
or service account tokens. BuildKit uses the rootless
[no-process-sandbox mode](https://github.com/moby/buildkit/blob/v0.35.2/docs/rootless.md)
so a Dockerfile process can interfere with the worker. Keep untrusted
fork jobs off these pools. Give other repositories separate workers,
policies and credentials.

Network policies and mutual TLS restrict the endpoint. Before the
one-year certificates expire, run `lib/nefcloud-linux/rotate-buildkit-tls.sh`
from the repository root on Linux with OpenSSL 3, kubectl and SOPS.
The script generates a fresh CA in tmpfs, verifies both certificates,
encrypts them to the cluster recipient and discards the CA private key.
Rotate between builds. Merge both encrypted files together and restart
the BuildKit DaemonSet to load the new certificates. New runner pods
will use the new client certificate.
