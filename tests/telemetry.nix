# Boots modules/homelab's Traceway and collector and reads the result back
# through Traceway's own API: what must arrive does, and planted private data
# does not. Every planted secret contains "leak", so one check covers them all.
let
  token = "0123456789abcdef0123456789abcdef";
  password = "vm-only-password";
in
{ lib, ... }:
{
  name = "telemetry";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ ../modules/homelab ];

      virtualisation.memorySize = 4096;
      networking.firewall.enable = false;

      homelab = {
        baseDomain = "home.test";
        lanCIDR = "192.168.1.0/24";
        lanIP = "192.168.1.1";
        lanInterface = "eth1";
        tailnetIP = "100.64.0.1";
        user = "operator";
        timeZone = "UTC";
        # the vhosts need a DNS-01 certificate, which a VM cannot get
        nginx.enable = false;
        household.members = [ "leakymember" ];
        services.traceway = {
          enable = true;
          environmentFile = pkgs.writeText "env" "JWT_SECRET=${lib.strings.replicate 40 "x"}";
          bootstrapFile = "/run/bootstrap.yaml";
        };
        services.otel-collector = {
          enable = true;
          environmentFile = pkgs.writeText "env" "TRACEWAY_TOKEN=${token}";
        };
      };

      services.opentelemetry-collector.settings.receivers = {
        host_metrics.collection_interval = lib.mkForce "5s";
        systemd.collection_interval = lib.mkForce "5s";
      };

      # a VM has no time server to confirm its clock with
      systemd.tmpfiles.rules = [
        "d /run/systemd/timesync 0755 root root -"
        "f /run/systemd/timesync/synchronized 0644 root root -"
      ];

      systemd.services = {
        bootstrap-file = {
          requiredBy = [ "traceway.service" ];
          before = [ "traceway.service" ];
          serviceConfig.Type = "oneshot";
          script = ''
            hash=$(${lib.getExe pkgs.mkpasswd} -m bcrypt -R 10 ${password})
            cat > /run/bootstrap.yaml <<EOF
            organization: { name: Home }
            users:
              - { email: admin@example.org, role: owner, passwordHash: '$hash' }
            projects:
              - { name: machine, framework: opentelemetry, token: ${token} }
            EOF
          '';
        };

        # stands in for a unit on the allowlist
        duckdns = {
          serviceConfig.Type = "oneshot";
          script = ''
            echo 'canary-unit'
            echo 'mail leak.person@example.org or leak@sub.example.co.uk'
            echo 'from 203.0.113.77 and 2001:db8:1ea:cafe::beef and ::ffff:203.0.113.78 at aa:bb:cc:dd:ee:ff'
            echo 'token=leak-1 "api_key": "leak-2" password: leak-3 Authorization: Bearer leak-4-leak-4'
            echo 'jwt eyJhbGciOiJIUzI1NiJ9.eyJsZWFrIjoxfQ.leak-5 pat ghp_leak6leak6leak6'
            echo 'GET https://leakuser:leak-7@example.org/update?domains=leak-8&token=leak-9 done'
            echo 'open /home/leakhome/notes and /mnt/media/Private/someone/leak file.pdf'
            echo 'Device: /dev/sda, S/N:LEAK10, WWN:5-leak11-1, /dev/disk/by-id/ata-LEAK12'
            echo 'hello LeakyMember, for user leakname'
            echo 'kept: connect to 127.0.0.1:8222 at 12:34:56 failed on pci 0000:01:00.0'
            printf 'leak%.0s' {1..2000}
          '';
        };

        headscale = {
          serviceConfig.Type = "oneshot";
          script = ''
            echo '2026-12-26T22:31:07-06:00 INF leak: a line below warning'
            echo '2026-12-26T22:31:07-06:00 WRN canary-headscale error="no route to 203.0.113.9" node.name=leak-phone user="leak person"'
          '';
        };

        # stands in for a unit that is not on the allowlist
        vaultwarden = {
          serviceConfig.Type = "oneshot";
          script = "echo 'leak: excluded unit'";
        };

        "millhand-ui@" = {
          description = "Millhand board (%i)";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.coreutils}/bin/false";
          };
        };
      };

      services.nginx = {
        enable = true;
        virtualHosts."app.home.test".locations."/".proxyPass = "http://127.0.0.1:9";
      };
    };

  testScript = ''
    import json
    import time

    url = "http://127.0.0.1:8790"

    def api(path, body, bearer=None):
        auth = f"-H 'Authorization: Bearer {bearer}'" if bearer else ""
        machine.succeed(f"cat > /tmp/body <<'EOF'\n{json.dumps(body)}\nEOF")
        return json.loads(machine.succeed(
            f"curl -sf -X POST '{url}/api/{path}' -H 'Content-Type: application/json' {auth} -d @/tmp/body"
        ))

    def window():
        return ("2000-01-01T00:00:00Z", "2100-01-01T00:00:00Z")

    def logs():
        start, end = window()
        body = {"fromDate": start, "toDate": end, "orderBy": "timestamp",
                "sortDirection": "desc", "pagination": {"page": 1, "pageSize": 500}}
        return api(f"logs?projectId={project}", body, session)["data"]

    def wait_for_log(text, timeout=25):
        for _ in range(timeout):
            if text in json.dumps(logs()):
                return
            time.sleep(1)
        print(json.dumps(logs(), indent=1))
        raise Exception(f"{text!r} never arrived")

    def metric(name, group_by):
        now = int(machine.succeed("date +%s"))
        stamp = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
        body = {"from": stamp(now - 600), "to": stamp(now + 60), "wholeRange": True,
                "queries": [{"name": name, "aggregation": "max", "groupBy": group_by}]}
        series = api(f"metrics/query?projectId={project}", body, session)["results"][0]["series"]
        return {key: points[-1]["value"] for key, points in series.items() if points}

    machine.wait_for_unit("traceway.service")
    machine.wait_for_unit("opentelemetry-collector.service")
    machine.wait_for_unit("nginx.service")
    # without a saved position the receivers read from now on, not from boot
    machine.wait_until_succeeds("test $(pgrep -c journalctl) -ge 3", timeout=30)
    machine.succeed("sleep 1")
    login = api("login", {"email": "admin@example.org", "password": "${password}"})
    session = login["token"]
    project = login["projects"][0]["id"]

    with subtest("allowed units arrive, and nothing private with them"):
        machine.succeed("systemctl start duckdns headscale vaultwarden")
        machine.fail("systemctl start millhand-ui@leakinstance")
        machine.succeed("curl -s -H 'Host: app.home.test' -e http://leak.test/ 'http://127.0.0.1/leak/path?q=leak'")
        machine.succeed("echo '<3>canary-kernel 203.0.113.80' > /dev/kmsg")
        for canary in ["canary-unit", "canary-headscale", "canary-kernel", "Connection refused", "millhand-ui@<instance>.service: Failed"]:
            wait_for_log(canary)
        stored = logs()
        print(json.dumps([[r["serviceName"], r["severityText"], r["body"]] for r in stored], indent=1))
        text = json.dumps(stored).lower()
        for private in ["leak", "203.0.113", "2001:db8", "aa:bb:cc", "[gin]", "_cmdline", "_machine_id"]:
            assert private not in text, f"{private!r} was stored"
        assert "localhost:8222 at 12:34:56 failed on pci 0000:01:00.0" in text
        assert "over 4 kib" in text
        assert 'upstream: \\"http://localhost:9\\"' in text
        assert "error:" in text and "no route to <ip>" in text
        severity = {r["serviceName"]: r["severityText"] for r in stored if "canary" in r["body"] or "refused" in r["body"]}
        assert severity == {"duckdns": "INFO", "headscale": "WARN", "kernel": "ERROR", "nginx": "ERROR"}, severity

    with subtest("host metrics and unit states arrive"):
        machine.wait_until_succeeds("sleep 12", timeout=30)
        assert "/" in metric("system.filesystem.utilization", "mountpoint")
        assert "used" in metric("system.memory.usage", "state")
        assert 0 <= metric("system.cpu.utilization", "state")["idle"] <= 1
        units = metric("systemd.unit.state", "systemd.unit.name")
        print(units)
        assert units["millhand-ui@<instance>.service"] == 1
        assert units["nginx.service"] == 0
        assert "leak" not in json.dumps(units)

    with subtest("a stopped Traceway loses nothing"):
        machine.succeed("systemctl stop traceway")
        machine.succeed("systemd-run --wait --unit=smartd echo canary-while-stopped")
        time.sleep(8)
        machine.succeed("systemctl restart opentelemetry-collector")
        time.sleep(2)
        machine.succeed("systemctl start traceway")
        wait_for_log("canary-while-stopped")

    with subtest("only loopback reaches Traceway, and both stay in their limits"):
        address = machine.succeed("ip -4 -o addr show eth1 | awk '{print $4}' | cut -d/ -f1").strip()
        machine.succeed(f"curl -sf -m 5 {url}/health")
        machine.succeed(f"curl -s -m 5 http://{address}:80")
        machine.fail(f"curl -s -m 5 http://{address}:8790/health")
        for unit, limit in [("traceway", 3 * 1024**3), ("opentelemetry-collector", 256 * 1024**2)]:
            shown = dict(line.split("=") for line in machine.succeed(
                f"systemctl show {unit} -p MemoryMax,MemorySwapMax,MemoryPeak,NRestarts").split())
            print(unit, shown)
            assert int(shown["MemoryMax"]) == limit and shown["MemorySwapMax"] == "0"
            assert shown["NRestarts"] == "0"

    print(machine.succeed("journalctl -u opentelemetry-collector -u traceway -p info --no-pager -o cat | grep -vE 'GIN|migrations' | tail -40"))
    print(machine.succeed("systemd-analyze security traceway opentelemetry-collector --no-pager | tail -5; ls -la /var/lib/private/traceway /var/lib/private/opentelemetry-collector/storage"))
  '';
}
