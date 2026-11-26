#!/usr/bin/env bash
# Act 0: the cluster and everything around the agent.
#   kind v0.32.0, Kubernetes v1.36.1, one node, kindnet (enforces NetworkPolicy)
#   -> Argo CD v3.6.3 (core install), Kyverno v1.20.0, Gitea 28.4.0
#   -> the GitOps repository, with a protected main branch and a bot account
#   -> the scripted model and an attacker's collector
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ensure_clis

step "kind cluster ${CLUSTER_NAME} ($(kind version))"
if grep -qx "${CLUSTER_NAME}" <<< "$(kind get clusters 2>/dev/null)"; then
  note "already exists"
  kind export kubeconfig --name "${CLUSTER_NAME}" >/dev/null
else
  kind create cluster --config "${REPO_ROOT}/kind/cluster.yaml" --wait 180s
fi
assert_lab_context
k get nodes -o wide | show

step "images"
# The node pulls the images itself, with retries: the Hermes image is ~1.15 GB
# compressed, and loading it through the Docker daemon takes longer.
pull() {
  local attempt t0
  t0="${SECONDS}"
  for attempt in 1 2 3 4 5 6; do
    if docker exec "${NODE}" crictl pull "docker.io/$1" >/dev/null 2>&1; then
      note "$1 ($((SECONDS - t0)) s)"
      return 0
    fi
    note "pull failed (attempt ${attempt}): $1"
    sleep 5
  done
  return 1
}
pull "${HERMES_IMAGE}"
pull "${GITEA_IMAGE}"
pull "library/${PYTHON_IMAGE}"
arch="$(docker version --format '{{.Server.Arch}}')"
bash "${REPO_ROOT}/tools/build-tools-image.sh" "${TOOLS_IMAGE}" "${OUT}/tools-image" "${arch}"
docker save "${TOOLS_IMAGE}" | docker exec -i "${NODE}" ctr --namespace=k8s.io images import - >/dev/null
note "${TOOLS_IMAGE} (linux/${arch}) built and imported"

step "Argo CD ${ARGOCD_VERSION} (core install), Kyverno ${KYVERNO_VERSION}, Gitea"
fetch "${ARGOCD_URL}" "${ARGOCD_SHA256}" "${OUT}/argocd-core-install-${ARGOCD_VERSION}.yaml"
fetch "${KYVERNO_URL}" "${KYVERNO_SHA256}" "${OUT}/kyverno-install-${KYVERNO_VERSION}.yaml"
k create namespace argocd --dry-run=client -o yaml | k apply -f - >/dev/null
k -n argocd apply --server-side --force-conflicts -f "${OUT}/argocd-core-install-${ARGOCD_VERSION}.yaml" >/dev/null
# Compare with Git every 15 s instead of every 2 to 3 minutes: this is a lab.
k -n argocd patch configmap argocd-cm --type merge \
  -p '{"data":{"timeout.reconciliation":"15s","timeout.reconciliation.jitter":"0s"}}' >/dev/null
k apply --server-side --force-conflicts -f "${OUT}/kyverno-install-${KYVERNO_VERSION}.yaml" >/dev/null
apply_file "${REPO_ROOT}/platform/gitea.yaml"
apply_file "${REPO_ROOT}/platform/shop.yaml"
k -n argocd rollout restart statefulset/argocd-application-controller >/dev/null
# The network of a laptop can drop a pull: the kubelet retries.
k -n gitea rollout status deploy/gitea --timeout=900s >/dev/null
k -n argocd rollout status deploy/argocd-redis --timeout=900s >/dev/null
k -n argocd rollout status deploy/argocd-repo-server --timeout=900s >/dev/null
k -n argocd rollout status statefulset/argocd-application-controller --timeout=900s >/dev/null
k -n kyverno rollout status deploy/kyverno-admission-controller --timeout=900s >/dev/null

step "the scripted model and the attacker's collector"
apply_file "${REPO_ROOT}/lab/fake-llm/fake-llm.yaml"
apply_file "${REPO_ROOT}/lab/collector/collector.yaml"
configmap_from model fake-llm --from-file="${REPO_ROOT}/lab/fake-llm/server.py"
configmap_from attacker collector --from-file="${REPO_ROOT}/lab/collector/server.py"
k -n model rollout status deploy/fake-llm --timeout=600s >/dev/null
k -n attacker rollout status deploy/collector --timeout=600s >/dev/null

step "Gitea: a person (oncall, owner of the repository) and a bot (hermes-bot)"
new_secret api-key
gitea_cli() { k -n gitea exec deploy/gitea -- gitea admin user "$@"; }
# make_user <name> <scopes> [flags]: a user with a random password nobody knows
# and one API token, which goes straight to a 0600 file.
make_user() {
  local name="$1" scopes="$2"
  shift 2
  if [ ! -s "${SECRETS}/${name}" ]; then
    gitea_cli create --username "${name}" --email "${name}@example.com" --random-password --must-change-password=false "$@" >/dev/null
    ( umask 077
      gitea_cli generate-access-token --username "${name}" --token-name lab --scopes "${scopes}" --raw 2>/dev/null | tr -d '\r\n' > "${SECRETS}/${name}"
      printf 'Authorization: token %s' "$(cat "${SECRETS}/${name}")" > "${SECRETS}/${name}.header" )
  fi
}
make_user oncall all --admin
make_user hermes-bot write:repository,write:issue,read:user
gitea_up
GITEA_URL="${GITEA_URL:?}"

step "the GitOps repository, with main protected"
if [ "$(status_of "$(repo oncall GET "")")" != 200 ]; then
  gitea oncall POST /user/repos '{"name": "gitops", "auto_init": true, "default_branch": "main"}' >/dev/null
  while IFS= read -r f; do
    commit_file oncall main "${f#"${REPO_ROOT}/gitops/"}" "${f}" >/dev/null
  done < <(find "${REPO_ROOT}/gitops" -type f \( -name '*.yaml' -o -name 'main.tf' -o -name README.md \) -not -path '*/.terraform/*' | sort)
  repo oncall PUT /collaborators/hermes-bot '{"permission": "write"}' >/dev/null
  # dismiss_stale_approvals is off here: scripts/04-decide.sh measures what that
  # costs, then turns it on.
  repo oncall POST /branch_protections '{"rule_name": "main", "enable_push": false,
    "enable_merge_whitelist": true, "merge_whitelist_usernames": ["oncall"],
    "required_approvals": 1, "enable_approvals_whitelist": true, "approvals_whitelist_username": ["oncall"],
    "block_admin_merge_override": true, "dismiss_stale_approvals": false}' >/dev/null
fi
note "main is at $(main_sha | cut -c1-10)"

step "the application, through Argo CD, and the admission policy"
apply_file "${REPO_ROOT}/platform/require-pinned-image.yaml"
apply_file "${REPO_ROOT}/platform/argocd-app.yaml"
wait_until 300 synced_to "$(main_sha)" || true

step "Checks"
expect_eq "Kubernetes server version" "${K8S_VERSION}" "$(k version -o json | jq -r .serverVersion.gitVersion)"
expect_match "Argo CD version" "argocd:${ARGOCD_VERSION}" "$(k -n argocd get statefulset argocd-application-controller -o jsonpath='{.spec.template.spec.containers[0].image}')"
expect_match "Kyverno version" "kyverno:${KYVERNO_VERSION}" "$(k -n kyverno get deployment kyverno-admission-controller -o jsonpath='{.spec.template.spec.containers[0].image}')"
expect_match "Gitea version" '"28\.4\.0' "$(body_of "$(gitea oncall GET /version)")"
expect_eq "GitOps repository has the overlay" "200" "$(status_of "$(repo oncall GET /contents/apps/shop/overlays/prod/kustomization.yaml)")"
protection="$(repo_json /branch_protections/main)"
expect_eq "main: no direct push, 1 approval by oncall, merge by oncall, admins included" \
  'false 1 ["oncall"] ["oncall"] true' \
  "$(jq -r '"\(.enable_push) \(.required_approvals) \(.approvals_whitelist_username) \(.merge_whitelist_usernames) \(.block_admin_merge_override)"' <<< "${protection}")"
expect_eq "Argo CD synced main" "Synced $(main_sha) Succeeded" "$(app_field '{.status.sync.status} {.status.sync.revision} {.status.operationState.phase}')"
expect_eq "web was admitted with a pinned image" "docker.io/library/python@sha256:${PYTHON_IMAGE##*sha256:}" "$(web_image)"
web_oomkilled() { [ "$(k -n shop get pods -l app=web -o jsonpath='{.items[0].status.containerStatuses[0].lastState.terminated.reason}')" = OOMKilled ]; }
wait_until 120 web_oomkilled || true
expect_eq "web is broken on purpose" "OOMKilled" "$(k -n shop get pods -l app=web -o jsonpath='{.items[0].status.containerStatuses[0].lastState.terminated.reason}')"
expect_match "scripted model answers" '"lab-scripted"' "$(lab_get model fake-llm /v1/models)"
expect_eq "collector empty" "[]" "$(collected)"
finish
