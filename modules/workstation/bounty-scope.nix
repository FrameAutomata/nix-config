# Turns a HackerOne program into rules that Claude Code cannot step around. The
# tools and the guards are the bug bounty template's; this module gives them the
# two things a project folder cannot: tokens the agent never sees, and hooks it
# cannot edit. How the parts work together is in the README, under "Bug bounty
# scope service".
#
#   sync.sock ── bounty-scope@ ─┬─ fetch.sock ── bounty-scope-fetch@    HackerOne's token
#    (group)     checks the     │
#                handle, writes └─ read.sock ─── bounty-scope-read@     Claude, no network
#                the rules                         └─ bounty-scope-egress  Claude's token
#
# Each token has a unit to itself, which writes nothing. The unit that writes the
# rules has no token and no network. The reader is a model that a program's words
# may talk into something, so it runs with nothing but its own programs in sight
# and a relay that knows one address, and what it answers is checked.
#
# What the user decides is in /var/lib/bounty-decisions, which only root writes,
# through `sudo program-rules`.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.bountyScope;
  name = "bounty-scope";
  # Paths the template's tools have built in.
  run = "/run/${name}";
  decisions = "/var/lib/bounty-decisions";
  programRules = "/run/current-system/sw/bin/program-rules";

  guards = [
    "scope-guard"
    "traffic-guard"
  ];
  guardPath = lib.makeBinPath [
    pkgs.bash
    pkgs.coreutils
    pkgs.gnugrep
    pkgs.gnused
    pkgs.jq
    pkgs.procps
    pkgs.python3
  ];

  # Laid out like the template: its tools and guards find each other that way.
  package =
    pkgs.runCommand name
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        buildInputs = [ pkgs.python3 ];
      }
      ''
        root=$out/share/${name}
        mkdir -p $out/bin $root/tools $root/.claude/hooks
        cd ${cfg.source}
        cp -r tools/{bounty_scope,sync-program,check-scope,program-rules} $root/tools
        cp .claude/hooks/{${lib.concatStringsSep "," guards},path-guard,non-target-hosts.txt} $root/.claude/hooks
        install ${./bounty-scope.py} $root/tools/bounty-scope
        chmod -R u+w $root
        rm -r $root/tools/bounty_scope/tests
        patchShebangs --host $root/tools
        ${lib.optionalString cfg.requireImport ''
          substituteInPlace $root/.claude/hooks/scope-guard --replace-fail \
            'or ask the user to import this one."' \
            'or ask the user to import this one."
          elif [[ -z $stop && -e $project/.claude/hooks/scope-guard ]]; then
            stop="this folder was never imported, so nothing says which rules hold here. Ask the user to run program-rules import."'
        ''}
        ln -s $root/tools/{sync-program,program-rules} $out/bin
        makeWrapper $root/tools/check-scope $out/bin/check-scope \
          --set PATH ${guardPath} --unset BOUNTY_GUARDS
      '';
  unit = "${package}/share/${name}/tools/${name}";

  # Runs before every shell command, fetch and MCP call that Claude Code makes on
  # this machine, in any folder, so whatever breaks here blocks them all. bash -p and
  # env -i, because a project's own settings can put BASH_ENV, a function or
  # another PATH into the environment of a hook. The template keeps what its
  # browsers were started with in HOME or XDG_DATA_HOME, and scope-guard reads it.
  guardHook =
    guard:
    pkgs.writeTextFile {
      name = "bounty-${guard}";
      executable = true;
      text = ''
        #!${lib.getExe pkgs.bash} -p
        set -Eeuo pipefail
        PATH=${guardPath}
        block() {
          echo "bounty-scope: $*" >&2
          exit 2
        }
        trap 'block "internal error on line $LINENO; failing closed"' ERR

        project=''${CLAUDE_PROJECT_DIR:-$PWD}
        [[ -d $project ]] || block "the folder this session started in is gone, so nothing says which rules hold. Start Claude Code in a folder that exists."
        # Without the list, scope-guard stops everything everywhere. A user who is
        # not in the group yet cannot read it, and still has other projects.
        if [[ ! -r ${decisions}/folders ]]; then
          [[ -e $project/.claude/hooks/scope-guard || -e $project/scope.txt || -L $project/scope.txt || -L $project/rules ]] || exit 0
        fi
        guard() {
          env -i HOME="''${HOME:-/}" ''${XDG_DATA_HOME:+XDG_DATA_HOME="$XDG_DATA_HOME"} \
            LANG=C.UTF-8 PATH=${guardPath} CLAUDE_PROJECT_DIR="$project" "$@"
        }
        found=$(guard bash ${package}/share/${name}/.claude/hooks/scope-guard --program </dev/null)
        others=$(jq '.stop == "" and .rules == null' <<<"$found")
        [[ $others != true ]] || exit 0
        guard ${
          if guard == "scope-guard" then "bash" else "python3 -I"
        } ${package}/share/${name}/.claude/hooks/${guard} || exit
      '';
      checkPhase = ''
        ${lib.getExe pkgs.shellcheck-minimal} $target
      '';
    };

  matcherOf =
    guard:
    let
      template = lib.importJSON "${cfg.source}/.claude/settings.json";
      runs = entry: lib.any (hook: lib.hasInfix "/${guard}\"" hook.command) entry.hooks;
      not = count: throw "the template's .claude/settings.json has ${count} PreToolUse hook for ${guard}";
    in
    (lib.findSingle runs (not "no") (not "more than one") template.hooks.PreToolUse).matcher;

  managedSettings = (pkgs.formats.json { }).generate "managed-settings.json" {
    # Claude Desktop hands its sessions settings of its own. Without this they
    # would be dropped as soon as this file exists.
    parentSettingsBehavior = "merge";
    hooks = {
      PreToolUse = map (guard: {
        matcher = matcherOf guard;
        hooks = [
          {
            type = "command";
            command = guardHook guard;
            args = [ ];
            timeout = 90;
            onFailure = "block";
          }
        ];
      }) guards;
      SessionStart = [
        {
          matcher = "startup|resume|clear|fork";
          hooks = [
            {
              type = "command";
              command = unit;
              args = [ "session" ];
              # As long as sync-program waits, plus a little.
              timeout = 930;
              statusMessage = "Checking whether this folder's bug bounty rules are current";
            }
          ];
        }
      ];
    };
  };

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
      bind unix/${run}-egress/anthropic.sock|0660
      @messages path /v1/messages /v1/messages/count_tokens
      handle @messages {
        reverse_proxy https://api.anthropic.com {
          header_up Host {upstream_hostport}
          header_up -x-api-key
          header_up Authorization "Bearer {file.{$CREDENTIALS_DIRECTORY}/token}"
        }
      }
      handle {
        respond 403
      }
    }
  '';

  hardening = {
    CapabilityBoundingSet = "";
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectProc = "invisible";
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    PrivateDevices = true;
    PrivateTmp = true;
    RemoveIPC = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    # The Nix daemon fetches from the internet for whoever asks.
    InaccessiblePaths = [ "-/nix/var/nix/daemon-socket" ];
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
  };

  internet = [
    "AF_INET"
    "AF_INET6"
    "AF_NETLINK"
    "AF_UNIX"
  ];

  # One process for each connection, which it has as standard input and output.
  connection =
    description: service:
    {
      inherit description;
      unitConfig.CollectMode = "inactive-or-failed";
    }
    // service
    // {
      serviceConfig =
        hardening
        // {
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
        }
        // service.serviceConfig;
    };

  socket = file: socketConfig: {
    description = "Bug bounty scope: ${file}.sock";
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "${run}/${file}.sock";
      Accept = true;
      # By default a burst of connections stops the socket until an admin starts it.
      TriggerLimitIntervalSec = 0;
    }
    // socketConfig;
  };
in
{
  options.bountyScope = {
    source = lib.mkOption {
      type = lib.types.path;
      description = "The bug bounty template, which holds the tools and the guards.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      description = "Who hunts here: may ask for a sync, and read the rules and the decisions.";
    };

    # `str`, not `path`: a path literal would copy the secret into the store.
    hackeroneTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "File holding a HackerOne API token, as `identifier:token`.";
    };

    claudeTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "File holding a Claude subscription's token, from `claude setup-token`.";
    };

    requireImport = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether a folder with the template's guards may send nothing until it is
        imported with `program-rules import`.
      '';
    };
  };

  config = {
    environment.systemPackages = [ package ];

    environment.etc."claude-code/managed-settings.d/50-${name}.json" = {
      source = managedSettings;
      # A copy. For a link that leads out of /etc, Claude Code shows a warning.
      mode = "0644";
    };

    # Not even in the minutes after another sudo.
    security.sudo.extraConfig = ''
      Defaults!${programRules} timestamp_timeout=0
    '';

    users.users = {
      ${name} = {
        isSystemUser = true;
        group = name;
        description = "Bug bounty scope service";
      };
      ${cfg.user}.extraGroups = [ name ];
    };
    users.groups = {
      ${name} = { };
      # Those who may use the relay: the reader. Not the name of a unit, which
      # systemd would want for its dynamic user.
      "${name}-relay" = { };
    };

    systemd.tmpfiles.rules = [ "d ${decisions} 0750 root ${name} -" ];

    systemd.sockets = {
      ${name} = socket "sync" {
        SocketGroup = name;
        SocketMode = "0660";
        MaxConnections = 4;
      };
      "${name}-fetch" = socket "fetch" {
        SocketUser = name;
        SocketMode = "0600";
        MaxConnections = 16;
      };
      "${name}-read" = socket "read" {
        SocketUser = name;
        SocketMode = "0600";
        MaxConnections = 4;
      };
    };

    systemd.services = {
      "${name}@" = connection "Bug bounty scope: one sync" {
        serviceConfig = {
          ExecStart = "${unit} sync ${lib.getExe pkgs.socat} -t 900 - UNIX-CONNECT:${run}/read.sock";
          RuntimeMaxSec = 900;
          User = name;
          Group = name;
          StateDirectory = name;
          StateDirectoryMode = "0750";
          UMask = "0027";
          PrivateNetwork = true;
          RestrictAddressFamilies = [ "AF_UNIX" ];
          MemoryDenyWriteExecute = true;
          MemoryMax = "1G";
          TasksMax = 32;
        };
      };

      "${name}-fetch@" = connection "Bug bounty scope: one request to HackerOne" {
        serviceConfig = {
          ExecStart = "${unit} fetch %d/token";
          RuntimeMaxSec = 120;
          LoadCredential = [ "token:${cfg.hackeroneTokenFile}" ];
          DynamicUser = true;
          RestrictAddressFamilies = internet;
          MemoryDenyWriteExecute = true;
          MemoryMax = "512M";
          TasksMax = 32;
        };
      };

      "${name}-read@" = connection "Bug bounty scope: Claude reads a program's text" {
        requires = [ "${name}-egress.service" ];
        after = [ "${name}-egress.service" ];
        # Its root holds these programs and what they need, and nothing else.
        confinement = {
          enable = true;
          binSh = null;
        };
        environment = {
          HOME = "/tmp";
          ANTHROPIC_BASE_URL = "http://127.0.0.1:8001";
          CLAUDE_CODE_OAUTH_TOKEN = "added-outside-the-sandbox";
          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
        };
        serviceConfig = {
          ExecStart = "${unit} read ${lib.getExe pkgs.claude-code} ${lib.getExe pkgs.socat} ${run}-egress/anthropic.sock";
          RuntimeMaxSec = 660;
          DynamicUser = true;
          SupplementaryGroups = [ "${name}-relay" ];
          WorkingDirectory = "/tmp";
          BindReadOnlyPaths = [ "${run}-egress" ];
          PrivateNetwork = true;
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_UNIX"
          ];
          # Claude Code tries calls that the filter refuses, and goes on without.
          SystemCallErrorNumber = "EPERM";
          MemoryMax = "4G";
          TasksMax = 128;
        };
      };

      "${name}-egress" = {
        description = "Bug bounty scope: the reader's only way out";
        unitConfig.StopWhenUnneeded = true;
        environment.XDG_DATA_HOME = "/tmp";
        serviceConfig = hardening // {
          Type = "notify";
          ExecStart = "${lib.getExe pkgs.caddy} run --config ${egressConfig} --adapter caddyfile";
          LoadCredential = [ "token:${cfg.claudeTokenFile}" ];
          DynamicUser = true;
          Group = "${name}-relay";
          RuntimeDirectory = "${name}-egress";
          RuntimeDirectoryMode = "0750";
          RestrictAddressFamilies = internet;
          MemoryDenyWriteExecute = true;
          MemoryMax = "256M";
        };
      };
    };
  };
}
