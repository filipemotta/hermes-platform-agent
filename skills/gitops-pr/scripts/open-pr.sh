#!/usr/bin/env bash
# Usage: open-pr.sh <branch> <issue> "<title>" "<body>"
# Renders the overlays, shows the rendered difference, commits, pushes the
# branch and opens the pull request. It never touches main.
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
branch="$1"
issue="$2"
dir="${WORK}/${branch}"
if [ "${branch}" = main ]; then
  echo "refusing: main only changes through a pull request" >&2
  exit 1
fi
cd "${dir}"
if [ -z "$(git status --porcelain)" ]; then
  echo "nothing changed in ${dir}" >&2
  exit 1
fi
for overlay in apps/*/overlays/*/; do
  kubectl kustomize "${overlay}" > /dev/null
  echo "RENDERED ${overlay}"
done
git --no-pager diff --unified=0
bot_git commit -qam "$3"
bot_git push -q origin "HEAD:refs/heads/${branch}"
response="$(api POST "/repos/${REPO}/pulls" "$(json_object head "${branch}" base main title "$3" body "$4

Refs #${issue}")")"
echo "PR=$(json 'd["number"]' <<< "${response}")"
