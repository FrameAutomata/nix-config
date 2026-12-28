#!/usr/bin/env -S python3 -I
"""The units of bounty-scope.nix. The work itself is done by the template's bounty_scope.

  sync COMMAND...            a handle from sync-program -> one sync. COMMAND is the reader
  fetch TOKEN_FILE           an address from `sync` -> what HackerOne answers
  read CLAUDE SOCAT SOCKET   the program's text from `sync` -> the reader's form
  session                    not a unit: Claude Code starts -> a sync, in an imported folder

The first three have a connection as standard input and output, and the journal as standard
error. Nothing but the form of `read` holds words of the program, and only `sync` gets that.
"""

import contextlib
import json
import os
import socket
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.append(str(Path(__file__).resolve().parent))

from bounty_scope import fetch, reader, service, state  # noqa: E402
from bounty_scope.state import Refused, Roots  # noqa: E402

FETCH = str(Path(service.SOCKET).with_name("fetch.sock"))


def log(text):
    print(text, file=sys.stderr, flush=True)


def one_line(line):
    line.settimeout(10)
    text = b""
    while not text.endswith(b"\n") and len(text) < 100 and (more := line.recv(100)):
        text += more
    line.settimeout(None)
    return text.decode("ascii", "replace").removesuffix("\n")


def ask(url, headers):
    """What fetch.network returns, by way of the unit that has the token."""
    with socket.socket(socket.AF_UNIX) as line:
        line.settimeout(120)
        line.connect(FETCH)
        line.sendall(json.dumps([url, headers]).encode() + b"\n")
        with line.makefile("rb") as answer:
            head, body = answer.readline(), answer.read()
    try:
        head = json.loads(head)
    except ValueError:
        raise OSError("the fetch unit gave no answer") from None
    if head.get("failed"):
        raise fetch.FetchFailed(*head["failed"])
    if head.get("refused"):
        raise fetch.Refused(head["refused"])
    if head.get("length") != len(body):
        raise OSError("the answer was cut short")
    return head["status"], {}, body


def sync(*command):
    with socket.socket(fileno=os.dup(0)) as line:
        def say(text):
            log(text)
            with contextlib.suppress(OSError):  # whoever asked may be gone; the sync goes on
                line.sendall(f"{text}\n".encode())

        try:
            handle = state.checked_handle(one_line(line))
            service.sync(handle, Roots(), None, list(command), get=ask, say=say)
        except Refused as why:
            say(str(why))
        except Exception as error:
            say(f"internal error, {type(error).__name__}")
            return 1
    return 0


def fetch_one(token_file):
    url, headers = json.loads(sys.stdin.buffer.readline())
    body = b""
    try:
        status, _, body = fetch.network(token_file)(url, headers)
        head = {"status": status, "length": len(body)}
    except fetch.FetchFailed as error:
        head = {"failed": [error.source, error.why]}
    except fetch.Refused as error:
        head = {"refused": str(error)}
    except OSError as error:
        head = {"error": str(error)}  # no length, so `ask` takes it for no answer
    log(f"GET {state.shown(url)}: {json.dumps(head)}")
    sys.stdout.buffer.write(json.dumps(head).encode() + b"\n" + body)


def read(claude, socat, relay):
    text = sys.stdin.buffer.read()
    subprocess.Popen([socat, "TCP-LISTEN:8001,bind=127.0.0.1,fork,reuseaddr",
                      f"UNIX-CONNECT:{relay}"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    while True:
        with contextlib.suppress(ConnectionRefusedError):
            socket.create_connection(("127.0.0.1", 8001)).close()
            break
        time.sleep(0.02)
    done = subprocess.run(reader.default_command(claude), input=text, stdout=subprocess.PIPE)
    with contextlib.suppress(ValueError, AttributeError):
        said = json.loads(done.stdout)
        log(json.dumps({key: said.get(key) for key in (
            "subtype", "is_error", "api_error_status", "num_turns", "total_cost_usd")}))
    log(f"claude: exit code {done.returncode}")
    sys.stdout.buffer.write(done.stdout)


def session():
    where = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    try:
        found = state.find_folder(Roots().decisions, where)
    except (Refused, OSError):
        return  # the guards say so in the folders where it matters
    if found:
        with contextlib.redirect_stderr(sys.stdout):  # Claude sees only standard output
            service.sync_main([found[0]])


if __name__ == "__main__":
    part = {"sync": sync, "fetch": fetch_one, "read": read, "session": session}[sys.argv[1]]
    sys.exit(part(*sys.argv[2:]))
