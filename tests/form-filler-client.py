"""One job to the form filler's socket. Prints one JSON object: the events by name and how the
connection ended. With --hold FILE it makes FILE.ready at "ready" and says go once FILE is there.
With --code it knows what the person would find in their email. No answer, code or address is an
argument, since the journal keeps command lines."""
import argparse
import base64
import json
import os
import socket
import sys
import time

CANARY = "canary-7f3a"
CODE = "K7P4Q2XA"
ANSWERS = {
    "first_name": {"text": "Zoë 日本 Ådal"},
    "email": {"text": f"{CANARY}@example.com"},
    "country": {"pick": ["Canada +1"]},
    "phone": {"text": "+1 214 555 0100"},
    "resume": {"file": {"name": f"{CANARY} - Resume.pdf", "type": "application/pdf",
                        "data": base64.b64encode(b"%PDF-1.4 " + CANARY.encode() + b"x" * 200_000).decode()}},
    "candidate-location": {"find": "Springfield", "accept": ["Springfield, IL, USA"]},
    "question_1": {"pick": ["Yes"]},
    "question_2[]": {"pick": ["Go", "Python"]},
    "question_3": {"text": f"Because it moves data. {CANARY}"},
    "keep": {"pick": ["Globex may keep it for a year."]},
    "consent": {"pick": ["I agree to let Globex store my data."]},
}
p = argparse.ArgumentParser()
p.add_argument("socket")
p.add_argument("mode")
p.add_argument("--seen", default="")
p.add_argument("--hold")
p.add_argument("--code", action="store_true")
p.add_argument("--job", default="1000")
a = p.parse_args()

began, events, end = time.monotonic(), {}, "eof"
try:
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(200)
        s.connect(a.socket)
        job = {"mode": a.mode, "url": f"http://jobs.globex.test:8000/globex/jobs/{a.job}"}
        if a.mode != "read":
            job |= {"answers": ANSWERS, "blank": [], "seen": a.seen}
        if a.code:
            job["code"] = "ask"
        s.sendall((json.dumps(job) + "\n").encode())
        for line in s.makefile("r", encoding="utf-8"):
            event = json.loads(line)
            name = event.pop("event")
            event.pop("picture", None)
            events[name] = event
            if a.hold and name in ("ready", "holding"):
                open(a.hold + ".ready", "w").close()
                while not os.path.exists(a.hold):
                    time.sleep(0.05)
            if name in ("ready", "holding"):
                s.sendall(b"go\n")
            if name == "code":
                s.sendall(CODE.encode() + b"\n")
except OSError as e:
    end = f"{type(e).__name__}: {e.strerror}"
print(json.dumps({"events": events, "end": end, "seconds": round(time.monotonic() - began, 1)}))
