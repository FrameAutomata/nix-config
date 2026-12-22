# Bug bounty tooling: the recon, source-review and proxy binaries an agent
# shells out to, plus `claude-via` for running Claude Code against another
# provider's models. Imported by frame-automata and frame-automobile, the
# machines Thomas hunts from, and deliberately NOT by wonudesktop — same
# admin-vs-not split as dev-tools.nix, whose family this joins.
#
# What steers the agent is NOT declared here. Skills, plugins and MCP
# registrations are per-user state under ~/.claude that Claude Code's own
# commands install and update (OpenCode reads the same ~/.claude/skills), and
# ZAP's MCP add-on comes from ZAP's marketplace into ~/.ZAP. A store copy of any
# of them would be read-only to the tool that is meant to update it. This layer
# is only the half that has to be on PATH, so a skill calling `subfinder` finds
# the same binary on both machines.
{ pkgs, ... }:

let
  # Every model alias and the subagent model are pinned to the one ID, so a
  # session measures that model alone. Left unset, Claude Code sends background
  # and subagent work to its default Claude IDs through the same gateway.
  #
  # The key is read at run time from a file the user places. The store is
  # world-readable, and frame-automobile holds no agenix identity to decrypt
  # with; on frame-automata an age secret can be written to the same path.
  claudeVia = pkgs.writeShellApplication {
    name = "claude-via";
    runtimeInputs = [
      pkgs.claude-code
      pkgs.coreutils
    ];
    text = ''
      gateway="''${1:-}"
      model="''${2:-}"
      if [ -z "$gateway" ] || [ -z "$model" ]; then
        echo "usage: claude-via <openrouter|opencode|opencode-go> <model-id> [claude args...]" >&2
        exit 64
      fi
      shift 2

      case "$gateway" in
        openrouter)
          base_url="https://openrouter.ai/api"
          key_name="openrouter"
          ;;
        opencode)
          base_url="https://opencode.ai/inference/anthropic"
          key_name="opencode"
          ;;
        opencode-go)
          base_url="https://opencode.ai/inference/go/anthropic"
          key_name="opencode"
          ;;
        *)
          echo "claude-via: unknown gateway '$gateway'" >&2
          exit 64
          ;;
      esac

      key_file="''${XDG_CONFIG_HOME:-$HOME/.config}/claude-via/$key_name.token"
      if [ ! -r "$key_file" ]; then
        echo "claude-via: put the $key_name API key in $key_file (mode 600)" >&2
        exit 78
      fi

      ANTHROPIC_AUTH_TOKEN="$(tr -d '[:space:]' < "$key_file")"
      export ANTHROPIC_AUTH_TOKEN
      # Exported empty rather than unset: a non-empty API key in the caller's
      # environment would win over the token and go to the gateway instead.
      export ANTHROPIC_API_KEY=""
      export ANTHROPIC_BASE_URL="$base_url"
      export ANTHROPIC_MODEL="$model"
      export ANTHROPIC_DEFAULT_OPUS_MODEL="$model"
      export ANTHROPIC_DEFAULT_SONNET_MODEL="$model"
      export ANTHROPIC_DEFAULT_HAIKU_MODEL="$model"
      export CLAUDE_CODE_SUBAGENT_MODEL="$model"

      exec claude "$@"
    '';
  };
in

{
  environment.systemPackages = with pkgs; [
    subfinder
    dnsx
    httpx
    katana
    gau
    ffuf
    arjun
    # No nuclei-templates beside it: nuclei fetches and updates its own, and
    # the store copy would hold every scan to the templates of the lock's date.
    nuclei
    interactsh
    seclists

    semgrep
    codeql
    trufflehog
    gitleaks

    # Beside ZAP, not instead of it. ZAP's MCP add-on, by its 2026-04 launch
    # tool list, can crawl, scan and read history but cannot send one edited
    # request; PortSwigger's MCP extension can, and it loads without a
    # Professional licence.
    burpsuite
    zap

    jq
    # The rate guard hook in a bug bounty program folder runs on it, and fails
    # closed: without it every shell command in that folder is blocked.
    python3
    claudeVia
  ];

  # Plasma links all of /share today, behind an upstream FIXME to stop.
  # Restated so ffuf's wordlists do not silently depend on that:
  # /run/current-system/sw/share/wordlists/seclists
  environment.pathsToLink = [ "/share/wordlists" ];
}
