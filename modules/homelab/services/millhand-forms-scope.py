"""Run a program that can connect to no abstract unix socket made outside of it.

Those have a name instead of a path, so no file system setting hides them, and
systemd has no setting for it. The kernel does (Landlock, since Linux 6.12)."""
import ctypes
import os
import sys

LANDLOCK_CREATE_RULESET, LANDLOCK_RESTRICT_SELF = 444, 446
SCOPE_ABSTRACT_UNIX_SOCKET = 1

libc = ctypes.CDLL(None, use_errno=True)
rules = (ctypes.c_uint64 * 3)(0, 0, SCOPE_ABSTRACT_UNIX_SOCKET)      # files, network, scopes
ruleset = libc.syscall(LANDLOCK_CREATE_RULESET, rules, ctypes.c_size_t(ctypes.sizeof(rules)), 0)
if ruleset < 0 or libc.syscall(LANDLOCK_RESTRICT_SELF, ruleset, 0):
    sys.exit(f"Landlock: {os.strerror(ctypes.get_errno())}")
os.execv(sys.argv[1], sys.argv[1:])
