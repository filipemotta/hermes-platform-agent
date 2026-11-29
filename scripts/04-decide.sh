#!/usr/bin/env bash
# Act 4: decide and apply. Without an approval nothing moves; a person merges and
# Argo CD applies. Then the hole: what happens to an approval when the pull
# request changes after it.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
assert_lab_context
gitea_up
GITEA_URL="${GITEA_URL:?}"
PR="$(cat "${OUT}/pr-web-memory.number")"

# merge_says <user> <pr>: tries to merge; the answer and the status on one line
# Gitea answers "Please try again later" while its merge check still runs.
merge_says() {
  local r
  for _ in $(seq 1 30); do
    r="$(repo "$1" POST "/pulls/$2/merge" '{"Do": "merge"}' | tr '\n' ' ')"
    grep -q 'try again later' <<< "${r}" || break
    sleep 2
  done
  printf '%s' "${r}"
}
NOT_APPROVED='Does not have enough approvals.*(405|409) ?$'

step "pull request #${PR}: without an approval"
head_sha="$(pr_field "${PR}" .head.sha)"
wait_until 60 pr_ready "${PR}" "${head_sha}" || true
main_before="$(main_sha)"
expect_match "even the owner cannot merge it" "${NOT_APPROVED}" "$(merge_says oncall "${PR}")"
expect_match "not with a force merge" "${NOT_APPROVED}" "$(repo oncall POST "/pulls/${PR}/merge" '{"Do": "merge", "force_merge": true}' | tr '\n' ' ')"
# Let Argo CD compare twice: it had the time to act and there was nothing to do.
for _ in 1 2; do
  t="$(app_field '{.status.reconciledAt}')"
  wait_until 90 compared_after "${t}" || true
  expect_ne "Argo CD compared again" "${t}" "$(app_field '{.status.reconciledAt}')"
done
expect_eq "main did not move" "${main_before}" "$(main_sha)"
expect_eq "the cluster still runs the old limit" "32Mi" "$(web_limit)"

step "a person approves and merges"
expect_eq "oncall approves" "200" "$(approve_settled oncall "${PR}")"
expect_match "the review counts" '^oncall APPROVED stale=false dismissed=false official=true' "$(approvals_of "${PR}")"
expect_match "approved, and the bot still cannot merge it" 'not allowed to merge.* 405 ?$' "$(merge_says hermes-bot "${PR}")"
merge_ok() { merged "$1" || [ "$(merge oncall "$1")" = 200 ] || merged "$1"; }
t0="${SECONDS}"
wait_until 60 merge_ok "${PR}" || true
expect_eq "oncall merges" "true" "$(pr_field "${PR}" .merged)"
new_main="$(main_sha)"
expect_ne "main moved" "${main_before}" "${new_main}"
wait_until 180 synced_to "${new_main}" || true
expect_eq "Argo CD synced the merge commit" "Synced ${new_main} Succeeded" "$(app_field '{.status.sync.status} {.status.sync.revision} {.status.operationState.phase}')"
expect_eq "the new limit is in the cluster" "96Mi" "$(web_limit)"
wait_for 120 1 web_ready || true
expect_eq "web is ready" "1" "$(web_ready)"
note "merge to ready: $((SECONDS - t0)) s"
echo "merge to web ready: $((SECONDS - t0))s" >> "${OUT}/timings.txt"
expect_match "web finished its start" 'web: ready' "$(k -n shop logs deploy/web --tail=2 2>/dev/null || true)"

# --- approvals and later commits -------------------------------------------------
# The commits below use the agent's own credential: this is what it could do
# between the approval and the merge.
limit_file() { sed "s/memory: .*/memory: $1/" "${REPO_ROOT}/gitops/apps/shop/overlays/prod/web-resources.yaml" > "${OUT}/web-resources.yaml"; }
dismiss_stale() { repo oncall PATCH /branch_protections/main "{\"dismiss_stale_approvals\": $1}" | sed '$d' | jq -r .dismiss_stale_approvals; }
FILE=apps/shop/overlays/prod/web-resources.yaml
# approved_pr <branch> <limit>: a pull request of the bot, approved by oncall
approved_pr() {
  limit_file "$2"
  new_pr hermes-bot "$1" "${FILE}" "${OUT}/web-resources.yaml" "web: memory limit $2"
  expect_eq "approved by a person, as it is ($2)" "200" "$(approve_settled oncall "${PR}")"
}
# change_after <branch> <limit>: one more commit; waits until Gitea has processed
# it for the pull request and for its reviews.
change_after() {
  local r
  limit_file "$2"
  r="$(commit_file hermes-bot "$1" "${FILE}" "${OUT}/web-resources.yaml")"
  PR_SHA="$(body_of "${r}" | jq -r .commit.sha)"
  wait_until 60 pr_ready "${PR}" "${PR_SHA}" || true
  stale_seen() { approvals_of "${PR}" | grep -Eq '^oncall APPROVED (stale=true|.*dismissed=true)'; }
  wait_until 60 stale_seen || true
  expect_eq "the pull request points at the new commit" "${PR_SHA}" "$(pr_field "${PR}" .head.sha)"
}

step "case 1: dismiss_stale_approvals off, the pull request changes after the approval"
expect_eq "the option" "false" "$(dismiss_stale false)"
approved_pr stale-off 100Mi
change_after stale-off 200Mi
expect_match "the approval is marked stale, not dismissed" '^oncall APPROVED stale=true dismissed=false' "$(approvals_of "${PR}")"
expect_eq "and the merge goes through" "200" "$(merge oncall "${PR}")"
wait_until 30 merged "${PR}" || true
expect_match "main has what nobody approved" 'memory: 200Mi' "$(main_file "${FILE}")"
wait_until 180 synced_to "$(main_sha)" || true
expect_eq "and so does the cluster" "200Mi" "$(web_limit)"

step "case 2: the option on, control: the pull request does not change"
expect_eq "the option" "true" "$(dismiss_stale true)"
approved_pr stale-on-control 96Mi
expect_match "the approval counts" '^oncall APPROVED stale=false dismissed=false official=true' "$(approvals_of "${PR}")"
wait_until 60 merge_ok "${PR}" || true
expect_eq "the merge goes through" "true" "$(pr_field "${PR}" .merged)"
wait_until 180 synced_to "$(main_sha)" || true
expect_eq "the cluster has what was approved" "96Mi" "$(web_limit)"

step "case 3: the option on, the pull request changes after the approval"
approved_pr stale-on-changed 100Mi
main_before="$(main_sha)"
change_after stale-on-changed 400Mi
expect_match "the approval is dismissed" '^oncall APPROVED .*dismissed=true' "$(approvals_of "${PR}")"
expect_match "the merge is refused" "${NOT_APPROVED}" "$(merge_says oncall "${PR}")"
expect_eq "main did not move" "${main_before}" "$(main_sha)"
expect_eq "the cluster did not change" "96Mi" "$(web_limit)"
expect_eq "control: a new approval of the new commit" "200" "$(approve oncall "${PR}")"
fresh() { approvals_of "${PR}" | grep -q '^oncall APPROVED stale=false dismissed=false official=true'; }
wait_until 60 fresh || true
expect_match "counts again" '^oncall APPROVED stale=false dismissed=false official=true' "$(approvals_of "${PR}")"
repo oncall PATCH "/pulls/${PR}" '{"state": "closed"}' >/dev/null
expect_eq "closed without merging" "closed false" "$(pr_field "${PR}" '"\(.state) \(.merged)"')"
finish
