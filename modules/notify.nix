# ntfy failure alerts, shared by the server (posts to localhost) and its
# clients (post to the public vhost). A plain function file — the
# modules/homelab/secret-option.nix idiom — so neither tree imports the other.
#
# Returns a config fragment: the homelab-notify@ template, an onFailure hook on
# each named unit, and an assertion that each name is real.
{
  config,
  pkgs,
  lib,
  hostName,
  endpoint,
  notifyOnFailure,
  # Units whose log lines stay on this machine: everyone who can reach the
  # topic reads the alert. A template is named once, without its @.
  privateUnits ? [ ],
}:

let
  script = pkgs.writeShellScript "homelab-notify" ''
    unit="$1"
    case " ${toString privateUnits} " in
      *" ''${unit%%@*} "*)
        # systemd names the run that failed; -I would show a later one.
        run="-I"
        [ -z "''${MONITOR_INVOCATION_ID:-}" ] || run="--invocation=$MONITOR_INVOCATION_ID"
        body="Its log can hold private details, so it is not sent here. On ${hostName}: sudo journalctl -u '$unit' $run"
        ;;
      *)
        # -I scopes to the failed invocation; without it a one-line failure ships
        # 14 lines of an older run. Journal tail rides stdin, not argv — argv is
        # world-readable in /proc.
        # The file names on a board name employers, and a backup prints them.
        body=$(${pkgs.systemd}/bin/journalctl -u "$unit" -I -n 15 --no-pager -o cat \
          | ${pkgs.gnused}/bin/sed -E "s#(/var/lib/private/millhand)/[^\"':]*#\1/<path>#g" \
          | ${pkgs.coreutils}/bin/tail -c 3800)
        ;;
    esac
    # An empty body makes ntfy answer 400, so curl -f fails and the alert is
    # lost precisely when something is wrong. Send a placeholder instead.
    [ -n "$body" ] || body="(no journal output for $unit)"
    printf '%s' "$body" \
      | ${pkgs.curl}/bin/curl -fsS -m 10 \
          -H "Title: ${hostName}: $unit failed" \
          -H "Priority: high" \
          -H "Tags: rotating_light" \
          --data-binary @- \
          "${endpoint}"
  '';

  # genAttrs below fabricates a service for any name, so a typo would silently
  # emit a [Service]-less stub while the real unit got no alerting. That stub
  # is exactly "no serviceConfig and no script" — checked against every unit
  # the server registers, none of which look like one.
  isStub =
    u:
    let
      s = config.systemd.services.${u} or null;
    in
    s == null || (s.serviceConfig == { } && s.script == "");
in
{
  assertions = map (unit: {
    assertion = !(isStub unit);
    message = ''
      notifyOnFailure: "${unit}" is not a unit this system defines, so the
      alert hook would attach to an empty stub. Check the spelling.
    '';
  }) notifyOnFailure;

  systemd.services = {
    "homelab-notify@" = {
      description = "Failure notification for %i";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${script} %i";
      };
    };
  }
  // lib.genAttrs notifyOnFailure (unit: {
    onFailure = [ "homelab-notify@${unit}.service" ];
  });
}
