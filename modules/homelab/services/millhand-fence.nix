# What every Millhand unit is held to, the boards (millhand.nix) and the form
# filler (millhand-forms.nix) alike.
{
  hardening = {
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectProc = "invisible";
    ProtectClock = true;
    ProtectHostname = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    SystemCallArchitectures = "native";
    UMask = "0077";
  };

  # DNS is not cut only because the host's resolvers are public
  # (networking.nameservers = homelab.upstreamDNS): a LAN resolver there would
  # be fenced for any lookup that does not go through nsncd.
  privateNetworks = [
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "169.254.0.0/16"
    "100.64.0.0/10"
    # One-way traffic still reaches every LAN device: Wake-on-LAN, SSDP,
    # devices that take broadcast commands.
    "224.0.0.0/4"
    "255.255.255.255/32"
    # The units here may not open an IPv6 socket, but io_uring opens one
    # without the system call that RestrictAddressFamilies filters.
    "::/0"
  ];
}
