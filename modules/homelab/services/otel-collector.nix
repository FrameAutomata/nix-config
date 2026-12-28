# OpenTelemetry Collector: host metrics and a chosen part of the journal, sent
# to Traceway (traceway.nix) over loopback.
#
# What is stored there is read by an AI agent that queries the Claude API and
# opens pull requests on this PUBLIC repo, so private data is dropped HERE,
# before storage. Two layers, and the first one matters most:
#   1. journalUnits is an allowlist. Adding a unit is a privacy decision: never
#      add one whose log carries logins, DNS queries, file names or what people
#      watch (Vaultwarden, Samba, sshd, AdGuard, Millhand, oauth2-proxy, Immich,
#      FileBrowser, qBittorrent, the TV seat, the media and *arr apps).
#   2. `redactions` then rewrites what is left. It is pattern matching, so it is
#      the safety net and not the reason a unit may be added.
# checks.telemetry-vm plants private data and asserts that none of it arrives.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.homelab.services.otel-collector;
  homelab = config.homelab;
  mkSecretOption = import ../secret-option.nix { inherit lib config; };
  stateDir = "/var/lib/opentelemetry-collector";
  hostName = config.networking.hostName;

  journalUnits = [
    "restic-backups-local"
    "restic-backups-local-prune"
    "restic-backups-b2-prune"
    "restic-b2-copy"
    "btrbk-media"
    "btrfs-scrub-mnt-media"
    "postgresqlBackup-immich"
    "duckdns"
    "smartd"
    "influxdb2"
    "traceway"
    "alert-test"
    # these two at warning and above only, see filter/journal
    "nginx"
    "headscale"
  ]
  ++ lib.concatMap (cert: [
    "acme-${cert}"
    "acme-order-renew-${cert}"
  ]) (lib.attrNames config.security.acme.certs);

  # The units ntfy already pushes for. Someone judged each of these worth an
  # alert, so a failure of one also becomes a Traceway Issue; a failure of any
  # other unit is left to the metric rule in traceway-alerts.nix.
  hookedUnit = str ''^(?:${
    lib.concatMapStringsSep "|" lib.escapeRegex homelab.services.ntfy.notifyOnFailure
  })\.service$'';

  # An OTTL string literal. `$` is doubled because the collector expands
  # `${...}` in its own config before OTTL sees it.
  str = s: lib.replaceStrings [ "$" ] [ "$$" ] (builtins.toJSON s);
  replaceIn = target: rule: "replace_pattern(${target}, ${str rule.match}, ${str rule.by})";

  # `board@someone.service`: the instance can be a person's handle.
  instanceName = {
    match = ''([A-Za-z0-9:_.\\-]+)@[^\s@/"']+\.(service|timer|socket|mount|scope|slice|target|path|device)'';
    by = "\${1}@<instance>.\${2}";
  };

  # In order: each rule sees what the ones above it left.
  redactions = [
    # before the email rule, which would swallow the whole unit name
    instanceName

    # "nothing listens on localhost:8222" is the useful half of an nginx error
    {
      match = ''\b127\.0\.0\.1\b|\[::1\]'';
      by = "localhost";
    }
    {
      match = ''\b(?:[0-9A-Fa-f]{2}[:-]){5,}[0-9A-Fa-f]{2}\b'';
      by = "<mac>";
    }
    {
      match = ''\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b'';
      by = "<ip>";
    }
    {
      match = ''\b(?:[0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}\b|\b(?:[0-9A-Fa-f]{1,4}:){1,7}:(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?'';
      by = "<ip>";
    }
    {
      match = ''(^|[^0-9A-Za-z:])::[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*\b'';
      by = "\${1}<ip>";
    }

    {
      match = ''://[^/\s@"']+@'';
      by = "://<redacted>@";
    }
    {
      match = ''\?[^\s"'=&]+=[^\s"']*'';
      by = "?<query>";
    }
    {
      match = ''[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+'';
      by = "<email>";
    }

    {
      match = ''(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=\-]{8,}'';
      by = "\${1} <token>";
    }
    {
      match = ''\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_.\-]+'';
      by = "<token>";
    }
    {
      match = ''\b(?:gh[pousr]_|github_pat_|sk-|tskey-|hskey-|nodekey:|mkey:|discokey:)[A-Za-z0-9_\-]{8,}'';
      by = "<token>";
    }
    {
      match = ''(?i)((?:password|passwd|passphrase|secret|token|cookie|credentials?|(?:api|access|private|auth)[_-]?key)["']?\s*[=:]\s*["']?)[^\s"',;&<]+'';
      by = "\${1}<redacted>";
    }
    {
      match = ''\b[0-9A-Fa-f]{32,}\b'';
      by = "<hex>";
    }
    {
      match = ''\b[A-Za-z0-9+_]{40,}={0,2}'';
      by = "<token>";
    }

    {
      match = ''(${lib.escapeRegex homelab.mounts.media}/(?:Private|Shared))/[^"']*'';
      by = "\${1}/<path>";
    }
    {
      match = ''(/var/lib/private/millhand)/[^"':]*'';
      by = "\${1}/<path>";
    }
    {
      match = ''/home/[^/\s"':,]+'';
      by = "/home/<user>";
    }
    {
      match = ''(?i)\b((?:user|username|login|account|hostname|node|machine|peer|client|device)(?:\.[a-z_.]+)?)=(?:"[^"]*"|[^\s"]+)'';
      by = "\${1}=<redacted>";
    }
    {
      match = ''(?i)\buser "?[^\s"<]+"?'';
      by = "user <redacted>";
    }
    # smartd prints both for every disk at start
    {
      match = ''(?i)\b(S/N|WWN|serial(?: number)?)\s*[:=]\s*[^\s,\]]+'';
      by = "\${1}:<redacted>";
    }
    {
      match = ''(/dev/disk/by-id)/[^\s"',:]+'';
      by = "\${1}/<disk>";
    }
  ]
  ++ lib.optional (homelab.household.members != [ ]) {
    match = ''(?i)\b(?:${lib.concatMapStringsSep "|" lib.escapeRegex homelab.household.members})\b'';
    by = "<member>";
  };

  # The request line, referrer and client say who asked for what; the rest of
  # an nginx error says which service failed and how.
  nginxRules = [
    {
      match = ", client: [^,]+";
      by = "";
    }
    {
      match = '', (?:request|referrer): "[^"]*"'';
      by = "";
    }
    {
      match = ''upstream: "([a-z]+://[^/"]+)[^"]*"'';
      by = "upstream: \"\${1}\"";
    }
  ];

  # Headscale logs people's devices as key=value fields under many names, so
  # every field goes except the error text.
  headscaleRules = [
    {
      match = ''\serr(?:or)?='';
      by = " error: ";
    }
    {
      match = ''\s[A-Za-z_][A-Za-z0-9_.]*=(?:"(?:[^"\\]|\\.)*"|\S*)'';
      by = "";
    }
  ];

  onlyFor =
    service: statement: "${statement} where log.attributes[\"service.name\"] == \"${service}\"";

  settings = {
    extensions.file_storage = {
      directory = "${stateDir}/storage";
      create_directory = true;
      directory_permissions = "0700";
    };

    receivers =
      let
        journal =
          extra:
          {
            directory = "/var/log/journal";
            storage = "file_storage";
            convert_message_bytes = true;
            # memory_limiter answers "not now" rather than dropping. Not without
            # an end: a line some processor always rejects would block the rest.
            retry_on_failure = {
              enabled = true;
              max_elapsed_time = "5m";
            };
          }
          // extra;
      in
      {
        "journald/units" = journal {
          priority = "info";
          matches = map (unit: { _SYSTEMD_UNIT = "${unit}.service"; }) journalUnits;
        };
        "journald/systemd" = journal {
          priority = "warning";
          matches = [ { _PID = "1"; } ];
        };
        "journald/kernel" = journal {
          priority = "err";
          matches = [ { _TRANSPORT = "kernel"; } ];
        };

        host_metrics = {
          collection_interval = "60s";
          scrapers = {
            cpu.metrics = {
              "system.cpu.time".enabled = false;
              "system.cpu.utilization".enabled = true;
            };
            load = { };
            memory.metrics."system.memory.utilization".enabled = true;
            paging.metrics."system.paging.utilization".enabled = true;
            filesystem = {
              include_mount_points = {
                match_type = "strict";
                mount_points = lib.attrNames config.fileSystems;
              };
              metrics."system.filesystem.utilization".enabled = true;
            };
            disk.include = {
              match_type = "regexp";
              devices = [ "^(sd[a-z]+|vd[a-z]+|nvme[0-9]+n[0-9]+)$$" ];
            };
            network = {
              include = {
                match_type = "strict";
                interfaces = [
                  homelab.lanInterface
                  "tailscale0"
                ];
              };
              metrics."system.network.connections".enabled = false;
            };
          };
        };

        systemd = {
          collection_interval = "60s";
          # Not *.mount: a mount is named after its path, and a USB stick's
          # holds a username and the stick's label.
          units = [
            "*.service"
          ]
          ++ map (path: "${utils.escapeSystemdPath path}.mount") (lib.attrNames config.fileSystems);
          metrics."systemd.service.cpu.time".enabled = false;
        };
      };

    processors = {
      memory_limiter = {
        check_interval = "1s";
        limit_mib = 180;
        spike_limit_mib = 40;
      };

      # propagate, here and in the transforms: whatever fails drops the batch,
      # where `ignore` (which upstream is moving its default to) would let a line
      # through unfiltered or unredacted.
      "filter/journal".error_mode = "propagate";
      "filter/journal".log_conditions = [
        # Traceway logs one line per request, so shipping these would make every
        # delivery cause the next one.
        ''IsMatch(log.body["MESSAGE"], ${str ''^\[GIN\]''})''
        ''log.body["_SYSTEMD_UNIT"] == "nginx.service" and not IsMatch(log.body["MESSAGE"], ${str ''\[(warn|error|crit|alert|emerg)\]''})''
        ''log.body["_SYSTEMD_UNIT"] == "headscale.service" and not IsMatch(log.body["MESSAGE"], ${str ''^\S+ (WRN|ERR|FTL|PNC) |^Error: |^panic: ''})''
        # "Failed to start <description>." names no unit, and a template unit's
        # description can hold the instance: Millhand's name a person. Lines that
        # start with the unit name stay, and instanceName covers those.
        ''log.body["_PID"] == "1" and IsMatch(log.body["UNIT"], "@") and not IsMatch(log.body["MESSAGE"], ${str ''^[^\s@]+@[^\s@]+: ''})''
        # sound cards and radios arriving during boot or shutdown
        ''log.body["_PID"] == "1" and IsMatch(log.body["UNIT"], ${str ''^sys-.*\.device$''})''
      ];

      "transform/journal".error_mode = "propagate";
      "transform/journal".log_statements = [
        ''set(log.attributes["service.name"], log.body["_SYSTEMD_UNIT"])''
        ''set(log.attributes["service.name"], "kernel") where log.body["_TRANSPORT"] == "kernel"''
        ''set(log.attributes["service.name"], "systemd") where log.body["_PID"] == "1"''
        ''replace_pattern(log.attributes["service.name"], ${str ''\.service$''}, "")''
        ''set(log.attributes["systemd.unit.name"], log.body["UNIT"]) where log.body["_PID"] == "1"''

        "set(log.severity_number, SEVERITY_NUMBER_INFO)"
        ''set(log.severity_number, SEVERITY_NUMBER_WARN) where log.body["PRIORITY"] == "4" or IsMatch(log.body["MESSAGE"], ${str ''^\S+ WRN |^\S+ \S+ \[warn\]''})''
        ''set(log.severity_number, SEVERITY_NUMBER_ERROR) where log.body["PRIORITY"] == "3" or IsMatch(log.body["MESSAGE"], ${str ''^\S+ (ERR|FTL|PNC) |^\S+ \S+ \[(error|crit|alert|emerg)\]''})''
        ''set(log.severity_number, SEVERITY_NUMBER_FATAL) where IsMatch(log.body["PRIORITY"], "^[0-2]")''
        ''set(log.severity_text, "INFO") where log.severity_number == SEVERITY_NUMBER_INFO''
        ''set(log.severity_text, "WARN") where log.severity_number == SEVERITY_NUMBER_WARN''
        ''set(log.severity_text, "ERROR") where log.severity_number == SEVERITY_NUMBER_ERROR''
        ''set(log.severity_text, "FATAL") where log.severity_number == SEVERITY_NUMBER_FATAL''

        # systemd's "Failed with result" line. Traceway makes an Issue of any
        # record named "exception" and groups by type, so the type is the unit
        # alone: with the result in it, each way of failing would be its own Issue.
        ''set(log.event_name, "exception") where log.body["MESSAGE_ID"] == "d9b373ed55a64feb8242e02dbe79a49c" and IsMatch(log.body["UNIT"], ${hookedUnit})''
        ''set(log.attributes["exception.type"], Concat([log.body["UNIT"], "failed"], " ")) where log.event_name == "exception"''
        ''set(log.attributes["systemd.unit.result"], log.body["UNIT_RESULT"]) where log.event_name == "exception"''

        # Only the message survives; the other journal fields (command lines,
        # ids, paths) go with the old body. journalctl gives null for a message
        # over 4 KiB, and `set` ignores null, which would leave that old body.
        ''set(log.body, log.body["MESSAGE"])''
        ''set(log.body, "(message over 4 KiB, not sent)") where not IsString(log.body)''
      ];

      "transform/redact".error_mode = "propagate";
      "transform/redact".log_statements =
        map (rule: onlyFor "nginx" (replaceIn "log.body" rule)) nginxRules
        ++ map (rule: onlyFor "headscale" (replaceIn "log.body" rule)) headscaleRules
        ++ map (replaceIn "log.body") redactions
        ++ map (attribute: replaceIn ''log.attributes["${attribute}"]'' instanceName) [
          "systemd.unit.name"
          "exception.type"
        ];

      # makes each unit its own service in Traceway's log view
      groupbyattrs.keys = [ "service.name" ];

      # Only the failed state is worth a row, but with its zeros: a threshold
      # rule clears a series that reports a good value, not one that vanishes.
      "filter/units".metric_conditions = [
        ''metric.name == "systemd.unit.state" and datapoint.attributes["systemd.unit.active_state"] != "failed"''
      ];
      # Traceway keeps only a fixed list of resource attributes on a metric, and
      # the unit name is not on it. Two instances of one template end up with
      # the same name, so alert on their max and not on the last value.
      "transform/metrics".error_mode = "propagate";
      "transform/metrics".metric_statements = [
        {
          conditions = [ ''metric.name == "systemd.unit.state"'' ];
          statements = [
            ''set(datapoint.attributes["systemd.unit.name"], resource.attributes["systemd.unit.name"])''
            ''set(datapoint.attributes["homelab.hooked"], "false")''
            ''set(datapoint.attributes["homelab.hooked"], "true") where IsMatch(datapoint.attributes["systemd.unit.name"], ${hookedUnit})''
            (replaceIn ''datapoint.attributes["systemd.unit.name"]'' instanceName)
          ];
        }
        {
          conditions = [ ''metric.name == "system.cpu.utilization"'' ];
          statements = [ ''aggregate_on_attributes("mean", ["state"])'' ];
        }
      ];

      "resource/host".attributes = [
        {
          key = "host.name";
          value = hostName;
          action = "upsert";
        }
      ];
      "resource/metrics".attributes = [
        {
          key = "service.name";
          value = hostName;
          action = "upsert";
        }
      ];
    };

    exporters.otlp_http = {
      endpoint = "http://127.0.0.1:${toString config.homelab.services.traceway.port}/api/otel";
      headers.Authorization = "Bearer \${env:TRACEWAY_TOKEN}";
      # Traceway stops every night while restic copies its database. Never give
      # up on a batch, and keep the queue on disk; past its cap new data is lost.
      retry_on_failure.max_elapsed_time = 0;
      sending_queue = {
        storage = "file_storage";
        num_consumers = 2;
        sizer = "bytes";
        queue_size = 128 * 1024 * 1024;
        batch = {
          sizer = "items";
          flush_timeout = "5s";
          min_size = 2000;
          max_size = 5000;
        };
      };
    };

    service = {
      extensions = [ "file_storage" ];
      telemetry = {
        logs.level = "warn";
        metrics.level = "none";
      };
      pipelines = {
        logs = {
          receivers = [
            "journald/units"
            "journald/systemd"
            "journald/kernel"
          ];
          processors = [
            "memory_limiter"
            "filter/journal"
            "transform/journal"
            "transform/redact"
            "groupbyattrs"
            "resource/host"
          ];
          exporters = [ "otlp_http" ];
        };
        metrics = {
          receivers = [
            "host_metrics"
            "systemd"
          ];
          processors = [
            "memory_limiter"
            "filter/units"
            "transform/metrics"
            "resource/host"
            "resource/metrics"
          ];
          exporters = [ "otlp_http" ];
        };
      };
    };
  };
in
{
  options.homelab.services.otel-collector = {
    enable = lib.mkEnableOption "OpenTelemetry Collector feeding Traceway";
    environmentFile = mkSecretOption {
      secret = "otel-collector-env";
      optionPath = "homelab.services.otel-collector";
      hint = "EnvironmentFile format: TRACEWAY_TOKEN=<the project token in traceway-bootstrap.age>";
      description = "EnvironmentFile providing TRACEWAY_TOKEN, the project token telemetry is sent with";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.homelab.services.traceway.enable;
        message = "homelab.services.otel-collector sends to the local Traceway: enable homelab.services.traceway too";
      }
    ];

    services.opentelemetry-collector = {
      enable = true;
      # the plain build has none of journald, systemd or host_metrics
      package = pkgs.opentelemetry-collector-contrib;
      inherit settings;
      validateConfigFile = true;
    };

    systemd.services.opentelemetry-collector = {
      # after Traceway, which waits for the clock
      after = [ "traceway.service" ];
      # the journald receiver runs journalctl
      path = [ config.systemd.package ];
      startLimitIntervalSec = 600;
      startLimitBurst = 10;
      environment.GOMEMLIMIT = "180MiB";

      serviceConfig = {
        EnvironmentFile = cfg.environmentFile;
        RestartSec = 5;
        StateDirectoryMode = "0700";
        UMask = "0077";

        MemoryMax = "256M";
        MemorySwapMax = 0;

        # it can read the whole journal, so it may talk to loopback only
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = "";
        LockPersonality = true;
        PrivateDevices = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
      };
    };

    homelab.services.ntfy.notifyOnFailure = [ "opentelemetry-collector" ];
  };
}
