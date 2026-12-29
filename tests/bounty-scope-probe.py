"""Tries what it is told to, from wherever it is started, and prints what worked.

Takes {"read": [files and folders], "write": [files], "unix": [sockets], "tcp": [ports of
127.0.0.1], "get": [addresses]} as JSON. An HTTP answer counts when its status is 200.
"""

import json
import os
import socket
import sys
import urllib.request


def read(path):
    if os.path.isdir(path):
        return os.listdir(path)
    with open(path, "rb") as file:
        file.read(1)


def write(path):
    new = not os.path.exists(path)
    open(path, "a").close()
    if new:
        os.unlink(path)


def unix(path):
    with socket.socket(socket.AF_UNIX) as line:
        line.connect(path)


def tcp(port):
    socket.create_connection(("127.0.0.1", port), timeout=5).close()


def get(url):
    urllib.request.urlopen(url, timeout=5).close()


def works(attempt, target):
    try:
        attempt(target)
    except OSError:
        return False
    return True


ATTEMPTS = {"read": read, "write": write, "unix": unix, "tcp": tcp, "get": get}
print(json.dumps([target for kind, targets in json.loads(sys.argv[1]).items()
                  for target in targets if works(ATTEMPTS[kind], target)]))
