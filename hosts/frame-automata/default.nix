{ config, pkgs, ... }:

let
  site = import ../../site.nix;
in

{
  imports = [
    ./hardware-configuration.nix
    ./filesystems.nix
    ./bounty-scope.nix
    ./kinect.nix
    ./magnitude.nix
    ./sre-agent.nix
    ../../modules/common
    ../../modules/common/amdgpu.nix
    ../../modules/workstation
    ../../modules/workstation/dev-tools.nix
    ../../modules/workstation/dev-databases.nix
    ../../modules/workstation/dev-android.nix
    ../../modules/workstation/dev-security.nix
    ../../modules/workstation/dev-containers.nix
    ../../modules/homelab-client
  ];

  networking.hostName = "frame-automata";
  time.timeZone = site.timeZone;

  boot.kernelPackages = pkgs.linuxPackages_latest;

  # DC_DISABLE_SUBVP_FAMS. Waking from sleep, amdgpu can fail to allocate the
  # hidden "phantom plane" that SubVP needs with two monitors; the display
  # firmware then hangs and leaves a black screen with a frozen cursor (RX 9070
  # XT, 7.3.10 and 7.3.11). SubVP only lets the VRAM clock drop at idle, so the
  # price is some idle power. Drop this once drm/amd#6307 is fixed.
  boot.kernelParams = [ "amdgpu.dcdebugmask=0x20000" ];

  services.hardware.openrgb = {
    enable = true;
    motherboard = "amd";
  };

  users.users.frame-automata = {
    isNormalUser = true;
    description = "Thomas"; # GECOS, shown on the SDDM login screen
    extraGroups = [
      "networkmanager"
      "wheel"
      # Not "docker": its socket is root without a password, and so a way for
      # an agent around everything that bounty-scope.nix keeps out of its reach.
      # `sudo docker` still works, and podman needs neither.
    ];
  };

  # modules/common runs sshd and leaves reachability to the host. SSH is not
  # opened: this is a personal desktop and the tailnet carries household
  # devices. To reach it from the laptop, give the user an
  # openssh.authorizedKeys.keys entry and open :22 on tailscale0 only.

  # Pin the apex to the LAN IP. A client not yet on the tailnet cannot use
  # AdGuard's split DNS, so it resolves this to the WAN address and depends on
  # router hairpin NAT — which is what hangs `tailscale up` on a first join.
  # hosts/wheezertbts pins the same name for the same reason.
  networking.extraHosts = "${site.lanIP} ${site.baseDomain}";

  # Decrypted at activation with this host's SSH host key, which is agenix's
  # default identity and is enrolled in keys.nix. The CIFS shares are
  # x-systemd.automount, so they mount on first access rather than at boot and
  # cannot race this.
  age.secrets.samba-client.file = ./secrets/samba-client.age;

  homelabClient = {
    enable = true;
    notifyOnFailure = [ "nixos-upgrade" ];
    mounts = {
      enable = true;
      owner = "frame-automata";
      # "wheezertbts" is the admin's private area — household.nix names each
      # member's share after their handle and includes the admin.
      shares = [
        "media"
        "shared"
        "wheezertbts"
      ];
      # A runtime path, not a path literal: the option is typed `str` precisely
      # so the plaintext can never be copied into the world-readable store.
      credentialsFile = config.age.secrets.samba-client.path;
    };
  };

  # package = overrides the module default, which would otherwise build from
  # claude-desktop's own nixpkgs input rather than this host's.
  programs.claude-desktop = {
    enable = true;
    package = pkgs.claude-desktop;
    cowork.kvmUsers = [ "frame-automata" ];
  };

  # For claude-desktop, NOT for the claude-code modules/workstation/dev-tools.nix installs.
  # The app downloads its own claude-code at runtime into
  # ~/.config/Claude/claude-code/<version>/ and execs it; that binary is a
  # generic-linux build whose PT_INTERP is /lib64/ld-linux-x86-64.so.2, so it
  # hits NixOS's stub-ld and dies with 127 ("cannot run dynamically linked
  # executable"). The two claude-codes are independent — the overlay's is
  # patchelf'd and fine, and it is a different version besides, so bumping it
  # fixes nothing here.
  #
  # nix-ld takes over environment.ldso (i.e. that same /lib64 path) and points
  # it at a real loader, which fixes every future download too. Patching the
  # binary in place would not: the download dir carries a .payload sha256 that
  # matches it byte-for-byte plus a second unexplained digest in .verified, and
  # the app re-downloads on each claude-code release regardless.
  #
  # No `libraries` here on purpose — the module's own default set (zlib, curl,
  # openssl, stdenv.cc.cc, ...) is assigned under config, so additions merge
  # with it rather than replacing it, and that set already covers this binary.
  programs.nix-ld.enable = true;

  # Weekly update from whatever is committed, so deploying is pushing.
  # upgrade = false is required, not cosmetic: --upgrade is added whenever
  # `channel` is null, and this host has no channels to refresh.
  system.autoUpgrade = {
    enable = true;
    flake = "github:FrameAutomata/nix-config#frame-automata";
    operation = "switch";
    upgrade = false;
    dates = "Mon 02:00";
    persistent = true;
    randomizedDelaySec = "45min";
    allowReboot = false;
  };

  system.stateVersion = "26.05"; # never change this
}
