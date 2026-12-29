"""Types at a terminal: runs a command on one, and answers its questions.

Takes {"command": [...], "answers": [[question, answer], ...]} as JSON and prints the
screen. Ends as the command does, or with 99 when a question did not come.
"""

import json
import sys

import pexpect

job = json.loads(sys.argv[1])
child = pexpect.spawn(job["command"][0], job["command"][1:], encoding="utf-8", timeout=40,
                      dimensions=(60, 250))
child.logfile_read = sys.stdout
try:
    for question, answer in job["answers"]:
        child.expect_exact(question)
        child.sendline(answer)
    child.expect(pexpect.EOF)
except (pexpect.TIMEOUT, pexpect.EOF):
    print("\nthe screen never showed this:", question)
    sys.exit(99)
child.close()
sys.exit(child.exitstatus if child.signalstatus is None else 98)
