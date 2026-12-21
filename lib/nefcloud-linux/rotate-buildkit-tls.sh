#!/usr/bin/env bash
# Run from the repository root. Keep private keys in tmpfs, publish only SOPS.
set -euo pipefail
umask 077
dir=nefcloud/cluster/arc
dns=buildkit.low-tide-buildkit.svc.cluster.local
work=$(mktemp -d /dev/shm/low-tide-buildkit.XXXXXXXX)
trap 'rm -rf "$work"' EXIT

openssl req -new -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
    -subj '/CN=Low Tide BuildKit CA' -days 370 -addext 'basicConstraints=critical,CA:TRUE' \
    -keyout "$work/ca.key" -out "$work/ca.pem"

issue() {
    local role=$1 subject=$2 namespace=$3 path=$4
    local verify=(-purpose "ssl$role")
    printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=%sAuth\n' "$role" > "$work/extensions"
    if [[ "$role" == server ]]; then
        printf 'subjectAltName=DNS:%s\n' "$dns" >> "$work/extensions"
        verify+=(-verify_hostname "$dns")
    fi
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc \
        -subj "/CN=$subject" -keyout "$work/key.pem" -out "$work/request"
    openssl x509 -req -in "$work/request" -CA "$work/ca.pem" -CAkey "$work/ca.key" \
        -days 365 -extfile "$work/extensions" -out "$work/cert.pem"
    openssl verify -CAfile "$work/ca.pem" "${verify[@]}" "$work/cert.pem"
    kubectl create secret generic "buildkit-$role" --namespace="$namespace" --dry-run=client \
        --from-file="$work/ca.pem" --from-file="$work/cert.pem" --from-file="$work/key.pem" -o yaml |
        sops encrypt --filename-override "$path" --input-type yaml --output-type yaml > "$work/$role.yaml"
}

issue server "$dns" low-tide-buildkit "$dir/buildkit/secrets.yaml"
issue client low-tide-runner actions-runners "$dir/low-tide/secrets-buildkit.yaml"
# Stage both before replacing either file. Never overwrite ARC's registration token.
cp "$work/server.yaml" "$dir/buildkit/secrets.yaml"
cp "$work/client.yaml" "$dir/low-tide/secrets-buildkit.yaml"
