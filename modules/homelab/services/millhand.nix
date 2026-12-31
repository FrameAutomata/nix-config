# Millhand triage boards (github.com/FrameAutomata/Millhand) for the household,
# all behind ONE vhost, https://jobs.<baseDomain>. A person signs in with
# GitHub and lands on their own board; the pipeline keeps running in GitHub
# Actions on their private copy. This box serves the board and, once the admin
# turns a board's owner mode on (`millhand-owner`), runs its AI features too,
# spending the provider key the admin set for it (`millhand-key`).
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
# routes (start-over, pipeline runs, the template update that pushes) to any
# peer it does not trust as the local admin, and behind nginx every TCP peer is
# loopback. UI_TRUST_LOOPBACK_PEER is what would hand those routes to anyone
# who can sign in, so it is never set.
# `--forwarded-allow-ips 127.0.0.1` makes the board see the real client from
# nginx's X-Forwarded-For, and UI_LAN=1 is what accepts the vhost's
# cross-origin POSTs AND turns the board's password check on at all.
# UI_REMOTE_OWNER is the one deliberate widening: it names the board's own
# GitHub login, and a request whose X-Millhand-Login (nginx's, set over the
# client's) matches it may use the owner's routes: the AI features, and the
# Setup wizard, which writes the copy's repository secrets and variables with
# the board's GH_TOKEN (hence that token's Secrets and Variables grants). It
# lives in the registry file, written only by `millhand-owner`, because the
# app ignores it from a checkout's .env and refuses to start with it beside
# UI_TRUST_LOOPBACK_PEER.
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

  hosted = lib.getExe' cfg.package "millhand-hosted";
  packets = lib.getExe' cfg.package "millhand-packets";
  home = "/var/lib/millhand/%i";
  checkout = "${home}/checkout";

  ghEnv = {
    GH_NO_UPDATE_NOTIFIER = "1";
    GH_PROMPT_DISABLED = "1";
    GIT_TERMINAL_PROMPT = "0";
  };
  boardEnv = ghEnv // {
    HOME = home;
    PYTHONUNBUFFERED = "1";
    # Where the links in its Discord messages lead.
    PACKETS_BOARD_URL = "https://${vhost}";
  };
  uiEnv = boardEnv // {
    UI_LAN = "1";
    UI_ALLOWED_HOSTS = vhost;
    # Present and empty, so the checkout's .env cannot set it: Millhand loads
    # .env without overriding a name the environment already has, and behind
    # nginx every peer is loopback.
    UI_TRUST_LOOPBACK_PEER = "";
  };

  # The board fetches the postings people paste and runs node and LibreOffice
  # over what it fetched. Millhand guards its own fetch; privateNetworks covers
  # every other process, in every unit carrying a board's identity: the clone
  # and update units too, since the board can write the .git/config that git
  # obeys there.
  #
  # Loopback stays open because nginx and the hourly refresh reach the board
  # over it, and that is the fence's known hole: through 127.0.0.1 every
  # internal vhost answers (nginx.nix allows 127.0.0.1) and so does every
  # service bound to loopback, Vaultwarden, Immich, FileBrowser, AdGuard's UI,
  # Scrutiny and Navidrome among them. Millhand's fetch of a pasted link
  # refuses loopback; node, LibreOffice, npm and git do not. The fix is
  # serving the board on a unix socket (uvicorn --uds, nginx proxy_pass unix:,
  # curl --unix-socket for the refresh) and then adding "localhost" to a
  # board's IPAddressDeny, as the form filler has it.
  inherit (import ./millhand-fence.nix) hardening privateNetworks;

  # A board's own identity: one dynamic user per person, its state dir the
  # only thing it can write. boardUser alone is that identity without the
  # registry file, for what runs a checkout's code but needs no credentials.
  boardUser = hardening // {
    DynamicUser = true;
    User = "millhand-%i";
    StateDirectory = "millhand/%i";
    StateDirectoryMode = "0700";
    CapabilityBoundingSet = [ "" ];
    AmbientCapabilities = [ "" ];
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
    # Fail a filtered call rather than kill the process. LibreOffice chowns
    # its profile files to their owner (a no-op), and ~@privileged turned that
    # into SIGSYS, killing every résumé render; the call stays blocked either
    # way, and the board runs node and LibreOffice down paths nobody listed.
    SystemCallErrorNumber = "EPERM";
    IPAddressDeny = privateNetworks;
    # A socket is a way around the line above: the Nix daemon builds a
    # derivation with the host's network for any user who asks, and tailscaled
    # answers for the tailnet. Each covers a directory that has to outlive the
    # board: one made anew is not covered (RuntimeDirectoryPreserve below).
    InaccessiblePaths = [
      "-/nix/var/nix/daemon-socket"
      "/run/tailscale"
    ];
    # A crash's core dump holds the keys and the person's answers. 1, not 0:
    # with 0 systemd-coredump still runs.
    LimitCORE = 1;
    # No IPv6 at all. The LAN's devices hold global addresses in the ISP's
    # prefix, which no fixed range can fence and which Millhand's guard reads
    # as public. A failed socket() sends every client here (Python, Node, curl,
    # Go) to the IPv4 address at once, where ::/0 in privateNetworks alone would
    # be a cgroup drop that hangs each connect to a dual-stack host until it
    # times out.
    # Nothing a board does needs IPv6: it listens on 127.0.0.1 and github.com
    # has no IPv6 address.
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_UNIX"
    ];
  };
  boardIdentity = boardUser // {
    EnvironmentFile = "${registry}/%i.env";
  };
  # Every board may connect to the form filler; only one that `millhand-forms`
  # turned on is told where it is.
  hasForms = cfg.formFiller != null;
  formAccess = lib.optionalAttrs hasForms { SupplementaryGroups = [ "millhand-forms" ]; };

  # The same settings as systemd-run arguments, rendered the way NixOS renders
  # a unit (a list is one assignment per element), so a transient unit cannot
  # drift from the template units. The caller replaces "%i" with the handle:
  # a transient unit is no template instance, so %i cannot mean it there.
  transientArgs =
    { serviceConfig, environment }:
    let
      value =
        v:
        if v == true then
          "true"
        else if v == false then
          "false"
        else
          toString v;
    in
    lib.escapeShellArgs (
      lib.concatLists (
        lib.mapAttrsToList (k: v: map (x: "--property=${k}=${value x}") (lib.toList v)) serviceConfig
      )
      ++ lib.mapAttrsToList (k: v: "--setenv=${k}=${v}") environment
    );

  # Per invocation, never written to .git/config: a token there would outlive
  # its rotation. gh answers git's credential request from GH_TOKEN.
  gitAuth = ''git -c credential.helper= -c "credential.helper=!gh auth git-credential"'';

  # Shared by every script that reads the registry. Values are written only by
  # the commands below, which admit nothing but [A-Za-z0-9._/:-], so a plain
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

  # A copy's export-reports.yml packages its whole report history, and a
  # board's Refresh fills in the reports it lacks from the newest such run.
  # Millhand never dispatches one, since a run spends the account's Actions
  # minutes; attach does, and the refresh when a board's missing reports grow.
  # A board's record is when this box last dispatched one for it, and the
  # fewest reports the board has reported missing since. Attach records 0, so
  # a backlog its export never filled (the run failed, or its artifact expired
  # before the board's first Refresh) is growth once that day has passed.
  exportState = "/var/lib/millhand-refresh";
  # The most one board can hold the hourly refresh: its Refresh, then a
  # dispatch. gh has no timeout of its own.
  refreshSec = 300;
  dispatchSec = 60;
  exportHelpers = ''
    export_record() { printf '%s/%s' ${exportState} "$1"; }
    write_export_record() {
      local tmp
      install -d -m 0700 ${exportState}
      tmp=$(mktemp "${exportState}/.record.XXXXXX")
      printf 'dispatched=%s\nmissing=%s\n' "$2" "$3" >"$tmp"
      mv "$tmp" "$(export_record "$1")"
    }
    # dispatch_export <handle> <repo> <token> <missing>. The token rides the
    # environment, never argv. What gh said is left in gh_said as one line,
    # without the characters a terminal acts on. A dispatch GitHub did not
    # answer in time (124) may still have started, so it is recorded like one
    # that did: retrying it hourly would break the once-a-day bound.
    # --foreground because attach runs on a terminal, and without it Ctrl-C
    # never reaches gh.
    dispatch_export() {
      local cfgdir rc=0
      cfgdir=$(mktemp -d)
      gh_said=$(GH_TOKEN="$3" GH_CONFIG_DIR="$cfgdir" \
        timeout --foreground ${toString dispatchSec} \
        gh workflow run export-reports.yml -R "$2" </dev/null 2>&1) || rc=$?
      rm -rf "$cfgdir"
      [ "$rc" -ne 124 ] || gh_said="no answer from GitHub within ${toString dispatchSec} s"
      gh_said=$(printf '%s' "$gh_said" | tr '\n' ' ' \
        | LC_ALL=C sed 's/[\x01-\x1f\x7f]//g; s/\xc2\+[\x80-\x9f]//g')
      if [ "$rc" -eq 0 ] || [ "$rc" -eq 124 ]; then
        write_export_record "$1" "$(date +%s)" "$4"
      fi
      return "$rc"
    }
  '';

  # The day each board's packets were last built, so a sweep that runs hourly
  # builds them once, and a day the box was off at the hour still gets its run.
  packetsState = "/var/lib/millhand-packets";

  # The keys that may read a board's log, one file for each board and all of
  # them in `keys`, which sshd reads as the account below.
  logState = "/var/lib/millhand-log";
  logUser = "millhand-log";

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

        board_file() {
          board_handle "$1"
          local f
          f=$(envfile "$1")
          [ -e "$f" ] || die "$1 has no board (millhand-list)"
          printf '%s' "$f"
        }

        # Through a temp file in the registry itself, so a board never starts on
        # a half-written EnvironmentFile and the result keeps mktemp's 0600.
        setv() {
          local tmp
          tmp=$(mktemp "$registry/.edit.XXXXXX")
          { grep -v "^$2=" "$1" || [ $? -eq 1 ]; printf '%s=%s\n' "$2" "$3"; } >"$tmp"
          mv "$tmp" "$1"
        }
        unsetv() {
          local tmp
          tmp=$(mktemp "$registry/.edit.XXXXXX")
          grep -v "^$2=" "$1" >"$tmp" || [ $? -eq 1 ]
          mv "$tmp" "$1"
        }

        # A checkout reaches pipeline/hosted.py by a template merge and then the
        # nightly fast-forward, so an older one is normal, not an error.
        has_hosted() { [ -e "${privateRoot}/$1/checkout/pipeline/hosted.py" ]; }
        has_packets() { [ -e "${privateRoot}/$1/checkout/pipeline/packets.py" ]; }
        has_forms() { grep -qs FORM_RUNNER_SOCKET "${privateRoot}/$1/checkout/pipeline/form_runner.py"; }
        need_hosted() {
          has_hosted "$1" || die "$1's checkout predates hosted setup (no pipeline/hosted.py). It arrives once their copy merges the Millhand template update; the nightly fast-forward, or sudo systemctl start millhand-update@$1, then brings it here."
        }

        # What a checkout's code prints reaches root's terminal, so the control
        # characters a terminal acts on (C0 but tab and newline, DEL, UTF-8 C1)
        # are dropped, per stream, so stdout stays machine-readable.
        scrub() { LC_ALL=C sed -u 's/[\x01-\x08\x0b-\x1f\x7f]//g; s/\xc2\+[\x80-\x9f]//g'; }
        run_scrubbed() { { "$@" 2>&1 1>&3 3>&- | scrub >&2; } 3>&1 | scrub; }

        ${exportHelpers}

        regen_log_keys() {
          local tmp f
          tmp=$(mktemp "${logState}/.keys.XXXXXX")
          for f in ${logState}/*.key; do
            [ ! -e "$f" ] || cat "$f" >>"$tmp"
          done
          chown root:${logUser} "$tmp"
          chmod 0640 "$tmp"
          mv "$tmp" ${logState}/keys
          # sshd asks for the key only at sign-in, so an open connection would
          # outlive the key it came with.
          loginctl terminate-user ${logUser} 2>/dev/null || true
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
            read -rsp "Fine-grained GitHub token for $1 (that repository only: Actions, Secrets and Variables read and write, Contents read): " t
            echo >&2
          else
            IFS= read -r t || true
          fi
          [[ "$t" =~ ^[A-Za-z0-9_]+$ ]] || die "that does not look like a GitHub token"
          printf '%s' "$t"
        }

        # grant_probe <repo> <token> <cfgdir> <endpoint> <permission> <what fails without it>
        # A GET, so it proves read at most: write cannot be checked without
        # writing to the person's repository.
        grant_probe() {
          local said
          said=$(GH_TOKEN="$2" GH_CONFIG_DIR="$3" GH_PROMPT_DISABLED=1 \
            gh api "repos/$1/$4?per_page=1" --silent 2>&1) && return 0
          if [[ "$said" == *"HTTP 403"* ]]; then
            echo "warning: the token has no $5 access on $1; without it, $6. It needs $5: read and write (edit the token's permissions on GitHub, or make a new one and run millhand-token); only read can be checked without writing" >&2
          else
            echo "warning: could not confirm $5 access on $1; without $5: read and write, $6" >&2
          fi
        }

        # The clone is what must work, so it is the hard check. Every other
        # grant is a feature the board loses, not a board that cannot run, so
        # its probe only warns, and never stops an attach or a rotation.
        check_access() {
          local cfgdir
          cfgdir=$(mktemp -d)
          if ! GH_TOKEN="$2" GH_CONFIG_DIR="$cfgdir" GIT_TERMINAL_PROMPT=0 \
               ${gitAuth} ls-remote --quiet "https://github.com/$1.git" HEAD >/dev/null; then
            rm -rf "$cfgdir"
            die "that token cannot read https://github.com/$1 (it needs Contents: read on that repository)"
          fi
          grant_probe "$1" "$2" "$cfgdir" actions/runs Actions "Refresh and Push fail"
          grant_probe "$1" "$2" "$cfgdir" actions/secrets Secrets \
            "the Setup wizard on the board cannot save to GitHub and millhand-key --also-cloud refuses"
          grant_probe "$1" "$2" "$cfgdir" actions/variables Variables \
            "the Setup wizard on the board cannot save to GitHub"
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
    echo "starting the board; its first start provisions the checkout, which can take a few minutes"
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

    # A copy that has been running for days has every tracker row and only
    # the reports its newest daily minted.
    rc=0
    dispatch_export "$handle" "$repo" "$token" 0 || rc=$?
    case "$rc" in
      0)
        echo "dispatched Export Reports on $repo''${gh_said:+ ($gh_said)}: the board fills in its older reports at its next Refresh once that run finishes, a minute or two from now"
        ;;
      124)
        echo "warning: Export Reports on $repo may not have started ($gh_said); if it did, the board fills in its older reports at its next Refresh once it finishes. ${
          if cfg.refreshInterval != null then
            "If they are still missing a day from now, millhand-refresh dispatches another"
          else
            "If they stay missing, run it from the copy's Actions tab"
        }" >&2
        ;;
      *)
        echo "warning: could not dispatch Export Reports on $repo, so the board's older reports stay missing until one runs; ${
          if cfg.refreshInterval != null then
            "millhand-refresh tries again once the board reports them missing"
          else
            "run it from the copy's Actions tab"
        }. GitHub said: $gh_said" >&2
        ;;
    esac
  '';

  tokenCommand = adminCommand "millhand-token" ''
    [ $# -eq 1 ] || { echo "usage: millhand-token <handle>   (new token on stdin or prompted)" >&2; exit 2; }
    handle=$1
    f=$(board_file "$handle")
    repo=$(getv JOB_SEARCH_REPO "$f")
    token=$(read_token "$repo")
    check_access "$repo" "$token"
    setv "$f" GH_TOKEN "$token"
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
    rm -f "$f" "$(export_record "$handle")" "${packetsState}/$handle" "${logState}/$handle.key"
    regen_log_keys
    regen_maps
    systemctl stop "millhand-ui@$handle.service"
    echo "detached $handle: its sign-in no longer reaches a board, and its token is gone."
    echo "The checkout and tracker stay in ${privateRoot}/$handle; millhand-attach with the same repo reuses them."
  '';

  listCommand = adminCommand "millhand-list" ''
    printf '%-14s %-20s %-36s %-5s %-5s %-7s %-5s %-4s %s\n' HANDLE GITHUB COPY PORT OWNER PACKETS FORMS LOG BOARD
    for h in $(attached); do
      f=$(envfile "$h")
      owner=off
      [ -z "$(getv UI_REMOTE_OWNER "$f")" ] || owner=on
      hour=$(getv PACKETS_HOUR "$f")
      forms=off
      [ -z "$(getv FORM_RUNNER_SOCKET "$f")" ] || forms=on
      log=off
      [ ! -e "${logState}/$h.key" ] || log=on
      printf '%-14s %-20s %-36s %-5s %-5s %-7s %-5s %-4s %s\n' "$h" "$(getv GITHUB_LOGIN "$f")" \
        "$(getv JOB_SEARCH_REPO "$f")" "$(getv PORT "$f")" "$owner" "''${hour:-off}" "$forms" "$log" \
        "$(systemctl is-active "millhand-ui@$h.service" || true)"
    done
  '';

  ownerCommand = adminCommand "millhand-owner" ''
    usage() { echo "usage: millhand-owner <handle> on|off" >&2; exit 2; }
    [ $# -eq 2 ] || usage
    handle=$1
    f=$(board_file "$handle")
    login=$(getv GITHUB_LOGIN "$f")
    was=off
    [ -z "$(getv UI_REMOTE_OWNER "$f")" ] || was=on
    case "$2" in
      on)
        setv "$f" UI_REMOTE_OWNER "$login"
        systemctl restart "millhand-ui@$handle.service"
        echo "owner mode $was -> on for $handle: the board's AI features are on for GitHub account $login, spending the provider keys set with millhand-key; sudo millhand-check $handle lists what is ready"
        grep -qE '^[A-Z][A-Z0-9_]*_API_KEY=' "$f" \
          || echo "note: no provider key is set for this board; unless its checkout's .env has one, its AI features have nothing to run on: sudo millhand-key $handle <NAME>_API_KEY" >&2
        has_hosted "$handle" \
          || echo "note: this checkout predates owner mode, so the board ignores it until their copy takes the Millhand template update" >&2
        ;;
      off)
        unsetv "$f" UI_REMOTE_OWNER
        systemctl restart "millhand-ui@$handle.service"
        echo "owner mode $was -> off for $handle: the board is back to reading, moving cards, Push and Refresh, with no packets or forms until it is on again; its provider keys stay set (millhand-key --remove drops one)"
        ;;
      *) usage ;;
    esac
  '';

  # The key arrives on a hidden prompt or stdin, never argv, which is
  # world-readable in /proc; it reaches gh on stdin for the same reason.
  keyCommand = adminCommand "millhand-key" ''
    usage() {
      echo "usage: millhand-key <handle> <NAME>_API_KEY [--also-cloud]   (key on stdin or prompted)" >&2
      echo "       millhand-key <handle> <NAME>_API_KEY --remove [--also-cloud]" >&2
      exit 2
    }
    [ $# -ge 2 ] || usage
    handle=$1 var=$2
    shift 2
    cloud=0 remove=0
    for a in "$@"; do
      case "$a" in
        --also-cloud) cloud=1 ;;
        --remove) remove=1 ;;
        *) usage ;;
      esac
    done
    f=$(board_file "$handle")
    [[ "$var" =~ ^[A-Z][A-Z0-9_]*_API_KEY$ ]] || die "'$var' is not a provider key name (like GEMINI_API_KEY)"
    repo=$(getv JOB_SEARCH_REPO "$f")

    if [ "$remove" -eq 0 ]; then
      if [ -t 0 ]; then
        read -rsp "$var for $handle's board: " value
        echo >&2
      else
        IFS= read -r value || true
      fi
      [[ "$value" =~ ^[A-Za-z0-9_-]+$ ]] || die "that does not look like an API key (letters, digits, - and _ only)"
    fi

    # Before the board's half, so a refusal leaves nothing changed.
    if [ "$cloud" -eq 1 ]; then
      cfgdir=$(mktemp -d)
      trap 'rm -rf "$cfgdir"' EXIT
      if [ "$remove" -eq 0 ]; then
        out=$(printf '%s' "$value" | GH_TOKEN="$(getv GH_TOKEN "$f")" GH_CONFIG_DIR="$cfgdir" \
          gh secret set "$var" --repo "$repo" 2>&1) \
          || die "could not set the repository secret $var on $repo, so nothing was changed. The board's token needs Secrets: read and write on that repository, which a token made before boards asked for it lacks: edit the token's permissions on GitHub, or make a new one and run millhand-token $handle (or set the secret in the copy's Settings, or run this without --also-cloud to set the board's key alone). GitHub said: $out"
        echo "set repository secret $var on $repo: its daily evaluates on this key from its next run"
      else
        # The token reads the repository (attach checks it), so a 404 here is
        # the secret, not the repository: already gone, or never set.
        if out=$(GH_TOKEN="$(getv GH_TOKEN "$f")" GH_CONFIG_DIR="$cfgdir" \
          gh secret delete "$var" --repo "$repo" 2>&1); then
          echo "deleted repository secret $var on $repo: its daily has no $var from its next run"
        elif [[ "$out" == *"HTTP 404"* ]]; then
          echo "$repo has no repository secret $var, so there was none to delete"
        else
          die "could not delete the repository secret $var on $repo, so nothing was changed. The board's token needs Secrets: read and write on that repository. GitHub said: $out"
        fi
      fi
    fi

    if [ "$remove" -eq 0 ]; then
      setv "$f" "$var" "$value"
      echo "set $var for $handle's board"
    else
      unsetv "$f" "$var"
      echo "removed $var from $handle's board"
    fi
    systemctl restart "millhand-ui@$handle.service"
    echo "restarted the board; sudo millhand-check $handle shows what it can do now"
  '';

  # The webhook is a credential (whoever holds it can post there), so it comes
  # on a hidden prompt or stdin like a provider key.
  packetsCommand = adminCommand "millhand-packets" ''
    usage() {
      echo "usage: millhand-packets <handle> on <hour 0-23>   (Discord webhook on stdin or prompted; empty keeps the one set)" >&2
      echo "       millhand-packets <handle> off|now" >&2
      exit 2
    }
    [ $# -ge 2 ] || usage
    handle=$1
    f=$(board_file "$handle")
    case "$2" in
      on)
        [ $# -eq 3 ] || usage
        [[ "$3" =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || die "'$3' is not an hour from 0 to 23"
        # Without it the kits it builds could not be opened, and Millhand's
        # guard on what a build fetches is off.
        [ -n "$(getv UI_REMOTE_OWNER "$f")" ] || die "turn owner mode on first: sudo millhand-owner $handle on"
        if [ -t 0 ]; then
          read -rsp "Discord webhook for $handle (Enter keeps the one set): " hook
          echo >&2
        else
          IFS= read -r hook || true
        fi
        [ -n "$hook" ] || hook=$(getv PACKETS_DISCORD_WEBHOOK "$f")
        [[ "$hook" =~ ^https://([a-z]+\.)?discord(app)?\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]] \
          || die "that does not look like a Discord webhook (https://discord.com/api/webhooks/...)"
        setv "$f" PACKETS_DISCORD_WEBHOOK "$hook"
        setv "$f" PACKETS_HOUR "$3"
        setv "$f" PUSH_ON_REFRESH true
        systemctl restart "millhand-ui@$handle.service"
        echo "packets on for $handle: built once a day after ''${3}:00 on the board's provider key, and its card moves now go to its copy with the hourly refresh (about 2 Actions minutes each time one is waiting)"
        has_packets "$handle" \
          || echo "note: this checkout has no pipeline/packets.py yet, so nothing is built until their copy takes the Millhand template update" >&2
        ;;
      off)
        [ $# -eq 2 ] || usage
        unsetv "$f" PACKETS_DISCORD_WEBHOOK
        unsetv "$f" PACKETS_HOUR
        unsetv "$f" PUSH_ON_REFRESH
        systemctl restart "millhand-ui@$handle.service"
        echo "packets off for $handle; its webhook is forgotten, and its card moves wait for Push again"
        ;;
      now)
        [ $# -eq 2 ] || usage
        [ -n "$(getv PACKETS_HOUR "$f")" ] || die "packets are off for $handle (millhand-packets $handle on <hour>)"
        [ -n "$(getv UI_REMOTE_OWNER "$f")" ] || die "turn owner mode on first: sudo millhand-owner $handle on"
        has_packets "$handle" || die "$handle's checkout has no pipeline/packets.py yet; it arrives with the Millhand template update"
        unit="millhand-packets@$handle.service"
        rc=0
        systemctl start "$unit" || rc=$?
        run_scrubbed journalctl -u "$unit" -I -o cat --no-pager
        exit "$rc"
        ;;
      *) usage ;;
    esac
  '';

  # Millhand keeps what it has sent in the checkout, so two installs that both
  # send could each apply to the same role.
  formsCommand = adminCommand "millhand-forms" ''
    usage() { echo "usage: millhand-forms <handle> on|off" >&2; exit 2; }
    [ $# -eq 2 ] || usage
    handle=$1
    f=$(board_file "$handle")
    case "$2" in
      on)
        [ -n "$(getv UI_REMOTE_OWNER "$f")" ] || die "turn owner mode on first: sudo millhand-owner $handle on"
        setv "$f" FORM_RUNNER_SOCKET ${config.systemd.sockets.millhand-forms.socketConfig.ListenStream}
        systemctl restart "millhand-ui@$handle.service"
        echo "form filling on for $handle; nothing is sent until they approve it on the board. sudo millhand-check $handle says whether it is ready"
        echo "Send from this board only: in every other copy of theirs, run python -m pipeline.apply_form stop, and mark what those have sent as Applied on this board (README \"Filling in application forms\")"
        has_forms "$handle" \
          || echo "note: this checkout can't use the form filler yet, so nothing is filled in until their copy takes the Millhand template update" >&2
        [ -n "$(getv PACKETS_HOUR "$f")" ] \
          || echo "note: packets are off for $handle, so no form is filled in by itself, and a role it sends is marked Applied in their copy only once they press Push" >&2
        ;;
      off)
        unsetv "$f" FORM_RUNNER_SOCKET
        systemctl restart "millhand-ui@$handle.service"
        echo "form filling off for $handle; what was sent stays on record in the checkout"
        ;;
      *) usage ;;
    esac
  '';

  # For a key that can do nothing else, so that a computer (or an agent on it)
  # can be given a board's log without the admin's login.
  logCommand = adminCommand "millhand-log" ''
    usage() {
      echo "usage: millhand-log <handle> on <ssh-ed25519 public key>   (one made for this: ssh-keygen -t ed25519 -f ~/.ssh/millhand-log)" >&2
      echo "       millhand-log <handle> off" >&2
      exit 2
    }
    [ $# -ge 2 ] || usage
    handle=$1 what=$2
    shift 2
    board_file "$handle" >/dev/null
    case "$what" in
      on)
        # The comment is dropped: it usually names a person and a computer.
        [[ "$*" =~ ^ssh-ed25519\ (AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43})(\ .*)?$ ]] \
          || die "that is not an ssh-ed25519 public key (the one line in the .pub file)"
        key=''${BASH_REMATCH[1]}
        for f in ${logState}/*.key; do
          [ -e "$f" ] && [ "$f" != "${logState}/$handle.key" ] || continue
          ! grep -qF "$key" "$f" || die "that key already reads $(basename "$f" .key)'s log; make another for $handle"
        done
        tmp=$(mktemp "${logState}/.key.XXXXXX")
        printf 'restrict,command="%s" ssh-ed25519 %s\n' "$handle" "$key" >"$tmp"
        mv "$tmp" "${logState}/$handle.key"
        regen_log_keys
        echo "log access on for $handle: whoever holds that key reads what its last packets run printed, employers and roles included, with ssh ${logUser}@<this server>, and can do nothing else"
        ;;
      off)
        [ $# -eq 0 ] || usage
        rm -f "${logState}/$handle.key"
        regen_log_keys
        echo "log access off for $handle"
        ;;
      *) usage ;;
    esac
  '';

  # As the board, so a link the board put in the log's place leads nowhere the
  # board could not go itself.
  logArgs = transientArgs {
    serviceConfig = boardUser // {
      WorkingDirectory = checkout;
      PrivateNetwork = true;
      RuntimeMaxSec = 60;
    };
    environment = { };
  };
  logShowCommand = adminCommand "millhand-log-show" ''
    [ $# -eq 1 ] || die "usage: millhand-log-show <handle>"
    handle=$1
    board_file "$handle" >/dev/null
    [ -e "${logState}/$handle.key" ] || die "log access is off for $handle"
    unit="millhand-packets@$handle.service"
    # The times are the journal's: systemd forgets a unit that ended well.
    systemctl show "$unit" -p ActiveState
    run_scrubbed journalctl -u "$unit" -I -o short-iso --no-hostname --no-pager || true
    args=(${logArgs})
    run_scrubbed systemd-run --description="Read a Millhand board's log" \
      --pipe --wait --collect --quiet "''${args[@]//"%i"/$handle}" \
      -- ${lib.getExe' pkgs.coreutils "tail"} -c 2000000 career-ops/output/packets.log </dev/null
  '';

  # The account's login shell, so it has no other. sshd hands it the key's own
  # command (the handle) and never what the client asked for.
  logShell = pkgs.writeShellScriptBin "millhand-log-shell" ''
    [ "''${1-}" = -c ] || exit 1
    exec ${config.security.wrapperDir}/sudo -n ${lib.getExe logShowCommand} "$2"
  '';

  seedArgs = transientArgs {
    serviceConfig = boardUser // {
      WorkingDirectory = checkout;
    };
    environment = boardEnv;
  };
  # The board's environment, for its provider keys, minus the two
  # credentials no readiness check reads.
  checkArgs = transientArgs {
    serviceConfig =
      boardIdentity
      // formAccess
      // {
        WorkingDirectory = checkout;
        UnsetEnvironment = [
          "GH_TOKEN"
          "UI_PASSWORD"
        ];
      };
    environment = uiEnv;
  };

  # Root only checks and starts: the checkout's code runs in a transient unit
  # under the board's own identity, so whatever it writes is the board's.
  seedCommand = adminCommand "millhand-seed" ''
    usage() {
      echo "usage: millhand-seed <handle> [--replace] < seed.tgz" >&2
      echo "       (seed.tgz from python -m pipeline.hosted pack --out seed.tgz, on a laptop clone of their copy)" >&2
      exit 2
    }
    if [ $# -lt 1 ] || [ $# -gt 2 ]; then usage; fi
    handle=$1
    replace=()
    case "''${2-}" in
      "") ;;
      --replace) replace=(--replace) ;;
      *) usage ;;
    esac
    board_file "$handle" >/dev/null
    need_hosted "$handle"
    [ ! -t 0 ] || die "give the setup archive on stdin: copy here what python -m pipeline.hosted pack --out seed.tgz made on a laptop clone of their copy, then sudo millhand-seed $handle < seed.tgz (README \"AI features\")"
    args=(${seedArgs})
    run_scrubbed systemd-run --unit="millhand-seed-$handle" --description="Seed the Millhand board's checkout ($handle)" \
      --pipe --wait --collect --quiet "''${args[@]//"%i"/$handle}" \
      -- ${hosted} seed "''${replace[@]}" \
      || die "seeding $handle's checkout failed (see above); the board was not restarted"
    systemctl restart "millhand-ui@$handle.service"
    echo "seeded $handle's checkout and restarted the board; sudo millhand-check $handle shows what is ready"
  '';

  checkCommand = adminCommand "millhand-check" ''
    usage() { echo "usage: millhand-check <handle> [--json] [--strict]" >&2; exit 2; }
    [ $# -ge 1 ] || usage
    handle=$1
    shift
    for a in "$@"; do
      case "$a" in
        --json | --strict) ;;
        *) usage ;;
      esac
    done
    board_file "$handle" >/dev/null
    need_hosted "$handle"
    args=(${checkArgs})
    run_scrubbed systemd-run --unit="millhand-check-$handle" --description="Check the Millhand board's checkout ($handle)" \
      --pipe --wait --collect --quiet "''${args[@]//"%i"/$handle}" \
      -- ${hosted} check "$@" </dev/null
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

  provisionScript = pkgs.writeShellApplication {
    name = "millhand-provision";
    text = ''
      if [ ! -e pipeline/hosted.py ]; then
        echo "this checkout predates hosted provisioning (no pipeline/hosted.py); nothing to do, and the board runs as before"
        exit 0
      fi
      exec ${hosted} provision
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

  packetsAll = withPrelude {
    name = "millhand-packets-boards";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      config.systemd.package
    ];
    # The day is recorded before the build: a failed one pages and is not tried
    # again until tomorrow, or it would spend the key and message the person
    # every hour. What it printed stays in its own journal: this unit's output
    # goes to the household's ntfy topic when one fails.
    text = ''
      status=0
      today=$(date +%F)
      now=$(date +%-H)
      for h in $(attached); do
        hour=$(getv PACKETS_HOUR "$(envfile "$h")")
        [ -n "$hour" ] || continue
        # Without one nobody could open a kit, approve a form or press Stop.
        [ -n "$(getv UI_REMOTE_OWNER "$(envfile "$h")")" ] || continue
        [ "$now" -ge "$hour" ] || continue
        [ "$(cat "${packetsState}/$h" 2>/dev/null)" != "$today" ] || continue
        [ -e "${privateRoot}/$h/checkout/pipeline/packets.py" ] || continue
        printf '%s\n' "$today" >"${packetsState}/$h"
        if systemctl start "millhand-packets@$h.service"; then
          echo "$h: packets built"
        else
          echo "$h: packets failed; see journalctl -u millhand-packets@$h" >&2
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
      pkgs.jq
      pkgs.gh
    ];
    text = ''
      body=$(mktemp)
      trap 'rm -f "$body"' EXIT

      ${exportHelpers}

      # A board lacks reports its cloud tracker links when it started
      # mid-history or was down across two dailies (Refresh pulls only the
      # newest). A report the export does not hold either stays missing for
      # good, so after a dispatch another goes only when the count has grown
      # past the fewest the board reported since, and a day has passed;
      # otherwise such a report would dispatch one every hour. A count of 0
      # keeps a record until its day is out, so one that falls to 0 and grows
      # again waits too. Never fails the refresh, and a board on an older
      # checkout sends no count at all.
      request_export() {
        local h=$1 f=$2 missing rec at="" fewest=0 now recent=0 repo rc=0
        missing=$(jq -r '.missing_reports // 0' "$body" 2>/dev/null) || return 0
        [[ "$missing" =~ ^[0-9]+$ ]] || return 0
        rec=$(export_record "$h")
        now=$(date +%s)
        if [ -e "$rec" ]; then
          at=$(getv dispatched "$rec")
          fewest=$(getv missing "$rec")
          [[ "$fewest" =~ ^[0-9]+$ ]] || fewest=0
        fi
        if [[ "$at" =~ ^[0-9]+$ ]]; then
          # Written while the clock ran ahead, it would never come of age.
          if [ "$at" -gt "$now" ]; then
            at=$now
            write_export_record "$h" "$at" "$fewest"
          fi
          [ $((now - at)) -ge 86400 ] || recent=1
        fi
        if [ "$missing" -eq 0 ]; then
          if [ "$recent" -eq 0 ]; then
            rm -f "$rec"
          elif [ "$fewest" -ne 0 ]; then
            write_export_record "$h" "$at" 0
          fi
          return 0
        fi
        if [[ "$at" =~ ^[0-9]+$ ]]; then
          if [ "$missing" -lt "$fewest" ]; then
            write_export_record "$h" "$at" "$missing"
            return 0
          fi
          if [ "$missing" -eq "$fewest" ] || [ "$recent" -eq 1 ]; then
            return 0
          fi
        fi
        repo=$(getv JOB_SEARCH_REPO "$f")
        dispatch_export "$h" "$repo" "$(getv GH_TOKEN "$f")" "$missing" || rc=$?
        case "$rc" in
          0)
            echo "$h: $missing reports missing; dispatched Export Reports on $repo, which the next refresh fills them in from"
            ;;
          124)
            echo "$h: $missing reports missing; Export Reports on $repo may not have started ($gh_said), and counts as dispatched" >&2
            ;;
          *)
            echo "$h: $missing reports missing, and could not dispatch Export Reports on $repo: $gh_said" >&2
            ;;
        esac
        return 0
      }

      refresh_one() {
        local h=$1 f code
        f=$(envfile "$h")
        # Credentials ride stdin, not argv: argv is world-readable in /proc.
        code=$(printf 'Authorization: Basic %s\n' \
            "$(printf ':%s' "$(getv UI_PASSWORD "$f")" | base64 -w0)" \
          | curl -sS -m ${toString refreshSec} -o "$body" -w '%{http_code}' -X POST -H @- \
              -H ${lib.escapeShellArg "Host: ${vhost}"} \
              -H ${lib.escapeShellArg "Origin: https://${vhost}"} \
              "http://127.0.0.1:$(getv PORT "$f")/api/refresh") || true
        case "$code" in
          200)
            echo "$h: $(cat "$body")"
            request_export "$h" "$f"
            ;;
          409)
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

    package = lib.mkOption {
      type = lib.types.package;
      description = ''
        Millhand's `packages.<system>.board`: the board server
        (`millhand-board`, its main program) and `millhand-hosted`, which
        provisions, checks and seeds a checkout.
      '';
    };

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

    boardMemoryMax = lib.mkOption {
      type = lib.types.str;
      default = "2G";
      example = "3G";
      description = ''
        systemd MemoryMax for each board (`millhand-ui@`), which also gets no
        swap. A board runs node merges and LibreOffice résumé renders (several
        candidates per tailored résumé) on a server every other service shares
        (16 GB on wheezertbts), so a runaway render meets the OOM killer inside
        its own board instead of squeezing the box; systemd then restarts that
        board. Raise it if a board's journal shows OOM kills during ordinary
        renders.
      '';
    };

    boardTasksMax = lib.mkOption {
      type = lib.types.ints.positive;
      default = 512;
      description = ''
        systemd TasksMax (processes and threads) for each board
        (`millhand-ui@`), so a fork or thread loop in the node or LibreOffice
        a checkout runs is refused inside that board rather than exhausting
        the host's PIDs. Raise it if a board logs failures to start a process
        or thread.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      attachCommand
      tokenCommand
      detachCommand
      listCommand
      ownerCommand
      keyCommand
      seedCommand
      checkCommand
      packetsCommand
      logCommand
    ]
    ++ lib.optional hasForms formsCommand;

    users.users.${logUser} = {
      isSystemUser = true;
      group = logUser;
      description = "Reads a Millhand board's log over ssh";
      shell = lib.getExe logShell;
    };
    users.groups.${logUser} = { };
    security.sudo.extraRules = [
      {
        users = [ logUser ];
        runAs = "root";
        commands = [
          {
            command = lib.getExe logShowCommand;
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];
    # Last, because a Match block runs to the next one.
    services.openssh.extraConfig = lib.mkAfter ''
      Match User ${logUser}
        AuthenticationMethods publickey
        AuthorizedKeysFile ${logState}/keys
    '';

    systemd.services.tailscaled = lib.mkIf config.services.tailscale.enable {
      serviceConfig.RuntimeDirectoryPreserve = true;
    };

    systemd.tmpfiles.rules = [
      "d /run/tailscale 0755 root root -"
      "d ${registry} 0700 root root -"
      "d ${mapsDir} 0750 root nginx -"
      "d ${logState} 0750 root ${logUser} -"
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
      extraConfig.request-logging = false;
    };

    homelab.nginx.internal.${subdomain} = {
      proxyPass = "http://127.0.0.1:$millhand_port";
      # The Setup wizard uploads a résumé. Kept above the app's own cap (which
      # refuses with a sentence), so nginx's bare 413 never meets a résumé the
      # app would take.
      clientMaxBodySize = "10m";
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
          access_log off;
          default_type text/plain;
          location / {
            return 403 "No job board is linked to the GitHub account $http_x_millhand_login.\nAsk the admin to link it, or sign out at https://${vhost}/oauth2/sign_out and use the account they linked.\n";
          }
        }
      '';

      # A board's requests name companies and roles, and the access log would keep
      # them for months. An error's line has the request in it too, and a board
      # that is restarting is an error.
      virtualHosts.${vhost} = {
        extraConfig = ''
          access_log off;
          error_log stderr crit;
        '';
        locations = {
          "/".extraConfig = ''
            auth_request /oauth2/auth;
            error_page 401 = @millhand_sign_in;
            auth_request_set $millhand_login $upstream_http_x_auth_request_user;
            proxy_set_header Authorization $millhand_auth;
            proxy_set_header X-Millhand-Login $millhand_login;
            proxy_hide_header WWW-Authenticate;
            # Refresh and Push wait on GitHub and can outlast nginx's 60 s
            # default; the hourly refresh allows them 300 s too.
            proxy_read_timeout 300s;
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
    };

    systemd.services = {
      # Wants, not Requires: every start provisions first and the board starts
      # whatever the result, so a failed provision pages and shows in the
      # page's readiness messages but is never a down board.
      "millhand-ui@" = {
        description = "Millhand board (%i)";
        after = [
          "network-online.target"
          "millhand-provision@%i.service"
        ];
        wants = [
          "network-online.target"
          "millhand-provision@%i.service"
        ];
        partOf = [ "millhand-boards.service" ];
        onFailure = lib.optional homelab.services.ntfy.enable "homelab-notify@%N.service";
        # With RestartSec=10s the default 5-in-10s limit can never trip, so a
        # crash loop would restart forever without ever reaching onFailure.
        startLimitIntervalSec = 300;
        startLimitBurst = 5;
        environment = uiEnv;
        serviceConfig =
          boardIdentity
          // formAccess
          // {
            WorkingDirectory = checkout;
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe cfg.package)
              "--host 127.0.0.1"
              "--port \${PORT}"
              "--forwarded-allow-ips 127.0.0.1"
            ];
            Restart = "on-failure";
            RestartSec = "10s";
            MemoryMax = cfg.boardMemoryMax;
            # Swap is uncapped by default, so a board at MemoryMax would push the
            # excess into the swap every service shares and meet the OOM killer
            # only once that is full.
            MemorySwapMax = "0";
            TasksMax = cfg.boardTasksMax;
          };
      };

      # No registry file: provisioning needs no credentials, and npm must never
      # see the board's GitHub token. Nothing schedules it either: the nightly
      # update restarts a board whose checkout moved, and that start
      # re-provisions, so a new pin or lockfile lands on its own.
      "millhand-provision@" = {
        description = "Provision the Millhand board's checkout (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        partOf = [ "millhand-boards.service" ];
        onFailure = lib.optional homelab.services.ntfy.enable "homelab-notify@%N.service";
        environment = boardEnv;
        serviceConfig = boardUser // {
          Type = "oneshot";
          WorkingDirectory = checkout;
          ExecStart = lib.getExe provisionScript;
          # A oneshot has no start timeout by default, and the board waits on
          # this one, so a stall would hold it down indefinitely. Millhand caps
          # each step (a git call at 5 minutes, an npm install at 15) but not
          # the run, whose caps add up to about 40, so a stall late in a slow
          # provision is killed here, with no sentence naming the step. A
          # longer limit would hold the board down longer on every such start.
          TimeoutStartSec = "20min";
        };
      };

      "millhand-clone@" = {
        description = "Clone the Millhand board's checkout (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        environment = ghEnv // {
          HOME = home;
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
          HOME = home;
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

      # The board's own identity and limits: it fetches postings and renders
      # résumés as the board does.
      "millhand-packets@" = {
        description = "Build the Millhand board's packets (%i)";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        partOf = [ "millhand-boards.service" ];
        environment = boardEnv;
        serviceConfig =
          boardIdentity
          // formAccess
          // {
            Type = "oneshot";
            WorkingDirectory = checkout;
            ExecStart = packets;
            # Kits by the AI, then forms at up to 8 minutes a try.
            TimeoutStartSec = "3h";
            UnsetEnvironment = [
              "GH_TOKEN"
              "UI_PASSWORD"
            ];
            MemoryMax = cfg.boardMemoryMax;
            MemorySwapMax = "0";
            TasksMax = cfg.boardTasksMax;
          };
      };

      millhand-packets = {
        description = "Build the day's packets on every Millhand board that asked for them";
        after = [ "millhand-boards.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe packetsAll;
          StateDirectory = baseNameOf packetsState;
          StateDirectoryMode = "0700";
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
        environment = ghEnv;
        serviceConfig = hardening // {
          Type = "oneshot";
          ExecStart = lib.getExe refreshAll;
          # A oneshot has no start timeout by default, and one that never ends
          # absorbs every later timer start and never fails, so never pages.
          # Every call in it is capped and every board is a member's, so a run
          # past this (one board to spare) is stuck in something uncapped.
          TimeoutStartSec = (refreshSec + dispatchSec) * (lib.length members + 1);
          CapabilityBoundingSet = [ "" ];
          ReadOnlyPaths = [ registry ];
          StateDirectory = baseNameOf exportState;
          StateDirectoryMode = "0700";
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
      # Later in the hour than the refresh, whose results it builds from.
      millhand-packets = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:30";
      };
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
      "millhand-packets"
      "oauth2-proxy"
    ]
    ++ lib.optional (cfg.refreshInterval != null) "millhand-refresh"
    ++ lib.optional (cfg.updateInterval != null) "millhand-update";

    # Their logs name the employers and roles a person is looking at, and the
    # addresses people sign in with.
    homelab.services.ntfy.privateUnits = [
      "millhand-boards"
      "millhand-packets"
      "millhand-provision"
      "millhand-refresh"
      "millhand-ui"
      "millhand-update"
      "oauth2-proxy"
    ];

    # Every tracker and report: the only copy outside an Actions cache that
    # evicts after 7 idle days. Stopping the starter stops every board and any
    # provisioning in flight (PartOf), and starting it brings them back.
    homelab.services.backup = {
      statePaths = [
        privateRoot
        registry
      ];
      quiesceUnits = [ "millhand-boards" ];
      excludePaths = [
        "${privateRoot}/*/checkout/.ui-cache/latest"
        # npm's trees and cache, fontconfig's cache, LibreOffice's profile:
        # the next provision or résumé render rebuilds each
        "${privateRoot}/*/checkout/node_modules"
        "${privateRoot}/*/checkout/career-ops/node_modules"
        "${privateRoot}/*/.npm"
        "${privateRoot}/*/.cache"
        "${privateRoot}/*/checkout/output/.lo-profile"
      ];
    };
  };
}
