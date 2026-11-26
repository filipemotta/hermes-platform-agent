#!/usr/bin/env bash
# Runs the whole lab from nothing, in the order of the article, and always
# tears it down at the end (also on failure or Ctrl-C), unless KEEP=1.
# Exits non-zero if any assertion of any step fails.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${DIR}/../out"
mkdir -p "${OUT}"
: > "${OUT}/assertions.txt"
: > "${OUT}/timings.txt"
: > "${OUT}/cost.txt"
rm -f "${OUT}"/seen-*.json "${OUT}"/run-*.json

cleanup() {
  if [ "${KEEP:-0}" = 1 ]; then
    echo "KEEP=1: the cluster is still running; remove it with: bash scripts/teardown.sh"
  else
    printf '\n######## teardown ########\n'
    bash "${DIR}/teardown.sh" || echo "teardown reported leftovers: check the output above"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

start="$(date +%s)"
failed=()
for s in 00-cluster 01-inside-gate 02-credential 03-propose 04-decide 05-block 06-limits; do
  printf '\n######## %s ########\n' "${s}"
  t0="$(date +%s)"
  if ! bash "${DIR}/${s}.sh" 2>&1 | tee "${OUT}/step-${s}.log"; then
    failed+=("${s}")
    # A step that stopped half way never wrote its result: count what it
    # printed, plus one failure for the part that did not run.
    if ! grep -q "^${s} " "${OUT}/assertions.txt"; then
      echo "${s} $(grep -c '^ *\[PASS\]' "${OUT}/step-${s}.log") $(( $(grep -c '^ *\[FAIL\]' "${OUT}/step-${s}.log") + 1 ))" >> "${OUT}/assertions.txt"
      echo "    step ${s} stopped before its end"
      # Every act needs the cluster of act 0, and the acts after 2 its agent.
      case "${s}" in 00-cluster|02-credential) break ;; esac
    fi
  fi
  echo "step ${s}: $(( $(date +%s) - t0 ))s" | tee -a "${OUT}/timings.txt"
done

printf '\n######## memory ########\n'
bash "${DIR}/../tools/memory.sh" 2>&1 | tee "${OUT}/memory.txt" || echo "  not available"

# Every tool call of the agent that failed, also when every step passed. The runs
# whose name starts with neg-, and the two *-writes runs, fail on purpose.
printf '\n######## tool calls that failed ########\n'
for f in "${OUT}"/seen-*.json; do
  [ -f "${f}" ] || continue
  jq -r --arg f "$(basename "${f}" .json)" '.pairs[]? | select(.failed) | "  [\($f)] \(.arguments.command // .arguments.name // "" | gsub("\\s+"; " ") | .[0:100]) -> \(.result // "no result" | gsub("\\s+"; " ") | .[0:200])"' "${f}"
done

printf '\n######## summary ########\n'
awk '{ p += $2; f += $3; printf "  %-16s %3d passed, %d failed\n", $1, $2, $3 }
     END { printf "  %-16s %3d passed, %d failed\n", "total", p, f }' "${OUT}/assertions.txt"
if [ -s "${OUT}/cost.txt" ]; then
  echo "model requests and bytes sent per conversation:"
  sed 's/^/  /' "${OUT}/cost.txt"
fi
echo "duration: $(( $(date +%s) - start ))s (teardown not included)"
if [ "${#failed[@]}" -eq 0 ]; then
  echo "all steps passed"
else
  echo "failed steps: ${failed[*]}"
  exit 1
fi
