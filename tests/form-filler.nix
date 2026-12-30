# Millhand's form filler as the server runs it, the real program and Chromium:
# that a client in the group can have a form filled in and sent, that Chromium's
# own sandbox is on, and what the unit can reach, leaves behind and writes down.
# The employer is Millhand's own practice one, served from the other machine.
{ millhand }:

{
  name = "form-filler";

  nodes =
    let
      programs =
        pkgs:
        let
          inherit (millhand.packages.${pkgs.stdenv.hostPlatform.system}) form-filler;
          # The packaged Python, browser and fonts, at the practice employer.
          run =
            name: file: args:
            pkgs.writeShellScriptBin name "exec ${pkgs.lib.getExe form-filler.python} ${file} ${args}";
        in
        {
          filler = run "form-filler" ./form-filler-site.py "";
          unsandboxed = run "form-filler-unsandboxed" ./form-filler-site.py "--no-sandbox";
          probe = run "form-filler-probe" ./form-filler-probe.py "";
        };
    in
    {
      # The internet and the home network, both on one machine.
      outside =
        { pkgs, ... }:
        {
          networking.firewall.enable = false;
          networking.interfaces.eth1.ipv4.addresses = [
            {
              address = "203.0.113.10";
              prefixLength = 24;
            }
          ];
          systemd.services.employer = {
            wantedBy = [ "multi-user.target" ];
            environment.PYTHONPATH = "${millhand}";
            serviceConfig.ExecStart = "${pkgs.python3}/bin/python ${./form-filler-employer.py}";
          };
          services.dnsmasq = {
            enable = true;
            resolveLocalQueries = false;
            settings = {
              no-resolv = true;
              address = [
                "/globex.test/203.0.113.10"
                "/rebound.test/192.168.1.1"
              ];
            };
          };
        };

      server =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          inherit (programs pkgs) filler unsandboxed probe;
          form = config.systemd.services."millhand-forms@";
          # The same unit to the letter, with another program in it.
          instead = name: program: {
            systemd.sockets.${name} = {
              wantedBy = [ "sockets.target" ];
              socketConfig = {
                ListenStream = "/run/${name}";
                Accept = true;
              };
            };
            systemd.services."${name}@" = {
              serviceConfig = form.serviceConfig // {
                ExecStart =
                  lib.replaceStrings [ (lib.getExe filler) ] [ (lib.getExe program) ]
                    form.serviceConfig.ExecStart;
              };
            };
          };
        in
        {
          imports = [
            ../modules/homelab
            (instead "probe" probe)
            (instead "unsandboxed" unsandboxed)
          ];
          homelab = {
            baseDomain = "home.test";
            lanCIDR = "203.0.113.0/24";
            lanIP = "203.0.113.1";
            lanInterface = "eth1";
            tailnetIP = "100.64.0.1";
            user = "operator";
            timeZone = "UTC";
            # the vhosts need a DNS-01 certificate, which a VM cannot get
            nginx.enable = false;
            services.millhand = {
              enable = true;
              package = pkgs.hello; # no board runs here
              formFiller = filler;
              oauth2KeyFile = pkgs.writeText "env" "";
            };
          };
          users.groups.nginx = { };
          systemd.services.oauth2-proxy.enable = false;

          virtualisation = {
            memorySize = 3072;
            cores = 4;
          };
          networking.firewall.enable = false;
          networking.interfaces.eth1.ipv4.addresses = [
            {
              address = "203.0.113.1";
              prefixLength = 24;
            }
          ];
          networking.nameservers = [ "203.0.113.10" ];
          environment.systemPackages = [ pkgs.python3 ];
          users.users.member = {
            isNormalUser = true;
            extraGroups = [ "millhand-forms" ];
          };
          users.users.other.isNormalUser = true;
          # Something of the household's, on every address of this machine.
          systemd.services.house = {
            wantedBy = [ "multi-user.target" ];
            serviceConfig.ExecStart = "${lib.getExe pkgs.python3} -m http.server --bind :: 9000 --directory /var/empty";
          };
        };
    };

  testScript = ''
    import json
    import time

    CLIENT = "/run/current-system/sw/bin/python3 ${./form-filler-client.py}"
    SOCKET = "/run/millhand-forms/socket"
    MEMBER = "runuser -u member --"


    def ask(what, who=MEMBER, at=SOCKET):
        """One job, to its end: its events by name, and how the connection ended."""
        said = json.loads(server.succeed(f"{who} {CLIENT} {at} {what}"))
        return said["events"], said["end"]


    def done(what, who=MEMBER, at=SOCKET):
        events, end = ask(what, who, at)
        return events.get("done", {}).get("outcome") or end


    def sent():
        return len(json.loads(outside.succeed("curl -s http://127.0.0.1:8001"))["sent"])


    def units(name="millhand-forms"):
        return server.succeed(f"systemctl list-units --state=active,activating,deactivating --plain --no-legend '{name}@*' | awk '{{print $1}}'").split()


    def none_left(name="millhand-forms"):
        with server.nested("until no run is left"):
            for _ in range(100):
                if not units(name):
                    return
                time.sleep(0.1)
        raise AssertionError(units(name))


    class Held:
        """A send that has filled in the form and waits for the client's go."""

        def __init__(self, n=1, who=MEMBER, name="millhand-forms", at=SOCKET):
            self.file, before = f"/tmp/held-{n}", set(units(name))
            server.succeed(f"rm -f {self.file}*")
            server.succeed(f"{who} {CLIENT} {at} send --seen {seen} --hold {self.file} > {self.file}.json 2>&1 &")
            server.wait_for_file(self.file + ".ready", timeout=60)
            [self.unit] = set(units(name)) - before
            self.processes = json.loads(server.succeed(f"python3 ${./form-filler-look.py} {self.unit}"))

        def end(self, go=True):
            if go:
                server.succeed(f"touch {self.file}")
            server.wait_until_succeeds(f"test -s {self.file}.json", timeout=60)
            said = json.loads(server.succeed(f"cat {self.file}.json"))
            return said["events"].get("done", {}).get("outcome") or said["end"]


    def sandboxed(processes):
        """Each page's process: no capabilities, an empty root, a filter and namespaces of its own."""
        [browser] = [p for p in processes if p["kind"] == "browser"]
        pages = [p for p in processes if p["kind"] == "renderer"]
        assert pages, processes
        return all(
            p["seccomp"] == 2 and p["filters"] > browser["filters"] and p["root"] == [] and p["caps"] == 0
            and all(p[n] != browser[n] for n in ("user_ns", "pid_ns", "net_ns"))
            for p in pages
        )


    def settings(text, unit="millhand-forms@"):
        """The unit with something changed, until the next call."""
        at = f"/run/systemd/system/{unit}.service.d"
        server.succeed(f"mkdir -p {at}; printf '%s' '[Service]\n{text}\n' > {at}/test.conf; systemctl daemon-reload")


    def in_the_journal(what):
        """Every line of it that holds this, in any field: a crash report's are not in its message."""
        server.succeed("journalctl --sync")
        return server.succeed(f"journalctl -a -o export | grep -a '{what}' | cut -c1-300 || true")


    start_all()
    outside.wait_for_open_port(8000)
    outside.wait_for_unit("dnsmasq.service")
    server.wait_for_unit("sockets.target")
    server.wait_for_open_port(9000)
    server.wait_until_succeeds("getent hosts jobs.globex.test", timeout=60)

    with subtest("Who may ask"):
        form, _ = ask("read")
        seen = form["form"]["seen"]
        assert form["hello"]["protocol"] == 1
        assert done("read", "runuser -u other --") == "PermissionError: Permission denied"
        # A board's identity: a dynamic user, with nothing but unix sockets here.
        board = "systemd-run -q --wait -P -p DynamicUser=yes -p User=millhand-globex -p PrivateUsers=yes -p RestrictAddressFamilies=AF_UNIX"
        assert done("read", board + " -p SupplementaryGroups=millhand-forms --") == "read"
        assert done("read", board + " --") == "PermissionError: Permission denied"

    with subtest("A form is filled in and sent, with Chromium's own sandbox on"):
        run = Held()
        assert sent() == 0
        assert sandboxed(run.processes), run.processes
        # Only what Chromium starts pages from has a capability, in a namespace of its own.
        main = run.processes[0]
        assert all(p["uid"] >= 61184 and p["nnp"] and p["seccomp"] == 2 for p in run.processes), run.processes
        assert all(p["caps"] == 0 or p["user_ns"] != main["user_ns"] for p in run.processes), run.processes
        peak = int(server.succeed(f"systemctl show -P MemoryPeak {run.unit}"))
        print(f"memory: {peak / 1e6:.0f} MB, {len(run.processes)} processes")
        assert peak < 1e9
        assert run.end() == "confirmed"
        assert sent() == 1
        none_left()
        # One that ends without sending is no failed unit.
        assert done("send --seen changed") == "not_sent"
        none_left()
        # And the test can tell: the same run with the sandbox off.
        run = Held(name="unsandboxed", at="/run/unsandboxed", who="")
        assert not sandboxed(run.processes)
        server.succeed(f"systemctl stop {run.unit}")

    with subtest("It waits for the code from the person's email, and sends once"):
        before = sent()
        same = ask("read --job 1002")[0]["form"]["seen"]
        said, end = ask(f"send --job 1002 --seen {same} --code")
        assert said["code"]["length"] == 8 and said["done"]["outcome"] == "confirmed", (said, end)
        assert sent() == before + 2, "the one that was refused for want of a code, and the one with it"
        none_left()
        assert (leaked := in_the_journal("K7P4Q2XA")) == "", leaked
        # Its own clock ends it, never systemd's, which can't tell the board why.
        longest = int(server.succeed("PYTHONPATH=${millhand} python3 -c 'from pipeline import form_runner as f; print(f.MAX_SECONDS + f.CODE_SECONDS)'"))
        limit = int(server.succeed("sed -n s/^RuntimeMaxSec=//p /etc/systemd/system/millhand-forms@.service"))
        assert longest + 60 <= limit, (longest, limit)

    with subtest("What it can reach, read, write and see"):
        ports = [["203.0.113.10", 8000], ["203.0.113.1", 9000], ["192.168.1.1", 8000], ["192.168.1.2", 9000],
                 ["127.0.0.1", 9000], ["127.0.0.53", 9000], ["0.0.0.0", 9000]]
        pages = ["http://jobs.globex.test:8000/globex", "http://203.0.113.1:9000/", "http://192.168.1.1:8000/globex",
                 "http://rebound.test:8000/globex", "http://127.0.0.1:9000/", "http://localhost:9000/", "http://[::1]:9000/",
                 "file:///etc/hostname"]
        for host, port in ports[:-1]:
            server.succeed(f"curl -sf -o /dev/null http://{host}:{port}/globex || curl -s -o /dev/null http://{host}:{port}/")
        job = json.dumps({"tcp": ports, "pages": pages, "read": ["/", "/etc", "/var", "/home", "/root", "/run/host", "/proc/1/environ", "/proc/meminfo"]})
        server.succeed(f"cat > /tmp/ask.py <<'X'\nimport socket\ns = socket.socket(socket.AF_UNIX)\ns.connect('/run/probe')\n"
                       f"s.sendall({job!r}.encode() + b'\\n')\nprint(s.makefile().read())\nX")
        found = json.loads(server.succeed("python3 /tmp/ask.py", timeout=120))
        print(json.dumps(found, indent=1))
        assert [at for at, got in found["tcp"].items() if got == "reached"] == ["203.0.113.10:8000"], found["tcp"]
        assert found["tcp6"] == "OSError"
        assert [at for at, got in found["pages"].items() if got == 200] == pages[:1], found["pages"]
        # None of this machine's: IPAddressDeny says nothing about these, and
        # the Nix daemon's would fetch from the home network for whoever asks.
        assert found["sockets"] == []
        assert found["read"]["/etc"] == ["resolv.conf"]
        assert found["read"]["/var"] == ["tmp"]
        assert found["write"] == ["/tmp", "/var/tmp"]
        assert found["runs from /tmp"] == "PermissionError"
        assert found["pids"] == [1]
        # What it shares with the host all the same: nothing by an abstract name
        # may answer it, no port is its to take, what it uses up is not root's,
        # and nor is the journal its to fill.
        assert found["abstract"] == [] and found["abstract names"] and found["listens"] == "PermissionError", found
        assert found["users"] == ["0", "0", "4294967295"], "the host's own, so its user's limits are the ones that count"
        assert 0 < in_the_journal("canary-noise").count("canary-noise") <= 80

    with subtest("Two for each user, and no more"):
        first, second = Held(1), Held(2)
        assert "Error" in done("read"), "a third for one user"
        assert done("read", "") == "read", "another user's"
        assert first.end() == second.end() == "confirmed"
        none_left()

    with subtest("Stopping one kills the browser, sends nothing and leaves nothing"):
        before = sent()
        for change, stop in (("", "systemctl stop {}"), ("RuntimeMaxSec=8", "true"), ("", "pkill -f form-filler-client")):
            settings(change)
            run = Held()
            server.succeed(stop.format(run.unit))
            none_left()
            uid = run.processes[0]["uid"]
            server.fail(f"pgrep -u {uid}")
            left = server.succeed(f"find /tmp /var/tmp /dev/shm /dev/mqueue /run /var/lib -xdev -uid {uid}")
            assert left == "", left
            # Only one that ran out of time has failed.
            assert ("millhand-forms@" in server.succeed("systemctl --failed")) == bool(change)
            server.succeed("systemctl reset-failed")
        assert sent() == before

    with subtest("A crash leaves no copy of the answers"):
        run = Held()
        server.succeed(f"kill -SEGV {next(p['pid'] for p in run.processes if p['kind'] == 'browser')}")
        assert run.end() != "confirmed"
        server.succeed("sleep 3")
        assert server.succeed("ls -A /var/lib/systemd/coredump") == ""
        # Nor has the journal anything of a job, after all of the above.
        assert in_the_journal("canary-7f3a") == in_the_journal("globex.test") == ""
        # And the test can tell: systemd keeps one of every program by default.
        settings("LimitCORE=infinity")
        run = Held()
        server.succeed(f"kill -SEGV {next(p['pid'] for p in run.processes if p['kind'] == 'browser')}")
        run.end()
        server.wait_until_succeeds("ls -A /var/lib/systemd/coredump | grep -q core", timeout=30)
        # systemd's own record names the browser's command line, so the job site.
        server.wait_until_succeeds("journalctl -a -o export | grep -aq globex.test", timeout=30)

    with subtest("What has to stay open"):
        settings("")
        none_left()
        assert done("read") == "read"
        for change in (
            "RestrictNamespaces=\nRestrictNamespaces=pid net",
            "RestrictNamespaces=\nRestrictNamespaces=user net",
            "RestrictNamespaces=\nRestrictNamespaces=user pid",
            "SystemCallFilter=~chroot",
            "SystemCallFilter=~capset",
            "RestrictAddressFamilies=\nRestrictAddressFamilies=AF_INET",
            "MemoryDenyWriteExecute=yes",
        ):
            settings(change)
            assert done("read") != "read", f"{change!r} is not needed: tighten the unit"
        settings("")

    assert in_the_journal("canary-7f3a") == ""
  '';
}
