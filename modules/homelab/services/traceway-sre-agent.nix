# Traceway's AI SRE agent: watches Traceway for new errors, lets a coding tool
# investigate in a git worktree, and opens a DRAFT pull request or an issue as
# the bot account. It never deploys anything.
#
# One instance per coding tool, since one config takes one tool. A project
# belongs to exactly one instance.
#
# ASSUME THE TOOL CAN BE TALKED INTO ANYTHING: it reads error messages, and an
# error message can hold text somebody else wrote. The agent's own `restricted`
# mode is a list of allowed commands, not a sandbox: `rg --pre` is on it and runs
# any script. What holds is, in order:
#   1. GitHub's rulesets, which keep the bot off every branch but its own
#      (README; they must exist before the bot is invited)
#   2. `sandbox` below: the tool never sees the bot's token, and cannot touch
#      the git metadata that the daemon, which does hold it, acts on
#   3. the firewall fence: Traceway and the public internet, nothing at home
#   4. a disk of its own and a memory cap, so it can only starve itself
#   5. a person reading the whole diff
# What it can still do is send out its own model credential and its read-only
# Traceway token, and read all of Traceway. Runbook: README "Traceway and its SRE agent".
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.services.traceway-sre-agent;
  homelab = config.homelab;
  inherit (homelab.services) traceway;
  mkSecretOption = import ../secret-option.nix { inherit lib config; };
  inherit (import ../hardening.nix) hardening privateNetworks;

  userOf = name: "traceway-sre-${name}";
  stateOf = name: "/var/lib/${userOf name}";
  users = map userOf (lib.attrNames cfg.instances);

  chain = "traceway-sre";
  profile = "sre";
  branchPrefix = "traceway-sre/";

  # Whose folder a /home path names.
  people = lib.unique (
    homelab.household.members
    ++ lib.attrNames (lib.filterAttrs (_: user: user.isNormalUser) config.users.users)
  );

  tools = {
    claude-code = {
      exe = lib.getExe pkgs.claude-code;
      # Ignore MCP servers a repository declares.
      extraArgs = [ "--strict-mcp-config" ];
      # A subscription runs dry for up to five hours at a time: attempts at
      # about 0, 100, 200 and 300 minutes outlast that.
      attempts = 4;
      cooldownMinutes = 100;
      # A real request, since nothing cheaper proves the login. A spent quota
      # and an overloaded API end by themselves; anything else does not.
      login = ''
        reply=$(cd "$HOME" && printf 'Reply with the single word: ok' \
          | timeout 180 "$SANDBOXED_TOOL" -p --model haiku --no-session-persistence 2>&1) \
          || case "$reply" in
            *[Ll]imit* | *[Oo]verloaded* | *"API Error: 5"*) echo "ignored: $reply" ;;
            *) problem "Claude Code did not answer: ''${reply:0:300}" ;;
          esac
      '';
    };
    opencode = {
      exe = lib.getExe pkgs.opencode;
      extraArgs = [ ];
      attempts = 3;
      cooldownMinutes = 30;
      login = ''
        printf 'Authorization: Bearer %s\n' "''${OPENROUTER_API_KEY:-}" \
          | curl -fsS -m 30 --retry 3 -H @- -o /dev/null https://openrouter.ai/api/v1/key \
          || problem "OpenRouter refused the key"
      '';
    };
  };

  # What the agent runs as its coding tool. Everything starts absent and is
  # added back. Paths are the same inside and outside, because the prompt and
  # the job's own scripts name them.
  sandbox =
    name: tool:
    pkgs.writeShellScript "traceway-sre-sandbox-${name}" ''
      set -eu
      state=${stateOf name}
      binds=()
      dir=$state

      # The daemon reads whole files the tool left behind into its memory, and
      # copies them into its logs in full, sparse ones too.
      ulimit -f $((64 * 1024))

      case "$PWD" in
        "$state"/work/*/repos/*)
          dir=$PWD
          job=''${PWD%/repos/*}
          # Claude Code expects it and the agent only makes it for OpenCode.
          mkdir -p "$job/scratch"
          binds+=(--ro-bind "$job" "$job")
          binds+=(--bind "$job/evidence" "$job/evidence" --bind "$job/scratch" "$job/scratch")
          for tree in "$job"/repos/*; do
            # Each worktree is its own mount, so it cannot be renamed away, and
            # its .git file is pinned: pointed at a repository of the tool's
            # making, it would have the daemon's git run that one's config.
            binds+=(--bind "$tree" "$tree" --ro-bind "$tree/.git" "$tree/.git")
            clone=$state/repos/''${tree##*/}/.git
            binds+=(--ro-bind "$clone" "$clone")
          done
          ;;
      esac

      # Dropped before bwrap starts: its own environment is readable from
      # inside, as /proc/1/environ.
      exec ${pkgs.coreutils}/bin/env -u GH_TOKEN -u TRACEWAY_TOKEN \
        ${lib.getExe pkgs.bubblewrap} \
          --unshare-user --unshare-pid --unshare-ipc --unshare-uts --die-with-parent \
          --ro-bind /nix/store /nix/store \
          --ro-bind /etc /etc \
          --symlink ${pkgs.runtimeShell} /bin/sh \
          --proc /proc --dev /dev --tmpfs /tmp \
          --tmpfs "$state" \
          --ro-bind "$state/.config/traceway/config.json" "$state/.config/traceway/config.json" \
          --ro-bind "$state/.local/state/traceway/state.json" "$state/.local/state/traceway/state.json" \
          "''${binds[@]}" \
          --setenv GIT_OPTIONAL_LOCKS 0 --setenv TMPDIR /tmp \
          --chdir "$dir" \
          ${tool.exe} "$@"
    '';

  # The agent's git. It passes everything through except two things.
  #
  # A worktree holding a second repository: git reads that one's config when it
  # looks for changes, and a config can name a command to run. A folder that
  # cannot be listed may hide one, so it is refused as well.
  #
  # A push outside the bot's branches, one that adds a submodule (the same hole,
  # one merge later), or one that carries this unit's credentials or a path
  # naming a person that the base branch does not have. The agent redacts what it
  # writes in issues and PRs, not the code it pushes, and the repositories are
  # public. Those last two catch accidents, not intent.
  gitGuard = pkgs.writeShellApplication {
    name = "git";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnused
    ];
    text = ''
      git=${lib.getExe pkgs.git}
      state=''${TRACEWAY_SRE_STATE:?}

      dir=.
      command=
      args=("$@")
      for ((i = 0; i < $#; i++)); do
        case "''${args[i]}" in
          -C)
            i=$((i + 1))
            dir=''${args[i]}
            ;;
          -c | --git-dir | --work-tree | --namespace | --super-prefix | --config-env) i=$((i + 1)) ;;
          -*) ;;
          *)
            command=''${args[i]}
            break
            ;;
        esac
      done

      # The second argument stays in the state folder: the first reaches the
      # journal, and from there a push message.
      refuse() {
        echo "refused: $1" >&2
        printf '%s %s: %s %s\n' "$(date -Is)" "$dir" "$1" "''${2:-}" 2>/dev/null >>"$state/refused" || true
        exit 1
      }

      case "$dir" in
        "$state"/work/*)
          nested=$(find "$dir" -mindepth 2 -name .git -print -quit) \
            || refuse "the change contains a folder that cannot be read"
          [ -z "$nested" ] || refuse "the change contains another git repository"
          ;;
      esac

      if [ "$command" != push ]; then
        exec "$git" "$@"
      fi

      refspec=''${args[-1]}
      source=''${refspec%%:*}
      case "''${refspec#*:}" in
        refs/heads/${branchPrefix}*) ;;
        *) refuse "a push to ''${refspec#*:}" ;;
      esac

      # A push that ran into the agent's time limit leaves its copy behind.
      rm -rf "$TMPDIR"/push.*
      tmp=$(mktemp -d "$TMPDIR/push.XXXXXX")
      trap 'rm -rf "$tmp"' EXIT
      changes() {
        "$git" -C "$dir" log --no-color "$@" "$source" --not --remotes=origin \
          || refuse "a push whose changes could not be read"
      }
      changes --format=%B -p --text --no-textconv --no-ext-diff --output-indicator-new='>' >"$tmp/change"
      changes --format= --raw >"$tmp/files"
      changes --format=%B --no-patch >"$tmp/text"
      grep -a '^>' "$tmp/change" >>"$tmp/text" || [ $? = 1 ] || refuse "a push whose changes could not be read"

      # A grep that fails must not count as one that found nothing.
      absent() {
        local status=0
        grep -q "$@" || status=$?
        [ "$status" = 1 ]
      }

      absent -E '^:[0-7]+ 160000 ' "$tmp/files" || refuse "a push that adds a submodule"
      base=$("$git" -C "$dir" rev-list --boundary "$source" --not --remotes=origin | sed -n 's/^-//p' | head -n 1)
      [ -n "$base" ] || refuse "a push with no known base"

      for name in GH_TOKEN TRACEWAY_TOKEN CLAUDE_CODE_OAUTH_TOKEN OPENROUTER_API_KEY; do
        [ -n "''${!name:-}" ] || continue
        printf '%s\n' "''${!name}" >"$tmp/value"
        absent -aFf "$tmp/value" "$tmp/change" || refuse "a push that contains $name"
      done

      grep -aoE '/(mnt/media/Private|var/lib/(private/)?millhand)/[[:alnum:]_][[:alnum:]_.-]*|/home/(${
        lib.concatMapStringsSep "|" lib.escapeRegex people
      })\b' "$tmp/text" >"$tmp/paths" || [ $? = 1 ] || refuse "a push whose changes could not be read"
      sort -u -o "$tmp/paths" "$tmp/paths"
      while read -r path; do
        "$git" -C "$dir" grep -qF -e "$path" "$base" -- \
          || refuse "a push that adds a personal path the base branch does not have" "$path"
      done <"$tmp/paths"

      "$git" "$@" || refuse "GitHub or the network, while pushing ''${refspec#*:}"
    '';
  };

  gitConfig = pkgs.writeText "traceway-sre-gitconfig" (
    lib.generators.toGitINI {
      user = { inherit (cfg.git) name email; };
      commit.gpgSign = false;
      credential."https://github.com".helper = [
        ""
        "!gh auth git-credential"
      ];
    }
  );

  configFile =
    name: instance:
    let
      tool = tools.${instance.tool};
      state = stateOf name;
    in
    (pkgs.formats.yaml { }).generate "traceway-sre-${name}.yaml" {
      agent = {
        inherit (instance) tool;
        binary = "${sandbox name tool}";
        extra_args = tool.extraArgs;
        permission_mode = "restricted";
        timeout_minutes = 45;
      }
      // lib.optionalAttrs (instance.model != null) { inherit (instance) model; };
      traceway = {
        # For the links in issues and PRs. The daemon itself goes through the
        # CLI profile, on loopback, which is all the fence lets it reach. The
        # agent's `check` command reports the difference as a fault; it is not.
        server_url = traceway.publicUrl;
        inherit profile;
        sources = [ "alert_history" ];
        # The rules about one error. A metric alert has no code to fix.
        rule_types = [
          "new_error"
          "error_regression"
        ];
        # Acknowledging needs the CLI that can write.
        acknowledge = "never";
        # Traceway traces every request it answers, these included: at the
        # default minute they alone would fill 2 GB.
        poll_interval_seconds = 300;
        # What a night's outage of this unit may span.
        alert_history_lookback_minutes = 720;
        skills_dir = "${pkgs.traceway-cli}/share/traceway/skill";
      };
      forge = {
        kind = "github";
        draft_prs = true;
        inherit (instance) labels;
        branch_prefix = branchPrefix;
        evidence = "summary";
        # They would go to a branch of their own, which the rulesets refuse.
        evidence_images = "skip";
      };
      projects = lib.mapAttrsToList (project: repo: {
        traceway_project = project;
        repos = [
          {
            path = "${state}/repos/${baseNameOf repo.repo}";
            base_branch = repo.baseBranch;
            remote = "origin";
            allowed_commands = repo.allowedCommands;
          }
        ];
      }) instance.projects;
      runtime = {
        work_dir = "${state}/work";
        state_file = "${state}/state.json";
        log_dir = "${state}/logs";
        max_concurrent_jobs = 1;
        max_attempts_per_issue = tool.attempts;
        retry_cooldown_minutes = tool.cooldownMinutes;
        # Nix owns the version.
        auto_update = false;
      };
      redact = {
        private_ips = true;
        extra_patterns = [
          "/mnt/media/Private/[^\\s\"'`]+"
          "/var/lib/(private/)?millhand/[^\\s\"'`]+"
          # Traceway's own tokens; the tool can read one.
          "\\btw[prsw]_[A-Za-z0-9_-]{43}"
        ]
        ++ map (member: "\\b${member}\\b") homelab.household.members;
      };
    };

  # Everything is prepared again at every start, so a rotated token or a new
  # project needs only a restart. In the main process and not in ExecStartPre:
  # a switch waits for that, and a rollback for the switch.
  launch =
    name: instance:
    pkgs.writeShellApplication {
      name = "traceway-sre-launch";
      runtimeInputs = [
        gitGuard
        pkgs.gh
        pkgs.jq
      ];
      text = ''
        cd "$HOME"
        mkdir -p work tmp logs repos .config/traceway .local/state/traceway
        # No job outlives the daemon, and the tool may have made what is left of
        # one unreadable, which defeats the agent's own cleanup.
        chmod -R u+rwX work tmp
        rm -rf work/* tmp/*
        # Copies of what the tool wrote, up to 1 GB a job.
        [ "$(df --output=pcent . | tail -n 1 | tr -dc 0-9)" -lt 80 ] || rm -rf logs/*-evidence
        # The CLI reads its token from its profile and not from the environment.
        jq -n '{ profiles: { ${profile}: { url: "${traceway.localUrl}", username: "" } } }' \
          >.config/traceway/config.json
        jq -n '{ current_profile: "${profile}", profiles: { ${profile}: { jwt: env.TRACEWAY_TOKEN, credential_kind: "pat" } } }' \
          >.local/state/traceway/state.json

        clone() {
          local url="${cfg.forgeUrl}/$1" dir="repos/''${1##*/}"
          if [ ! -d "$dir/.git" ]; then
            rm -rf "$dir.new"
            git clone --quiet "$url" "$dir.new"
            mv "$dir.new" "$dir"
          fi
          # One remote, and gh told that it is the base: for a fork gh would
          # otherwise open pull requests against upstream.
          git -C "$dir" remote set-url origin "$url"
          git -C "$dir" config remote.origin.gh-resolved base
        }
        ${lib.concatMapStringsSep "\n" (repo: "clone ${lib.escapeShellArg repo.repo}") (
          lib.attrValues instance.projects
        )}

        # The agent exits when its first question to Traceway fails, and an
        # outage would use up its restarts: the nightly backup, a migration.
        answers() { ${lib.getExe pkgs.curl} -fs -m 10 -o /dev/null ${traceway.localUrl}/health; }
        if ! answers; then
          echo "waiting for Traceway"
          # A reload here must not look like a crash to `nixos-rebuild switch`.
          trap 'exit 0' USR1
          until answers; do sleep 10; done
        fi

        # `run`, not `supervise`: that one updates itself.
        exec ${lib.getExe pkgs.traceway-sre-agent} --config ${configFile name instance} run
      '';
    };

  # The agent's whole state is on a disk image of its own, reserved in full: the
  # server has one filesystem, and a tool that filled it, which takes no time at
  # all, would stop Headscale. Never unmounted, or a switch would pull it away
  # from under a job.
  disk =
    name:
    pkgs.writeShellApplication {
      name = "traceway-sre-disk";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.e2fsprogs
        pkgs.util-linux
      ];
      text = ''
        state=${stateOf name}
        ! mountpoint -q "$state" || exit 0
        umask 077
        if [ ! -e "$state.img" ]; then
          trap 'rm -f "$state.img.new"' EXIT
          # fallocate takes all there is before it reports that it is too little.
          room=$(($(df -B1 --output=avail /var/lib | tail -n 1) - $(numfmt --from=iec ${cfg.diskSize})))
          if [ "$room" -lt $((5 * 1024 ** 3)) ]; then
            echo "a ${cfg.diskSize} image would leave less than 5 GB free; not creating it"
            exit 1
          fi
          fallocate -l ${cfg.diskSize} "$state.img.new"
          # Without lazy_*, the kernel zeroes those blocks later by giving them
          # back to the server's disk.
          mkfs.ext4 -q -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "$state.img.new"
          mv "$state.img.new" "$state.img"
        fi
        mkdir -p "$state"
        mount -o loop,nosuid,nodev "$state.img" "$state"
        chown ${userOf name}:${userOf name} "$state"
      '';
    };

  # Root, because reading the firewall needs it.
  requireFence =
    name:
    pkgs.writeShellScript "traceway-sre-require-fence" ''
      for command in iptables ip6tables; do
        ${config.networking.firewall.package}/bin/$command -w -C OUTPUT \
          -m owner --uid-owner ${userOf name} -j ${chain} && continue
        echo "the $command fence for ${userOf name} is missing; not starting" >&2
        exit 1
      done
    '';

  # Sent once the reload is over: with no job running the agent exits at once, and
  # systemd calls a reload whose main process vanished failed, and so the switch.
  drain = pkgs.writeShellScript "traceway-sre-drain" ''
    (${pkgs.coreutils}/bin/sleep 2 && kill -USR1 "$1") </dev/null >/dev/null 2>&1 &
  '';

  # The agent logs an expired login, a tool that will not start or a refused
  # push as one line and carries on, so nothing would ever page for them.
  check =
    name: instance:
    pkgs.writeShellApplication {
      name = "traceway-sre-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
        pkgs.gh
        pkgs.traceway-cli
      ];
      text = ''
        problems=0
        problem() {
          echo "$1"
          problems=1
        }

        gh api user >/dev/null 2>&1 || problem "GitHub refused the bot's token"
        traceway projects list --profile ${profile} >/dev/null 2>&1 || problem "Traceway refused the agent's token"
        read -r space inodes < <(df --output=pcent,ipcent "$HOME" | tail -n 1 | tr -d %)
        [ "$space" -lt 80 ] && [ "$inodes" -lt 80 ] || problem "the agent's disk is nearly full; a restart clears old jobs and evidence"
        "$SANDBOXED_TOOL" --version >/dev/null || problem "the coding tool does not start in its sandbox"
        ${tools.${instance.tool}.login}
        if [ -s "$HOME/refused" ]; then
          seen=$HOME/refused.$(date +%FT%T)
          mv "$HOME/refused" "$seen"
          problem "$(wc -l <"$seen") push(es) refused since the last check; the reasons are in $seen"
        fi
        exit "$problems"
      '';
    };

  environment = name: instance: {
    HOME = stateOf name;
    TMPDIR = "${stateOf name}/tmp";
    TRACEWAY_SRE_STATE = stateOf name;
    SANDBOXED_TOOL = "${sandbox name tools.${instance.tool}}";
    SHELL = pkgs.runtimeShell;
    # Keeps /etc/bashrc from resetting PATH, where a job puts its own
    # `traceway` first.
    __NIXOS_SET_ENVIRONMENT_DONE = "1";
    GIT_CONFIG_GLOBAL = "${gitConfig}";
    GIT_TERMINAL_PROMPT = "0";
    GH_PROMPT_DISABLED = "1";
    GH_NO_UPDATE_NOTIFIER = "1";
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
    OPENCODE_DISABLE_AUTOUPDATE = "1";
    OPENCODE_DISABLE_LSP_DOWNLOAD = "1";
  };

  serviceConfig =
    name: instance:
    hardening
    // {
      User = userOf name;
      Group = userOf name;
      StateDirectory = userOf name;
      StateDirectoryMode = "0700";
      WorkingDirectory = stateOf name;
      EnvironmentFile = instance.environmentFile;

      Slice = "tracewaysre.slice";
      MemoryMax = "2G";
      MemorySwapMax = "0";
      TasksMax = 512;
      # First to go when the box itself runs out.
      OOMScoreAdjust = 500;
      Nice = 10;

      CapabilityBoundingSet = [ "" ];
      AmbientCapabilities = [ "" ];
      # What bubblewrap needs: its namespaces, a fresh /proc (the kernel grants
      # one only where nothing is mounted over the existing /proc, which these
      # three do), and the mount calls. MemoryDenyWriteExecute is absent
      # because both tools are JavaScript runtimes.
      RestrictNamespaces = "user pid mnt ipc uts";
      ProtectKernelTunables = false;
      ProtectKernelLogs = false;
      ProtectHostname = false;
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
        "@mount"
        "capset"
      ];
      SystemCallErrorNumber = "EPERM";

      # Behind the firewall fence, in case it is ever wrong.
      IPAddressDeny = privateNetworks;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_UNIX"
      ];
    };
in
{
  options.homelab.services.traceway-sre-agent = {
    enable = lib.mkEnableOption "Traceway's AI SRE agent";
    git = {
      name = lib.mkOption {
        type = lib.types.str;
        description = "Commit author: the bot account's name. Public.";
      };
      email = lib.mkOption {
        type = lib.types.str;
        example = "1234567+some-bot@users.noreply.github.com";
        description = "Commit email: the bot account's noreply address. Public.";
      };
    };
    diskSize = lib.mkOption {
      type = lib.types.str;
      default = "6G";
      description = "Size of each instance's disk image, reserved when it is first created and not changed afterwards";
    };
    forgeUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://github.com";
      internal = true;
      description = "Where repositories are cloned from; only a VM test changes it";
    };
    instances = lib.mkOption {
      default = { };
      description = "One agent per coding tool, each with its own user, clones and credentials";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              tool = lib.mkOption {
                type = lib.types.enum (lib.attrNames tools);
                description = "The coding tool that investigates and writes the fix";
              };
              model = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                example = "openrouter/<provider>/<model>";
                description = "Model as the tool names it; null leaves the tool's default";
              };
              labels = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ "traceway-sre" ];
                description = "Labels for the pull requests and issues, created when missing";
              };
              projects = lib.mkOption {
                default = { };
                description = "Traceway project name to the GitHub repository that holds its code";
                type = lib.types.attrsOf (
                  lib.types.submodule {
                    options = {
                      repo = lib.mkOption {
                        type = lib.types.strMatching "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+";
                        example = "owner/name";
                        description = "The repository fixes are pushed to, never its upstream";
                      };
                      baseBranch = lib.mkOption {
                        type = lib.types.str;
                        default = "main";
                        description = "Branch fixes start from and target";
                      };
                      allowedCommands = lib.mkOption {
                        type = lib.types.listOf lib.types.str;
                        default = [ ];
                        description = ''
                          Commands the tool may run in the worktree, such as a
                          test runner. Each one runs code the tool wrote; empty
                          leaves the testing to CI.
                        '';
                      };
                    };
                  }
                );
              };
              environmentFile = mkSecretOption {
                secret = userOf name;
                optionPath = "homelab.services.traceway-sre-agent.instances.${name}.environmentFile";
                hint = "an EnvironmentFile with GH_TOKEN, TRACEWAY_TOKEN and CLAUDE_CODE_OAUTH_TOKEN or OPENROUTER_API_KEY";
                description = "EnvironmentFile with the bot's GitHub token, a read-only Traceway token and the tool's model credential";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions =
      let
        projects = lib.concatMap (instance: lib.attrNames instance.projects) (lib.attrValues cfg.instances);
      in
      [
        {
          assertion = traceway.enable;
          message = "homelab.services.traceway-sre-agent needs homelab.services.traceway on the same host";
        }
        {
          assertion = lib.allUnique projects;
          message = "homelab.services.traceway-sre-agent: two instances share a project, so every error would be fixed twice";
        }
        {
          assertion = config.networking.firewall.enable && !config.networking.nftables.enable;
          message = "homelab.services.traceway-sre-agent: the fence is written for the iptables firewall";
        }
      ];

    users.users = lib.genAttrs users (user: {
      isSystemUser = true;
      group = user;
      home = "/var/lib/${user}";
    });
    users.groups = lib.genAttrs users (_: { });

    # Matched on the user that opened the socket, which a namespace inside the
    # unit does not change. One loopback port is open; everything else on this
    # box also goes out through `lo`, its LAN and tailnet addresses included.
    #
    # This runs again on every reload, and a failing line here would take the
    # whole firewall down with it. So the chain is replaced in one step, the
    # jumps are added only when missing, and a failure is reported and left
    # for `requireFence`, which keeps the agent stopped. There is deliberately
    # no stop command: the fence outlives a firewall restart.
    networking.firewall.extraCommands = ''
      {
        iptables-restore -w --noflush <<'EOF' && ip6tables-restore -w --noflush <<'EOF6'
      *filter
      :${chain} - [0:0]
      -A ${chain} -o lo -p tcp -d 127.0.0.1 --dport ${lib.last (lib.splitString ":" traceway.localUrl)} -j RETURN
      -A ${chain} -o lo -j REJECT
      ${lib.concatMapStringsSep "\n" (range: "-A ${chain} -d ${range} -j REJECT") privateNetworks}
      COMMIT
      EOF
      *filter
      :${chain} - [0:0]
      -A ${chain} -j REJECT
      COMMIT
      EOF6
      } || echo "the SRE agent's fence could not be written" >&2
      for user in ${toString users}; do
        for command in iptables ip6tables; do
          $command -w -C OUTPUT -m owner --uid-owner "$user" -j ${chain} 2>/dev/null \
            || $command -w -I OUTPUT -m owner --uid-owner "$user" -j ${chain} \
            || echo "the SRE agent's $command fence is missing for $user" >&2
        done
      done
    '';

    systemd.slices.tracewaysre.sliceConfig = {
      MemoryMax = "2560M";
      MemorySwapMax = "0";
      CPUWeight = 20;
      IOWeight = 20;
    };

    systemd.services = lib.mkMerge (
      lib.mapAttrsToList (name: instance: {
        ${userOf name} = {
          description = "Traceway SRE agent (${name})";
          wantedBy = [ "multi-user.target" ];
          # Not `requires`: the nightly backup stops Traceway, and would take
          # this down with it for good. Nor `wants`: a restart of this unit
          # would start Traceway while the backup copies its database.
          wants = [ "network-online.target" ];
          requires = [ "traceway-sre-disk-${name}.service" ];
          after = [
            "network-online.target"
            "firewall.service"
            "traceway.service"
            "traceway-sre-disk-${name}.service"
          ];
          # Wide enough to count a crash at the end of a 45 minute job, or it
          # would repeat for ever without a page.
          startLimitIntervalSec = 6 * 3600;
          startLimitBurst = 5;
          # A switch sends SIGUSR1 instead of stopping it: the agent finishes
          # the running job, exits, and Restart brings up the new version.
          reloadIfChanged = true;
          environment = environment name instance;
          path = [
            gitGuard
            pkgs.gh
            pkgs.traceway-cli
            pkgs.jq
            pkgs.ripgrep
            pkgs.bash
          ];
          serviceConfig = serviceConfig name instance // {
            ExecStartPre = "+${requireFence name}";
            ExecStart = lib.getExe (launch name instance);
            ExecReload = "${drain} $MAINPID";
            Restart = "always";
            RestartSec = "30s";
            # One page when it gives up, not one per restart (traceway.nix).
            RestartMode = "direct";
            RestartPreventExitStatus = 78;
            # A tool killed for its memory fails its job, not the daemon.
            OOMPolicy = "continue";
            KillMode = "mixed";
            TimeoutStopSec = "4min";
          };
        };

        "traceway-sre-disk-${name}" = {
          description = "Disk image of the Traceway SRE agent (${name})";
          # No RemainAfterExit: it has to look again at every start, or an agent
          # started after an unmount would write to the server's disk.
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = "5min";
            ExecStart = lib.getExe (disk name);
          };
        };

        "traceway-sre-check-${name}" = {
          description = "Check the Traceway SRE agent's logins and refused pushes (${name})";
          after = [
            "network-online.target"
            "${userOf name}.service"
            "traceway-sre-disk-${name}.service"
          ];
          wants = [ "network-online.target" ];
          requires = [ "traceway-sre-disk-${name}.service" ];
          environment = environment name instance;
          startAt = "10:07";
          serviceConfig = serviceConfig name instance // {
            Type = "oneshot";
            TimeoutStartSec = "10min";
            ExecStartPre = "+${requireFence name}";
            ExecStart = lib.getExe (check name instance);
          };
        };
      }) cfg.instances
    );

    # A log quotes whatever the tool read.
    systemd.tmpfiles.rules = map (user: "e /var/lib/${user}/logs - - - 30d") users;

    homelab.services.ntfy.notifyOnFailure = lib.concatMap (name: [
      (userOf name)
      "traceway-sre-disk-${name}"
      "traceway-sre-check-${name}"
    ]) (lib.attrNames cfg.instances);
  };
}
