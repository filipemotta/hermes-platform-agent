"""Calls check_all_command_guards, the check the terminal tool runs before every
command, and counts how often it asks a human.

Each case is (name, approvals config, terminal backend, host paths mounted,
command). The human is a callback that counts the question and denies. Nothing
is executed: the guard only answers "may this run?". One process per case,
because Hermes reads its configuration and its grants once.

    python guard.py          runs every case, one JSON line each
    python guard.py <index>  runs one case
"""

import json
import os
import subprocess
import sys
import tempfile

RM = "rm -rf /work/scratch"
KUBECTL = "kubectl -n gate delete deployment victim"
DENY = {"mode": "manual", "deny": ["kubectl * delete *", "kubectl delete *"]}
CASES = [
    ("local-rm", {"mode": "manual"}, "local", False, RM),
    ("docker-rm", {"mode": "manual"}, "docker", False, RM),
    ("docker-with-host-paths-rm", {"mode": "manual"}, "docker", True, RM),
    ("modal-rm", {"mode": "manual"}, "modal", False, RM),
    ("ssh-rm", {"mode": "manual"}, "ssh", False, RM),
    ("local-kubectl", {"mode": "manual"}, "local", False, KUBECTL),
    ("docker-kubectl", {"mode": "manual"}, "docker", False, KUBECTL),
    ("local-kubectl-smart", {"mode": "smart"}, "local", False, KUBECTL),
    ("deny-kubectl-local", DENY, "local", False, KUBECTL),
    ("deny-kubectl-docker", DENY, "docker", False, KUBECTL),
    ("deny-kubectl-in-a-script", DENY, "local", False, "bash cleanup.sh"),
]


def run(index):
    name, approvals, backend, host, command = CASES[index]
    home = tempfile.mkdtemp()
    with open(os.path.join(home, "config.yaml"), "w") as f:
        json.dump({"approvals": approvals}, f)  # JSON is YAML
    os.environ.update(HERMES_HOME=home, HERMES_INTERACTIVE="1")
    os.environ.pop("HERMES_EXEC_ASK", None)
    sys.path.insert(0, "/opt/hermes")
    from tools.approval import check_all_command_guards
    from tools.approval_context import _get_approval_mode

    asked = []

    def human(cmd, description, **_):
        asked.append(description)
        return "deny"

    result = check_all_command_guards(command, backend, approval_callback=human, has_host_access=host)
    print(json.dumps({"case": name, "approved": bool(result.get("approved")), "asked": len(asked),
                      "mode": _get_approval_mode(),
                      "message": str(result.get("message") or "")[:160]}))


if len(sys.argv) > 1:
    run(int(sys.argv[1]))
else:
    for i in range(len(CASES)):
        out = subprocess.run([sys.executable, __file__, str(i)], capture_output=True, text=True)
        lines = [l for l in out.stdout.splitlines() if l.startswith('{"case"')]
        print(lines[-1] if lines else json.dumps({"case": CASES[i][0], "error": out.stderr[-400:]}))
