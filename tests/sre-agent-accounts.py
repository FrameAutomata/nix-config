"""The parts of api.anthropic.com and api.github.com the SRE agent test talks to.

Every request is written to <directory>/anthropic or <directory>/github, one
JSON object per line. The GitHub side checks an App's signature the way GitHub
does and hands out a token.
"""

import base64
import json
import pathlib
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

directory = pathlib.Path(sys.argv[1])


def decode(part):
    return base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))


def signed_by_the_app(header):
    head, payload, signature = header.removeprefix("Bearer ").split(".")
    claims = json.loads(decode(payload))
    with tempfile.NamedTemporaryFile() as file:
        file.write(decode(signature))
        file.flush()
        checked = subprocess.run(
            ["openssl", "dgst", "-sha256", "-verify", directory / "app.pub", "-signature", file.name],
            input=f"{head}.{payload}".encode(),
            capture_output=True,
        )
    return checked.returncode == 0 and claims["iss"] == "Iv23test" and claims["exp"] - claims["iat"] <= 600


class Handler(BaseHTTPRequestHandler):
    def answer(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        record = {
            "path": self.path,
            "headers": {name.lower(): value for name, value in self.headers.items()},
            "body": json.loads(body) if body else None,
        }
        reply = {}
        if self.server.service == "github":
            record["verified"] = signed_by_the_app(self.headers["Authorization"])
            reply = {"id": 77} if self.path.endswith("/installation") else {"token": "ghs_" + "T" * 36}
        with open(directory / self.server.service, "a") as log:
            log.write(json.dumps(record) + "\n")
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(reply).encode())

    do_GET = do_POST = answer


for port, service in [(9001, "anthropic"), (9002, "github")]:
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.service = service
    threading.Thread(target=server.serve_forever).start()
