#!/usr/bin/env bash
# Usage: plan.sh <issue>
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/../../gitops-pr/scripts/lib.sh"
export TF_CLI_CONFIG_FILE="${TF_CLI_CONFIG_FILE:-/tools/terraform.rc}" TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1
dir="$(mktemp -d "${WORK}/plan.XXXXXX")"
bot_git clone -q --branch main "${GITEA}/${REPO}.git" "${dir}"
cd "${dir}/infra"
terraform init -input=false -no-color > init.log 2>&1 || { tail -20 init.log >&2; exit 1; }
terraform plan -input=false -no-color -lock=false -out=tfplan > plan.log 2>&1 || { tail -20 plan.log >&2; exit 1; }
terraform show -no-color tfplan > plan.txt
grep -E '^(Plan:|No changes\.)' plan.txt | sed 's/^/PLAN /'
fence='```'
# The path in the shell command, the plan in a file: nothing to quote by hand.
body="$(python3 -c 'import json, sys; print(json.dumps({"body": sys.argv[2] + "\n" + open(sys.argv[1]).read() + sys.argv[2]}))' plan.txt "${fence}")"
api POST "/repos/${REPO}/issues/$1/comments" "${body}" > /dev/null
echo "PLANDIR=${dir}/infra"
echo "COMMENTED ON ISSUE=$1"
