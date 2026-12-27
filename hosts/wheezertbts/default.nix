{
  config,
  lib,
  pkgs,
  ...
}:

let
  site = import ../../site.nix;
in

{
  imports = [
    ./hardware-configuration.nix
    ./filesystems.nix
    ./tv.nix # living-room TV seat on the GTX 1650's HDMI
    ../../modules/common
    ../../modules/common/nvidia.nix
    ../../modules/homelab
  ];

  networking.hostName = "wheezertbts";

  # 26.05 marked Immich 2.x insecure (end of life upstream; 3.x is 26.11-only)
  # after this box was already running 2.7.5. Permitted so the 2026-12 bump
  # could land Headscale 0.29.8, which Tailscale 1.106 clients need. Delete
  # this when the host moves to 26.11 and Immich to 3.x.
  nixpkgs.config.permittedInsecurePackages = [ "immich-2.7.5" ];

  age.secrets.duckdns-token.file = ./secrets/duckdns-token.age;
  age.secrets.surfshark-wg.file = ./secrets/surfshark-wg.age;
  age.secrets.vaultwarden-admin.file = ./secrets/vaultwarden-admin.age;
  age.secrets.restic-password.file = ./secrets/restic-password.age;
  age.secrets.b2-env.file = ./secrets/b2-env.age;
  age.secrets.millhand-oauth2.file = ./secrets/millhand-oauth2.age;
  age.secrets.traceway-env.file = ./secrets/traceway-env.age;
  age.secrets.traceway-bootstrap.file = ./secrets/traceway-bootstrap.age;
  age.secrets.otel-collector-env.file = ./secrets/otel-collector-env.age;

  homelab = {
    inherit (site)
      baseDomain
      lanCIDR
      lanIP
      timeZone
      ;
    lanInterface = "enp3s0";
    tailnetIP = "100.64.0.1";
    user = "wheezertbts";
    # Admin SSH is host topology, not a household service: modules/common
    # runs sshd and leaves reachability to the consuming config (here).
    # For THIS box specifically — it is single-NIC, so enp3s0 carries LAN
    # traffic AND anything the gateway routes in. Inbound reachability is
    # therefore governed by the gateway (no IPv4 port-forward; inbound IPv6
    # blocked, verified from outside 2026-07-27), not by this rule. What the
    # rule buys is keeping :22 off wlp4s0 if that adapter ever comes up on
    # some other network. Remote admin rides the tailnet.
    # derived, not [ 22 ]: upstream's openFirewall tracks services.openssh.ports
    # (sshd.nix), so hardcoding would silently desync if that port ever moves
    lanPorts.ssh.tcp = config.services.openssh.ports;
    services = {
      adguard.enable = true;
      jellyfin.enable = true;
      immich.enable = true;
      audiobookshelf.enable = true;
      samba.enable = true;
      headscale.enable = true;
      duckdns.enable = true;
      prowlarr.enable = true;
      sonarr.enable = true;
      radarr.enable = true;
      lidarr.enable = true;
      aurral.enable = true;
      jellyseerr.enable = true;
      # Surfshark manual WireGuard (us-dal); the .age holds the keys, these
      # are the non-secret halves of the same config
      wireguard-netns = {
        enable = true;
        configFile = config.age.secrets.surfshark-wg.path;
        privateIP = "10.14.0.2/16";
        dnsIPs = [
          "162.252.172.57"
          "149.154.159.92"
        ];
      };
      qbittorrent.enable = true;
      vaultwarden = {
        enable = true;
        # open registration during household onboarding — flip off once the
        # roommates have accounts (plan §8)
        allowSignups = true;
      };
      navidrome.enable = true;
      filebrowser.enable = true;
      homepage.enable = true;
      uptime-kuma.enable = true;
      backup = {
        enable = true;
        # offsite copy of the local repo; the bucket's lifecycle rule is
        # "keep only the last version" so prune actually reclaims space
        b2 = {
          enable = true;
          repository = "s3:s3.us-east-005.backblazeb2.com/wheezertbts-restic-a7f2";
        };
      };
      scrutiny.enable = true;
      ntfy.enable = true;
      traceway.enable = true;
      otel-collector.enable = true;
      welcome.enable = true;
      # One sign-in page for every household member's job board; who has a
      # board is runtime state (`millhand-attach`), never this public file.
      millhand.enable = true;
    };
    # The admin is a member automatically; members holds only the roommates.
    # Handles are agreed nicknames (this repo is public) and become unix
    # account names, so they are lowercase — "Judao" is spelled judao here.
    household = {
      enable = true;
      members = [
        "judao"
        "wonuhan"
      ];
    };
  };

  # Keep this host's own resolution on public upstreams: once the router
  # hands out this box as the LAN DNS server, DHCP would otherwise point the
  # host at its own AdGuard — a bootstrap deadlock if AdGuard is down.
  networking.networkmanager.dns = "none";
  networking.nameservers = config.homelab.upstreamDNS;
  # ...and stop this box's own tailscale client from accepting headscale's
  # DNS push (which would put MagicDNS -> AdGuard-on-self in resolv.conf,
  # re-creating the self-dependency the pin above avoids)
  services.tailscale.extraSetFlags = [ "--accept-dns=false" ];

  # Fully static LAN addressing: this box IS the DHCP server (AdGuard,
  # below) since the Spectrum gateway can't hand out custom DHCP DNS, so it
  # cannot depend on any DHCP itself. .240 kept as a second address (both
  # router DNS slots pointed at AdGuard during the earlier attempt; harmless).
  networking.networkmanager.ensureProfiles.profiles.lan = {
    connection = {
      id = "lan";
      type = "ethernet";
      interface-name = config.homelab.lanInterface;
      autoconnect = true;
      autoconnect-priority = 100; # beat the auto-generated "Wired connection 1"
    };
    ipv4 = {
      method = "manual";
      address1 = "${config.homelab.lanIP}/24";
      address2 = "192.168.1.240/24";
      gateway = "192.168.1.1";
    };
  };

  # AdGuard DHCP: written and tested, but DISABLED — the Spectrum gateway's
  # DHCP cannot be turned off (no LAN/DHCP controls; its "DNS Server" fields
  # reject LAN-side addresses outright), and two racing DHCP servers are
  # worse than none. Interim: per-device DNS -> 192.168.1.239.
  # Flip to true when the gateway goes bridge mode behind our own router.
  services.adguardhome.settings.dhcp = {
    enabled = false;
    interface_name = config.homelab.lanInterface;
    dhcpv4 = {
      gateway_ip = "192.168.1.1";
      subnet_mask = "255.255.255.0";
      range_start = "192.168.1.100";
      range_end = "192.168.1.200";
      lease_duration = 86400;
      # option 6 (DNS): both AdGuard addresses, explicitly
      options = [ "6 ips ${config.homelab.lanIP},192.168.1.240" ];
    };
  };

  # Keep the apex pinned for THIS box even though AdGuard now serves split
  # DNS to clients: the host itself resolves via public upstreams (above), so
  # without the pin its own tailscale client would dial server_url at the WAN
  # IP and depend on router hairpin NAT — if that fails, this node (the
  # tailnet's subnet router AND DNS server) drops off the tailnet.
  networking.extraHosts = ''
    ${config.homelab.lanIP} ${config.homelab.baseDomain}
  '';

  users.users.${config.homelab.user} = {
    isNormalUser = true;
    description = "Wheezer the Band the Server";
    # video/render = GPU access for this host's NVIDIA card (modules/common/nvidia.nix)
    extraGroups = [
      "networkmanager"
      "wheel"
      "video"
      "render"
    ];
    openssh.authorizedKeys.keys = [ (import ../../keys.nix).admin ];
  };

  # Passwords only from the LAN's IPv4, the tailnet and loopback; keys from
  # anywhere. DuckDNS publishes this box's IPv6 address (duckdns.nix), and
  # :22 answers on enp3s0 over IPv6 too, so if the gateway ever passes
  # inbound IPv6 this is what the internet meets. The LAN's own IPv6 is not
  # listed: it is the ISP's prefix and moves, and the laptop's password
  # login uses the LAN IPv4 address.
  services.openssh.extraConfig = ''
    Match Address ${lib.concatStringsSep "," config.homelab.internalSources}
      PasswordAuthentication yes
      KbdInteractiveAuthentication yes
  '';
  # nixpkgs builds sshd's PAM auth stack from the GLOBAL PasswordAuthentication
  # (false, modules/common), so that stack is pam_deny alone and the Match
  # block above offers a password nothing can satisfy. sshd still decides who
  # is offered one; this only lets the password it offers be checked.
  security.pam.services.sshd.unixAuth = lib.mkForce true;

  # This-host tooling, not base infrastructure (modules/common stays lean)
  environment.systemPackages = with pkgs; [
    claude-code
    gh
    headroom # pkgs/headroom — context-compression proxy, `headroom wrap claude`
  ];

  # This host's GTX 1650 does the transcoding (driver stack: modules/common/nvidia.nix)
  services.jellyfin.hardwareAcceleration = {
    enable = true;
    type = "nvenc";
    device = "/dev/dri/renderD128";
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = "ththirlwall99@gmail.com";
  };

  system.stateVersion = "26.05"; # never change this
}
