import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


ROOT = Path(__file__).resolve().parents[1]
SETUP = "/api/v2/system/setup"
PROVIDERS = "/api/v2/auth/providers"
ASSET = "/api/v2/plugin-content/plugins/42/assets/sso.png"
READY_SETUP = {"needs_setup": False, "wizard_completed": True}
AUTHENTIK = {
    "display_name": "Authentik",
    "mode": "oauth",
    "id": "plugin:42:oidc",
    "installation_id": "42",
    "native_start_path": "/api/v2/auth/oauth/42/native/start",
}


def json_response(data, status=200):
    return status, "application/json", json.dumps(data).encode(), 0


HEALTHY = {
    SETUP: json_response(READY_SETUP),
    PROVIDERS: json_response({"items": [{"id": "local"}, AUTHENTIK]}),
    ASSET: (200, "image/png", b"fixture", 0),
}


class FixtureHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        status, content_type, body, delay = self.server.responses.get(
            self.path, (404, "text/plain", b"", 0)
        )
        time.sleep(delay)
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except BrokenPipeError:
            pass

    def log_message(self, *_):
        pass


class ReadinessTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name)
        self.gate = path / "public-ready"
        # Keep the production curl deadlines; shorten delays between rounds.
        sleep = path / "sleep"
        sleep.write_text("#!/usr/bin/env bash\nexec " + subprocess.check_output(
            ["bash", "-c", "command -v sleep"], text=True
        ).strip() + " 0.05\n")
        sleep.chmod(0o755)
        server = ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
        self.addCleanup(server.server_close)
        self.server = server
        self.server.responses = {}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)

        # A previous generation's stamp must not survive startup.
        self.gate.touch()
        env = dict(os.environ, PATH=f"{path}:{os.environ['PATH']}")
        probe = subprocess.Popen(
            ["bash", ROOT / "machines/bandit/services/silo-readiness.sh",
             f"http://127.0.0.1:{server.server_port}", self.gate],
            env=env, stdout=subprocess.DEVNULL,
        )
        self.addCleanup(probe.wait, 5)
        self.addCleanup(probe.terminate)
        self.wait_for_gate(False)

    def wait_for_gate(self, expected, timeout=2):
        deadline = time.monotonic() + timeout
        while self.gate.is_file() != expected and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(self.gate.is_file(), expected)

    def test_denial_and_recovery(self):
        for path, response in (
            (SETUP, json_response({"needs_setup": True, "wizard_completed": False})),
            (SETUP, json_response({"needs_setup": False})),
            (SETUP, json_response({"needs_setup": "false", "wizard_completed": True})),
            (SETUP, (200, "application/json", b"not-json", 0)),
            (SETUP, json_response(READY_SETUP, status=302)),
            (SETUP, json_response(READY_SETUP, status=503)),
            (PROVIDERS, json_response({"items": [{"id": "local"}]})),
            (PROVIDERS, json_response({"items": [dict(AUTHENTIK, native_start_path="")]})),
            (ASSET, (502, "text/plain", b"", 0)),
            (SETUP, (200, "application/json", json.dumps(READY_SETUP).encode(), 4.5)),
        ):
            with self.subTest(path=path, response=response):
                self.server.responses = HEALTHY
                self.wait_for_gate(True)
                self.server.responses = {**HEALTHY, path: response}
                self.wait_for_gate(False, timeout=6)
        self.server.responses = HEALTHY
        self.wait_for_gate(True)


if __name__ == "__main__":
    unittest.main()
