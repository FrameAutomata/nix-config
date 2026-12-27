# The Traceway AI SRE Agent: reads the server's alerts from Traceway and has
# Claude Code investigate them in a checkout of this repo, which ends in a draft
# pull request or an issue. Runbook: README "Traceway SRE agent".
#
# What Claude reads (log lines, alert texts) can be written by whoever can make
# a service log something, so it is treated as hostile, and the agent's own
# command allowlist is not a boundary: `rg --pre` and `git grep -O` each run any
# program. The boundary is `sandbox` below. Inside it there is no credential of
# any kind, no network but two unix sockets, no Nix daemon and nothing of this
# machine's files. The credentials live in three places Claude cannot reach:
#
#   Claude login     traceway-sre-egress, which adds it to requests passing by
#   GitHub App key   traceway-sre-github-token@, which trades it for tokens that
#                    last an hour and work on one repo
#   Traceway token   traceway-sre-egress, and the agent for its own polling
#
# The agent itself runs `git` in the folder Claude has just edited, with GitHub
# access. A folder decides what git executes (a nested repository's
# core.fsmonitor, for one), so Claude gets every .git read-only and `git` below
# refuses a worktree that holds another one.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.tracewaySreAgent;

  user = "traceway-sre";
  state = "/var/lib/${user}";
  checkout = "${state}/${lib.last (lib.splitString "/" cfg.githubRepo)}";
  work = "${state}/work";
  egress = "/run/${user}-egress";
  tokenSocket = "/run/${user}-github.sock";
  profile = "sre";

  yaml = pkgs.formats.yaml { };

  egressConfig = pkgs.writeText "Caddyfile" ''
    {
      admin off
      auto_https off
      persist_config off
      log {
        level WARN
      }
    }

    http://:8001 {
      bind unix/${egress}/anthropic.sock|0660
      @messages path /v1/messages /v1/messages/count_tokens
      handle @messages {
        reverse_proxy https://api.anthropic.com {
          header_up Host {upstream_hostport}
          header_up -x-api-key
          header_up Authorization "Bearer {file.{$CREDENTIALS_DIRECTORY}/claude-token}"
        }
      }
      handle {
        respond 403
      }
    }

    http://:8002 {
      bind unix/${egress}/traceway.sock|0660
      # A read-only token may still create more read-only tokens.
      @api {
        path /api/*
        not path /api/personal-access-tokens* /api/auth/*
      }
      handle @api {
        reverse_proxy ${cfg.serverUrl} {
          header_up Host {upstream_hostport}
          header_up Authorization "Bearer {file.{$CREDENTIALS_DIRECTORY}/traceway-token}"
        }
      }
      handle {
        respond 403
      }
    }
  '';

  githubToken = pkgs.writeShellApplication {
    name = "traceway-sre-github-token";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
      pkgs.openssl
    ];
    text = ''
      b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
      now=$(date +%s)
      unsigned=$(printf '{"alg":"RS256","typ":"JWT"}' | b64).$(
        printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 300)) ${lib.escapeShellArg cfg.githubAppId} | b64)
      jwt=$unsigned.$(printf '%s' "$unsigned" | openssl dgst -sha256 -sign "$CREDENTIALS_DIRECTORY/github-app-key" | b64)

      api() {
        curl -fsS -m 20 -H "Accept: application/vnd.github+json" \
          -H @<(printf 'Authorization: Bearer %s\n' "$jwt") "''${@:2}" "https://api.github.com/$1"
      }
      installation=$(api repos/${cfg.githubRepo}/installation | jq -er .id)
      api "app/installations/$installation/access_tokens" --json ${
        lib.escapeShellArg (
          builtins.toJSON {
            repositories = [ (baseNameOf cfg.githubRepo) ];
            permissions = {
              contents = "write";
              issues = "write";
              pull_requests = "write";
            };
          }
        )
      } | jq -er .token
    '';
  };

  # Asked for on every use, so a job that runs for an hour never pushes with an
  # expired token and nothing keeps one on disk.
  readToken = ''
    token=$(${lib.getExe pkgs.socat} -u UNIX-CONNECT:${tokenSocket} -)
    if [ -z "$token" ]; then
      echo "no GitHub token; the reason is in: journalctl -u '${user}-github-token@*'" >&2
      exit 1
    fi
  '';

  gh = pkgs.writeShellApplication {
    name = "gh";
    text = ''
      if [ "''${1:-}" != --version ]; then
        ${readToken}
        export GH_TOKEN=$token
      fi
      exec ${lib.getExe pkgs.gh} "$@"
    '';
  };

  gitCredential = pkgs.writeShellApplication {
    name = "traceway-sre-git-credential";
    text = ''
      [ "''${1:-}" = get ] || exit 0
      ${readToken}
      printf 'username=x-access-token\npassword=%s\n' "$token"
    '';
  };

  gitConfig = pkgs.writeText "gitconfig" (
    lib.generators.toGitINI {
      user = {
        name = cfg.commitName;
        email = cfg.commitEmail;
      };
      credential."https://github.com".helper = lib.getExe gitCredential;
      core = {
        fsmonitor = false;
        hooksPath = "/dev/null";
      };
    }
  );

  git = pkgs.writeShellApplication {
    name = "git";
    runtimeInputs = [ pkgs.findutils ];
    text = ''
      dir=$PWD
      if [ "''${1:-}" = -C ]; then dir=$2; fi
      case $dir/ in
        ${work}/*)
          if [ -d "$dir" ]; then
            pointer=$(cat "$dir/.git")
            nested=$(find "$dir" -mindepth 2 -name .git -print -quit)
            if [[ $pointer != "gitdir: ${checkout}/.git/worktrees/"* || -n $nested ]]; then
              echo "refusing to run git in $dir: Claude left another repository there (''${nested:-.git was replaced})" >&2
              exit 1
            fi
          fi
          ;;
      esac
      exec ${lib.getExe pkgs.git} "$@"
    '';
  };

  # Both ignore their arguments: the agent allows a command with any that are
  # added to it. They run inside the sandbox.
  formatCheck = pkgs.writeShellApplication {
    name = "sre-fmt-check";
    runtimeInputs = [
      cfg.formatter
      pkgs.diffutils
    ];
    text = ''
      copy=$(mktemp -d)
      cp -r "$SRE_WORKTREE" "$copy/now"
      rm -rf "$copy/now/.git"
      cp -r "$copy/now" "$copy/formatted"
      cd "$copy/formatted"
      treefmt --quiet --no-cache --tree-root .
      cd ..
      if diff -ru now formatted; then
        echo "formatting: ok"
      else
        echo "formatting: the lines above are what nixfmt would change; CI fails until they are changed" >&2
        exit 1
      fi
    '';
  };

  dryBuild = pkgs.writeShellApplication {
    name = "sre-dry-build";
    runtimeInputs = [
      pkgs.git
      pkgs.nix
    ];
    runtimeEnv.NIX_CONFIG = ''
      extra-experimental-features = nix-command flakes
      accept-flake-config = false
      allow-import-from-derivation = false
      build-users-group =
      flake-registry =
      sandbox = false
      substitute = false
    '';
    # `path:`, because a plain flake reference leaves out new files git does not
    # know yet. The inputs come from this machine's last upgrade.
    text = ''
      if [ ! -e /nix/var/nix/db/db.sqlite ]; then
        nix-store --load-db < "$SRE_STORE/registration"
      fi
      log=$(mktemp)
      if nix build --dry-run --offline --no-link --no-write-lock-file \
        "path:$SRE_WORKTREE#checks.x86_64-linux.${cfg.dryBuildCheck}" 2> "$log"; then
        echo "dry build of ${cfg.dryBuildCheck}: ok, it evaluates. Nothing was built."
      else
        tail -n 60 "$log" >&2
        echo "dry build of ${cfg.dryBuildCheck}: failed. If it could not fetch an input, flake.lock on main is newer than this machine's last upgrade, which is not a fault in the change." >&2
        exit 1
      fi
    '';
  };

  tools = [
    formatCheck
    dryBuild
    pkgs.bashInteractive
    pkgs.coreutils
    pkgs.findutils
    pkgs.git
    pkgs.gnugrep
    pkgs.gnused
    pkgs.jq
    pkgs.ripgrep
  ];

  profileConfig =
    url:
    pkgs.writeText "config.json" (
      builtins.toJSON {
        profiles.${profile} = {
          inherit url;
          username = "";
        };
      }
    );
  profileState =
    jwt:
    builtins.toJSON {
      current_profile = profile;
      profiles.${profile} = {
        inherit jwt;
        credential_kind = "pat";
      };
    };

  # The relay adds the real token. The CLI only wants to see one.
  sandboxProfile = profileConfig "http://127.0.0.1:8002";
  sandboxProfileState = pkgs.writeText "state.json" (profileState "added-outside-the-sandbox");

  insideSandbox = pkgs.writeShellApplication {
    name = "traceway-sre-inside";
    text = ''
      mkdir -p ~/.config/traceway ~/.local/state/traceway
      cp ${sandboxProfile} ~/.config/traceway/config.json
      cp ${sandboxProfileState} ~/.local/state/traceway/state.json

      relay() {
        ${lib.getExe pkgs.socat} "TCP-LISTEN:$1,bind=127.0.0.1,fork,reuseaddr" "UNIX-CONNECT:/run/egress/$2.sock" >/dev/null 2>&1 &
        until (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; do sleep 0.02; done
      }
      relay 8001 anthropic
      relay 8002 traceway

      exec ${lib.getExe pkgs.claude-code} "$@"
    '';
  };

  sandboxStore = pkgs.closureInfo {
    rootPaths = [
      insideSandbox
      pkgs.traceway-cli
      pkgs.traceway-sre-agent
    ]
    ++ tools
    ++ cfg.flakeInputs;
  };

  passwd = pkgs.writeText "passwd" "claude:x:1000:1000::/home/claude:${lib.getExe pkgs.bashInteractive}\n";
  group = pkgs.writeText "group" "claude:x:1000:\n";

  # Takes Claude Code's place as the agent's coding tool.
  sandbox = pkgs.writeShellApplication {
    name = "traceway-sre-sandbox";
    text = ''
      args=(
        --unshare-all --unshare-user --disable-userns --die-with-parent
        --uid 1000 --gid 1000 --hostname sandbox
        --clearenv
        --tmpfs /nix/store
        --ro-bind ${sandboxStore} ${sandboxStore}
      )
      # Only what the tools need, not the store: this machine's whole
      # configuration is in there. Writable, because a dry build writes its
      # derivations to it, and gone when Claude is.
      while read -r path; do args+=(--ro-bind "$path" "$path"); done < ${sandboxStore}/store-paths
      args+=(
        --tmpfs /nix/var/nix
        --proc /proc
        --dev /dev
        --tmpfs /tmp
        --tmpfs /home/claude
        --ro-bind ${passwd} /etc/passwd
        --ro-bind ${group} /etc/group
        --symlink ${lib.getExe pkgs.bashInteractive} /bin/sh
        --symlink ${pkgs.coreutils}/bin/env /usr/bin/env
        --ro-bind ${egress} /run/egress
        --setenv HOME /home/claude
        --setenv USER claude
        --setenv SHELL ${lib.getExe pkgs.bashInteractive}
        --setenv LANG C.UTF-8
        --setenv TERM dumb
        --setenv GIT_OPTIONAL_LOCKS 0
        --setenv GIT_PAGER cat
        --setenv ANTHROPIC_BASE_URL http://127.0.0.1:8001
        --setenv CLAUDE_CODE_OAUTH_TOKEN added-outside-the-sandbox
        --setenv CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC 1
        --setenv SRE_STORE ${sandboxStore}
      )
      path=${lib.makeBinPath tools}

      # The version check and --check's one-word request belong to no job.
      name=''${PWD#${work}/}
      if [ "$name" != "$PWD" ]; then
        job=${work}/''${name%%/*}
        # The job folder is read-only so that nothing above a worktree can be
        # renamed, which would take the read-only .git below with it.
        args+=(--ro-bind "$job" "$job" --bind "$job/evidence" "$job/evidence")
        # where `traceway` leaves a record of each call when a task runs
        if [ -d "$job/spool" ]; then args+=(--bind "$job/spool" "$job/spool"); fi
        for tree in "$job"/repos/*; do
          args+=(--bind "$tree" "$tree" --ro-bind "$tree/.git" "$tree/.git")
        done
        args+=(--ro-bind ${checkout}/.git ${checkout}/.git --setenv SRE_WORKTREE "$PWD" --chdir "$PWD")
        path=$job/bin:$path
      else
        args+=(--chdir /tmp)
      fi

      exec ${lib.getExe pkgs.bubblewrap} "''${args[@]}" --setenv PATH "$path" -- ${lib.getExe insideSandbox} "$@"
    '';
  };

  configFile = yaml.generate "traceway-sre-agent.yaml" cfg.settings;

  # Every way the agent is started goes through here.
  start = pkgs.writeShellApplication {
    name = "traceway-sre-start";
    runtimeInputs = [
      git
      pkgs.jq
    ];
    text = ''
      umask 077
      mkdir -p "$XDG_CONFIG_HOME/traceway" "$XDG_STATE_HOME/traceway"
      cp ${profileConfig cfg.serverUrl} "$XDG_CONFIG_HOME/traceway/config.json"
      jq --rawfile token "$CREDENTIALS_DIRECTORY/traceway-token" \
        '.profiles[].jwt = ($token | rtrimstr("\n"))' <<<${lib.escapeShellArg (profileState "")} \
        > "$XDG_STATE_HOME/traceway/state.json"
      if [ ! -e ${checkout}/.git ]; then
        git clone --quiet https://github.com/${cfg.githubRepo}.git ${checkout}
      fi
      exec ${lib.getExe pkgs.traceway-sre-agent} --config ${configFile} "$@"
    '';
  };

  agentUnit = {
    environment = {
      HOME = state;
      XDG_CONFIG_HOME = "/tmp/config";
      XDG_STATE_HOME = "/tmp/state";
      GH_CONFIG_DIR = "/tmp/gh";
      GH_NO_UPDATE_NOTIFIER = "1";
      GIT_CONFIG_GLOBAL = "${gitConfig}";
      PATH = lib.makeBinPath [
        git
        pkgs.bashInteractive
        pkgs.coreutils
      ];
    };
    serviceConfig = {
      User = user;
      Group = user;
      StateDirectory = user;
      StateDirectoryMode = "0700";
      WorkingDirectory = state;
      UMask = "0077";
      LoadCredential = [ "traceway-token:${cfg.tracewayTokenFile}" ];

      # A game or a build on this desktop comes first.
      CPUWeight = 20;
      IOWeight = 20;
      MemoryMax = "8G";
      TasksMax = 1024;

      # The Nix daemon would build a derivation Claude wrote, and a
      # fixed-output one gets the network.
      InaccessiblePaths = [
        "-/etc/ssh"
        "-/run/agenix"
        "-/run/agenix.d"
        "-/run/docker.sock"
        "-/run/podman"
        "-/nix/var/nix/daemon-socket"
      ];
      ProtectHome = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      ProtectClock = true;
      ProtectKernelModules = true;
      # Not ProtectKernelTunables, ProtectKernelLogs or ProtectProc: each covers
      # part of /proc, and the kernel then refuses the sandbox a /proc of its own.
      RestrictSUIDSGID = true;
      RestrictRealtime = true;
      LockPersonality = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
        "AF_UNIX"
      ];
      SystemCallArchitectures = "native";
    };
  };

  # The unit's settings as systemd-run arguments, so that what a person starts
  # cannot drift from what the service does.
  transientArgs = lib.escapeShellArgs (
    lib.concatLists (
      lib.mapAttrsToList (
        name: value:
        map (v: "--property=${name}=${lib.generators.mkValueStringDefault { } v}") (lib.toList value)
      ) agentUnit.serviceConfig
    )
    ++ lib.mapAttrsToList (name: value: "--setenv=${name}=${value}") agentUnit.environment
  );

  command = pkgs.writeShellApplication {
    name = "sre-agent";
    runtimeInputs = [
      pkgs.jq
      config.systemd.package
    ];
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: sudo sre-agent check            test the setup; asks Claude for one word
             sudo sre-agent task FILE        run the task in FILE; publishes nothing
             sudo sre-agent trigger HASH     work on one Issue now; publishes the result
      EOF
        exit 2
      }
      run() {
        systemctl start ${user}-egress.service
        systemd-run --quiet --collect --pipe --wait ${transientArgs} -- ${lib.getExe start} "$@"
      }
      stopped() {
        if systemctl is-active --quiet ${user}-agent.service; then
          echo "the service is running, and only one of the two can use its records. First: sudo systemctl stop ${user}-agent" >&2
          exit 1
        fi
      }

      [ "$(id -u)" = 0 ] || usage
      case "''${1:-}:$#" in
        check:1) run --check </dev/null ;;
        trigger:2)
          stopped
          run trigger --project ${lib.escapeShellArg cfg.project} --issue "$2" </dev/null
          ;;
        task:2)
          stopped
          out=${state}/tasks/$(date +%Y%m%d-%H%M%S)
          run task --project ${lib.escapeShellArg cfg.project} --prompt-file - --out "$out" < "$2" || true
          # Claude wrote these. Without -r, jq prints control characters escaped.
          jq . "$out/answer.json" "$out/result.json"
          echo "everything it did: $out"
          ;;
        *) usage ;;
      esac
    '';
  };
in
{
  options.tracewaySreAgent = {
    autoStart = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Run the agent all the time. Without it, only `sre-agent` starts it.";
    };

    serverUrl = lib.mkOption {
      type = lib.types.str;
      example = "https://traceway.example.org";
      description = "The Traceway server to watch.";
    };

    project = lib.mkOption {
      type = lib.types.str;
      description = "Name of the Traceway project whose alerts it works on.";
    };

    githubRepo = lib.mkOption {
      type = lib.types.str;
      example = "owner/name";
      description = "Repository it investigates, and opens pull requests and issues in.";
    };

    githubAppId = lib.mkOption {
      type = lib.types.str;
      description = "Client ID (or App ID) of the GitHub App it acts as. Not a secret.";
    };

    commitName = lib.mkOption {
      type = lib.types.str;
      description = "Author of its commits: the App's bot account, `<app>[bot]`.";
    };

    commitEmail = lib.mkOption {
      type = lib.types.str;
      description = "The bot account's address, `<id>+<app>[bot]@users.noreply.github.com`.";
    };

    # `str`, not `path`: a path literal would copy the secret into the store.
    claudeTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "File holding a Claude subscription's token, from `claude setup-token`.";
    };

    githubAppKeyFile = lib.mkOption {
      type = lib.types.str;
      description = "File holding the GitHub App's private key (PEM).";
    };

    tracewayTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "File holding a read-only Traceway personal access token (`twp_...`).";
    };

    formatter = lib.mkOption {
      type = lib.types.package;
      description = "The repository's `nix fmt`.";
    };

    flakeInputs = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      description = "Sources of every flake input, which a dry build without network needs at hand.";
    };

    dryBuildCheck = lib.mkOption {
      type = lib.types.str;
      default = "host-wheezertbts";
      description = "The flake check a dry build evaluates.";
    };

    settings = lib.mkOption {
      inherit (yaml) type;
      description = "The agent's config.yaml; upstream documents every key in config.example.yaml.";
    };
  };

  config = {
    tracewaySreAgent.settings = lib.mapAttrsRecursive (_: lib.mkDefault) {
      agent = {
        tool = "claude-code";
        binary = lib.getExe sandbox;
        model = "claude-opus-5-6";
        effort = "high";
        max_budget_usd = 5;
        permission_mode = "restricted";
      };
      traceway = {
        server_url = cfg.serverUrl;
        inherit profile;
        sources = [ "alert_history" ];
        rule_types = [ "new_error" ];
        acknowledge = "never";
        # An alert older than this is never picked up, so turning the agent on
        # does not start it on a backlog.
        alert_history_lookback_minutes = 60;
        skills_dir = "${pkgs.traceway-cli}/share/traceway/skills/traceway";
        binary = lib.getExe pkgs.traceway-cli;
      };
      forge = {
        kind = "github";
        draft_prs = true;
        evidence = "summary";
        evidence_images = "skip";
        binary = lib.getExe gh;
      };
      projects = [
        {
          traceway_project = cfg.project;
          repos = [
            {
              path = checkout;
              base_branch = "main";
              allowed_commands = [
                "sre-fmt-check"
                "sre-dry-build"
              ];
            }
          ];
        }
      ];
      runtime = {
        work_dir = work;
        state_file = "${state}/state.json";
        log_dir = "${state}/logs";
        max_concurrent_jobs = 1;
        # Each attempt has the budget to itself.
        max_attempts_per_issue = 1;
        auto_update = false;
      };
      redact.private_ips = true;
    };

    environment.systemPackages = [ command ];

    users.users.${user} = {
      isSystemUser = true;
      group = user;
      description = "Traceway SRE agent";
    };
    users.groups.${user} = { };

    systemd.services = {
      "${user}-agent" = {
        description = "Traceway SRE agent";
        wantedBy = lib.optional cfg.autoStart "multi-user.target";
        wants = [
          "network-online.target"
          "${user}-egress.service"
        ];
        after = [
          "network-online.target"
          "${user}-egress.service"
        ];
        startLimitBurst = 5;
        startLimitIntervalSec = 3600;
        environment = agentUnit.environment // {
          PATH = lib.mkForce agentUnit.environment.PATH;
        };
        serviceConfig = agentUnit.serviceConfig // {
          ExecStart = "${lib.getExe start} run";
          Restart = "on-failure";
          RestartSec = 60;
        };
      };

      "${user}-egress" = {
        description = "Traceway SRE agent: the only way out of Claude's sandbox";
        environment.XDG_DATA_HOME = "/tmp";
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.caddy} run --config ${egressConfig} --adapter caddyfile";
          Restart = "on-failure";
          RestartSec = 5;
          LoadCredential = [
            "claude-token:${cfg.claudeTokenFile}"
            "traceway-token:${cfg.tracewayTokenFile}"
          ];
          # The group is the agent's, for the sockets. The user is nobody else's.
          DynamicUser = true;
          Group = user;
          RuntimeDirectory = "${user}-egress";
          RuntimeDirectoryMode = "0750";
          MemoryMax = "256M";
          CapabilityBoundingSet = "";
          ProtectHome = true;
          ProtectProc = "invisible";
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          PrivateDevices = true;
          RestrictNamespaces = true;
          RestrictRealtime = true;
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_NETLINK"
            "AF_UNIX"
          ];
          SystemCallArchitectures = "native";
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
        };
      };

      "${user}-github-token@" = {
        description = "Traceway SRE agent: one GitHub token";
        serviceConfig = {
          ExecStart = lib.getExe githubToken;
          StandardOutput = "socket";
          StandardError = "journal";
          LoadCredential = [ "github-app-key:${cfg.githubAppKeyFile}" ];
          DynamicUser = true;
          CapabilityBoundingSet = "";
          ProtectHome = true;
          ProtectProc = "invisible";
          PrivateDevices = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
        };
      };
    };

    systemd.sockets."${user}-github-token" = {
      description = "Traceway SRE agent: GitHub tokens";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = tokenSocket;
        SocketUser = user;
        SocketMode = "0600";
        Accept = true;
      };
    };
  };
}
