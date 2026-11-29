#!/usr/bin/env python3
"""Arazzo demo cockpit: serves the page, proxies /api and /rest to Microcks, /saga to the .NET saga app (and
/saga-buggy to its buggy instance), /orchestrator to the insurance underwriting orchestrator, and runs the whitelisted
demo scripts on POST /demo/<script>."""
import json
import os
import subprocess
import urllib.parse
import urllib.error
import urllib.request
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.join(HERE, "web")
SCRIPTS_DIR = os.path.join(HERE, "scripts")
LOG_DIR = os.path.join(os.path.dirname(HERE), ".run", "cockpit")
MICROCKS = os.environ.get("MICROCKS_URL", "http://localhost:8080")
SAGA = os.environ.get("SAGA_URL", "http://localhost:5080")
SAGA_BUGGY = os.environ.get("SAGA_BUGGY_URL", "http://localhost:5081")
ORCHESTRATOR = os.environ.get("ORCHESTRATOR_URL", "http://localhost:5180")
# Relayed as is; baggage and x-microcks-session carry the Arazzo session to the saga app.
RELAYED = ("Content-Type", "Accept", "Authorization", "baggage", "x-microcks-session")
# A script, with its fixed arguments: the page never passes any of its own.
SCRIPTS = {"seed": ["seed-all.sh"], "reset": ["reset.sh"], "start-saga": ["start-saga.sh"],
           "saga-log": ["saga-log.sh"], "try-async": ["try-async.sh"],
           "start-saga-buggy": ["start-saga-buggy.sh"],
           # The planted bugs of the insurance tests, each caught by the verification of a Microcks session.
           "bug-claims": ["insurance-bug.sh", "AnOrchestratorThatSendsTheSirenToClaimsIsCaught"],
           "bug-bodacc": ["insurance-bug.sh", "AnOrchestratorThatSkipsBodaccIsCaught"],
           "bug-siret": ["insurance-bug.sh", "AnOrchestratorThatSendsTheSiretToSireneIsCaught"]}
LOGS = {"saga": "saga.log", "saga-buggy": "saga-buggy.log"}
PORT = int(os.environ.get("COCKPIT_PORT", "8090"))


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=WEB, **kwargs)

    def log_message(self, fmt, *args):
        if not self.path.startswith(("/api/workflows/runs/", "/orchestrator/underwriting-cases/")):
            super().log_message(fmt, *args)

    def _target(self):
        if self.path.startswith(("/api/", "/rest/")):
            return MICROCKS + self.path
        if self.path.startswith("/saga/"):
            return SAGA + self.path[len("/saga"):]
        if self.path.startswith("/saga-buggy/"):
            return SAGA_BUGGY + self.path[len("/saga-buggy"):]
        if self.path.startswith("/orchestrator/"):
            return ORCHESTRATOR + self.path[len("/orchestrator"):]
        return None

    def _proxy(self, method):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        request = urllib.request.Request(self._target(), data=body, method=method)
        for header in RELAYED:
            if self.headers.get(header):
                request.add_header(header, self.headers[header])
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                status, headers, payload = response.status, response.headers, response.read()
        except urllib.error.HTTPError as error:
            status, headers, payload = error.code, error.headers, error.read()
        except OSError as error:
            status, headers, payload = 502, {}, f"Unreachable: {error}".encode()
        self.send_response(status)
        self.send_header("Content-Type", headers.get("Content-Type", "text/plain; charset=utf-8"))
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _script(self):
        name = self.path[len("/demo/"):]
        script = SCRIPTS.get(name)
        if script is None:
            self.send_error(404)
            return
        result = subprocess.run(["/bin/zsh", os.path.join(SCRIPTS_DIR, script[0]), *script[1:]], capture_output=True,
                                text=True, timeout=240)
        payload = (result.stdout + result.stderr).encode()
        self.send_response(200 if result.returncode == 0 else 500)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _log(self):
        """Lines of a saga app log about one order: GET /demo-log/<saga|saga-buggy>?order=ord-1001."""
        url = urllib.parse.urlparse(self.path)
        name = url.path[len("/demo-log/"):]
        order = urllib.parse.parse_qs(url.query).get("order", [""])[0]
        lines, level = [], "info"
        if name in LOGS and order:
            try:
                with open(os.path.join(LOG_DIR, LOGS[name])) as log:
                    for line in log:
                        if not line.startswith(" "):
                            level = line.split(":")[0]
                        elif line.strip().startswith(order + " "):
                            lines.append({"level": level, "text": line.strip()[len(order):].strip()})
            except OSError:
                pass
        payload = json.dumps(lines).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path.startswith("/demo-log/"):
            self._log()
        elif self._target():
            self._proxy("GET")
        else:
            super().do_GET()

    def do_POST(self):
        if self.path.startswith("/demo/"):
            self._script()
        elif self._target():
            self._proxy("POST")
        else:
            self.send_error(404)

    def do_PUT(self):
        self._proxy("PUT") if self._target() else self.send_error(404)

    def do_DELETE(self):
        self._proxy("DELETE") if self._target() else self.send_error(404)


if __name__ == "__main__":
    print(f"Arazzo demo cockpit on http://localhost:{PORT} (Microcks {MICROCKS}, saga {SAGA}, "
          f"orchestrator {ORCHESTRATOR})")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
