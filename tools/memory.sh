#!/usr/bin/env bash
# Memory of the node container and of every container in the lab's namespaces.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib.sh"
docker stats --no-stream --format 'node {{.MemUsage}}' "${NODE}"
docker exec "${NODE}" crictl stats -o json | jq -r '.stats[]
  | [((.memory.workingSetBytes.value // "0") | tonumber / 1048576 | floor), .attributes.labels["io.kubernetes.pod.namespace"], .attributes.labels["io.kubernetes.pod.name"], .attributes.metadata.name]
  | select(.[1] != "kube-system" and .[1] != "local-path-storage") | "\(.[0]) MiB \(.[1])/\(.[2])/\(.[3])"' | sort -rn
