# Traceway: error tracking for this box and for what runs on it. Three sources
# feed it, one Traceway project each: failed units (modules/notify.nix), the
# Millhand boards (millhand.nix) and Traceway itself. The SRE agent
# (traceway-sre-agent.nix) turns new issues into draft PRs.
#
# Not packaged upstream: pkgs/traceway, the SQLite build.
#
# Projects, tokens and the first users come from the bootstrap file, which only
# an EMPTY database reads; afterwards they are changed in the UI. Alert channels
# and rules are UI state too: README "Traceway and its SRE agent".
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
  inherit (import ../hardening.nix) hardening;

  subdomain = "traceway";
  port = 8090;
  stateDir = "traceway";
  privateDir = "/var/lib/private/${stateDir}";
in
{
  options.homelab.services.traceway = {
    enable = lib.mkEnableOption "Traceway error tracking";
    localUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:${toString port}";
      readOnly = true;
      description = "Where everything on this box reaches Traceway";
    };
    publicUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://${subdomain}.${homelab.baseDomain}";
      readOnly = true;
      description = "Where people reach Traceway; LAN and tailnet only";
    };
    environmentFile = mkSecretOption {
      secret = "traceway-env";
      optionPath = "homelab.services.traceway.environmentFile";
      hint = "an EnvironmentFile with JWT_SECRET=<openssl rand -hex 32> and MONITORING_TRACEWAY_URL=<token>@${cfg.localUrl}";
      description = "EnvironmentFile with JWT_SECRET, and the connection string Traceway reports its own errors to";
    };
    bootstrapFile = mkSecretOption {
      secret = "traceway-bootstrap";
      optionPath = "homelab.services.traceway.bootstrapFile";
      hint = "the YAML naming the first users and the projects with their tokens";
      description = "Bootstrap YAML, applied once, to an empty database";
    };
    notifyHeaderFile = mkSecretOption {
      secret = "traceway-notify";
      optionPath = "homelab.services.traceway.notifyHeaderFile";
      hint = "one line, `Authorization: Bearer <token of the nix-config project>`";
      description = "Header line the failure hook authenticates with";
    };
    millhandEnvironmentFile = mkSecretOption {
      secret = "traceway-millhand";
      optionPath = "homelab.services.traceway.millhandEnvironmentFile";
      hint = "an EnvironmentFile with OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer <token of the millhand project>";
      description = "EnvironmentFile the Millhand boards report their errors with";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.traceway = {
      description = "Traceway error tracking";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      # Wide enough to count five starts that each hang until their timeout,
      # which upstream extends to 30 minutes while it migrates. A loop outside
      # this window restarts for ever without a page.
      startLimitIntervalSec = 3 * 3600;
      startLimitBurst = 5;

      environment = {
        GIN_MODE = "release";
        PORTS = toString port;
        APP_BASE_URL = cfg.publicUrl;
        SQLITE_PATH = "/var/lib/${stateDir}/traceway.db";
        STORAGE_TYPE = "local";
        STORAGE_PATH = "/var/lib/${stateDir}/storage";
        BOOTSTRAP_FILE = "%d/bootstrap.yaml";
        SQLITE_RETENTION_DAYS = "30";
        LOG_RECORDS_MAX_ROWS = "1000000";
        # Per connection, and there are many: the default can reach 4 GB.
        SQLITE_CACHE_SIZE_MB = "16";
        SOURCEMAP_CACHE_MAX_BYTES_MB = "64";
        GOMEMLIMIT = "512MiB";
      };

      serviceConfig = hardening // {
        Type = "notify";
        WatchdogSec = "60s";
        # Migrations run before it reports ready.
        TimeoutStartSec = "10min";
        ExecStart = lib.getExe pkgs.traceway;
        Restart = "on-failure";
        RestartSec = "10s";
        # Without this systemd runs OnFailure on every automatic restart, so a
        # crash loop would page five times instead of once, when it gives up at
        # the start limit above.
        RestartMode = "direct";

        DynamicUser = true;
        StateDirectory = stateDir;
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/${stateDir}";
        EnvironmentFile = cfg.environmentFile;
        LoadCredential = "bootstrap.yaml:${cfg.bootstrapFile}";

        # It can only listen on every interface, and tailscale0 is a trusted
        # one, so this is what keeps the bare port off the tailnet. It also
        # means alert channels and monitors reach nothing but this box.
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_UNIX"
        ];

        CapabilityBoundingSet = [ "" ];
        AmbientCapabilities = [ "" ];
        MemoryDenyWriteExecute = true;
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
        SystemCallErrorNumber = "EPERM";

        # Estimates, to be tuned from a week of MemoryPeak. No swap, so a leak
        # ends here and not in the swap the household shares.
        MemoryMax = "768M";
        MemorySwapMax = "0";
        TasksMax = 256;
      };
    };

    # A webhook channel in Traceway posts to ${ntfy}/traceway?template=traceway.
    # ntfy refuses a message over 4096 bytes and Traceway does not retry that.
    environment.etc."ntfy/templates/traceway.yml" = lib.mkIf homelab.services.ntfy.enable {
      text = ''
        title: "{{ trunc 200 .subject }}"
        message: |
          {{ splitList "View details:" .body | first | trunc 1500 }}
          {{ .url }}
      '';
    };

    homelab.services.ntfy.notifyOnFailure = [ "traceway" ];

    homelab.services.backup = {
      statePaths = [ privateDir ];
      quiesceUnits = [ "traceway" ];
      # Thirty days of errors, rewritten constantly. A restore brings back
      # users, projects, tokens and rules, and starts with no issues.
      excludePaths = [ "${privateDir}/traceway_telemetry.db*" ];
    };

    homelab.nginx.internal.${subdomain} = {
      proxyPass = cfg.localUrl;
      # The app's own cap on an upload.
      clientMaxBodySize = "64m";
      dashboard = {
        name = "Traceway";
        description = "Errors and logs";
        icon = "mdi-bug-outline";
        category = "Infrastructure";
      };
    };
  };
}
