#!/usr/bin/env bash
# Removes everything the lab created: the kind cluster "hermes" (and with it
# every namespace, CRD, repository and token), the lab's kubeconfig, the secrets
# generated for the run and the local tools image. Nothing else on the machine
# is touched. Exits non-zero if something is still there.
set -uo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# A kind binary that does not run must not look like a deleted cluster.
ensure_clis || true
if ! grep -q 'kind v' <<< "$(kind version 2>&1)"; then
  echo "kind does not run: $(kind version 2>&1 | head -c 200). Delete the cluster by hand: kind delete cluster --name ${CLUSTER_NAME}" >&2
  exit 1
fi

step "kind cluster ${CLUSTER_NAME}"
for attempt in 1 2 3; do
  kind delete cluster --name "${CLUSTER_NAME}" && break
  note "kind delete failed (attempt ${attempt}); retrying in 10s"
  sleep 10
done
rm -rf "${KUBECONFIG}" "${SECRETS}"
rm -f "${OUT}"/pf.*
docker image rm -f "${TOOLS_IMAGE}" >/dev/null 2>&1 || true
# In GitHub Actions out/ is published as an artifact: leave out the downloads.
[ "${GITHUB_ACTIONS:-}" != true ] || rm -rf "${OUT}/tools-image"

step "leftovers"
# An error of kind or docker is not an answer: it must not read as "nothing left".
# clusters_left: the cluster's name if it is there, "" if not, the error otherwise
clusters_left() {
  local out
  if out="$(kind get clusters 2>&1)"; then grep -x "${CLUSTER_NAME}" <<< "${out}" || true; else printf 'error: %s' "${out}"; fi
}
nodes_left() {
  local out
  if out="$(docker ps -a --filter "label=io.x-k8s.kind.cluster=${CLUSTER_NAME}" -q 2>&1)"; then printf '%s' "${out}"; else printf 'error: %s' "${out}"; fi
}
wait_for 60 "" nodes_left || true
expect_eq "kind cluster ${CLUSTER_NAME} gone" "" "$(clusters_left)"
expect_eq "no node containers left" "" "$(nodes_left)"
expect_eq "no kubeconfig and no secrets left in out/" "" "$(find "${KUBECONFIG}" "${SECRETS}" 2>/dev/null || true)"
expect_eq "no tools image left" "" "$(docker images -q "${TOOLS_IMAGE}" 2>&1)"
finish
