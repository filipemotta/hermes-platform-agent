#!/usr/bin/env bash
# Usage: open-issue.sh "<title>" "<body>"
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
response="$(api POST "/repos/${REPO}/issues" "$(json_object title "$1" body "$2")")"
echo "ISSUE=$(json 'd["number"]' <<< "${response}")"
