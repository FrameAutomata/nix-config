"""tests/practice_employer.py served to the network, with what it was sent at :8001."""
import http.server
import json
import tempfile
from pathlib import Path

from tests import practice_employer

real = http.server.ThreadingHTTPServer
http.server.ThreadingHTTPServer = lambda _at, handler: real(("0.0.0.0", 8000), handler)
page = Path(tempfile.mkdtemp()) / "page.html"
page.write_text(practice_employer.PAGE.read_text().replace(".localhost:", ".globex.test:"))
practice_employer.PAGE = page

practice = practice_employer.Practice()
practice.job()                                   # 1000: the plain one
practice.job(check="hidden", goodbye=True)       # 1001
practice.job(code="K7P4Q2XA")                    # 1002: emails one before it takes an application


class Told(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"sent": practice.sent, "requests": [[m, p] for m, p, _ in practice.requests]}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


real(("0.0.0.0", 8001), Told).serve_forever()
