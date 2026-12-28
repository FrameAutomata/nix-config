# Applies the alert rules the way a person does, breaks things, and reads what
# ntfy was sent. The rules under test are the real ones: where one needs time to
# pass, the clock is moved instead.
let
  traceway = import ./traceway-vm.nix;
in
{
  name = "alerts";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ traceway.node ];

      homelab.services.ntfy.enable = true;
      homelab.services.ntfy.privateUnits = [ "diary" ];
      systemd.services."diary@" = {
        onFailure = [ "homelab-notify@%N.service" ];
        serviceConfig.Type = "oneshot";
        script = "echo leakedline; exit 1";
      };
      systemd.services.copier = {
        onFailure = [ "homelab-notify@copier.service" ];
        serviceConfig.Type = "oneshot";
        script = "echo 'error: open /var/lib/private/millhand/leakedname/reports/001-leakedcorp.md: denied'; exit 1";
      };
      # this script asks far more often than a phone does
      services.ntfy-sh.settings.visitor-request-limit-exempt-hosts = "127.0.0.1";
      systemd.services.traceway.environment.NOTIFICATION_POLL_SECONDS = "5";

      # units nobody registered with ntfy
      systemd.services.stray = {
        # systemd forgets a finished unit that nothing refers to
        startAt = "2099-01-01";
        serviceConfig.Type = "oneshot";
        script = "test -e /run/fixed";
      };
      systemd.services."board@".serviceConfig.ExecStart = "${pkgs.coreutils}/bin/false";
      virtualisation.fileSystems."/mnt/broken" = {
        device = "tmpfs";
        fsType = "tmpfs";
        options = [
          "noauto"
          "no-such-option"
        ];
      };
    };

  testScript = traceway.helpers + ''
    import time

    HOUSEHOLD, SRE = "homelab", "homelab-sre"

    def pushes(topic):
        lines = machine.succeed(f"curl -sf 'http://127.0.0.1:2586/{topic}/json?poll=1&since=all'").splitlines()
        return [json.loads(line) for line in lines]

    def matching(topic, title, text=""):
        return [p for p in pushes(topic) if p.get("title") == title and text in p["message"]]

    def wait_for_push(topic, title, text="", timeout=40):
        for _ in range(timeout):
            if found := matching(topic, title, text):
                return found[0]
            time.sleep(1)
        print(json.dumps(pushes(topic), indent=1))
        raise Exception(f"no {title!r} with {text!r} on {topic}")

    def issues():
        body = {"fromDate": "2000-01-01T00:00:00Z", "toDate": "2100-01-01T00:00:00Z",
                "orderBy": "last_seen", "pagination": {"page": 1, "pageSize": 50}}
        found = api(f"exception-stack-traces?projectId={project}", body, session)["data"]
        return {issue["stackTrace"]: issue["count"] for issue in found}

    def wait_for_issues(expected, timeout=60):
        for _ in range(timeout):
            if issues() == expected:
                return
            time.sleep(1)
        raise Exception(f"expected {expected}, got {issues()}")

    def apply(arguments=""):
        return machine.succeed(
            f"printf '%s\n' ${traceway.email} ${traceway.password} | traceway-alerts {arguments} 2>&1")

    def move_clock(minutes):
        machine.succeed(f"date -s '+{minutes} minutes'")

    machine.wait_for_unit("ntfy-sh.service")
    # to the "no metrics" rule, none yet is the same as none any more
    machine.wait_until_succeeds("journalctl -u traceway | grep -q '| 200 |.*/otel/v1/metrics'", timeout=40)

    with subtest("the declared channels deliver, and applying twice adds nothing"):
        first = apply("--test")
        print(first)
        assert "updated:" not in first
        for topic in [HOUSEHOLD, SRE]:
            wait_for_push(topic, "Test", "Traceway Test Notification")
        second = apply()
        assert "created:" not in second and second.count("updated:") == first.count("created:"), second
        machine.fail("printf 'x@example.org\nwrong\n' | traceway-alerts")

    with subtest("a watched unit pushes at once and becomes one Issue"):
        machine.fail("systemctl start alert-test")
        push = wait_for_push(HOUSEHOLD, "machine: alert-test failed", "Failing on purpose")
        push = wait_for_push(SRE, "A watched unit failed", "alert-test.service failed")
        print(push)
        assert push["priority"] == 4 and "https://traceway.home.test/issues/" in push["message"]
        machine.fail("systemctl start alert-test")
        wait_for_issues({"alert-test.service failed": 2})
        assert len(matching(SRE, "A watched unit failed")) == 1

    with subtest("other units reach the household topic, without instance names"):
        machine.fail("systemctl start stray")
        machine.succeed("systemctl start board@leakinstance")
        machine.fail("systemctl start mnt-broken.mount")
        for unit in ["stray.service", "board@<instance>.service", "mnt-broken.mount"]:
            print(wait_for_push(HOUSEHOLD, "A unit failed", unit))
        assert not matching(HOUSEHOLD, "A unit failed", "alert-test"), "reported twice"
        assert "leakinstance" not in json.dumps(pushes(HOUSEHOLD) + pushes(SRE))
        wait_for_issues({"alert-test.service failed": 2})

    with subtest("a full disk alerts, and says when it is over"):
        machine.succeed("fallocate -l $(df --output=avail -B1 / | awk 'NR==2 {printf \"%d\", $1 * 0.95}') /filler")
        print(machine.succeed("df -h /"), wait_for_push(HOUSEHOLD, "Disk filling up: /"))
        machine.succeed("rm /filler")
        push = wait_for_push(HOUSEHOLD, "Over: Disk filling up: /")
        assert push["priority"] == 3 or "priority" not in push

    with subtest("a fixed unit says so"):
        machine.succeed("touch /run/fixed; systemctl start stray")
        time.sleep(6)
        move_clock(6)
        wait_for_push(HOUSEHOLD, "Over: A unit failed", "stray.service")

    with subtest("a failed unit that systemd forgot is closed after an hour"):
        machine.succeed("systemctl reset-failed board@leakinstance")
        for _ in range(4):
            time.sleep(11)
            move_clock(25)
        wait_for_push(HOUSEHOLD, "Over: A unit failed", "board@<instance>.service")

    with subtest("a private unit's alert leaves its log lines out"):
        machine.fail("systemctl start diary@one")
        push = wait_for_push(HOUSEHOLD, "machine: diary@one failed", "journalctl -u 'diary@one'")
        print(push)
        command = push["message"].split("sudo ")[1]
        machine.fail("systemctl start diary@one")
        assert machine.succeed(command + " -o cat | grep -c leakedline").strip() == "1"
        assert machine.succeed("journalctl -u diary@one -o cat | grep -c leakedline").strip() == "2"
        machine.fail("systemctl start copier")
        wait_for_push(HOUSEHOLD, "machine: copier failed", "error: open /var/lib/private/millhand/<path>: denied")
        assert "leaked" not in json.dumps(pushes(HOUSEHOLD) + pushes(SRE))

    with subtest("ntfy does not need Traceway, and Traceway catches up"):
        machine.succeed("systemctl stop traceway opentelemetry-collector")
        machine.fail("systemctl start alert-test")
        machine.wait_until_succeeds(
            "test $(curl -sf 'http://127.0.0.1:2586/homelab/json?poll=1&since=all' | grep -c 'alert-test failed') -eq 3", timeout=20)
        machine.succeed("systemctl start traceway opentelemetry-collector")
        wait_for_issues({"alert-test.service failed": 3})
        assert len(matching(SRE, "A watched unit failed")) == 1

    with subtest("a silent collector is noticed"):
        assert not matching(HOUSEHOLD, "No metrics from the server")
        machine.succeed("systemctl stop opentelemetry-collector")
        move_clock(31)
        print(wait_for_push(HOUSEHOLD, "No metrics from the server"))
  '';
}
