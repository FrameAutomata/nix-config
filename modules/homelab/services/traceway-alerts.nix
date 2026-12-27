# The alert channels and rules of the server's Traceway. They live in its
# database and its bootstrap file cannot create them, so `traceway-alerts` puts
# what is declared here in through the API. Run it after changing this file.
#
# A failed unit reaches Traceway without a hook of its own: otel-collector.nix
# turns systemd's "Failed with result" lines into Issues. modules/notify.nix
# does not depend on any of this, so its pushes survive Traceway being down.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  homelab = config.homelab;
  ntfy = homelab.services.ntfy;
  enabled = homelab.services.otel-collector.enable && ntfy.enable;

  # ntfy renders the headers as templates over the JSON Traceway posts.
  ntfyChannel = topic: {
    name = "ntfy ${topic}";
    channelType = "webhook";
    config = {
      url = "http://${config.services.ntfy-sh.settings.listen-http}/${topic}";
      method = "POST";
      headers = {
        Template = "yes";
        # every rule here is a warning, so "info" is Traceway saying it is over
        Title = ''{{if eq .ruleType "test"}}Test{{else}}{{if eq .severity "info"}}Over: {{end}}{{.ruleName}}{{end}}'';
        Message = ''{{.subject}}\n{{.url}}'';
        Priority = ''{{if eq .severity "info"}}3{{else}}4{{end}}'';
      };
    };
  };

  household = ntfyChannel ntfy.topic;
  sre = ntfyChannel "${ntfy.topic}-sre";

  daily = 24 * 60;

  rules = [
    {
      # The SRE agent works from this rule's history. Its own topic, because the
      # household one already had the push from modules/notify.nix.
      channel = sre;
      name = "A watched unit failed";
      ruleType = "new_error";
      config = { };
      cooldownMinutes = 15;
    }
    {
      channel = household;
      name = "A unit failed";
      ruleType = "metric_threshold";
      config = {
        metricName = "systemd.unit.state";
        # two instances of a template share a name, and max keeps the failed one
        aggregation = "max";
        operator = "gt";
        thresholdValue = 0;
        lookbackMinutes = 5;
        tags."homelab.hooked" = "false";
        groupBy = [ "systemd.unit.name" ];
      };
      cooldownMinutes = daily;
    }
    {
      channel = household;
      name = "No metrics from the server";
      ruleType = "no_data";
      config = {
        dataType = "metrics";
        # Rides out reboots and switches. The nightly backup needs no allowance:
        # Traceway is stopped with it, and first looks a minute after starting,
        # when the collector has delivered what it queued.
        silenceMinutes = 30;
      };
      # not daily: this one covers the whole rule, so it hides a second outage
      cooldownMinutes = 6 * 60;
    }
  ]
  ++ lib.mapAttrsToList (mountPoint: _: {
    channel = household;
    name = "Disk filling up: ${mountPoint}";
    ruleType = "metric_threshold";
    config = {
      metricName = "system.filesystem.utilization";
      aggregation = "last";
      operator = "gt";
      # a few kernels fill /boot, and then no generation can be installed
      thresholdValue = if mountPoint == "/boot" then 0.75 else 0.8;
      lookbackMinutes = 5;
      tags.mountpoint = mountPoint;
      # grouped rules are the ones that also say when it is over
      groupBy = [ "mountpoint" ];
    };
    cooldownMinutes = daily;
  }) config.fileSystems;

  declared = pkgs.writeText "traceway-alerts.json" (
    builtins.toJSON {
      channels = [
        household
        sre
      ];
      rules = map (
        rule:
        removeAttrs rule [ "channel" ]
        // {
          channelName = rule.channel.name;
          severity = "warning";
        }
      ) rules;
    }
  );

  apply = pkgs.writeShellApplication {
    name = "traceway-alerts";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      url=http://127.0.0.1:${toString homelab.services.traceway.port}/api
      declared=${declared}

      case "''${1-}" in
        "" | --test) ;;
        *)
          echo "usage: traceway-alerts [--test]"
          echo "Creates or updates the alert channels and rules this repo declares."
          echo "--test also sends a test message through each channel."
          exit 2
          ;;
      esac

      read -rp 'Traceway email: ' email
      read -rsp 'Password: ' password
      echo

      # stdin, not arguments: those are world-readable in /proc
      login=$(printf '%s\n%s\n' "$email" "$password" \
        | jq -Rn '{email: input, password: input}' \
        | curl -sS --fail-with-body -H 'Content-Type: application/json' -d @- "$url/login") \
        || { echo "Login failed: $login" >&2; exit 1; }
      token=$(jq -r .token <<<"$login")
      project=$(jq -r '.projects[] | select(.name == "${config.networking.hostName}") | .id' <<<"$login")
      [ -n "$project" ] || { echo "Traceway has no project named ${config.networking.hostName}" >&2; exit 1; }

      api() {
        curl -sS --fail-with-body -X "$1" \
          -H @<(printf 'Authorization: Bearer %s\n' "$token") \
          -H 'Content-Type: application/json' \
          -d @- "$url/$2?projectId=$project"
      }

      # save <route> <document>: prints the id
      save() {
        local name id reply
        name=$(jq -r .name <<<"$2")
        id=$(api GET "$1" </dev/null | jq -r --arg name "$name" 'first(.[][] | select(.name == $name) | .id) // empty')
        if [ -n "$id" ]; then
          reply=$(api PUT "$1/$id" <<<"$2") || { echo "$name: $reply" >&2; return 1; }
          echo "updated: $name" >&2
        else
          reply=$(api POST "$1" <<<"$2") || { echo "$name: $reply" >&2; return 1; }
          id=$(jq -r .id <<<"$reply")
          echo "created: $name" >&2
        fi
        echo "$id"
      }

      declare -A channel
      while read -r document; do
        name=$(jq -r .name <<<"$document")
        channel[$name]=$(save notification-channels "$document")
        if [ "''${1-}" = --test ]; then
          reply=$(api POST "notification-channels/''${channel[$name]}/test" </dev/null) \
            || { echo "$name: $reply" >&2; exit 1; }
          echo "tested:  $name"
        fi
      done < <(jq -c '.channels[]' "$declared")

      while read -r document; do
        id=''${channel[$(jq -r .channelName <<<"$document")]}
        save notification-rules "$(jq -c --argjson id "$id" 'del(.channelName) + {channelId: $id}' <<<"$document")" >/dev/null
      done < <(jq -c '.rules[]' "$declared")

      api GET notification-rules </dev/null \
        | jq -r --slurpfile declared "$declared" \
          '.rules[].name | select(IN($declared[0].rules[].name) | not) | "not declared in the repo, left alone: \(.)"'
    '';
  };
in
{
  config = lib.mkIf enabled {
    environment.systemPackages = [ apply ];

    systemd.services.alert-test = {
      description = "Fails on purpose, to test the alerts";
      serviceConfig.Type = "oneshot";
      script = ''
        echo "Failing on purpose, to test the alerts. Nothing is broken."
        exit 1
      '';
    };
    homelab.services.ntfy.notifyOnFailure = [ "alert-test" ];
  };
}
