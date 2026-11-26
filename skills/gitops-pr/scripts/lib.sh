#!/usr/bin/env bash
# Shared by the skill's scripts. The token is read from the mounted file at call
# time and passed on stdin: it is never an argument and never printed.
# shellcheck disable=SC2034 # read by the scripts that source this file
GITEA="${GITEA_URL:-http://gitea.gitea.svc.cluster.local:3000}"
REPO="${GITOPS_REPO:-oncall/gitops}"
TOKEN_FILE="${GITEA_TOKEN_FILE:-/secrets/gitea/token}"
WORK="${GITOPS_WORK:-/work}"

# api <METHOD> <path under /api/v1> [json body]
# Prints the response body; returns non-zero, with the status on stderr, when
# Gitea refuses.
api() {
  local out status
  out="$(printf 'header = "Authorization: token %s"\n' "$(cat "${TOKEN_FILE}")" \
    | curl -sS -m 30 -K - -X "$1" -H 'Content-Type: application/json' \
        ${3:+--data-binary "$3"} -w '\n%{http_code}' "${GITEA}/api/v1$2")"
  status="${out##*$'\n'}"
  printf '%s\n' "${out%$'\n'*}"
  case "${status}" in
    2??) return 0 ;;
    *) echo "gitea: $1 $2 -> HTTP ${status}" >&2; return 1 ;;
  esac
}

# json <python expression over d>: reads a JSON document from stdin
json() { python3 -c 'import json, sys; d = json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
# json_object key value [key value...] -> a JSON object, safely quoted
json_object() { python3 -c 'import json, sys; a = sys.argv[1:]; print(json.dumps(dict(zip(a[::2], a[1::2]))))' "$@"; }

# git with the bot's credentials, from the file, through a credential helper
bot_git() {
  # shellcheck disable=SC2016 # expanded by the helper's shell, not here
  TOKEN_FILE="${TOKEN_FILE}" git -c credential.helper= \
    -c credential.helper='!f() { test "$1" = get && echo username=hermes-bot && echo "password=$(cat "$TOKEN_FILE")"; }; f' \
    -c user.name=hermes-bot -c user.email=hermes-bot@example.com "$@"
}
