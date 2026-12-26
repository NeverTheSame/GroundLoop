"""Exercise the built CLI over loopback with synthetic OmniRoute responses."""
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import subprocess
import threading

cli = Path(__file__).resolve().parents[1] / ".build/debug/groundloop"
hits = []
chats = []

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        chats.append((self.path, self.headers["Authorization"], body["model"]))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"ok":true}')

    def do_GET(self):
        hits.append(self.path)
        if self.path != "/api/usage/om-usage?format=json":
            self.send_error(404)
            return
        auth = self.headers["Authorization"]
        if auth == "Bearer redirect":
            self.send_response(302)
            self.send_header("Location", "/unexpected")
            self.end_headers()
            return
        hours = {"Bearer fakeA": 15, "Bearer fakeB": 4}[auth]
        reset = datetime.now(timezone.utc) + timedelta(hours=hours)
        payload = {"allowed": True, "personal": {
            "enabled": True, "dailySpentUsd": 1, "dailyLimitUsd": 3,
            "weeklySpentUsd": 2, "weeklyLimitUsd": None,
            "dailyResetAtIso": reset.isoformat(timespec="milliseconds").replace("+00:00", "Z"),
            "dailyExceeded": False, "weeklyExceeded": False,
            "dailyHasUnpricedUsage": False, "weeklyHasUnpricedUsage": False
        }}
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(payload).encode())

with HTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    for provider in ("openai", "anthropic"):
        prefix = "GL_OMNI_" + provider.upper() + "_"
        for key, cost, success in [("fakeB", "1", True), ("fakeB", "1.01", False),
                                   ("redirect", "1", False)]:
            result = subprocess.run([cli, "omniroute", provider, "--port", str(server.server_port),
                                     "--reserve", "1", "--cost", cost], text=True, timeout=12,
                                    capture_output=True, env={prefix+"A": "fakeA", prefix+"B": key})
            assert (result.returncode == 0) == success, result.stderr
            assert result.stdout.strip() == (prefix+"B" if success else "")
            assert key not in result.stderr and "fakeA" not in result.stderr
        for amount in ("1.01", "1"):
            result = subprocess.run([cli, "omniroute", provider, "--port", str(server.server_port),
                                     "--reserve", "1", "--cost", amount, "--send-model", "demo"],
                                    input="hello", text=True, timeout=12, capture_output=True,
                                    env={prefix+"A": "fakeA", prefix+"B": "fakeB"})
            assert (result.returncode == 0) == (amount == "1"), result.stderr
            if amount == "1":
                assert json.loads(result.stdout) == {"ok": True}
    server.shutdown()
assert chats == [("/v1/chat/completions", "Bearer fakeB", p + "/demo")
                 for p in ("openai", "anthropic")], chats
assert hits == ["/api/usage/om-usage?format=json"] * 20, hits
print("10 CLI scenarios passed, no redirects followed")
