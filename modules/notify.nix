# ntfy failure alerts, shared by the server (posts to localhost) and its
# clients (post to the public vhost). A plain function file — the
# modules/homelab/secret-option.nix idiom — so neither tree imports the other.
#
# Returns a config fragment: the homelab-notify@ template, an onFailure hook on
# each named unit, and an assertion that each name is real.
#
# `traceway` (server only) also reports the failure to Traceway, where the SRE
# agent may quote it in a public issue. So the journal goes along only for the
# units in `journalUnits`, and an instance name, which can be a person's
# handle, never does. Both lists hold shell patterns.
{
  config,
  pkgs,
  lib,
  hostName,
  endpoint,
  notifyOnFailure,
  # { endpoint; headerFile; journalUnits; exclude; }
  traceway ? null,
}:

let
  # Traceway groups by type and message, and only when the type is made of
  # word characters and dots; a hyphen would make every failure a new issue.
  # Hence the rewritten name and the constant message.
  reportToTraceway = lib.optionalString (traceway != null) ''
    pushed=$?
    case "$unit" in
      ${lib.concatStringsSep " | " traceway.exclude}) exit $pushed ;;
    esac
    name="''${unit%%@*}"
    log="$name failed"
    case "$name" in
      ${lib.concatStringsSep " | " traceway.journalUnits}) log="$body" ;;
    esac
    printf '%s' "$log" \
      | ${lib.getExe pkgs.jq} -Rs \
          --arg host "${hostName}" \
          --arg unit "$name" \
          --arg type "SystemdUnitFailed.$(printf '%s' "$name" | ${pkgs.coreutils}/bin/tr -c 'A-Za-z0-9_.' _)" \
          --arg result "''${MONITOR_SERVICE_RESULT:-unknown}" \
          --arg time "$(${pkgs.coreutils}/bin/date +%s%N)" \
          'def attr($k; $v): { key: $k, value: { stringValue: $v } };
           { resourceLogs: [ {
             resource: { attributes: [ attr("service.name"; $host) ] },
             scopeLogs: [ { scope: { name: "homelab-notify" }, logRecords: [ {
               timeUnixNano: $time, severityNumber: 17, severityText: "ERROR",
               eventName: "exception", body: { stringValue: . },
               attributes: [
                 attr("exception.type"; $type),
                 attr("exception.message"; "a systemd unit failed"),
                 attr("systemd.unit"; $unit),
                 attr("systemd.result"; $result)
               ] } ] } ] } ] }' \
      | ${pkgs.curl}/bin/curl -fsS -m 10 --retry 5 --retry-delay 5 --retry-connrefused \
          -H @"${traceway.headerFile}" \
          -H "Content-Type: application/json" \
          --data-binary @- \
          -o /dev/null \
          "${traceway.endpoint}" \
      || echo "$name: not reported to Traceway" >&2
    exit $pushed
  '';

  script = pkgs.writeShellScript "homelab-notify" ''
    unit="$1"
    # -I scopes to the failed invocation; without it a one-line failure ships
    # 14 lines of an older run. Journal tail rides stdin, not argv — argv is
    # world-readable in /proc. sed: when DuckDNS refuses a renewal, lego logs
    # the request URL with the DuckDNS token in it, and the topic has no login.
    body=$(${pkgs.systemd}/bin/journalctl -u "$unit" -I -n 15 --no-pager -o cat \
      | ${pkgs.gnused}/bin/sed -E 's/(token=)[^&"[:space:]]+/\1***/gI' \
      | ${pkgs.coreutils}/bin/tail -c 3800)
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
    ${reportToTraceway}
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
