#!/usr/bin/env bash
# Standard static validation for this repository.
# Run it from the root of the repository. It detects which artifact types are
# present and runs the right validator for each.
# Exits non-zero if any validation fails.
set -uo pipefail
# Static checks only: no cluster is ever contacted.
export KUBECONFIG=/dev/null

FAILURES=0
fail()  { echo "  [FAIL] $1"; FAILURES=$((FAILURES + 1)); }
ok()    { echo "  [ok] $1"; }
skip()  { echo "  [skipped] $1 (missing tool: install with 'brew install $2')"; }
run()   { local desc="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi; }

echo "== validate.sh — $(date '+%Y-%m-%d %H:%M') =="

# --- Shell scripts ---
while IFS= read -r s; do
  [ -n "$s" ] || continue
  run "bash -n $s" bash -n "$s"
  if command -v shellcheck >/dev/null; then
    run "shellcheck $s" shellcheck "$s"
  else skip "shellcheck $s" shellcheck; fi
done < <(find . -name '*.sh' -not -path './.terraform/*' -not -path './out/*' -not -path './bin/*' | sort)

# --- Terraform ---
tf_files() { find . -name '*.tf' -not -path '*/.terraform/*' -not -path './out/*' -not -path './bin/*'; }
if tf_files | grep -q .; then
  # Linux without Terraform (a CI runner): the pinned version, into ./bin
  if ! command -v terraform >/dev/null && [ "$(uname -s)" = Linux ] \
    && bash tools/install-terraform.sh >/dev/null 2>&1; then
    PATH="$(pwd)/bin:${PATH}"
  fi
  if command -v terraform >/dev/null; then
    while IFS= read -r d; do
      [ -n "$d" ] || continue
      if (cd "$d" \
        && terraform fmt -check >/dev/null \
        && terraform init -backend=false -input=false >/dev/null \
        && terraform validate >/dev/null); then
        ok "terraform fmt+init+validate in $d"
      else fail "terraform in $d"; fi
    done < <(tf_files | while IFS= read -r f; do dirname "$f"; done | sort -u)
  else skip "terraform" terraform; fi
fi

# --- Kubernetes YAML ---
k8s_files=()
while IFS= read -r f; do k8s_files+=("$f"); done \
  < <(grep -rlE '^(apiVersion|kind):' --include='*.yaml' --include='*.yml' --exclude-dir=out --exclude-dir=bin . 2>/dev/null \
      | grep -vE '^\./(kind/|gitops/.*(kustomization|web-resources)\.yaml$)' | sort)  # kind, Kustomize: not API objects, or a partial one
if [ "${#k8s_files[@]}" -gt 0 ]; then
  if command -v kubeconform >/dev/null; then
    # -ignore-missing-schemas: third-party CRDs (Karpenter etc.) validate fields against official docs
    run "kubeconform (${#k8s_files[@]} files)" \
      kubeconform -strict -summary -ignore-missing-schemas "${k8s_files[@]}"
  else skip "kubeconform" kubeconform; fi
fi

# --- Helm ---
while IFS= read -r chart; do
  [ -n "$chart" ] || continue
  if command -v helm >/dev/null; then
    run "helm lint $chart" helm lint "$chart"
    run "helm template $chart" helm template "$chart"
  else skip "helm $chart" helm; fi
done < <(find . -name Chart.yaml -exec dirname {} \; | sort)

# --- Repository-specific checks ---
run "python syntax" python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' \
  lab/fake-llm/server.py lab/collector/server.py gate/detect.py gate/guard.py tools/hermes_run.py tools/test-fake-llm.py
run "scripted model (offline self-test)" python3 tools/test-fake-llm.py
run "skills: format, commands that exist, no write to the cluster (tools/test-skills.sh)" bash tools/test-skills.sh
# shellcheck disable=SC2016 # expanded by the inner bash
run "kustomize build of the overlay" bash -c 'kubectl kustomize gitops/apps/shop/overlays/prod > out-render.tmp && kubeconform -strict -summary out-render.tmp; rc=$?; rm -f out-render.tmp; exit $rc'
# The agent's role: read verbs only, no Secrets, no ConfigMaps, no wildcard.
if grep -E 'verbs:' agent/rbac.yaml | grep -qvE '\[get, list, watch\]'; then fail "agent/rbac.yaml: a verb that is not get, list or watch"; else ok "agent/rbac.yaml: get, list and watch only"; fi
if grep -E 'resources:' agent/rbac.yaml | grep -qE 'secrets|configmaps|\*|exec'; then fail "agent/rbac.yaml: secrets, configmaps, exec or a wildcard"; else ok "agent/rbac.yaml: no Secrets, ConfigMaps, exec or wildcard"; fi
if grep -rqE 'cidr: *0\.0\.0\.0/0' --include='*.yaml' --exclude-dir=out .; then fail "a NetworkPolicy to the whole internet"; else ok "no NetworkPolicy to the whole internet"; fi
if grep -hE '^ *image: ' agent/*.yaml gate/hermes.yaml lab/*/*.yaml platform/gitea.yaml | grep -vE '@sha256:[0-9a-f]{64}$|hermes-lab-tools:local$' | grep -q .; then
  fail "an image of the lab is not pinned by digest"; else ok "every image of the lab is pinned by digest"; fi
# The pins that appear in more than one file must agree.
for ref in "$(sed -n 's/^HERMES_IMAGE="\(.*\)"/\1/p' scripts/lib.sh)" "$(sed -n 's/^GITEA_IMAGE="\(.*\)"/\1/p' scripts/lib.sh)" "$(sed -n 's/^PYTHON_IMAGE="\(.*\)"/\1/p' scripts/lib.sh)"; do
  n="$(grep -rlF "image: ${ref}" agent gate lab platform 2>/dev/null | wc -l | tr -d ' ')"
  if [ -n "${ref}" ] && [ "${n}" -ge 1 ]; then ok "pin agrees in ${n} manifest(s): ${ref%@*}"; else fail "pin of ${ref%@*} differs between scripts/lib.sh and the manifests"; fi
done
if grep -rn --include='*.sh' -E "sed -i ''|base64 -D|stat -f|date -j" scripts tools skills | grep -q .; then fail "a macOS-only command"; else ok "no macOS-only command"; fi

echo "== result: $FAILURES failure(s) =="
[ "$FAILURES" -eq 0 ]
