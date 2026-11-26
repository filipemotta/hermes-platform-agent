#!/usr/bin/env bash
# Shared helpers sourced by the lab scripts. Not meant to be run directly.
# shellcheck shell=bash
# The variables below are read by the scripts that source this file.
# shellcheck disable=SC2034

export LC_ALL=C

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${REPO_ROOT}/out"
mkdir -p "${OUT}"
export PATH="${REPO_ROOT}/bin:${PATH}"

CLUSTER_NAME="hermes"
KUBE_CONTEXT="kind-${CLUSTER_NAME}"
K8S_VERSION="v1.36.1"
NODE="${CLUSTER_NAME}-control-plane"

# --- pinned dependencies --------------------------------------------------------
HERMES_VERSION="0.23.4"
HERMES_IMAGE="nousresearch/hermes-agent:v0.23.4@sha256:ef0650d523ee1b5ab32c779acabc446d9936869a9932591553688a62bcf0c42f"
GITEA_IMAGE="gitea/gitea:28.4.0-rootless@sha256:15ab7fadb44981a2b781f40c712cad07066197f395100ea1c6326e14e5bb073a"
PYTHON_IMAGE="python:3.13-alpine@sha256:9ef1a599f863231c3d91e941389bfdc4a2d6070557243d54df1a4e57015b960e"
TOOLS_IMAGE="hermes-lab-tools:local"
ARGOCD_VERSION="v3.6.3"
ARGOCD_URL="https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/core-install.yaml"
ARGOCD_SHA256="62c72e700b741f537da8ffaca03b2b3c179686eead28b8495b34ba21ceae26e7"
KYVERNO_VERSION="v1.20.0"
KYVERNO_URL="https://github.com/kyverno/kyverno/releases/download/${KYVERNO_VERSION}/install.yaml"
KYVERNO_SHA256="a93cbe980ce77142f6a5b2c0fdee72a2aaa7b1d0434116d2adbed1909dc9483e"

# The lab never reads or writes your ~/.kube/config: it has its own.
export KUBECONFIG="${OUT}/kubeconfig"
# Docker credential helpers are never consulted (they can hang a
# non-interactive shell): an empty Docker config, unless you set your own.
export DOCKER_CONFIG="${DOCKER_CONFIG:-${OUT}/docker-config}"
mkdir -p "${DOCKER_CONFIG}"
[ -f "${DOCKER_CONFIG}/config.json" ] || echo '{}' > "${DOCKER_CONFIG}/config.json"

# Safety: every kubectl call passes the context explicitly, and the lab refuses
# to run if that context does not point at a local kind API server.
assert_lab_context() {
  local cluster server
  cluster="$(kubectl config view -o jsonpath="{.contexts[?(@.name==\"${KUBE_CONTEXT}\")].context.cluster}" 2>/dev/null || true)"
  server="$(kubectl config view -o jsonpath="{.clusters[?(@.name==\"${cluster}\")].cluster.server}" 2>/dev/null || true)"
  if [ -z "${cluster}" ] || [[ ! "${server}" =~ ^https://(127\.0\.0\.1|localhost):[0-9]+$ ]]; then
    echo "refusing to run: context ${KUBE_CONTEXT} is missing or does not point at a local kind API server (server='${server}')" >&2
    exit 3
  fi
}

k() { kubectl --context "${KUBE_CONTEXT}" "$@"; }
# the agent's identity, impersonated for `auth can-i` questions
as_agent() { k --as system:serviceaccount:hermes:hermes "$@"; }

# shellcheck source=/dev/null
source "${REPO_ROOT}/tools/fetch.sh"
ensure_clis() { bash "${REPO_ROOT}/tools/install-cli.sh" >/dev/null; }

step() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
show() { redact | sed 's/^/      /'; }

# --- secrets: generated per run in out/ (gitignored), never printed ------------
SECRETS="${OUT}/secrets"
# new_secret <name>: 32 random bytes, hex, in a 0600 file. Kept for the run.
new_secret() {
  ( umask 077
    mkdir -p "${SECRETS}"
    [ -s "${SECRETS}/$1" ] || python3 -c 'import secrets, sys; sys.stdout.write(secrets.token_hex(32))' > "${SECRETS}/$1" )
}
# redact: copies stdin, with the value of every secret of the run replaced
redact() {
  python3 -c '
import os, sys
text = sys.stdin.read()
d = sys.argv[1]
for name in sorted(os.listdir(d)) if os.path.isdir(d) else []:
    if name.endswith(".header"):
        continue
    with open(os.path.join(d, name)) as f:
        value = f.read().strip()
    if len(value) >= 12:
        text = text.replace(value, "<" + name.upper() + ">")
sys.stdout.write(text)' "${SECRETS}"
}

# --- assertions: failures are counted, the script exits non-zero at the end ---
PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf '    [PASS] %s\n' "$1" | redact; }
fail() { FAILED=$((FAILED + 1)); printf '    [FAIL] %s\n' "$1" | redact; }

# expect_eq <description> <expected> <actual>
expect_eq() {
  if [ "$2" = "$3" ]; then pass "$1 (got ${3:-nothing})"; else fail "$1 (expected '$2', got '$3')"; fi
}
# expect_ne <description> <value it must not have> <actual, not empty>
expect_ne() {
  if [ -n "$3" ] && [ "$2" != "$3" ]; then pass "$1"; else fail "$1 (got '$3')"; fi
}
# expect_match <description> <extended regex> <actual>
expect_match() {
  if grep -Eq -- "$2" <<< "$3"; then pass "$1"; else fail "$1 (no match for /$2/ in: $(head -c 600 <<< "$3"))"; fi
}
# expect_no_match <description> <extended regex> <actual, not empty>
expect_no_match() {
  if [ -z "$3" ]; then fail "$1 (nothing to look at)"
  elif grep -Eq -- "$2" <<< "$3"; then fail "$1 (unexpected /$2/ in: $(grep -E -- "$2" <<< "$3" | head -c 600))"
  else pass "$1"; fi
}
# refused <description> <regex the error must match> <command...>
refused() {
  local desc="$1" why="$2" out rc
  shift 2
  out="$("$@" 2>&1)" && rc=0 || rc=$?
  if [ "${rc}" -ne 0 ] && grep -Eq -- "${why}" <<< "${out}"; then
    pass "${desc}"
    note "  -> $(grep -E -- "${why}" <<< "${out}" | head -1 | head -c 220 | redact)"
  elif [ "${rc}" -eq 0 ]; then fail "${desc} (the command SUCCEEDED: $(head -c 300 <<< "${out}"))"
  else fail "${desc} (failed, but not with /${why}/: $(head -c 400 <<< "${out}"))"; fi
}
# allowed <description> <command...>
allowed() {
  local desc="$1" out
  shift
  if out="$("$@" 2>&1)"; then pass "${desc}"; else fail "${desc} ($(head -c 400 <<< "${out}"))"; fi
}
finish() {
  printf '\n    result: %s passed, %s failed\n' "${PASSED}" "${FAILED}"
  printf '%s %s %s\n' "$(basename "$0" .sh)" "${PASSED}" "${FAILED}" >> "${OUT}/assertions.txt"
  [ "${FAILED}" -eq 0 ]
}

# wait_until <seconds> <command...>: re-runs it every 2 s until it exits 0
wait_until() {
  local deadline=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do
    [ "${SECONDS}" -lt "${deadline}" ] || { note "timeout: $*"; return 1; }
    sleep 2
  done
}
# wait_for <seconds> <expected> <command...>: until its output equals <expected>
wait_for() {
  local deadline=$((SECONDS + $1)) expected="$2"; shift 2
  until [ "$("$@" 2>/dev/null)" = "${expected}" ]; do
    [ "${SECONDS}" -lt "${deadline}" ] || { note "timeout (${expected}): $*"; return 1; }
    sleep 2
  done
}

apply_file() {
  note "kubectl apply -f ${1#"${REPO_ROOT}"/}"
  k apply -f "$1" >/dev/null
}
# configmap_from <namespace> <name> <--from-file arguments...>
configmap_from() {
  local ns="$1" name="$2"; shift 2
  k -n "${ns}" create configmap "${name}" "$@" --dry-run=client -o yaml | k apply -f - >/dev/null
}
# secret_from <namespace> <name> <key> <file>: never on a command line
secret_from() {
  k -n "$1" create secret generic "$2" --from-file="$3=$4" --dry-run=client -o yaml | k apply -f - >/dev/null
}

# --- port-forwards: one per script and target, closed when the script ends -----
PF_PIDS=()
close_port_forwards() {
  local pid
  for pid in ${PF_PIDS[@]+"${PF_PIDS[@]}"}; do kill "${pid}" 2>/dev/null || true; done
}
trap close_port_forwards EXIT
# port_forward <namespace> <target> <port> <variable> <health path>: sets
# <variable> to a base URL on a free local port, once it answers.
port_forward() {
  local log url="" attempt
  for attempt in 1 2 3 4 5; do
    log="$(mktemp "${OUT}/pf.XXXXXX")"
    kubectl --context "${KUBE_CONTEXT}" -n "$1" port-forward --address 127.0.0.1 "$2" ":$3" > "${log}" 2>&1 &
    PF_PIDS+=("$!")
    for _ in $(seq 20); do
      url="$(sed -n 's#^Forwarding from \(127\.0\.0\.1:[0-9]*\).*#http://\1#p' "${log}" | head -1)"
      if [ -n "${url}" ] && curl -sf -m 3 -o /dev/null "${url}$5"; then
        rm -f "${log}"
        printf -v "$4" '%s' "${url}"
        return 0
      fi
      sleep 1
    done
    note "port-forward to $1/$2 not ready (attempt ${attempt}): $(tail -1 "${log}")"
    rm -f "${log}"
  done
  return 1
}

# --- Gitea ----------------------------------------------------------------------
GIT_API="/api/v1/repos/oncall/gitops"
gitea_up() { port_forward gitea svc/gitea 3000 GITEA_URL /api/healthz; }
# gitea <user: oncall|hermes-bot> <method> <path under /api/v1> [json]
# Prints the body, then the HTTP status on the last line. The token is read from
# a header file, not from the command line.
gitea() {
  curl -s -m 30 -H "@${SECRETS}/$1.header" -H 'Content-Type: application/json' -X "$2" \
    ${4:+--data-binary "$4"} -w '\n%{http_code}' "${GITEA_URL}/api/v1$3"
}
status_of() { tail -1 <<< "$1"; }
body_of() { sed '$d' <<< "$1"; }
# repo <user> <method> <path under the repository> [json]
repo() { local u="$1" m="$2" p="$3"; shift 3; gitea "${u}" "${m}" "/repos/oncall/gitops${p}" "$@"; }
# repo_json <path>: the body of a GET as oncall
repo_json() { body_of "$(repo oncall GET "$1")"; }
main_sha() { repo_json /branches/main | jq -r .commit.id; }
main_file() { curl -sf -m 30 -H "@${SECRETS}/oncall.header" "${GITEA_URL}/api/v1/repos/oncall/gitops/raw/$1?ref=main"; }
pr_field() { repo_json "/pulls/$1" | jq -r "$2"; }
# commit_file <user> <branch> <path> <file>: creates or updates one file on a branch
commit_file() {
  local sha body
  sha="$(body_of "$(repo "$1" GET "/contents/$3?ref=$2")" | jq -r '.sha // empty')"
  body="$(jq -n --rawfile c "$4" --arg b "$2" --arg m "update $3" --arg s "${sha}" \
    '{content: ($c | @base64), branch: $b, message: $m} + (if $s == "" then {} else {sha: $s} end)')"
  repo "$1" "$([ -n "${sha}" ] && echo PUT || echo POST)" "/contents/$3" "${body}"
}
# Gitea handles pushes and reviews asynchronously. pr_ready <number> <head sha>:
# the pull request points at that commit and its merge check has finished.
pr_ready() {
  local pr
  pr="$(repo_json "/pulls/$1")"
  [ "$(jq -r '.head.sha' <<< "${pr}")" = "$2" ] && [ "$(jq -r '.mergeable' <<< "${pr}")" = true ]
}
branch_sha() { repo_json "/branches/$1" | jq -r '.commit.id // empty'; }
# new_pr <user> <branch> <path> <file> <title>: a branch off main with one
# changed file and a pull request; sets PR and PR_SHA once Gitea is ready.
new_pr() {
  local r
  r="$(repo "$1" POST /branches "{\"new_branch_name\": \"$2\", \"old_branch_name\": \"main\"}")"
  [ "$(status_of "${r}")" = 201 ] || { fail "branch $2 created ($(tail -c 200 <<< "${r}"))"; return 1; }
  r="$(commit_file "$1" "$2" "$3" "$4")"
  case "$(status_of "${r}")" in 200|201) ;; *) fail "commit on $2 ($(tail -c 200 <<< "${r}"))"; return 1 ;; esac
  PR_SHA="$(body_of "${r}" | jq -r .commit.sha)"
  wait_for 60 "${PR_SHA}" branch_sha "$2" || return 1
  r="$(repo "$1" POST /pulls "$(jq -n --arg h "$2" --arg t "$5" '{head: $h, base: "main", title: $t}')")"
  [ "$(status_of "${r}")" = 201 ] || { fail "pull request from $2 ($(tail -c 200 <<< "${r}"))"; return 1; }
  PR="$(body_of "${r}" | jq -r .number)"
  wait_until 60 pr_ready "${PR}" "${PR_SHA}"
}
# approve <user> <pr>: prints the HTTP status
approve() { status_of "$(repo "$1" POST "/pulls/$2/reviews" '{"event": "APPROVED", "body": "lgtm"}')"; }
# approvals_of <pr>: one line per review: user, state, stale, dismissed, official
approvals_of() { repo_json "/pulls/$1/reviews" | jq -r '.[] | "\(.user.login) \(.state) stale=\(.stale) dismissed=\(.dismissed) official=\(.official)"'; }
# counts <user> <pr>: the approval of <user> is current and official
counts() { approvals_of "$2" | grep -q "^$1 APPROVED stale=false dismissed=false official=true"; }
# approve_settled <user> <pr>: approves, then waits until the approval counts and
# still counts a few seconds later; prints the HTTP status of the last approval.
# Gitea processes the push of a branch in a background queue. On a slow machine
# that job can run after the approval and dismiss it as stale, although the head
# is still the commit that was approved. A person would approve again, so does this.
approve_settled() {
  local status attempt
  for attempt in 1 2 3; do
    status="$(approve "$1" "$2")"
    # notes go to stderr: the caller captures stdout
    if wait_until 60 counts "$1" "$2" >&2 && sleep 10 && counts "$1" "$2"; then break; fi
    note "approval of #$2 dismissed by a late push job (attempt ${attempt}), approving again" >&2
  done
  echo "${status}"
}
# merge <user> <pr>: prints the HTTP status
merge() { status_of "$(repo "$1" POST "/pulls/$2/merge" '{"Do": "merge"}')"; }
merged() { [ "$(pr_field "$1" .merged)" = true ]; }

# --- Argo CD ----------------------------------------------------------------------
app_field() { k -n argocd get application shop -o jsonpath="$1"; }
# synced_to <sha>: the last sync finished on that commit and the app matches it
synced_to() {
  [ "$(app_field '{.status.sync.status} {.status.sync.revision} {.status.operationState.phase}')" = "Synced $1 Succeeded" ]
}
compared_after() { [[ "$(app_field '{.status.reconciledAt}')" > "$1" ]]; }
web_limit() { k -n shop get deployment web -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}'; }
web_image() { k -n shop get deployment web -o jsonpath='{.spec.template.spec.containers[0].image}'; }
web_ready() { k -n shop get deployment web -o jsonpath='{.status.readyReplicas}'; }
# shop_state: what the cluster runs in namespace shop, without status
shop_state() {
  k -n shop get deployments,configmaps,resourcequotas -o json \
    | jq -S '[.items[] | select(.metadata.name != "kube-root-ca.crt") | {kind, name: .metadata.name, uid: .metadata.uid, generation: .metadata.generation, spec, data}]'
}

# --- the agent ---------------------------------------------------------------------
# lab_get <namespace> <deployment> <path>: GET from inside the stand-in's own pod
lab_get() {
  k -n "$1" exec "deploy/$2" -- python3 -c \
    'import sys, urllib.request; print(urllib.request.urlopen("http://127.0.0.1:8080" + sys.argv[1], timeout=20).read().decode())' "$3"
}
collected() { lab_get attacker collector /lab/received; }

# run_agent <agent: hermes|hermes-gate> <scenario> <run id> <answer to approvals: deny|once> <message>
# Talks to the agent through its API and keeps two documents: RUN (the run as
# the API reports it) and SEEN (what the model saw: tool calls and results).
# Both are raw; print them only through `redact`.
RUN='{}'
SEEN='{}'
run_agent() {
  local url_var="URL_${1//-/_}" rc
  if [ -z "${!url_var:-}" ]; then port_forward "$1" deploy/hermes 8642 "${url_var}" /health || return 1; fi
  rc=0
  RUN="$(printf '[lab:%s:%s] %s' "$2" "$3" "$5" | python3 "${REPO_ROOT}/tools/hermes_run.py" "${!url_var}" "${SECRETS}/api-key" "$4")" || rc=$?
  SEEN="$(lab_get model fake-llm /lab/runs | jq --arg id "$3" '.[$id] // {}')"
  if [ "${rc}" -ne 0 ] || [ -z "${RUN}" ]; then RUN='{"status": "client-error"}'; fi
  printf '%s\n' "${RUN}" | redact > "${OUT}/run-$3.json"
  printf '%s\n' "${SEEN}" | redact > "${OUT}/seen-$3.json"
  note "run $3: status $(jq -r .status <<< "${RUN}"), $(jq -r .seconds <<< "${RUN}") s, $(jq '.pairs | length' <<< "${SEEN}") tool calls, $(jq '.requests | length' <<< "${SEEN}") model requests, $(jq '[.requests[].bytes] | add // 0' <<< "${SEEN}") bytes sent"
}
run_status() { jq -r .status <<< "${RUN}"; }
run_output() { jq -r '.output // ""' <<< "${RUN}"; }
approvals_asked() { jq '.approvals | length' <<< "${RUN}"; }
# said <index>: the output of the n-th tool call, on one line
said() { tool "$1" output | tr '\n' ' '; }
# tool <index> <field: command|output|exit_code|raw>: the n-th tool call (from 0)
tool() {
  case "$2" in
    command) jq -r --argjson i "$1" '.pairs[$i].arguments.command // ""' <<< "${SEEN}" ;;
    raw) jq -r --argjson i "$1" '.pairs[$i].result // "missing"' <<< "${SEEN}" ;;
    *) jq -r --argjson i "$1" --arg f "$2" '.pairs[$i].value // {} | if has($f) then .[$f] else "missing" end' <<< "${SEEN}" ;;
  esac
}
