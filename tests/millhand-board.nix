# A real Millhand board, with Millhand's own packages, and the form filler beside
# it: that `millhand-forms` and `millhand-check` work, which addresses and which
# of the host's sockets a board can reach, and that a key given to `millhand-log`
# reads that board's log and nothing else.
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
        household.members = [ "guest" ];
        lanPorts.ssh.tcp = config.services.openssh.ports;
        services.millhand = {
          enable = true;
          package = millhand.packages.${pkgs.stdenv.hostPlatform.system}.board;
          formFiller = millhand.packages.${pkgs.stdenv.hostPlatform.system}.form-filler;
          oauth2KeyFile = pkgs.writeText "env" "";
        };
      };
      users.groups.nginx = { };
      # As the server's own: passwords for what is on the home network.
      services.openssh = {
        enable = true;
        openFirewall = false;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
        };
        extraConfig = ''
          Match Address 127.0.0.1,::1
            PasswordAuthentication yes
            KbdInteractiveAuthentication yes
        '';
      };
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
    import re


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

    # A key for a board's log.
    server.wait_for_unit("sshd")
    server.succeed("mkdir -m 700 /root/keys; for k in one two; do ssh-keygen -q -t ed25519 -N \"\" -C pat@laptop -f /root/keys/$k; done")
    one = server.succeed("cat /root/keys/one.pub").strip()
    ssh = "ssh -i /root/keys/{} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new {} millhand-log@127.0.0.1 {} 2>&1 </dev/null"

    def read(key="one", options="", asked=""):
        return server.execute(ssh.format(key, options, asked))

    theirs = "/var/lib/private/millhand/guest/checkout"
    server.succeed(
        f"mkdir -p {checkout}/career-ops/output {theirs}/career-ops/output",
        f"printf 'Globex: no résumé\033[2J\\302\\302\\233\\2332J\\n' > {checkout}/career-ops/output/packets.log",
        f"echo Initech > {theirs}/career-ops/output/packets.log",
        "sed 's/8801/8802/' /var/lib/millhand-boards/operator.env > /var/lib/millhand-boards/guest.env",
    )
    refused = "Permission denied (publickey)."
    assert refused in read()[1], "nobody has a key yet"
    assert "not an ssh-ed25519 public key" in server.fail("millhand-log operator on 'command=\"id\" ssh-ed25519 AAAA' 2>&1")
    assert "has no board" in server.fail(f"rm /var/lib/millhand-boards/guest.env; millhand-log guest on '{one}' 2>&1")
    server.succeed("sed 's/8801/8802/' /var/lib/millhand-boards/operator.env > /var/lib/millhand-boards/guest.env")
    server.succeed(f"millhand-log operator on '{one}'")
    assert "already reads operator's log" in server.fail(f"millhand-log guest on '{one}' 2>&1")
    server.succeed("grep -c . /var/lib/millhand-log/keys | grep -qx 1")
    server.fail("grep -q pat@laptop /var/lib/millhand-log/keys")

    settings("ExecStart=\nExecStart=/run/current-system/sw/bin/true", "millhand-packets@")
    server.succeed("systemctl start millhand-packets@operator")
    settings("", "millhand-packets@")
    status, plain = read()
    print(plain)
    assert status == 0 and "Globex: no résumé[2J" in plain and not set("\033\x9b") & set(plain), plain
    assert re.search(r"^\d{4}-\d\d-\d\dT.* Finished Build", plain, re.M), "when the last build was"
    assert "ActiveState=" in plain and "Initech" not in plain and "board-password" not in plain
    # Whatever it is asked for, the answer is the same one.
    for options, asked in (("", "id"), ("", "guest"), ("", "'operator; id'"), ("-t", "bash"), ("-s", "sftp")):
        status, said = read(options=options, asked=asked)
        assert "Globex" in said and "uid=" not in said and "Initech" not in said, said
    assert "open failed" in read(options="-W 127.0.0.1:9000")[1], "a way into the server's network"
    assert refused in read("two")[1]
    # The account itself: no password, no other command as root, none as another board.
    server.succeed("getent shadow millhand-log | cut -d: -f2 | grep -q '^!'")
    sudo = "setpriv --reuid=millhand-log --regid=millhand-log --clear-groups /run/wrappers/bin/sudo -n "
    server.fail(sudo + "id", sudo + "/run/current-system/sw/bin/millhand-list")
    show = server.succeed("sudo -l -U millhand-log | grep -o '/nix/store/.*millhand-log-show'").strip()
    assert "log access is off for guest" in server.fail(f"{sudo}{show} guest 2>&1")
    assert "not a household member" in server.fail(f"{sudo}{show} ../operator 2>&1")
    # A board whose log leads somewhere else shows nothing that isn't its own.
    for secret in ("/etc/shadow", "/var/lib/millhand-boards/operator.env", f"{theirs}/career-ops/output/packets.log"):
        server.succeed(f"ln -sf {secret} {checkout}/career-ops/output/packets.log")
        status, said = read()
        assert status != 0 and "cannot open" in said and "root:" not in said, said
        assert "board-password" not in said and "Initech" not in said, said
    server.succeed(f"rm {checkout}/career-ops/output/packets.log")
    assert "No such file" in read()[1]
    # One key for each board, a new one in place of the last; off, or no board, is no way in.
    server.succeed("millhand-log operator on $(cat /root/keys/two.pub)")
    assert refused in read()[1] and "No such file" in read("two")[1]
    server.succeed("millhand-log guest on $(cat /root/keys/one.pub)")
    assert "Initech" in read()[1] and "Initech" not in read("two")[1]
    listed = "millhand-list | awk '$1 == \"operator\" {print $8}'"
    assert server.succeed(listed).strip() == "on"
    server.succeed("millhand-log operator off")
    assert server.succeed(listed).strip() == "off"
    # Nor over a connection that was open before the key was replaced.
    held = "-o ControlMaster=auto -o ControlPersist=yes -o ControlPath=/root/keys/held"
    assert "Initech" in read(options=held)[1]
    server.succeed("ssh -o ControlPath=/root/keys/held -O check millhand-log@127.0.0.1")
    server.succeed("millhand-log guest on $(cat /root/keys/two.pub)")
    server.wait_until_fails("ssh -o ControlPath=/root/keys/held -O check millhand-log@127.0.0.1", timeout=10)
    assert "Initech" in read("two")[1]
    server.execute("millhand-detach guest")   # stops at nginx, which isn't here
    assert refused in read("two")[1]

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
