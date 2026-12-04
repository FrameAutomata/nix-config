# Millhand triage boards (github.com/FrameAutomata/Millhand) for the household,
# all behind ONE vhost, https://jobs.<baseDomain>. A person signs in with
# GitHub and lands on their own board; the pipeline keeps running in GitHub
# Actions on their private copy, and this box serves only the board.
#
# PEOPLE ARE RUNTIME STATE, NOT CONFIG. Like the Samba, FileBrowser and
# headscale accounts homelab-onboard creates, a board is attached at runtime
# (`sudo millhand-attach`) and lives under /var/lib. This repo is public and
# Millhand's first rule is that nothing public may reveal who is job searching,
# so no handle, GitHub login or copy is named here, and adding a person needs
# no rebuild.
#
# One process, dynamic user and checkout per person: the app has no multi-user
# model, so the checkout IS the isolation boundary.
#
# AUTHENTICATION IS OAUTH2-PROXY'S, AUTHORIZATION IS THE MAP. oauth2-proxy
# accepts any GitHub account; a login with no line in the runtime map gets the
# no-board page and never reaches a board. nginx then REPLACES the
# Authorization header with that board's internal password, so nothing a
# client sends can pick a board or reach one unauthenticated, and the person
# never holds a board password at all.
#
# THE LOAD-BEARING PART IS WHAT IS NOT SET. The app refuses its dangerous
# routes (start-over, pipeline runs, the route that writes repository secrets,
# the template update that pushes) to any peer it does not trust as the local
# admin, and behind nginx every TCP peer is loopback. UI_TRUST_LOOPBACK_PEER is
# what would hand those routes to anyone who can sign in, so it is never set.
# `--forwarded-allow-ips 127.0.0.1` makes the board see the real client from
# nginx's X-Forwarded-For, and UI_LAN=1 is what accepts the vhost's
# cross-origin POSTs AND turns the board's password check on at all.
#
# Checkouts are NOT managed by Nix: the board rewrites career-ops/ and
# .ui-cache/ inside them on every status change, Refresh and Push. Attach
# clones once; the nightly update only fast-forwards, so a vanished checkout
# fails loudly instead of becoming a quiet data reset.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.services.millhand;
  homelab = config.homelab;
  mkSecretOption = import ../secret-option.nix { inherit lib config; };

  subdomain = "jobs";
  vhost = "${subdomain}.${homelab.baseDomain}";
  members = lib.unique ([ homelab.user ] ++ homelab.household.members);

  # Root-only: each person's token and internal board password.
  registry = "/var/lib/millhand-boards";
  # nginx's master runs as nginx, not root, so the generated maps (which carry
  # the internal passwords) are group-nginx and kept apart from the tokens.
  mapsDir = "/var/lib/millhand-nginx";
  # DynamicUser state: what is reachable as /var/lib/millhand/<handle> inside a
  # board's unit really lives here (see CLAUDE.md's DynamicUser backup note).
  privateRoot = "/var/lib/private/millhand";

  oauthAddress = "127.0.0.1:4180";
  noBoardPort = 8800;
  firstPort = 8801;
  lastPort = 8899;

  # Mirrors `packages.<system>.ui` in Millhand's flake (held there to
  # requirements-ui.txt): the board imports none of the scraping stack.
  pythonEnv = pkgs.python3.withPackages (
    ps:
    (with ps; [
      fastapi
      uvicorn
      markdown
      python-multipart
    ])
    ++ ps.uvicorn.optional-dependencies.standard
  );

  ghEnv = {
    GH_NO_UPDATE_NOTIFIER = "1";
    GH_PROMPT_DISABLED = "1";
    GIT_TERMINAL_PROMPT = "0";
  };

  hardening = {
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectProc = "invisible";
    ProtectClock = true;
    ProtectHostname = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    SystemCallArchitectures = "native";
    UMask = "0077";
  };

  # A board's own identity: one dynamic user per person, its state dir the
  # only thing it can write.
  boardIdentity = hardening // {
    DynamicUser = true;
    User = "millhand-%i";
    StateDirectory = "millhand/%i";
    StateDirectoryMode = "0700";
    EnvironmentFile = "${registry}/%i.env";
    CapabilityBoundingSet = [ "" ];
    AmbientCapabilities = [ "" ];
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
  };

  # Per invocation, never written to .git/config: a token there would outlive
  # its rotation. gh answers git's credential request from GH_TOKEN.
  gitAuth = ''git -c credential.helper= -c "credential.helper=!gh auth git-credential"'';

  # Shared by every script that reads the registry. Values are written only by
  # the commands below, which admit nothing but [A-Za-z0-9._/-], so a plain
  # line read is exact and nothing is ever sourced.
  prelude = ''
    registry=${registry}
    die() { echo "error: $*" >&2; exit 1; }
    getv() { sed -n "s/^$1=//p" "$2" | head -n 1; }
    envfile() { printf '%s/%s.env' "$registry" "$1"; }
    attached() {
      local f
      for f in "$registry"/*.env; do
        [ -e "$f" ] || continue
        basename "$f" .env
      done
    }
  '';

  # Not every script calls every shared helper.
  withPrelude =
    args:
    pkgs.writeShellApplication (
      args
      // {
        excludeShellChecks = [ "SC2329" ];
        text = prelude + args.text;
      }
    );

  adminInputs = [
    pkgs.coreutils
    pkgs.gnused
    pkgs.gnugrep
    pkgs.gh
    pkgs.git
    config.systemd.package
  ];

  adminCommand =
    name: text:
    withPrelude {
      inherit name;
      runtimeInputs = adminInputs;
      text = ''
        maps=${mapsDir}
        members=(${lib.escapeShellArgs members})
        [ "$(id -u)" -eq 0 ] || die "run as root: sudo ${name}"

        is_member() {
          local m
          for m in "''${members[@]}"; do [ "$m" = "$1" ] && return 0; done
          return 1
        }

        board_handle() {
          is_member "$1" || die "'$1' is not a household member (homelab.household.members, or the admin)"
        }

        # Each map line matches the login case-insensitively, as GitHub does.
        regen_maps() {
          local ports auth h f login
          ports=$(mktemp "$maps/.ports.XXXXXX")
          auth=$(mktemp "$maps/.auth.XXXXXX")
          for h in $(attached); do
            f=$(envfile "$h")
            login=$(getv GITHUB_LOGIN "$f")
            printf '~*^%s$ %s;\n' "$login" "$(getv PORT "$f")" >>"$ports"
            printf '~*^%s$ "Basic %s";\n' "$login" \
              "$(printf ':%s' "$(getv UI_PASSWORD "$f")" | base64 -w0)" >>"$auth"
          done
          chown root:nginx "$ports" "$auth"
          chmod 0640 "$ports" "$auth"
          mv "$ports" "$maps/ports.map"
          mv "$auth" "$maps/auth.map"
          systemctl reload nginx.service
        }

        read_token() {
          local t
          if [ -t 0 ]; then
            read -rsp "Fine-grained GitHub token for $1 (Actions read/write, Contents read): " t
            echo >&2
          else
            IFS= read -r t || true
          fi
          [[ "$t" =~ ^[A-Za-z0-9_]+$ ]] || die "that does not look like a GitHub token"
          printf '%s' "$t"
        }

        # The clone is what must work, so it is the hard check. Actions access
        # can only be probed through the API, and a missing grant makes the
        # first refresh page, so a probe that cannot reach GitHub only warns.
        check_access() {
          local cfgdir
          cfgdir=$(mktemp -d)
          if ! GH_TOKEN="$2" GH_CONFIG_DIR="$cfgdir" GIT_TERMINAL_PROMPT=0 \
               ${gitAuth} ls-remote --quiet "https://github.com/$1.git" HEAD >/dev/null; then
            rm -rf "$cfgdir"
            die "that token cannot read https://github.com/$1 (it needs Contents: read on that repository)"
          fi
          if ! GH_TOKEN="$2" GH_CONFIG_DIR="$cfgdir" GH_PROMPT_DISABLED=1 \
               gh api "repos/$1/actions/runs?per_page=1" --silent 2>/dev/null; then
            echo "warning: could not confirm Actions access on $1; Refresh and Push need Actions read/write" >&2
          fi
          rm -rf "$cfgdir"
        }

        free_port() {
          local p used h
          used=" "
          for h in $(attached); do used+="$(getv PORT "$(envfile "$h")") "; done
          for ((p = ${toString firstPort}; p <= ${toString lastPort}; p++)); do
            [[ "$used" == *" $p "* ]] || { echo "$p"; return 0; }
          done
          die "no free board port left in ${toString firstPort}-${toString lastPort}"
        }

        ${text}
      '';
    };

  attachCommand = adminCommand "millhand-attach" ''
    if [ $# -ne 3 ]; then
      echo "usage: millhand-attach <handle> <github-login> <owner/repo>   (token on stdin or prompted)" >&2
      exit 2
    fi
    handle=$1 login=$2 repo=$3
    board_handle "$handle"
    [[ "$login" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ ]] || die "'$login' is not a GitHub login"
    [[ "$repo" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || die "'$repo' is not owner/name"
    f=$(envfile "$handle")
    [ ! -e "$f" ] || die "$handle already has a board (millhand-list); rotate its token with millhand-token, or millhand-detach first"
    for h in $(attached); do
      other=$(getv GITHUB_LOGIN "$(envfile "$h")")
      [ "''${other,,}" != "''${login,,}" ] || die "GitHub account $login already opens $h's board"
    done

    token=$(read_token "$repo")
    check_access "$repo" "$token"
    port=$(free_port)
    password=$(head -c 64 /dev/urandom | base64 -w0 | tr -dc 'A-Za-z0-9' | head -c 32)

    tmp=$(mktemp "$registry/.attach.XXXXXX")
    printf 'GITHUB_LOGIN=%s\nJOB_SEARCH_REPO=%s\nGH_TOKEN=%s\nUI_PASSWORD=%s\nPORT=%s\n' \
      "$login" "$repo" "$token" "$password" "$port" >"$tmp"
    mv "$tmp" "$f"

    unit="millhand-clone@$handle.service"
    if ! systemctl start "$unit"; then
      journalctl -u "$unit" -I -o cat --no-pager >&2
      rm -f "$f"
      die "could not clone $repo; nothing was attached"
    fi
    journalctl -u "$unit" -I -o cat --no-pager

    # Linked only once it answers, so the first sign-in never meets a 502.
    systemctl start millhand-boards.service
    systemctl start "millhand-ui@$handle.service"
    for _ in $(seq 60); do
      (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
      sleep 1
    done
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null \
      || echo "warning: the board is not answering yet; see journalctl -u millhand-ui@$handle" >&2
    regen_maps
    echo "attached: GitHub account $login signs in at https://${vhost} and lands on $handle's board ($repo, port $port)"
  '';

  tokenCommand = adminCommand "millhand-token" ''
    [ $# -eq 1 ] || { echo "usage: millhand-token <handle>   (new token on stdin or prompted)" >&2; exit 2; }
    handle=$1
    board_handle "$handle"
    f=$(envfile "$handle")
    [ -e "$f" ] || die "$handle has no board (millhand-list)"
    repo=$(getv JOB_SEARCH_REPO "$f")
    token=$(read_token "$repo")
    check_access "$repo" "$token"
    tmp=$(mktemp "$registry/.token.XXXXXX")
    { grep -v '^GH_TOKEN=' "$f"; printf 'GH_TOKEN=%s\n' "$token"; } >"$tmp"
    mv "$tmp" "$f"
    systemctl restart "millhand-ui@$handle.service"
    echo "rotated $handle's token and restarted the board"
  '';

  detachCommand = adminCommand "millhand-detach" ''
    [ $# -eq 1 ] || { echo "usage: millhand-detach <handle>" >&2; exit 2; }
    handle=$1
    board_handle "$handle"
    f=$(envfile "$handle")
    [ -e "$f" ] || die "$handle has no board (millhand-list)"
    # Unlinked before it stops, so a sign-in in between meets the no-board
    # page rather than a 502.
    rm -f "$f"
    regen_maps
    systemctl stop "millhand-ui@$handle.service"
    echo "detached $handle: its sign-in no longer reaches a board, and its token is gone."
    echo "The checkout and tracker stay in ${privateRoot}/$handle; millhand-attach with the same repo reuses them."
  '';

  listCommand = adminCommand "millhand-list" ''
    printf '%-14s %-20s %-36s %-5s %s\n' HANDLE GITHUB COPY PORT BOARD
    for h in $(attached); do
      f=$(envfile "$h")
      printf '%-14s %-20s %-36s %-5s %s\n' "$h" "$(getv GITHUB_LOGIN "$f")" \
        "$(getv JOB_SEARCH_REPO "$f")" "$(getv PORT "$f")" \
        "$(systemctl is-active "millhand-ui@$h.service" || true)"
    done
  '';

  cloneScript = pkgs.writeShellApplication {
    name = "millhand-clone";
    runtimeInputs = [
      pkgs.gh
      pkgs.git
    ];
    text = ''
      dest="/var/lib/millhand/$1/checkout"
      : "''${GH_TOKEN:?missing from the registry file}"
      : "''${JOB_SEARCH_REPO:?missing from the registry file}"
      want="https://github.com/$JOB_SEARCH_REPO.git"
      if [ -e "$dest" ]; then
        # The raw URL, not `remote get-url`, which expands insteadOf rewrites.
        have=$(git -C "$dest" config --get remote.origin.url || true)
        if [ "$have" = "$want" ]; then
          echo "reusing the existing checkout of $JOB_SEARCH_REPO at $(git -C "$dest" rev-parse --short HEAD)"
          exit 0
        fi
        echo "$dest holds a checkout of ''${have:-something else}; move it aside to attach $JOB_SEARCH_REPO" >&2
        exit 1
      fi
      ${gitAuth} clone --quiet "$want" "$dest"
      echo "cloned $JOB_SEARCH_REPO at $(git -C "$dest" rev-parse --short HEAD)"
    '';
  };

  updateScript = pkgs.writeShellApplication {
    name = "millhand-update-checkout";
    runtimeInputs = [
      pkgs.gh
      pkgs.git
      pkgs.coreutils
    ];
    text = ''
      checkout="/var/lib/millhand/$1/checkout"
      if [ ! -d "$checkout/.git" ]; then
        echo "no checkout at $checkout; detach and re-attach this board" >&2
        exit 1
      fi
      cd "$checkout"
      if ! git diff --quiet HEAD --; then
        echo "tracked files are modified; refusing to update. Inspect, do not reset blindly:" >&2
        git status --short --untracked-files=no >&2
        exit 1
      fi
      before=$(git rev-parse HEAD)
      ${gitAuth} fetch --quiet origin main
      if ! git merge --ff-only --quiet FETCH_HEAD; then
        echo "checkout has diverged from origin/main; refusing to merge or reset it" >&2
        exit 1
      fi
      after=$(git rev-parse HEAD)
      if [ "$before" != "$after" ]; then
        echo "updated $(git rev-parse --short "$before")..$(git rev-parse --short "$after")"
        touch "$RUNTIME_DIRECTORY/restart"
      else
        echo "already current at $(git rev-parse --short HEAD)"
      fi
    '';
  };

  restartIfUpdated = pkgs.writeShellScript "millhand-restart-if-updated" ''
    if [ -e "/run/millhand-update/$1/restart" ]; then
      exec ${config.systemd.package}/bin/systemctl restart "millhand-ui@$1.service"
    fi
  '';

  startAll = withPrelude {
    name = "millhand-start-boards";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      config.systemd.package
    ];
    # --no-block: each board is PartOf this unit, so waiting on its start job
    # from inside this unit's own start would order the two against each other.
    text = ''
      for h in $(attached); do
        systemctl start --no-block "millhand-ui@$h.service"
      done
    '';
  };

  updateAll = withPrelude {
    name = "millhand-update-boards";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      config.systemd.package
    ];
    text = ''
      status=0
      for h in $(attached); do
        unit="millhand-update@$h.service"
        if systemctl start "$unit"; then
          journalctl -u "$unit" -I -o cat --no-pager | sed "s/^/$h: /"
        else
          echo "$h: update failed:" >&2
          journalctl -u "$unit" -I -o cat --no-pager | sed "s/^/$h: /" >&2
          status=1
        fi
      done
      exit "$status"
    '';
  };

  # A 404 saying no run has succeeded yet, a 409 (a local job holds the
  # tracker), a 502 that is the cloud being unreachable, and a board that is
  # down (stopped for the backup window; the board's own unit pages on a crash)
  # are all "try next hour". Anything else is configuration that will not fix
  # itself (a token that is expired, revoked, under-scoped or pointed at the
  # wrong repo: a 502 the app words as "gh is not authenticated", or gh's own
  # HTTP 401/403/404) and fails so it pages, because a board that silently stops
  # refreshing looks exactly like a quiet job market.
  refreshAll = withPrelude {
    name = "millhand-refresh-boards";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.gnugrep
      pkgs.curl
    ];
    text = ''
      body=$(mktemp)
      trap 'rm -f "$body"' EXIT

      refresh_one() {
        local h=$1 f code
        f=$(envfile "$h")
        # Credentials ride stdin, not argv: argv is world-readable in /proc.
        code=$(printf 'Authorization: Basic %s\n' \
            "$(printf ':%s' "$(getv UI_PASSWORD "$f")" | base64 -w0)" \
          | curl -sS -m 300 -o "$body" -w '%{http_code}' -X POST -H @- \
              -H ${lib.escapeShellArg "Host: ${vhost}"} \
              -H ${lib.escapeShellArg "Origin: https://${vhost}"} \
              "http://127.0.0.1:$(getv PORT "$f")/api/refresh") || true
        case "$code" in
          200 | 409)
            echo "$h: $(cat "$body")"
            ;;
          000)
            echo "$h: board not reachable; skipping this refresh"
            ;;
          404)
            echo "$h: $(cat "$body")"
            grep -q 'No successful pipeline runs' "$body" || return 1
            ;;
          502)
            echo "$h: $(cat "$body")"
            if grep -qE 'not authenticated|HTTP 40[134]' "$body"; then
              echo "$h: GitHub refused this board's token, or it cannot see its copy: sudo millhand-token $h" >&2
              return 1
            fi
            ;;
          *)
            echo "$h: refresh answered HTTP $code: $(cat "$body")" >&2
            return 1
            ;;
        esac
      }

      status=0
      for h in $(attached); do refresh_one "$h" || status=1; done
      exit "$status"
    '';
  };
in
{
  options.homelab.services.millhand = {
    enable = lib.mkEnableOption "household Millhand job boards behind one GitHub sign-in";

    oauth2KeyFile = mkSecretOption {
      secret = "millhand-oauth2";
      optionPath = "homelab.services.millhand.oauth2KeyFile";
      hint = "OAUTH2_PROXY_CLIENT_ID, OAUTH2_PROXY_CLIENT_SECRET and OAUTH2_PROXY_COOKIE_SECRET for the GitHub OAuth App";
      description = "oauth2-proxy EnvironmentFile for the jobs vhost's GitHub sign-in";
    };

    refreshInterval = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "hourly";
      description = ''
        systemd calendar spec for pulling every board's newest cloud results, or
        null to leave it to the Refresh button. Hourly because the cloud daily's
        start drifts by hours, and an unchanged refresh is one API call plus a
        small artifact download.
      '';
    };

    updateInterval = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "*-*-* 03:30:00";
      description = ''
        systemd calendar spec for fast-forwarding every board's checkout to its
        copy's main (a board restarts only when it moved), or null to update by
        hand.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      attachCommand
      tokenCommand
      detachCommand
      listCommand
    ];

    systemd.tmpfiles.rules = [
      "d ${registry} 0700 root root -"
      "d ${mapsDir} 0750 root nginx -"
    ];

    services.oauth2-proxy = {
      enable = true;
      provider = "github";
      keyFile = cfg.oauth2KeyFile;
      httpAddress = "http://${oauthAddress}";
      redirectURL = "https://${vhost}/oauth2/callback";
      # Who may sign in is not oauth2-proxy's question here; which board a
      # login opens is the map's, and an unmapped login opens none.
      email.domains = [ "*" ];
      upstream = [ "static://202" ];
      setXauthrequest = true;
      reverseProxy = true;
      trustedProxyIP = [ "127.0.0.1" ];
      extraConfig.skip-provider-button = true;
    };

    homelab.nginx.internal.${subdomain} = {
      proxyPass = "http://127.0.0.1:$millhand_port";
      dashboard = {
        name = "Job board";
        description = "Your job search — sign in with GitHub";
        icon = "mdi-briefcase-search";
        category = "Household";
      };
    };

    services.nginx = {
      # Globs, not file names: a glob matching nothing is not an error, so
      # nginx -t passes before the first attach and on a switch that reloads
      # nginx before tmpfiles has run.
      appendHttpConfig = ''
        map $millhand_login $millhand_port {
          default ${toString noBoardPort};
          include ${mapsDir}/ports*.map;
        }
        map $millhand_login $millhand_auth {
          default "";
          include ${mapsDir}/auth*.map;
        }
        server {
          listen 127.0.0.1:${toString noBoardPort};
          default_type text/plain;
          location / {
            return 403 "No job board is linked to the GitHub account $http_x_millhand_login.\nAsk the admin to link it, or sign out at https://${vhost}/oauth2/sign_out and use the account they linked.\n";
          }
        }
      '';

      virtualHosts.${vhost}.locations = {
        "/".extraConfig = ''
          auth_request /oauth2/auth;
          error_page 401 = @millhand_sign_in;
          auth_request_set $millhand_login $upstream_http_x_auth_request_user;
          proxy_set_header Authorization $millhand_auth;
          proxy_set_header X-Millhand-Login $millhand_login;
          proxy_hide_header WWW-Authenticate;
        '';
        "= /oauth2/auth" = {
          proxyPass = "http://${oauthAddress}";
          recommendedProxySettings = true;
          extraConfig = ''
            internal;
            proxy_set_header Content-Length "";
            proxy_pass_request_body off;
          '';
        };
        "/oauth2/" = {
          proxyPass = "http://${oauthAddress}";
          recommendedProxySettings = true;
          extraConfig = ''
            proxy_set_header X-Auth-Request-Redirect $scheme://$host$request_uri;
          '';
        };
        "@millhand_sign_in".return = "307 https://${vhost}/oauth2/start?rd=$request_uri";
      };
    };

    systemd.services = {
      "millhand-ui@" = {
        description = "Millhand board (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        partOf = [ "millhand-boards.service" ];
        onFailure = lib.optional homelab.services.ntfy.enable "homelab-notify@%N.service";
        # With RestartSec=10s the default 5-in-10s limit can never trip, so a
        # crash loop would restart forever without ever reaching onFailure.
        startLimitIntervalSec = 300;
        startLimitBurst = 5;
        path = [
          pkgs.gh
          pkgs.git
        ];
        environment = ghEnv // {
          HOME = "/var/lib/millhand/%i";
          UI_LAN = "1";
          UI_ALLOWED_HOSTS = vhost;
          PYTHONUNBUFFERED = "1";
        };
        serviceConfig = boardIdentity // {
          WorkingDirectory = "/var/lib/millhand/%i/checkout";
          ExecStart = lib.concatStringsSep " " [
            "${pythonEnv}/bin/python -m uvicorn pipeline.app.server:app"
            "--host 127.0.0.1"
            "--port \${PORT}"
            "--forwarded-allow-ips 127.0.0.1"
          ];
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };

      "millhand-clone@" = {
        description = "Clone the Millhand board's checkout (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        environment = ghEnv // {
          HOME = "/var/lib/millhand/%i";
        };
        serviceConfig = boardIdentity // {
          Type = "oneshot";
          ExecStart = "${lib.getExe cloneScript} %i";
        };
      };

      "millhand-update@" = {
        description = "Fast-forward the Millhand board's checkout (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        environment = ghEnv // {
          HOME = "/var/lib/millhand/%i";
        };
        serviceConfig = boardIdentity // {
          Type = "oneshot";
          RuntimeDirectory = "millhand-update/%i";
          ExecStart = "${lib.getExe updateScript} %i";
          # The board's own user cannot restart a unit; this root half acts on
          # the flag the update leaves.
          ExecStartPost = "+${restartIfUpdated} %i";
        };
      };

      millhand-boards = {
        description = "Start every attached Millhand board";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = lib.getExe startAll;
        };
      };

      millhand-refresh = lib.mkIf (cfg.refreshInterval != null) {
        description = "Pull the newest cloud results into every Millhand board";
        after = [ "millhand-boards.service" ];
        serviceConfig = hardening // {
          Type = "oneshot";
          ExecStart = lib.getExe refreshAll;
          CapabilityBoundingSet = [ "" ];
          ReadOnlyPaths = [ registry ];
        };
      };

      millhand-update = lib.mkIf (cfg.updateInterval != null) {
        description = "Fast-forward every Millhand board's checkout";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe updateAll;
        };
      };
    };

    systemd.timers = {
      millhand-refresh = lib.mkIf (cfg.refreshInterval != null) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.refreshInterval;
          RandomizedDelaySec = "10m";
        };
      };
      millhand-update = lib.mkIf (cfg.updateInterval != null) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.updateInterval;
          Persistent = true;
          RandomizedDelaySec = "15m";
        };
      };
    };

    homelab.services.ntfy.notifyOnFailure = [
      "millhand-boards"
      "oauth2-proxy"
    ]
    ++ lib.optional (cfg.refreshInterval != null) "millhand-refresh"
    ++ lib.optional (cfg.updateInterval != null) "millhand-update";

    # Every tracker and report: the only copy outside an Actions cache that
    # evicts after 7 idle days. Stopping the starter stops every board
    # (PartOf), and starting it brings them back.
    homelab.services.backup = {
      statePaths = [
        privateRoot
        registry
      ];
      quiesceUnits = [ "millhand-boards" ];
      excludePaths = [ "${privateRoot}/*/checkout/.ui-cache/latest" ];
    };
  };
}
