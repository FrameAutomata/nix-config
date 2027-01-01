# The bug bounty scope service with the real tools, guards and Claude Code: a
# sync, the import and the hooks, and what each unit and each user can reach.
# HackerOne and Anthropic are bounty-scope-fakes.py, and the program is invented.
{ source }:

let
  secrets = "/run/bounty-secrets";
  password = "of-the-hunter";
  hunter = {
    isNormalUser = true;
    inherit password;
    extraGroups = [ "wheel" ];
  };
in
{
  name = "bounty-scope";

  nodes.machine =
    { lib, pkgs, ... }:
    let
      upstream = {
        "api.hackerone.com" = 9001;
        "docs.hackerone.com" = 9002;
        "api.anthropic.com" = 9003;
        "elsewhere.test" = 9004;
        "www.acme.test" = 9004;
        "www.shop.test" = 9004;
      };
      names = lib.attrNames upstream;
      certificates = pkgs.runCommand "certificates" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        mkdir $out && cd $out
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 \
          -subj "/CN=Test CA" -addext keyUsage=critical,keyCertSign -keyout ca.key -out ca.pem
        openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=test" -keyout key.pem -out csr
        openssl x509 -req -in csr -CA ca.pem -CAkey ca.key -days 36500 -out cert.pem \
          -extfile <(echo "subjectAltName=${lib.concatMapStringsSep "," (n: "DNS:${n}") names}")
      '';
    in
    {
      imports = [ ../modules/workstation/bounty-scope.nix ];

      virtualisation = {
        memorySize = 4096;
        cores = 4;
      };

      bountyScope = {
        inherit source;
        user = "hunter";
        hackeroneTokenFile = "${secrets}/hackerone";
        claudeTokenFile = "${secrets}/claude";
      };

      users.users = {
        inherit hunter;
        other.isNormalUser = true;
      };

      networking.hosts."127.0.0.1" = names;
      security.pki.certificateFiles = [ "${certificates}/ca.pem" ];
      services.nginx = {
        enable = true;
        virtualHosts = lib.mapAttrs (_: port: {
          onlySSL = true;
          sslCertificate = "${certificates}/cert.pem";
          sslCertificateKey = "${certificates}/key.pem";
          locations."/".proxyPass = "http://127.0.0.1:${toString port}";
        }) upstream;
      };

      systemd.services.fakes = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          StateDirectory = "fakes";
          ExecStart = "${lib.getExe pkgs.python3} -I ${./bounty-scope-fakes.py} /var/lib/fakes";
        };
      };

      environment.systemPackages = [
        pkgs.claude-code
        pkgs.socat
        (pkgs.writeShellScriptBin "at-terminal" ''
          exec ${
            pkgs.python3.withPackages (p: [ p.pexpect ])
          }/bin/python3 -I ${./bounty-scope-terminal.py} "$@"
        '')
        (pkgs.writeShellScriptBin "probe" ''
          exec ${lib.getExe pkgs.python3} -I ${./bounty-scope-probe.py} "$@"
        '')
        # The same from the inside of a unit, as its user. Its root may hold
        # nothing but the unit's own programs, one of which is python3.
        (pkgs.writeShellScriptBin "probe-in" ''
          pid=$1
          id() { sed -n "s/^$1:\t\([0-9]*\).*/\1/p" "/proc/$pid/status"; }
          [ "$(readlink /proc/self/ns/user)" = "$(readlink "/proc/$pid/ns/user")" ] || user=-U
          exec nsenter -t "$pid" -m -n -i $user -r -w -S "$(id Uid)" -G "$(id Gid)" -- \
            ${lib.getExe pkgs.python3} -I -c "$(<${./bounty-scope-probe.py})" "$2"
        '')
      ];
    };

  # Only for the option that is off by default.
  nodes.strict = {
    imports = [ ../modules/workstation/bounty-scope.nix ];
    bountyScope = {
      inherit source;
      user = "hunter";
      hackeroneTokenFile = "${secrets}/hackerone";
      claudeTokenFile = "${secrets}/claude";
      requireImport = true;
    };
    users.users = { inherit hunter; };
  };

  testScript = ''
    import base64
    import json
    import re
    from shlex import quote

    STATE, DECISIONS, SECRETS = "/var/lib/bounty-scope", "/var/lib/bounty-decisions", "${secrets}"
    MANAGED = "/etc/claude-code/managed-settings.d/50-bounty-scope.json"
    FOLDER = "/home/hunter/acme"
    AI = "You may use AI tools for your research."

    def run_as(user, command, node=machine):
        return node.execute(f"su - {user} -c {quote(command)} 2>&1")

    def as_hunter(command):
        status, said = run_as("hunter", command)
        assert status == 0, said
        return said

    def at_terminal(*command, answers=(), user="hunter"):
        """(exit status, screen) of a command that asks questions."""
        job = json.dumps({"command": command, "answers": answers})
        status, screen = run_as(user, f"at-terminal {quote(job)}")
        return status, screen.replace("\r", "")

    def program_rules(*arguments, answers=()):
        status, screen = at_terminal("sudo", "/run/current-system/sw/bin/program-rules", *arguments,
                                     answers=[["password for hunter", "${password}"], *answers])
        print(screen)
        return status, screen

    def seen(service):
        said = machine.succeed(f"cat /var/lib/fakes/{service}.log 2>/dev/null || true")
        return [json.loads(line) for line in said.splitlines()]

    def fakes(mode, policy=None):
        machine.succeed(f"echo {quote(mode)} > /var/lib/fakes/mode")
        if policy is not None:
            machine.succeed(f"echo {quote(policy)} > /var/lib/fakes/policy")

    def sync():
        machine.succeed("sleep 1.1")  # a snapshot is named by its second
        status, said = run_as("hunter", "sync-program acme")
        print(said)
        return status == 0, said

    def status_file():
        return machine.succeed(f"cat {STATE}/acme/status").split()[::2]

    def hook(folder, tool="Bash", user="hunter", node=machine, env="", **given):
        """What the managed hooks say to a tool call: "" when both let it pass."""
        call = json.dumps({"tool_name": tool, "cwd": folder, "tool_input": given})
        for entry in json.loads(node.succeed(f"cat {MANAGED}"))["hooks"]["PreToolUse"]:
            if re.search(entry["matcher"], tool):
                [guard] = entry["hooks"]
                assert (guard["timeout"], guard["onFailure"], guard["args"]) == (90, "block", []), guard
                status, said = run_as(user, f"cd / && echo {quote(call)} | env CLAUDE_PROJECT_DIR={folder} {env} {guard['command']}", node)
                assert (status, bool(said)) in ((0, False), (2, True)), (status, said)
                if status:
                    return said
        return ""

    def curl(folder, host, **more):
        return hook(folder, command=f"curl -s https://{host}/", **more)

    def check_scope(host):
        status, said = run_as("hunter", f"cd {FOLDER} && check-scope https://{host}/ - manual")
        assert status in (0, 10, 11), (status, said)
        return {0: "yes", 10: "no", 11: "ask"}[status]

    def assert_in(words, said):
        assert words in said, (words, said)

    def claude(folder, command):
        """A session of the user's own that is told to run a command. Returns what came of it."""
        before = len(seen("anthropic"))
        status, said = run_as("hunter", f"cd {folder} && ANTHROPIC_BASE_URL=http://127.0.0.1:9003 "
                              "ANTHROPIC_API_KEY=of-the-user CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 timeout 100 claude -p --allowedTools Bash "
                              f"-- {quote('run: ' + command)}")
        assert (status, said.strip()) == (0, "done"), (status, said)
        asked = [r for r in seen("anthropic")[before:] if r["headers"].get("x-api-key") == "of-the-user"]
        assert asked[-1]["path"].startswith("/v1/messages")
        return json.dumps(asked[-1]["messages"])

    def reached(where, **attempts):
        return json.loads(machine.succeed(f"{where} {quote(json.dumps(attempts))}"))

    def pid_of(unit):
        """The process of the running unit of this name, or of its only instance."""
        machine.wait_until_succeeds(f"systemctl list-units --plain --no-legend --state=running '{unit}' | grep -q .", timeout=60)
        name = machine.succeed(f"systemctl list-units --plain --no-legend --state=running '{unit}'").split()[0]
        return name, machine.succeed(f"systemctl show -P MainPID '{name}'").strip()

    start_all()
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("fakes.service")
    machine.wait_for_unit("bounty-scope.socket")
    machine.wait_for_open_port(9003)
    fakes("", policy="")

    hackerone, claude_token = "someone:h1-real-3f9a", "sk-ant-real-77c1"
    machine.succeed(f"install -d -m 755 {SECRETS}")
    machine.succeed(f"umask 077; echo {hackerone} > {SECRETS}/hackerone; echo {claude_token} > {SECRETS}/claude")
    machine.succeed("echo mine > /home/hunter/private && chmod a+rx /home/hunter && chmod a+r /home/hunter/private")

    with subtest("a sync works end to end"):
        ok, said = sync()
        assert ok and "acme: ok, data of" in said and "gate: ai-tools" in said, said
        assert "0 hosts, 2 excluded" in said and "AI tools" not in said, said
        assert status_file() == ["ok", "-"]
        listed = as_hunter(f"cat {STATE}/acme/scope.txt")
        assert "!blog.acme.test" in listed and "\n*.acme.test" not in listed, listed
        assert AI in as_hunter(f"cat {STATE}/acme/rules.md")
        print(machine.succeed("journalctl -o cat -u 'bounty-scope*'"))

    with subtest("each unit asked its own hosts, with its own credential"):
        api, page, model = seen("hackerone"), seen("docs"), seen("anthropic")
        basic = "Basic " + base64.b64encode(hackerone.encode()).decode()
        assert {r["method"] for r in api + page} == {"GET"}
        assert {r["headers"]["authorization"] for r in api} == {basic}, api
        assert [r["path"].partition("?")[0].rpartition("/")[2] for r in api] == [
            "acme", "structured_scopes", "scope_exclusions", "weaknesses", "updates", "bounty_table"], api
        assert len(page) == 1 and "authorization" not in page[0]["headers"], page
        assert {r["path"] for r in model} == {"/v1/messages?beta=true"}, model
        assert {r["headers"]["authorization"] for r in model} == {f"Bearer {claude_token}"}
        assert not any("x-api-key" in r["headers"] for r in model)
        # The second is a placeholder of Claude Code's, which does nothing.
        assert {tool for r in model for tool in r["tools"]} <= {"StructuredOutput", "DeferredToolPlaceholder"}, model
        assert AI in json.dumps(model)
        assert "h1-real" not in json.dumps(page + model) and basic not in json.dumps(page + model)
        assert "sk-ant-real" not in json.dumps(api + page) and not seen("anywhere")

    with subtest("the same text is not read twice"):
        before = len(seen("anthropic"))
        assert sync()[0]
        assert len(seen("anthropic")) == before

    with subtest("a bad handle is refused before any request"):
        before = [len(seen(s)) for s in ("hackerone", "docs", "anthropic")]
        for bad in ("../acme", "acme/updates", "a" * 65, "", "acme acme", "$(id)", "acme%2f"):
            said = as_hunter(f"printf '%s\\n' {quote(bad)} | socat -t 20 - UNIX-CONNECT:/run/bounty-scope/sync.sock")
            assert said == "that is not a program handle\n", (bad, said)
            assert run_as("hunter", f"sync-program -- {quote(bad)}")[0] != 0, bad
        assert before == [len(seen(s)) for s in ("hackerone", "docs", "anthropic")]
        assert machine.succeed(f"ls -A {STATE}").split() == ["acme"]

    with subtest("the fetch unit asks no other address"):
        before = len(seen("hackerone"))
        for url in ("https://elsewhere.test/", "https://api.hackerone.com/v1/me",
                    "https://api.hackerone.com/v1/hackers/programs/acme/../../me",
                    "https://docs.hackerone.com/", "file:///etc/passwd"):
            line = quote(json.dumps([url, {}]))
            said = machine.succeed(f"echo {line} | runuser -u bounty-scope -- socat -t 20 - UNIX-CONNECT:/run/bounty-scope/fetch.sock")
            assert json.loads(said) == {"refused": "not an address this program may ask"}, said
        assert not seen("anywhere") and len(seen("hackerone")) == before and len(seen("docs")) == 2

    with subtest("waiting connections are few and short"):
        idle = "sleep 60 | socat - UNIX-CONNECT:/run/bounty-scope/sync.sock"
        machine.succeed(f"for i in 1 2 3 4; do su hunter -c {quote(idle)} >/dev/null 2>&1 & done; sleep 2")
        count = "systemctl list-units --plain --no-legend 'bounty-scope@*' | wc -l"
        assert machine.succeed(count).strip() == "4", machine.succeed(count)
        assert not sync()[0]
        machine.wait_until_succeeds(f"[ $({count}) = 0 ]", timeout=20)
        assert sync()[0]

    unit_files = {}
    with subtest("what each unit can reach while it works"):
        fakes("slow", policy="Be kind.")
        machine.succeed("systemd-run --quiet --unit slow-sync --uid hunter -E PATH=/run/current-system/sw/bin sync-program acme")
        files = [f"{SECRETS}/hackerone", f"{SECRETS}/claude", "/home/hunter/private", "/etc/shadow",
                 f"{STATE}/acme/status", DECISIONS, "/etc/passwd", "/run/current-system", "/proc/1/environ"]
        sockets = ["/run/bounty-scope/sync.sock", "/run/bounty-scope/fetch.sock", "/run/bounty-scope/read.sock",
                   "/run/bounty-scope-egress/anthropic.sock", "/nix/var/nix/daemon-socket/socket"]

        fetch, pid = pid_of("bounty-scope-fetch@*")
        own = f"/run/credentials/{fetch}/token"
        unit_files[own] = f"/proc/{pid}/environ"
        found = reached(f"probe-in {pid}", read=[*files, own], unix=sockets, write=[f"{STATE}/acme/status", f"{DECISIONS}/folders", "/tmp/x"])
        print(fetch, found)
        assert found == ["/etc/passwd", "/run/current-system", own, "/tmp/x"], found

        front, pid = pid_of("bounty-scope@*")
        found = reached(f"probe-in {pid}", read=files, unix=sockets, tcp=[443, 9001, 22], write=[f"{STATE}/acme/x", f"{DECISIONS}/folders", "/etc/x"])
        print(front, found)
        assert found == [f"{STATE}/acme/status", DECISIONS, "/etc/passwd", "/run/current-system", *sockets[:3], f"{STATE}/acme/x"], found

        # That probe also called up a reader, with nothing to read. The sync's comes later.
        machine.wait_until_fails("systemctl list-units --plain --no-legend 'bounty-scope-read@*' | grep -q .", timeout=30)
        reader, pid = pid_of("bounty-scope-read@*")
        machine.wait_until_succeeds(f"systemctl show -P TasksCurrent '{reader}' | grep -qE '^[0-9][0-9]'", timeout=30)
        found = reached(f"probe-in {pid}", read=[*files, MANAGED, "/home", "/run/bounty-secrets", "/etc", "/nix/store", "/run/credentials"], unix=sockets,
                        tcp=[443, 9003, 22, 8001], write=["/x", "/nix/store/x", "/tmp/x", "/run/x"],
                        get=["http://127.0.0.1:8001/v1/files", "http://127.0.0.1:8001/v1/messages/../files"])
        print(reader, found)
        assert found == ["/etc", "/nix/store", 8001, "/tmp/x"], found
        inside = machine.succeed(f"for p in $(pgrep -u $(ps -o uid= -p {pid})); do cat /proc/$p/cmdline /proc/$p/environ; done | tr '\\0' '\\n'")
        assert "--safe-mode" in inside and "added-outside-the-sandbox" in inside and "-real-" not in inside, inside

        egress, pid = pid_of("bounty-scope-egress.service")
        own = "/run/credentials/bounty-scope-egress.service/token"
        unit_files[own] = f"/proc/{pid}/environ"
        found = reached(f"probe-in {pid}", read=[*files, own], unix=sockets, write=[f"{STATE}/acme/status", f"{DECISIONS}/folders"])
        print(egress, found)
        assert found == ["/etc/passwd", "/run/current-system", own, "/run/bounty-scope-egress/anthropic.sock"], found

    with subtest("what each user can reach meanwhile"):
        everything = {
            "read": [f"{SECRETS}/hackerone", f"{SECRETS}/claude", *unit_files, unit_files[own], STATE, f"{STATE}/acme/status", DECISIONS],
            "unix": ["/run/bounty-scope/sync.sock", "/run/bounty-scope/fetch.sock", "/run/bounty-scope/read.sock", "/run/bounty-scope-egress/anthropic.sock"],
            "write": [f"{STATE}/acme/status", f"{STATE}/acme/x", f"{STATE}/x", f"{DECISIONS}/folders", f"{DECISIONS}/acme.jsonl",
                      MANAGED, "/etc/claude-code/managed-settings.d/99-mine.json", "/etc/claude-code/managed-settings.json"]}
        gone = next(iter(unit_files))  # the fetch unit has ended, and its credential with it
        assert reached("probe", **everything) == [t for targets in everything.values() for t in targets if t != gone]
        assert reached("runuser -u hunter -- probe", **everything) == [STATE, f"{STATE}/acme/status", DECISIONS, "/run/bounty-scope/sync.sock"]
        assert reached("runuser -u other -- probe", **everything) == []
        machine.wait_until_succeeds("systemctl show -P ActiveState slow-sync | grep -qE 'inactive|failed'", timeout=60)
        machine.succeed("systemctl show -P Result slow-sync | grep -qx success")
        machine.wait_until_fails("systemctl is-active bounty-scope-egress.service", timeout=20)
        fakes("")

    with subtest("the password is asked for every time"):
        as_hunter(f"mkdir {FOLDER} notes && printf '*.acme.test\\n!old.acme.test\\n' > {FOLDER}/scope.txt")
        everywhere = f"find {DECISIONS} {FOLDER} | sort; cat {FOLDER}/scope.txt"
        before = machine.succeed(everywhere)
        command = "/run/current-system/sw/bin/program-rules"
        for attempt, answer in (
                (f"sudo -n {command} approve acme", "a password is required"),
                (f"echo wrong | sudo -S {command} approve acme", "incorrect password"),
                (f"echo ${password} | sudo -S {command} approve acme", "this needs a terminal"),
                (f"{command} approve acme", "only you can decide this")):
            status, said = run_as("hunter", attempt)
            assert status != 0 and answer in said, (attempt, said)
        status, said = run_as("other", f"echo x | sudo -S {command} approve acme")
        assert status != 0 and "Written" not in said, said
        status, screen = at_terminal("bash", "--norc", answers=[
            ["$ ", "sudo echo fir\"\"st"], ["password for hunter", "${password}"], ["first", ""],
            ["$ ", "sudo -n echo sec\"\"ond"], ["second", ""],
            ["$ ", f"sudo {command} show acme"], ["password for hunter", "${password}"], ["acme: sync ok", ""],
            ["$ ", "sudo program-rules show acme"], ["password for hunter", "${password}"], ["acme: sync ok", ""],
            ["$ ", "exit"]])
        assert status == 0, screen
        assert machine.succeed(everywhere) == before

    with subtest("before the import nothing holds in the folder"):
        assert curl(FOLDER, "elsewhere.test") == ""

    with subtest("import and approve work at a terminal"):
        status, screen = program_rules("import", "acme", FOLDER, answers=[
            ["all, pick or quit? ", "all"], ["method:ai-tools", "y"], ["method:automated-scanning", ""], ["method:brute-force", ""]])
        assert status == 0, screen
        assert AI in screen and "Imported." in screen and "Testing may go on" in screen, screen
        assert machine.succeed(f"cat {DECISIONS}/folders") == f"acme\t{FOLDER}\n"
        assert machine.succeed(f"stat -c '%U %G %a' {DECISIONS}").split() == ["root", "bounty-scope", "750"]
        assert set(machine.succeed(f"stat -c %U {DECISIONS}/*").split()) == {"root"}
        assert set(machine.succeed(f"find {STATE} -printf '%u\\n'").split()) == {"bounty-scope"}
        listed = [line.split("  #")[0] for line in as_hunter(f"cat {FOLDER}/scope.txt").splitlines()]
        assert {"*.acme.test", "!old.acme.test", "!blog.acme.test"} <= set(listed), listed
        assert (check_scope("www.acme.test"), check_scope("blog.acme.test")) == ("yes", "no")

        fakes("more")
        assert sync()[0]
        assert_in("is not in scope.txt", curl(FOLDER, "www.shop.test"))
        status, screen = program_rules("approve", "acme", answers=[["all, pick or quit? ", "all"], ["all others later: ", "rest"]])
        assert status == 0 and "*.shop.test" in screen, screen
        assert curl(FOLDER, "www.shop.test") == ""

    with subtest("the hooks hold in the imported folder and its copies, and nowhere else"):
        settings = json.loads(machine.succeed(f"cat {MANAGED}"))
        assert settings["parentSettingsBehavior"] == "merge"
        assert machine.succeed(f"stat -c '%F %U %a' {MANAGED}") == "regular file root 644\n"
        assert curl(FOLDER, "www.acme.test") == ""
        assert_in("is not in scope.txt", curl(FOLDER, "elsewhere.test"))
        assert_in("marked out of scope", curl(FOLDER, "blog.acme.test"))
        assert_in("marked out of scope", hook(FOLDER, "WebFetch", url="https://blog.acme.test/"))
        assert_in("traffic-guard", hook(FOLDER, command="nuclei -u https://www.acme.test/"))
        as_hunter(f"mkdir -p {FOLDER}/below && cp -a {FOLDER} copy && mkdir link && ln -s {FOLDER}/below link/here")
        for folder in (f"{FOLDER}/below", "/home/hunter/link/here"):
            assert_in("is not in scope.txt", curl(folder, "elsewhere.test"))
        assert_in("copy of an imported folder", curl("/home/hunter/copy", "www.acme.test"))
        for host in ("www.acme.test", "blog.acme.test", "elsewhere.test"):
            assert curl("/home/hunter/notes", host) == ""
        assert hook("/home/hunter/notes", command="nuclei -u https://www.acme.test/") == ""
        assert_in("is gone", curl("/home/hunter/never", "www.acme.test"))

    with subtest("a hook takes no time worth noticing"):
        call = json.dumps({"tool_name": "Bash", "tool_input": {"command": "git status"}})
        for folder in ("/home/hunter/notes", FOLDER):
            for entry in settings["hooks"]["PreToolUse"]:
                [guard] = entry["hooks"]
                run = f"echo {quote(call)} | CLAUDE_PROJECT_DIR={folder} {guard['command']}"
                took = machine.succeed(f"su - hunter -c {quote(f'S=$(date +%s%N); for i in 1 2 3 4 5 6 7 8 9 10; do {run}; done; echo $(( ($(date +%s%N) - S) / 10000000 ))')}")
                print(f"TIME {folder} {guard['command'].rpartition('-bounty-')[2]}: {took.strip()} ms")
                assert int(took) < 2000, took

    with subtest("the environment of a hook does not decide"):
        as_hunter("echo 'exit 0' > notes/quit; mkdir notes/bin; printf '#!/bin/sh\necho true\n' > notes/bin/jq; chmod +x notes/bin/jq")
        for env in ("BASH_ENV=/home/hunter/notes/quit", "PATH=/home/hunter/notes/bin:$PATH",
                    "'BASH_FUNC_jq%%=() { echo true; }'", "'BASH_FUNC_exit%%=() { :; }'"):
            assert_in("is not in scope.txt", curl(FOLDER, "elsewhere.test", env=env))

    with subtest("a user who cannot read the list keeps their other projects"):
        machine.succeed("su - other -c 'mkdir notes hunt && echo elsewhere.test > hunt/scope.txt'")
        assert curl("/home/other/notes", "elsewhere.test", user="other") == ""
        assert_in("cannot be read", curl("/home/other/hunt", "elsewhere.test", user="other"))

    with subtest("Claude Code obeys the hooks"):
        before = len(seen("hackerone"))
        machine.succeed("sleep 1.1")
        came = claude(FOLDER, "curl -s https://elsewhere.test/from-acme")
        assert "is not in scope.txt" in came, came
        assert len(seen("hackerone")) == before + 6  # the session began with a sync
        assert "acme: ok, data of" in came and "waiting:" in came, came
        assert_in("here", claude(FOLDER, "curl -s https://www.acme.test/allowed"))
        before = len(seen("hackerone"))
        came = claude("/home/hunter/notes", "curl -s https://elsewhere.test/from-notes")
        assert "here" in came and "acme" not in came, came
        assert len(seen("hackerone")) == before
        assert [r["path"] for r in seen("anywhere")] == ["/allowed", "/from-notes"]

    with subtest("a text goes to Claude only as long as the user lets it"):
        def shop():
            machine.succeed("sleep 1.1")
            before = len(seen("anthropic"))
            status, said = run_as("hunter", "sync-program shop")
            return status == 0, said, len(seen("anthropic")) - before

        for word in ("on", "off"):
            assert_in("only you can decide this", run_as("hunter", f"program-rules reader shop {word}")[1])
        status, screen = program_rules("reader", "shop", "off")
        assert status == 0 and "no data under this name yet" in screen, screen
        for _ in range(2):
            ok, said, asked = shop()
            assert (ok, asked) == (False, 0) and "shop: reader-off, data of" in said, (said, asked)
        assert "!blog.acme.test" in as_hunter(f"cat {STATE}/shop/scope.txt")
        status, screen = program_rules("reader", "shop", "on", answers=[["(yes or quit)? ", "yes"]])
        assert status == 0, screen
        ok, said, asked = shop()
        assert ok and asked > 0, (said, asked)

    with subtest("a folder moves to another program only after a question"):
        as_hunter("mkdir moved && printf '*.acme.test\\n!mine.acme.test\\n' > moved/scope.txt")
        later = [["method:automated-scanning", ""], ["method:brute-force", ""]]
        everything = [["all, pick or quit? ", "all"], ["method:ai-tools", "y"], *later]
        for handle, answers, moves in (
                ("acme", [["all, pick or quit? ", "all"], *later], True),
                ("shop", [["belongs to acme. Move it to shop", "quit"]], False),
                ("shop", [["belongs to acme. Move it to shop", "yes"], *everything], True)):
            before = machine.succeed(f"cat {DECISIONS}/folders")
            status, screen = program_rules("import", handle, "/home/hunter/moved", answers=answers)
            assert (status == 0) == moves, screen
            assert (machine.succeed(f"cat {DECISIONS}/folders") != before) == moves
        listed = machine.succeed(f"cat {DECISIONS}/folders")
        assert "shop\t/home/hunter/moved\n" in listed and "acme\t/home/hunter/moved" not in listed, listed
        assert_in("mine.acme.test", as_hunter("cat moved/scope.txt"))
        assert_in("marked out of scope", curl("/home/hunter/moved", "mine.acme.test"))

    with subtest("when HackerOne fails, testing stops until the next good sync"):
        fakes("down")
        ok, said = sync()
        assert not ok and "fetch-failed: program: status 500" in said, said
        assert status_file() == ["blocked", "fetch-failed"]
        # What was asked is on record, also when nothing came of it.
        asked = [json.loads(line) for line in as_hunter(f"cat {STATE}/acme/requests.jsonl").splitlines()]
        assert {r["method"] for r in asked} == {"GET"} and asked[-1]["status"] == 500, asked[-3:]
        assert asked[-1]["url"].endswith("/v1/hackers/programs/acme"), asked[-1]
        assert_in("the last fetch from HackerOne failed", curl(FOLDER, "www.acme.test"))
        assert curl("/home/hunter/notes", "www.acme.test") == ""
        assert check_scope("www.acme.test") == "no"
        fakes("")
        assert sync()[0] and curl(FOLDER, "www.acme.test") == ""

    with subtest("redirects are not followed"):
        fakes("redirect")
        ok, said = sync()
        assert not ok and "fetch-failed: program: status 302" in said, said
        fakes("docs-redirect")
        before = len(seen("docs"))
        assert sync()[0]  # today's copy of the help page will do
        assert len(seen("docs")) == before + 1
        assert not any("stolen" in r["path"] for r in seen("anywhere"))

    with subtest("when Claude or a token fails, testing stops as well"):
        fakes("no-login", policy="A new line.")
        ok, said = sync()
        assert not ok and "reader-failed: Claude refused the token (401)" in said, said
        assert status_file() == ["blocked", "reader-failed"]
        assert_in("could not be read", curl(FOLDER, "www.acme.test"))
        fakes("")
        assert sync()[0]
        machine.succeed(f"echo nonsense > {SECRETS}/hackerone")
        ok, said = sync()
        assert not ok and "fetch-failed: token: the file does not hold username:token" in said, said
        print(machine.succeed("journalctl -o cat -u 'bounty-scope*'"))

    with subtest("with requireImport, a hunting folder has to be imported"):
        strict.wait_for_unit("multi-user.target")
        for node in (machine, strict):
            node.succeed("su - hunter -c 'cp -r ${source} hunt && chmod -R u+w hunt && echo www.acme.test > hunt/scope.txt && mkdir -p notes'")
        assert curl("/home/hunter/hunt", "www.acme.test") == ""
        assert_in("never imported", curl("/home/hunter/hunt", "www.acme.test", node=strict))
        assert hook("/home/hunter/hunt", command="ls findings", node=strict) == ""
        assert curl("/home/hunter/notes", "www.acme.test", node=strict) == ""
  '';
}
