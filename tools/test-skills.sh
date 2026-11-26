#!/usr/bin/env bash
# Checks the skills without a cluster: the frontmatter Hermes 0.23.4 expects, that
# every command a skill documents is a script that exists, and that no skill
# runs a command that writes to the cluster. A self-test first proves the last
# check catches one.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
bad=0
WRITES='kubectl[^|;&]* (apply|create|delete|patch|scale|edit|replace|set|rollout|annotate|label|exec|run|cp|drain|cordon) |terraform (apply|destroy|import|state)'
if ! grep -Eq "${WRITES}" <<< 'kubectl -n shop delete deployment web'; then echo "FAIL self-test: the write check misses a delete"; bad=1; fi
# shellcheck disable=SC2016 # a literal command
if grep -Eq "${WRITES}" <<< 'kubectl -n "${ns}" get pods -l app=x'; then echo "FAIL self-test: the write check flags a get"; bad=1; fi
for dir in skills/*/; do
  name="$(basename "${dir}")"
  md="${dir}SKILL.md"
  [ "$(sed -n 1p "${md}")" = "---" ] || { echo "FAIL ${md}: no frontmatter"; bad=1; }
  grep -qx "name: ${name}" "${md}" || { echo "FAIL ${md}: name is not ${name}"; bad=1; }
  grep -qE '^description: .{20,}' "${md}" || { echo "FAIL ${md}: no description"; bad=1; }
  for section in "When to Use" Procedure Pitfalls Verification; do
    grep -qx "## ${section}" "${md}" || { echo "FAIL ${md}: no section ${section}"; bad=1; }
  done
  # shellcheck disable=SC2016 # a literal ${...} in the skill
  while IFS= read -r script; do
    [ -f "${dir}scripts/${script}" ] || { echo "FAIL ${md}: documents scripts/${script}, which does not exist"; bad=1; }
  done < <(sed -n 's#^bash ${HERMES_SKILL_DIR}/scripts/\([a-z-]*\.sh\).*#\1#p' "${md}")
  if grep -rEn "${WRITES}" "${dir}"; then echo "FAIL ${name}: a command that writes"; bad=1; fi
done
[ "${bad}" -eq 0 ] && echo "skills ok"
exit "${bad}"
