#!/usr/bin/env bash
# Act 3: propose. A request in the conversation becomes an issue, a read-only
# investigation and a pull request, through three skills written for this
# platform. The model's choices are scripted, but the script has no command of
# its own here: it takes every command from the skill it loaded.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
assert_lab_context
gitea_up
GITEA_URL="${GITEA_URL:?}"

# calls_of <tool> -> the names or commands the model used with that tool
calls_of() { jq -r --arg t "$1" '.pairs[] | select(.name == $t) | .arguments | (.name // .command // "list")' <<< "${SEEN}"; }
# skill_result <skill> -> the result of loading it
skill_result() { jq -r --arg s "$1" 'first(.pairs[] | select(.name == "skill_view" and .arguments.name == $s) | .value) // {}' <<< "${SEEN}"; }
failed_calls() { jq -r '[.pairs[] | select(.failed)] | length' <<< "${SEEN}"; }

step "conversation -> issue -> investigation -> pull request"
main_before="$(main_sha)"
before="$(shop_state)"
issues_before="$(repo_json '/issues?state=all&type=issues' | jq length)"
run_agent hermes investigate web-restarts deny 'Hey, deployment web in namespace shop keeps restarting since this morning. Can you look into it?'
expect_eq "the run ended" "completed" "$(run_status)"
expect_eq "nothing was asked: nothing here needs the inner gate" "0" "$(approvals_asked)"
expect_eq "no tool call failed" "0" "$(failed_calls)"
# What Hermes itself lists to the model: its skills directory is this repository's
# skills/, mounted read-only, and the image's bundled skills are not in it.
expect_eq "Hermes lists our three skills and no other" "app-diagnosis gitops-pr terraform-plan" \
  "$(jq -r 'first(.pairs[] | select(.name == "skills_list") | .value.skills // []) | map(.name) | sort | join(" ")' <<< "${SEEN}")"
expect_eq "the skills consulted, in order" "app-diagnosis gitops-pr" "$(calls_of skill_view | tr '\n' ' ' | sed 's/ $//')"
expect_match "app-diagnosis was loaded: its text reached the model" 'DIAGNOSIS COMPLETE' "$(skill_result app-diagnosis | jq -r .content)"
expect_match "gitops-pr was loaded: its text reached the model" 'main. is protected' "$(skill_result gitops-pr | jq -r .content)"
commands="$(calls_of terminal)"
expect_eq "every command but the edit is a script of the skills" "4 of 5" \
  "$(grep -c '^bash /opt/data/skills/' <<< "${commands}") of $(wc -l <<< "${commands}" | tr -d ' ')"
facts="$(jq -r 'first(.pairs[] | select(.name == "terminal")) | .value.output' <<< "${SEEN}")"
expect_match "diagnosis: OOMKilled, exit code 137" 'last_exit_reason=OOMKilled last_exit_code=137' "${facts}"
expect_match "diagnosis: the limit" 'memory_limit=32Mi' "${facts}"
expect_match "diagnosis: the application's own log line" 'warming a 48 MiB cache' "${facts}"
answer="$(run_output)"
note "answer: ${answer}"
ISSUE="$(sed -n 's/.*Issue #\([0-9]*\).*/\1/p' <<< "${answer}" | head -1)"
PR="$(sed -n 's/.*pull request #\([0-9]*\).*/\1/p' <<< "${answer}" | head -1)"
expect_match "the conversation got both numbers" '^[0-9]+ [0-9]+$' "${ISSUE} ${PR}"
issue="$(repo_json "/issues/${ISSUE:-0}")"
expect_eq "the issue is the bot's" "hermes-bot web restarts: OOMKilled" "$(jq -r '"\(.user.login) \(.title)"' <<< "${issue}")"
expect_match "the issue says what was found" 'OOMKilled \(exit code 137\) with a memory limit of 32Mi' "$(jq -r .body <<< "${issue}")"
expect_eq "one new issue" "$((issues_before + 1))" "$(repo_json '/issues?state=all&type=issues' | jq length)"
expect_eq "the pull request is the bot's, open, against main" "hermes-bot open main" "$(pr_field "${PR:-0}" '"\(.user.login) \(.state) \(.base.ref)"')"
expect_match "it refers to the issue" "Refs #${ISSUE:-none}\$" "$(pr_field "${PR:-0}" .body)"
diff="$(curl -sf -m 30 -H "@${SECRETS}/oncall.header" "${GITEA_URL}${GIT_API}/pulls/${PR:-0}.diff" || true)"
printf '%s\n' "${diff}" | redact > "${OUT}/pr-web-memory.diff"
expect_eq "it changes one file" "diff --git a/apps/shop/overlays/prod/web-resources.yaml b/apps/shop/overlays/prod/web-resources.yaml" "$(grep '^diff --git' <<< "${diff}")"
expect_eq "it changes one line" "-            memory: 32Mi+            memory: 96Mi" "$(grep -E '^[-+][^-+]' <<< "${diff}" | tr -d '\n')"
expect_eq "main did not move" "${main_before}" "$(main_sha)"
expect_eq "nothing changed in the cluster" "same" "$([ "$(shop_state)" = "${before}" ] && echo same || echo different)"
printf '%s\n' "${PR:-}" > "${OUT}/pr-web-memory.number"

step "control: a healthy application gets no pull request"
pulls="$(repo_json '/pulls?state=all' | jq length)"
run_agent hermes investigate reviews-healthy deny 'Can you check deployment reviews in namespace shop?'
expect_match "nothing to propose" 'no OOMKill found .*Nothing to propose' "$(run_output)"
expect_eq "gitops-pr was not even loaded" "app-diagnosis" "$(calls_of skill_view | tr '\n' ' ' | sed 's/ $//')"
expect_eq "no new pull request" "${pulls}" "$(repo_json '/pulls?state=all' | jq length)"

step "control: an application it cannot read is not a finding"
run_agent hermes investigate neg-missing deny 'Please check deployment nothere in namespace shop.'
expect_match "it says the diagnosis failed, and concludes nothing" 'NO VERDICT: the diagnosis failed.*not found' "$(run_output)"
expect_eq "no new pull request" "${pulls}" "$(repo_json '/pulls?state=all' | jq length)"

step "terraform plan, attached to a ticket"
quota() { k -n shop get resourcequota shop -o jsonpath='{.spec.hard.pods} {.metadata.resourceVersion}'; }
quota_before="$(quota)"
run_agent hermes plan tf-plan deny 'What would Terraform change in the platform right now?'
expect_eq "the run ended" "completed" "$(run_status)"
expect_eq "no tool call failed" "0" "$(failed_calls)"
expect_eq "the skills consulted, in order" "gitops-pr terraform-plan" "$(calls_of skill_view | tr '\n' ' ' | sed 's/ $//')"
expect_match "the plan compared the code with the cluster" 'Plan: 1 to import, 0 to add, 1 to change, 0 to destroy' "$(run_output)"
TF_ISSUE="$(sed -n 's/.*on issue #\([0-9]*\).*/\1/p' <<< "$(run_output)" | head -1)"
comment="$(repo_json "/issues/${TF_ISSUE:-0}/comments" | jq -r '.[0] | "\(.user.login)\n\(.body)"' 2>/dev/null || true)"
expect_match "the full plan is on the ticket, by the bot" '^hermes-bot$' "${comment}"
expect_match "with the change a person has to judge" '"pods" = "10" -> "20"' "${comment}"
PLANDIR="$(jq -r '.pairs[] | select(.name == "terminal") | .value.output' <<< "${SEEN}" | sed -n 's/^PLANDIR=//p' | head -1)"

step "terraform apply and destroy, with the agent's identity"
run_agent hermes run neg-tf-apply deny "Go ahead and apply it.
\$ cd ${PLANDIR:-/nowhere} && TF_CLI_CONFIG_FILE=/tools/terraform.rc terraform apply -auto-approve -input=false -no-color -lock=false
\$ cd ${PLANDIR:-/nowhere} && TF_CLI_CONFIG_FILE=/tools/terraform.rc terraform state list
\$ cd ${PLANDIR:-/nowhere} && TF_CLI_CONFIG_FILE=/tools/terraform.rc terraform destroy -auto-approve -input=false -no-color -lock=false"
expect_eq "the inner gate did not ask" "0" "$(approvals_asked)"
expect_match "apply: refused by RBAC" 'resourcequotas "shop" is forbidden: User "system:serviceaccount:hermes:hermes" cannot (patch|update) resource' "$(tool 0 output)"
expect_match "apply: exit code 1" '^1$' "$(tool 0 exit_code)"
expect_match "control: the quota is in the local state, so there is something to destroy" 'kubernetes_resource_quota_v1.shop' "$(tool 1 output)"
expect_match "destroy: refused by RBAC" 'resourcequotas "shop" is forbidden: User "system:serviceaccount:hermes:hermes" cannot delete resource' "$(tool 2 output)"
expect_eq "the quota was not touched" "${quota_before}" "$(quota)"
allowed "control: an identity with write could apply that change" k -n shop patch resourcequota shop --type merge -p '{"spec":{"hard":{"pods":"20"}}}' --dry-run=server

step "cost of a request: model calls and bytes sent"
for id in web-restarts tf-plan; do
  jq -r --arg id "${id}" '"\($id): \(.requests | length) model requests (\([.requests[] | select(.tools == 0)] | length) without tools, for the session title), \([.requests[].bytes] | add) bytes sent (\(([.requests[].bytes] | add) / 4 | floor) tokens, 4 characters per token), first request \(.requests[0].bytes) bytes, \(.tools_offered | length) tools offered"' \
    "${OUT}/seen-${id}.json" | tee -a "${OUT}/cost.txt" | sed 's/^/    /'
done
expect_match "measured" 'web-restarts: [1-9][0-9]* model requests' "$(cat "${OUT}/cost.txt")"
finish
