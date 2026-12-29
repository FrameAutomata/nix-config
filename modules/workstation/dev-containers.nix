# Docker and Podman, for the projects that ship container images and compose
# files. Imported by frame-automata and frame-automobile, the machines Thomas
# develops on, and deliberately NOT by wonudesktop — same admin-vs-not split as
# dev-tools.nix, whose family this joins.
#
# Two engines because they answer different questions. Docker is rootful, so a
# project's own scripts run as written: ports below 1024, --privileged,
# --network host. Podman is rootless, with no daemon and no privileged group:
# the one for an image you do not trust. That is also why podman's dockerCompat
# and dockerSocket stay off (upstream asserts against both while Docker is on):
# `docker` always means Docker here.
#
# Membership of the `docker` group is passwordless root, because the socket
# will bind-mount / into a privileged container. It is granted per host, on the
# user it belongs to, rather than silently from here: frame-automobile does, and
# frame-automata does not, where it is `sudo docker`.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  # No buildx or compose in systemPackages: pkgs.docker is a wrapper that
  # already points DOCKER_CLI_PLUGIN_DIRS at both, and adding them again would
  # shadow the versions it was built with.
  virtualisation.docker = {
    enable = true;

    # Socket-activated: a dev tool used in bursts should not hold a daemon from
    # boot. The trade is that containers with a restart policy do not come back
    # after a reboot until something touches the socket.
    enableOnBoot = false;

    # Docker publishes a bare `80:80` on every address and writes its own
    # firewall rules for it, so the NixOS firewall never gets a say: on the
    # laptop that is a dev stack with default passwords on any Wi-Fi it joins.
    # Loopback unless a project says 0.0.0.0. Both keys are needed: `ip` covers
    # only the default bridge, and compose always creates a network of its own.
    daemon.settings = {
      ip = "127.0.0.1";
      default-network-opts.bridge."com.docker.network.bridge.host_binding_ipv4" = "127.0.0.1";
    };

    # Nothing reclaims image layers or the build cache otherwise, and a few
    # rebuilds of a multi-stage image run to tens of GB. Default flags on
    # purpose: --all would also delete images pulled to test against, and
    # --volumes deletes data.
    #
    # An explicit day because "weekly" is Mon 00:00, the window nix.gc and
    # autoUpgrade already share.
    autoPrune = {
      enable = true;
      dates = "Sat 05:00";
      randomizedDelaySec = "30min";
    };
  };

  virtualisation.podman.enable = true;

  # `podman compose` only execs a provider, and Docker's copy is a CLI plugin
  # that is not on PATH. Named here rather than in podman.extraPackages, which
  # overrides the podman derivation itself: that misses the binary cache and
  # compiles podman from source on both machines at every nixpkgs bump.
  virtualisation.containers.containersConf.settings.engine = {
    compose_providers = [ (lib.getExe pkgs.docker-compose) ];
    compose_warning_logs = false;
  };

  # podman.autoPrune runs as root and so prunes only root's storage, which
  # nothing here uses. Rootless images live in each user's home.
  systemd.user.services.podman-prune = {
    description = "Prune this user's podman containers, images and networks";
    startAt = "Sat 05:00";
    # User units load in every user manager, and the SDDM greeter's has no
    # subuid range for podman to work with.
    unitConfig.ConditionUser = "!@system";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${lib.getExe config.virtualisation.podman.package} system prune --force";
    };
  };
  systemd.user.timers.podman-prune.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "30min";
  };

  # For `docker buildx build --platform linux/arm64`, which otherwise dies as
  # `exec format error` partway through and reads like a broken Dockerfile.
  #
  # preferStaticEmulators is what makes it work INSIDE a container: it sets
  # binfmt's fix-binary flag, so the kernel opens the emulator once, at
  # registration, and keeps it. Without it the registration names a path under
  # /run/binfmt that a build container does not have, so arm64 binaries run on
  # the host and builds still fail.
  boot.binfmt = {
    emulatedSystems = [ "aarch64-linux" ];
    preferStaticEmulators = true;
  };
}
