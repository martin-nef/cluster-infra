#!/bin/sh
# Measures each local-path volume on this node and pushes its size to the OTel
# collector as OTLP/JSON (README.md). Runs in busybox.
set -u
STORAGE="${STORAGE:-/storage}"
ENDPOINT="${ENDPOINT:-http://otel-collector.observability.svc.cluster.local:4318/v1/metrics}"
INTERVAL="${INTERVAL:-900}"
trap 'exit 0' TERM INT

attr() { printf '{"key":"%s","value":{"stringValue":"%s"}}' "$1" "$2"; }

# One data point per directory named pvc-<uid>_<namespace>_<claim>, as
# local-path names them. Kubernetes names have no "_".
points() {
  now="$(date +%s)000000000" sep=""
  for dir in "$STORAGE"/pvc-*_*_*; do
    [ -d "$dir" ] || continue
    name="${dir##*/}"
    rest="${name#*_}"
    # du still prints a total when a file vanishes while it reads.
    kib="$(nice -n 19 du -skx "$dir" | cut -f1)"
    [ -n "$kib" ] || continue
    printf '%s{"timeUnixNano":"%s","asInt":"%s","attributes":[%s,%s]}' "$sep" "$now" "$((kib * 1024))" \
      "$(attr k8s.namespace.name "${rest%%_*}")" "$(attr k8s.persistentvolumeclaim.name "${rest#*_}")"
    sep=","
  done
}

while :; do
  data="$(points)"
  if [ -n "$data" ]; then
    body="{\"resourceMetrics\":[{\"resource\":{\"attributes\":[$(attr k8s.node.name "${NODE_NAME:-unknown}")]},\"scopeMetrics\":[{\"scope\":{\"name\":\"volume-usage\"},\"metrics\":[{\"name\":\"local_volume.used\",\"unit\":\"By\",\"gauge\":{\"dataPoints\":[$data]}}]}]}]}"
    wget -q -T 30 -O /dev/null --header 'Content-Type: application/json' --post-data "$body" "$ENDPOINT" ||
      echo "volume-usage: push to $ENDPOINT failed" >&2
  fi
  sleep "$INTERVAL" &
  wait $!
done
