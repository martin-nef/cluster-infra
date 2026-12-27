# nefcloud-linux

The base runner contains GitHub's Actions runner, Git, the GitHub CLI,
curl, jq, zip, unzip, zstd, and gcc with the C library headers (Go's
race detector needs them). Projects can extend it in their own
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

The runner pods themselves have no Docker daemon or host socket. A
workflow that needs Docker must use a separate builder.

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
