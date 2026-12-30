# A real Millhand board, with Millhand's own packages, and the form filler beside
# it: that `millhand-forms` and `millhand-check` work, and which addresses and
# which of the host's sockets a board can reach.
{ millhand }:

{
  name = "millhand-board";

  nodes.server =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      board = config.systemd.services."millhand-ui@";
    in
    {
      imports = [ ../modules/homelab ];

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
          package = millhand.packages.${pkgs.stdenv.hostPlatform.system}.board;
          formFiller = millhand.packages.${pkgs.stdenv.hostPlatform.system}.form-filler;
          oauth2KeyFile = pkgs.writeText "env" "";
        };
      };
      users.groups.nginx = { };
      systemd.services.oauth2-proxy.enable = false;

      virtualisation = {
        memorySize = 3072;
        cores = 4;
      };
      networking.interfaces.eth1.ipv4.addresses = [
        {
          address = "203.0.113.1";
          prefixLength = 24;
        }
        {
          address = "192.168.77.1";
          prefixLength = 24;
        }
      ];

      # A board to the letter, asking what it can reach instead.
      systemd.services."board-probe@" = {
        inherit (board) environment;
        serviceConfig = board.serviceConfig // {
          Type = "oneshot";
          Restart = "no";
          ExecStart = "${lib.getExe pkgs.python3} ${./millhand-board-probe.py}";
        };
      };
      services.tailscale.enable = true;
      # Something of the household's, on every address of this machine.
      systemd.services.house = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${lib.getExe pkgs.python3} -m http.server --bind :: 9000 --directory /var/empty";
      };
    };

  testScript = ''
    import json


    def settings(text, unit):
        """The unit with something changed, until the next call."""
        at = f"/run/systemd/system/{unit}.service.d"
        server.succeed(f"mkdir -p {at}; printf '%s' '[Service]\n{text}\n' > {at}/test.conf; systemctl daemon-reload")


    server.wait_for_unit("sockets.target")
    server.wait_for_unit("tailscaled")
    server.wait_for_open_port(9000)
    checkout = "/var/lib/private/millhand/operator/checkout"
    server.succeed(
        f"mkdir -p {checkout} && cp -r --no-preserve=mode ${millhand}/. {checkout}/",
        f"mkdir -p {checkout}/config {checkout}/career-ops && echo '# Pat Doe' > {checkout}/career-ops/cv.md",
        f"printf 'filter:\n  never_apply: [Initech]\n' > {checkout}/config/search.yml",
        "printf '%s\n' GITHUB_LOGIN=pat JOB_SEARCH_REPO=pat/jobs PORT=8801 UI_PASSWORD=board-password GH_TOKEN=token"
        " > /var/lib/millhand-boards/operator.env",
    )
    assert "turn owner mode on first" in server.fail("millhand-forms operator on 2>&1")
    server.succeed("millhand-owner operator on")

    def forms():
        """What the board's own page is told, and what the admin is."""
        server.wait_for_open_port(8801, timeout=120)
        page = json.loads(server.succeed("curl -sf -u :board-password -H 'X-Millhand-Login: pat' http://127.0.0.1:8801/api/capabilities"))
        [said] = [line for line in server.succeed("millhand-check operator 2>&1").splitlines() if line.startswith("application:")]
        return page["features"]["application"]["available"], said

    available, said = forms()
    assert not available and said.startswith("application: not on a board."), said
    print(server.succeed("millhand-forms operator on 2>&1; millhand-list"))
    assert forms() == (True, "application: ready")
    settings("ExecStart=\nExecStart=/run/current-system/sw/bin/false", "millhand-forms@")
    assert forms()[1].startswith("application: not ready"), "one that is down"
    settings("", "millhand-forms@")
    server.succeed("systemctl reset-failed; millhand-forms operator off")
    assert not forms()[0]
    # Without an owner nobody could approve a form, or stop one.
    server.succeed("echo PACKETS_HOUR=0 >> /var/lib/millhand-boards/operator.env; millhand-owner operator off")
    server.succeed("systemctl start millhand-packets")
    server.fail("test -e /var/lib/millhand-packets/operator")
    assert "turn owner mode on first" in server.fail("millhand-packets operator now 2>&1")
    server.succeed("millhand-owner operator on; systemctl reset-failed millhand-ui@operator")
    server.execute("systemctl start millhand-packets")   # which has no AI key to build with
    server.succeed("test -e /var/lib/millhand-packets/operator")
    server.succeed(f"mv {checkout}/pipeline/form_runner.py /tmp/")
    assert "can't use the form filler yet" in server.succeed("millhand-forms operator on 2>&1; systemctl reset-failed millhand-ui@operator")
    server.succeed(f"mv /tmp/form_runner.py {checkout}/pipeline/")
    assert "can't use" not in server.succeed("millhand-forms operator on 2>&1; millhand-forms operator off")

    def probed():
        server.succeed("systemctl start board-probe@operator")
        return json.loads(server.succeed("journalctl -u board-probe@operator -o cat --no-pager | grep '^{' | tail -1"))

    found = probed()
    assert found["sockets"] == {
        "/run/millhand-forms/socket": "reached",
        "/nix/var/nix/daemon-socket/socket": "PermissionError",
        "/run/tailscale/tailscaled.sock": "PermissionError",
    }, found
    assert found["tcp"] == {"203.0.113.1:9000": "reached", "192.168.77.1:9000": "TimeoutError", "::1:9000": "OSError"}, found
    # Not even once tailscaled was down and is back, for a board that was up all along.
    def tailnet():
        """What a running board sees where tailscaled's socket is."""
        board = server.succeed("systemctl show -P MainPID millhand-ui@operator").strip()
        return server.succeed(f"nsenter -t {board} -m /run/current-system/sw/bin/ls -A /run/tailscale").split()

    assert tailnet() == []
    for down in ("systemctl restart tailscaled", "systemctl kill -s KILL tailscaled",
                 "systemctl stop tailscaled; systemctl restart millhand-ui@operator; systemctl start tailscaled"):
        server.succeed(down)
        server.wait_until_succeeds("curl -sf --unix-socket /run/tailscale/tailscaled.sock http://local-tailscaled.sock/localapi/v0/status", timeout=60)
        assert tailnet() == [], down
    # And the test can tell; and ::/0 holds where a socket was opened some other way.
    settings("InaccessiblePaths=\nRestrictAddressFamilies=\nRestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX", "board-probe@")
    found = probed()
    assert set(found["sockets"].values()) == {"reached"}, found
    assert found["tcp"]["::1:9000"] != "reached", found
  '';
}
