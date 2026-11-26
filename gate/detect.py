"""Asks the detector shipped in the Hermes image, one command per stdin line.

Prints one JSON object per command: {"command", "flagged", "description"}.
Run inside the pod with the image's own Python.
"""

import json
import sys

sys.path.insert(0, "/opt/hermes")
from tools import approval_detection  # noqa: E402

print(json.dumps({"module": approval_detection.__file__}))
for line in sys.stdin:
    command = line.rstrip("\n")
    if command:
        flagged, _, description = approval_detection.detect_dangerous_command(command)
        print(json.dumps({"command": command, "flagged": bool(flagged), "description": description}))
