"""Run by the same unit in a board's place: which sockets and addresses can it reach?"""
import json
import socket


def reach(family, at):
    try:
        with socket.socket(family, socket.SOCK_STREAM) as s:
            s.settimeout(3)
            s.connect(at)
            return "reached"
    except OSError as e:
        return type(e).__name__


print(json.dumps({
    "sockets": {at: reach(socket.AF_UNIX, at) for at in (
        "/run/millhand-forms/socket", "/nix/var/nix/daemon-socket/socket", "/run/tailscale/tailscaled.sock")},
    "tcp": {f"{host}:{port}": reach(socket.AF_INET6 if ":" in host else socket.AF_INET, (host, port))
            for host, port in (("203.0.113.1", 9000), ("192.168.77.1", 9000), ("::1", 9000))},
}))
