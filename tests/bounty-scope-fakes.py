"""Stand-ins for HackerOne, its help page, Anthropic and the hosts of an invented program.

Each logs what it was asked, one JSON object a line, in the folder given as the only
argument. The words in the file `mode` there change how they behave:

  down, docs-down       HackerOne's API, or its help page, fails
  redirect              both send the client to elsewhere.test, and with
  docs-redirect         only the page does
  slow                  HackerOne's first answer and Claude's take ten seconds
  no-login              Anthropic refuses the token
"""

import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

FOLDER = Path(sys.argv[1])
AI = "You may use AI tools for your research."
CSRF = "CSRF is not rewarded."
NOTHING = {k: [] for k in ("methods", "bug_types", "denied_hosts", "denied_paths", "limits",
                           "headers", "links")}


def words(file):
    path = FOLDER / file
    return path.read_text() if path.exists() else ""


def asset(id_, identifier, kind="URL", ok=True):
    return {"id": id_, "type": "structured-scope", "attributes": {
        "asset_identifier": identifier, "asset_type": kind, "instruction": None,
        "eligible_for_submission": ok, "eligible_for_bounty": ok, "max_severity": "high"}}


def rows(source, mode):
    """What the API holds on the program. With `more` in the mode, there is a new asset."""
    more = [asset("3", "*.shop.test", "WILDCARD")] if "more" in mode else []
    return {
        "structured_scopes": [asset("1", "*.acme.test", "WILDCARD"),
                              asset("2", "blog.acme.test", ok=False), *more],
        "weaknesses": [{"id": "60", "attributes": {"name": "Cross-site Scripting (XSS)",
                                                   "external_id": "cwe-79"}}],
        "scope_exclusions": [],
        "updates": [],
    }[source]


def said(message):
    """The texts of a message, each on its own."""
    content = message["content"]
    if isinstance(content, str):
        return [content]
    return [block["text"] for block in content if block.get("type") == "text"]


def form(texts):
    """The reader's form: a row for each of the lines above that is in the text."""
    text = next(t for t in texts if t.lstrip().startswith('{"sources"'))
    lines = {(s["id"], line) for s in json.loads(text)["sources"] for line in s["lines"]}
    row = {"source": "policy", "unless_quote": None}
    filled = {
        "methods": [{**row, "id": "ai-tools", "verdict": "allowed", "quote": AI}],
        "bug_types": [{**row, "id": "csrf", "verdict": "not_rewarded", "quote": CSRF}],
    }
    return NOTHING | {part: [r for r in found if (r["source"], r["quote"]) in lines]
                      for part, found in filled.items()}


def reply(body):
    """What Claude does next, as one content block."""
    tools = {tool["name"] for tool in body.get("tools", [])}
    texts = [text for m in body["messages"] if m["role"] == "user" for text in said(m)]
    if any(block.get("type") == "tool_result" for m in body["messages"]
           if isinstance(m["content"], list) for block in m["content"]):
        return {"type": "text", "text": "done"}
    if "StructuredOutput" in tools:
        return {"type": "tool_use", "id": "toolu_1", "name": "StructuredOutput",
                "input": form(texts)}
    asked = [t.partition("run: ")[2].strip() for t in texts if t.startswith("run: ")]
    if "Bash" in tools and asked:
        return {"type": "tool_use", "id": "toolu_1", "name": "Bash",
                "input": {"command": asked[-1], "description": "As told"}}
    return {"type": "text", "text": "ok"}


def events(block, model):
    """The same as a stream."""
    start, delta = {**block, "text": ""}, {"type": "text_delta", "text": block.get("text")}
    if block["type"] == "tool_use":
        start = {**block, "input": {}}
        delta = {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
    usage = {"input_tokens": 1, "output_tokens": 1}
    stop = "tool_use" if block["type"] == "tool_use" else "end_turn"
    yield {"type": "message_start", "message": {
        "id": "msg_1", "type": "message", "role": "assistant", "model": model, "content": [],
        "stop_reason": None, "stop_sequence": None, "usage": usage}}
    yield {"type": "content_block_start", "index": 0, "content_block": start}
    yield {"type": "content_block_delta", "index": 0, "delta": delta}
    yield {"type": "content_block_stop", "index": 0}
    yield {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
           "usage": usage}
    yield {"type": "message_stop"}


class Fake(BaseHTTPRequestHandler):
    def answer(self, status, body, kind="application/json", **headers):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        for key, value in {"Content-Type": kind, "Content-Length": len(body), **headers}.items():
            self.send_header(key, str(value))
        self.end_headers()
        self.wfile.write(body)

    def handle_any(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(body) if body.startswith(b"{") else None
        path, mode = self.path.partition("?")[0], words("mode").split()
        seen = {"method": self.command, "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()}}
        if body:
            seen |= {"messages": body.get("messages"),
                     "tools": [t.get("name") for t in body.get("tools", [])]}
        with open(FOLDER / f"{self.server.name}.log", "a") as file:
            file.write(json.dumps(seen) + "\n")
        getattr(self, self.server.name)(path, body, mode)

    do_GET = do_POST = do_HEAD = handle_any

    def hackerone(self, path, body, mode):
        *start, last = path.split("/")
        handle = (start + [last])[4:5]
        if "down" in mode:
            return self.answer(500, {})
        if "redirect" in mode:
            return self.answer(302, {}, Location="https://elsewhere.test/stolen")
        if handle not in (["acme"], ["shop"]):
            return self.answer(404, {})
        if start == ["", "v1", "hackers", "programs"]:
            if "slow" in mode:
                time.sleep(10)
            # Without `data` around it, unlike the lists and HackerOne's documentation.
            return self.answer(200, {"id": "9", "type": "program", "attributes": {
                "handle": last, "submission_state": "open", "gateway": False,
                "open_scope": False, "policy": f"{AI}\n{CSRF}\n{words('policy')}"}})
        if start != ["", "v1", "hackers", "programs", *handle] or last == "bounty_table":
            return self.answer(404, {})
        return self.answer(200, {"data": rows(last, mode), "links": {}})

    def docs(self, path, body, mode):
        if "docs-down" in mode:
            return self.answer(500, {})
        if "redirect" in mode or "docs-redirect" in mode:
            return self.answer(302, {}, Location="https://elsewhere.test/stolen")
        return self.answer(200, b"<html><body><h1>Core ineligible findings</h1>"
                                b"<p>Denial of service is never allowed.</p></body></html>",
                           "text/html")

    def anthropic(self, path, body, mode):
        if "no-login" in mode:
            return self.answer(401, {"type": "error", "error": {
                "type": "authentication_error", "message": "invalid bearer token"}})
        if path == "/v1/messages/count_tokens":
            return self.answer(200, {"input_tokens": 1})
        if path != "/v1/messages" or not body:
            return self.answer(404, {})
        if "slow" in mode:
            time.sleep(10)
        block = reply(body)
        if not body.get("stream"):
            return self.answer(200, {
                "id": "msg_1", "type": "message", "role": "assistant", "model": body["model"],
                "content": [block], "stop_sequence": None, "usage": {
                    "input_tokens": 1, "output_tokens": 1},
                "stop_reason": "tool_use" if block["type"] == "tool_use" else "end_turn"})
        self.answer(200, "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n"
                                 for e in events(block, body["model"])).encode(),
                    "text/event-stream")

    def anywhere(self, path, body, mode):
        self.answer(200, b"here\n", "text/plain")

    def log_message(self, *_):
        pass


for port, name in enumerate(("hackerone", "docs", "anthropic", "anywhere"), 9001):
    server = ThreadingHTTPServer(("127.0.0.1", port), Fake)
    server.name = name
    threading.Thread(target=server.serve_forever).start()
