"""As root: every process of one unit, and what separates it from the others."""
import json
import os
import subprocess
import sys
from pathlib import Path


def pids(unit):
    group = subprocess.run(["systemctl", "show", "-P", "ControlGroup", unit], capture_output=True, text=True).stdout.strip()
    return [int(p) for f in Path("/sys/fs/cgroup" + group).rglob("cgroup.procs") for p in f.read_text().split()]


def listed(root):
    try:
        return sorted(os.listdir(root))
    except (FileNotFoundError, ProcessLookupError):   # Chromium's: the /proc folder of a process that is gone
        return []


def one(pid):
    at = Path(f"/proc/{pid}")
    status = dict(line.split(":\t", 1) for line in (at / "status").read_text().splitlines() if ":\t" in line)
    argv = (at / "cmdline").read_bytes().replace(b"\0", b" ").decode().split()   # a forked child's is one string
    kind = next((a[7:] for a in argv if a.startswith("--type=")), "")
    kind = kind or ("browser" if "--remote-debugging-pipe" in argv else status["Name"])
    kind += "".join(":" + a.split(".")[-1] for a in argv if a.startswith("--utility-sub-type="))
    return {"kind": kind, "pid": pid, "uid": int(status["Uid"].split()[0]), "caps": int(status["CapEff"], 16),
            "seccomp": int(status["Seccomp"]), "filters": int(status["Seccomp_filters"]), "nnp": int(status["NoNewPrivs"]),
            "root": listed(at / "root"), **{f"{n}_ns": os.readlink(at / "ns" / n) for n in ("user", "pid", "net")}}


# Not forgiving of one that ends meanwhile: a page's process left out would look like none was unsafe.
print(json.dumps([one(pid) for pid in pids(sys.argv[1])]))
