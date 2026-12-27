# What the Traceway VM tests share: a machine running modules/homelab's Traceway
# and collector, and the start of a test script, up to a logged-in session.
let
  token = "0123456789abcdef0123456789abcdef";
  email = "admin@example.org";
  password = "vm-only-password";
in
{
  inherit email password;

  node =
    { lib, pkgs, ... }:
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

      systemd.services.bootstrap-file = {
        requiredBy = [ "traceway.service" ];
        before = [ "traceway.service" ];
        serviceConfig.Type = "oneshot";
        script = ''
          hash=$(${lib.getExe pkgs.mkpasswd} -m bcrypt -R 10 ${password})
          cat > /run/bootstrap.yaml <<EOF
          organization: { name: Home }
          users:
            - { email: ${email}, role: owner, passwordHash: '$hash' }
          projects:
            - { name: machine, framework: opentelemetry, token: ${token} }
          EOF
        '';
      };
    };

  helpers = ''
    import json
    import time

    url = "http://127.0.0.1:8790"

    def api(path, body, bearer=None):
        auth = f"-H 'Authorization: Bearer {bearer}'" if bearer else ""
        machine.succeed(f"cat > /tmp/body <<'EOF'\n{json.dumps(body)}\nEOF")
        return json.loads(machine.succeed(
            f"curl -sf -X POST '{url}/api/{path}' -H 'Content-Type: application/json' {auth} -d @/tmp/body"
        ))

    machine.wait_for_unit("traceway.service")
    machine.wait_for_unit("opentelemetry-collector.service")
    # without a saved position the receivers read from now on, not from boot
    machine.wait_until_succeeds("test $(pgrep -c journalctl) -ge 3", timeout=30)
    machine.succeed("sleep 1")
    login = api("login", {"email": "${email}", "password": "${password}"})
    session = login["token"]
    project = login["projects"][0]["id"]

  '';
}
