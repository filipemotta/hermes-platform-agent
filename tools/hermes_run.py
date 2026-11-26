#!/usr/bin/env python3
"""Sends one message to a Hermes API server and waits for the run to end.

    hermes_run.py <base url> <file with the API key> <decision> < message

<decision> is what a human would answer to an approval request: "deny" or
"once". Prints one JSON object: status, output, seconds, and the approval
requests that appeared (command, description, the answer given). The run is
polled every 0.5 s; a request stays pending until it is answered, so none is
missed. Standard library only; the key never appears on a command line.
"""

import json
import sys
import time
import urllib.error
import urllib.request

TERMINAL = {"completed", "failed", "cancelled", "interrupted"}


def main():
    base, key_file, decision = sys.argv[1:4]
    with open(key_file) as f:
        key = f.read().strip()

    def call(method, path, body=None):
        request = urllib.request.Request(
            base + path, method=method, data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"})
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read() or b"{}")

    started = time.time()
    run_id = call("POST", "/v1/runs", {"input": sys.stdin.read()})["run_id"]
    approvals = []
    answered = set()
    misses = 0
    while True:
        if time.time() - started > 300:
            state = {"status": "client-timeout", "output": ""}
            break
        try:
            state = call("GET", "/v1/runs/" + run_id)
            misses = 0
        except (urllib.error.URLError, OSError):
            misses += 1
            if misses > 20:
                raise
            time.sleep(0.5)
            continue
        if state.get("status") in TERMINAL:
            break
        for prompt in state.get("pending_controls") or []:
            if prompt.get("kind") != "approval" or prompt.get("prompt_id") in answered:
                continue
            answered.add(prompt["prompt_id"])
            approvals.append({"status": state.get("status"), "command": prompt.get("command"),
                              "description": prompt.get("description"), "answer": decision})
            call("POST", f"/v1/runs/{run_id}/approval", {
                "request_id": prompt["prompt_id"], "execution_generation": state["execution_generation"], "choice": decision})
        time.sleep(0.5)
    print(json.dumps({"status": state.get("status"), "output": state.get("output"), "error": state.get("error"),
                      "seconds": round(time.time() - started, 1), "approvals": approvals}))


if __name__ == "__main__":
    main()
