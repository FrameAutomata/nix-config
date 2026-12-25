# Unit settings shared by the services here that handle other people's input
# (millhand.nix, traceway.nix, traceway-sre-agent.nix). A plain attrset, the
# secret-option.nix idiom. Each unit adds its own user, capabilities and
# syscall filter, and overrides what it cannot live with, saying why.
{
  # Everything that is not the public internet, except loopback and IPv6. For
  # IPAddressDeny; a unit using it also gives up AF_INET6 (see boardUser in
  # millhand.nix for why denying ::/0 is not the same thing).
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
  ];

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
}
