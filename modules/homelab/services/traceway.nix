# Traceway (pkgs/traceway): stores what otel-collector.nix sends, and alerts on
# it. Telemetry is a DuckDB file, settings and accounts are SQLite.
#
# It has no bind-address setting and listens on every interface, and
# tailscale0 is a trusted interface, so the firewall alone would leave the port
# open to the tailnet. The IPAddress* fence below is what keeps it behind nginx.
# The same fence stops it from sending anything out: an alert channel has to be
# on loopback (ntfy is).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.services.traceway;
  homelab = config.homelab;
  mkSecretOption = import ../secret-option.nix { inherit lib config; };
  subdomain = "traceway";
  stateDir = "/var/lib/traceway";
in
{
  options.homelab.services.traceway = {
    enable = lib.mkEnableOption "Traceway, telemetry storage and alerting";
    port = lib.mkOption {
      type = lib.types.port;
      default = 8790;
      description = "Port for the UI and for OTLP ingest under /api/otel";
    };
    retentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 14;
      description = "Days of logs, metrics and Issues kept";
    };
    environmentFile = mkSecretOption {
      secret = "traceway-env";
      optionPath = "homelab.services.traceway";
      hint = "EnvironmentFile format: JWT_SECRET=<at least 32 characters>";
      description = "EnvironmentFile providing JWT_SECRET, which signs login sessions";
    };
    bootstrapFile = mkSecretOption {
      secret = "traceway-bootstrap";
      optionPath = "homelab.services.traceway";
      hint = "YAML with the first organization, owner login and project token; README \"Traceway\"";
      description = ''
        Traceway's BOOTSTRAP_FILE. Read only while the database is empty, so
        editing it later changes nothing. Without it, whoever opened the page
        first would become the owner.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.traceway = {
      description = "Traceway telemetry storage and alerting";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];

      startLimitIntervalSec = 600;
      startLimitBurst = 10;

      environment = {
        GIN_MODE = "release";
        PORTS = toString cfg.port;
        APP_BASE_URL = "https://${subdomain}.${homelab.baseDomain}";
        BOOTSTRAP_FILE = "%d/bootstrap.yaml";
        DB_TYPE = "sqlite";
        SQLITE_PATH = "${stateDir}/traceway.db";
        STORAGE_TYPE = "local";
        STORAGE_PATH = "${stateDir}/storage";
        DUCKDB_RETENTION_DAYS = toString cfg.retentionDays;
        LOG_RECORDS_MAX_ROWS = "2000000";
        DUCKDB_THREADS = "2";
        # DuckDB's own cap and Go's together stay under MemoryMax, so a heavy
        # query is refused or spills to disk instead of being OOM-killed.
        DUCKDB_MEMORY_LIMIT = "1536MB";
        GOMEMLIMIT = "1GiB";
      };

      serviceConfig = {
        Type = "notify";
        # Retention deletes by date, so starting on a clock that is ahead would
        # empty the database. Bounded, and `-`, because Traceway without a
        # confirmed clock still beats no Traceway. NOT time-sync.target: making
        # that wait for a real sync would hold back every calendar timer too.
        ExecStartPre = "-${pkgs.coreutils}/bin/timeout 60 ${pkgs.runtimeShell} -c 'until [ -e /run/systemd/timesync/synchronized ]; do ${pkgs.coreutils}/bin/sleep 1; done'";
        ExecStart = lib.getExe pkgs.traceway;
        TimeoutStartSec = "5min";
        Restart = "on-failure";
        RestartSec = 5;

        EnvironmentFile = cfg.environmentFile;
        LoadCredential = "bootstrap.yaml:${cfg.bootstrapFile}";

        DynamicUser = true;
        StateDirectory = "traceway";
        StateDirectoryMode = "0700";
        WorkingDirectory = stateDir;
        UMask = "0077";

        # Without MemorySwapMax a service at its cap moves into the shared swap
        # instead of stopping there.
        MemoryMax = "3G";
        MemorySwapMax = 0;

        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = "";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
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

    homelab.services.ntfy.notifyOnFailure = [ "traceway" ];

    homelab.services.backup = {
      # DynamicUser: the real state dir (see backup.nix statePaths docs)
      statePaths = [ "/var/lib/private/traceway" ];
      # two weeks of regenerable telemetry; the accounts, rules and channels
      # worth restoring are in traceway.db
      excludePaths = [ "/var/lib/private/traceway/traceway_telemetry.duckdb*" ];
      quiesceUnits = [ "traceway" ];
    };

    homelab.nginx.internal.${subdomain} = {
      proxyPass = "http://127.0.0.1:${toString cfg.port}";
      dashboard = {
        name = "Traceway";
        description = "Server logs, metrics and alerts";
        icon = "mdi-radar";
        category = "Infrastructure";
      };
    };
  };
}
