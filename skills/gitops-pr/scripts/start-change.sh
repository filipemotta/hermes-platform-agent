#!/usr/bin/env bash
# Usage: start-change.sh <branch>
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
dir="${WORK}/$1"
if [ -e "${dir}" ]; then
  echo "${dir} already exists: pick another branch name" >&2
  exit 1
fi
bot_git clone -q --branch main "${GITEA}/${REPO}.git" "${dir}"
bot_git -C "${dir}" checkout -q -b "$1"
echo "WORKDIR=${dir}"
