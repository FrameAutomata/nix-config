# DuckDNS IP updater. The token comes from an agenix EnvironmentFile
# (DUCKDNS_TOKEN=...) declared by the host as age.secrets.duckdns-token.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.services.duckdns;
  # DuckDNS updates are keyed on the subdomain, i.e. the first label of baseDomain
  subdomain = lib.head (lib.splitString "." config.homelab.baseDomain);
in
{
  options.homelab.services.duckdns.enable = lib.mkEnableOption "DuckDNS IP updater";

  config = lib.mkIf cfg.enable {
    systemd.services.duckdns = {
      description = "Update DuckDNS IP";
      path = [
        pkgs.curl
        pkgs.iproute2
        pkgs.gawk
      ];
      # DuckDNS answers HTTP 200 with body "KO" on a bad/empty token, so
      # curl -f alone cannot detect failure — check the body explicitly.
      # verbose=true makes the body OK / current IPv4 / current IPv6 /
      # UPDATED|NOCHANGE, one per line.
      #
      # The AAAA exists so LAN clients reach this box directly over IPv6
      # instead of dying on the gateway's IPv4 hairpin (which refuses).
      # DuckDNS only auto-detects IPv4, and passing ipv6= switches that
      # detection off, so the first call detects IPv4 alone (-4: detection
      # reads the request's source address) and the second, only when the
      # AAAA is wrong, writes both addresses explicitly and checks the result.
      # The address is the /64 SLAAC one: generated on this box, so it
      # survives a gateway reset that could reassign the DHCPv6 /128; never
      # temporary (rotates daily) and never a ULA (unroutable off the LAN).
      #
      # Without such an address the AAAA is left alone: DuckDNS can clear it
      # only together with the A record Headscale lives on, so a person
      # decides. A stale AAAA can fail the apex cert's renewal, or send IPv6
      # clients to whoever the ISP gives the prefix next, so the second run in
      # a row without one fails the unit for ntfy. The second, so the first
      # run after boot never pages; only that one, because the failure hook
      # pushes on every failed run. The count lives in /run, so a reboot
      # starts it again.
      script = ''
        update() {
          resp=$(curl -4 -fsS "https://www.duckdns.org/update?domains=${subdomain}&token=$DUCKDNS_TOKEN&verbose=true$1")
          echo "$resp"
        }
        field() { sed -n "$1p" <<<"$resp"; }

        update "&ip="
        [ "$(field 1)" = OK ]
        ipv4=$(field 2)
        [ -n "$ipv4" ]

        ipv6=$(ip -6 -o addr show dev ${config.homelab.lanInterface} scope global -temporary -deprecated -tentative \
          | awk '$4 ~ /\/64$/ && $4 !~ /^f[cd]/ { sub(/\/64$/, "", $4); print $4; exit }')
        missing="$RUNTIME_DIRECTORY/runs-without-ipv6"
        if [ -z "$ipv6" ]; then
          runs=$(($(cat "$missing" 2>/dev/null || echo 0) + 1))
          echo "$runs" >"$missing"
          echo "no stable global IPv6 on ${config.homelab.lanInterface} (run $runs in a row); the AAAA still names '$(field 3)'"
          if [ "$runs" -eq 2 ]; then
            echo "If IPv6 is not coming back, clear the record: README, \"IPv6 record for the apex\", \"If ntfy reports no IPv6\""
            exit 1
          fi
          exit 0
        fi
        rm -f "$missing"
        [ "$(field 3)" = "$ipv6" ] && exit 0

        update "&ip=$ipv4&ipv6=$ipv6"
        [ "$(field 1)" = OK ] && [ "$(field 2)" = "$ipv4" ] && [ "$(field 3)" = "$ipv6" ]
      '';
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = config.homelab.duckdnsTokenFile;
        RuntimeDirectory = "duckdns";
        RuntimeDirectoryPreserve = "yes";
      };
    };

    systemd.timers.duckdns = {
      description = "Update DuckDNS IP periodically";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "5min";
      };
    };

    homelab.services.ntfy.notifyOnFailure = [ "duckdns" ];
  };
}
