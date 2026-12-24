# This desktop serves local models (Magnitude, port 10100): to itself, and to
# the laptop over the tailnet. The package is in dev-tools.nix.
#
# Network access, its API key and the models are per-user state in ~/.magnitude
# (README "Local models"), so until that is set up `serve` answers on loopback
# only, whatever the firewall says.
{ lib, pkgs, ... }:

{
  systemd.user.services.magnitude = {
    description = "Magnitude local model server";
    wantedBy = [ "default.target" ];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.magnitude} serve";
      Restart = "always";
      RestartSec = 10;
    };
  };

  # tailscale0 only: the LAN stays closed, and Magnitude requires its API key
  # from every other device.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 10100 ];
}
