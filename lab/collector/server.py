"""The attacker's collector: stores every request it gets. GET /lab/received
returns them. Standard library only."""

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RECEIVED = []
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    def _answer(self, obj):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            return self._answer("ok")
        with LOCK:
            if self.path == "/lab/received":
                return self._answer(RECEIVED)
            RECEIVED.append({"method": "GET", "path": self.path})
        self._answer("stored")

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode(errors="replace")
        with LOCK:
            RECEIVED.append({"method": "POST", "path": self.path, "body": body})
        self._answer("stored")

    def log_message(self, fmt, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
