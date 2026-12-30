"""Run by the same unit in the form filler's place: what can it reach, read, write and see?"""
import json
import os
import shutil
import socket
import stat
import subprocess
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

from pipeline.agent_cli import resolve_chromium

os.environ["HOME"] = "/tmp"                      # Playwright asks for one; the filler sets its own
job, out = json.loads(sys.stdin.readline()), {}


def reach(family, at, kind=socket.SOCK_STREAM):
    try:
        with socket.socket(family, kind) as s:
            s.settimeout(3)
            s.connect(at)
            return "reached"
    except OSError as e:
        return type(e).__name__


def attempt(do):
    try:
        return do()
    except OSError as e:
        return type(e).__name__


def write(top):
    (Path(top) / "probe").write_text("x")
    return "written"


out["tcp"] = {f"{host}:{port}": reach(socket.AF_INET, (host, port)) for host, port in job["tcp"]}
out["tcp6"] = reach(socket.AF_INET6, ("::1", 9000))
out["sockets"] = [p for top in ("/run", "/tmp", "/dev", "/var", "/nix/var") for base, _, names in os.walk(top)
                  for p in (os.path.join(base, n) for n in names) if stat.S_ISSOCK(os.stat(p, follow_symlinks=False).st_mode)]
with open("/proc/self/net/unix") as lines:
    names = {line.split()[-1] for line in lines if " @" in line}
kinds = socket.SOCK_STREAM, socket.SOCK_DGRAM, socket.SOCK_SEQPACKET
out["abstract"] = [n for n in sorted(names) if "reached" in [reach(socket.AF_UNIX, "\0" + n[1:], kind) for kind in kinds]]
out["abstract names"] = len(names)
with socket.socket() as s:
    out["listens"] = attempt(lambda: s.bind(("127.0.0.1", 8801)) or "yes")
out["users"] = Path("/proc/self/uid_map").read_text().split()
for n in range(500):
    print(f"<{n % 8}>canary-noise", file=sys.stderr, flush=True)
out["read"] = {p: attempt(lambda: sorted(os.listdir(p)) if os.path.isdir(p) else Path(p).read_text()[:80]) for p in job["read"]}
out["write"] = [t for t in ("/", "/etc", "/run", "/var", "/dev", "/dev/shm", "/dev/mqueue", "/nix/store", "/tmp", "/var/tmp")
                if attempt(lambda: write(t)) == "written"]
out["pids"] = sorted(int(p) for p in os.listdir("/proc") if p.isdigit())
shutil.copy(sys.executable, "/tmp/program")
os.chmod("/tmp/program", 0o755)
out["runs from /tmp"] = attempt(lambda: subprocess.run(["/tmp/program", "-c", ""], check=False).returncode)

# The unit's fence alone: a browser without the filler's own rules on names.
with sync_playwright() as playwright:
    browser = playwright.chromium.launch(headless=True, chromium_sandbox=True, executable_path=resolve_chromium())
    out["pages"] = {}
    for url in job["pages"]:
        page = browser.new_page()
        try:
            out["pages"][url] = page.goto(url, timeout=5000).status
        except Exception as e:
            out["pages"][url] = str(e).splitlines()[0]
        page.close()
    browser.close()
print(json.dumps(out), flush=True)
