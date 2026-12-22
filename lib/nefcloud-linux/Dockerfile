FROM ghcr.io/actions/actions-runner:2.339.1@sha256:c42d2486c3e48af611257202bf1616cceaa916d5b56d5a1c84a5a138d206e84f
LABEL org.opencontainers.image.source=https://github.com/martin-nef/cluster-infra

USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl gcc gh git jq libc6-dev unzip zip zstd \
    && rm -rf /var/lib/apt/lists/*
USER runner
# gcc and libc6-dev: Go's race detector (go test -race) needs cgo.
RUN test -x /home/runner/run.sh && test -w /home/runner \
    && gh --version && git --version && jq --version && curl --version \
    && echo 'int main(void){return 0;}' | gcc -x c -o /tmp/cc-test - && /tmp/cc-test && rm /tmp/cc-test \
    && zip -v >/dev/null && unzip -v >/dev/null
