# Bug bounty project template

Copy this folder once per program, fill in `scope.txt` and `program.md`, and
start `claude` (or `claude-via ...`) inside the copy. From the nix-config
checkout:

    cp -r templates/bug-bounty ~/Projects/bug-bounty/<program>

- `.claude/settings.json` lets passive recon and read-only proxy calls run
  without prompting, asks before scans, crawlers, fuzzers and Intruder, and
  turns off bypass-permissions mode in this project, where it would skip
  those prompts.
- `.claude/hooks/scope-guard` blocks Burp and ZAP calls, and the URLs, hosts
  and IP ranges given to testing tools, that aim outside `scope.txt`, and any
  command, fetch or Playwright/Firefox browser call that names a `!` host. It
  needs `jq` on PATH (`dev-security.nix`) and fails closed without it. The
  rules and hook assume the MCP servers are registered as `zap`, `burp`,
  `playwright` and `firefox`; a browser server under another name is not
  checked until its prefix is added to the hook's matcher.
- `.claude/skills/validate-finding` is the proof procedure and
  `.claude/skills/report-writing` drafts the HackerOne report; findings go in
  `findings/`.
- `.claude/skills/` also carries seven Trail of Bits plugins, which Claude Code
  loads from there with nothing to install: audit-context-building,
  static-analysis (semgrep, CodeQL, SARIF), variant-analysis,
  differential-review, insecure-defaults, cvss-scoring and fp-check. Claude
  Code asks you to trust each new copy of this folder once; until you do,
  none of them load. Their skills appear as `/<plugin>:<skill>`, for example
  `/static-analysis:semgrep`. Source, licence and the changes made are in
  `THIRD-PARTY.md`.
- `fp-check` is installed but off: it adds a model check every time Claude
  finishes a turn, which costs a call per turn and can trip up non-Claude
  models under `claude-via`. Turn it on for a deep source-code verification
  from `/plugin` → Installed, or set `"fp-check@skills-dir": true` in
  `.claude/settings.local.json`.
- Don't also install these plugins from the Trail of Bits marketplace: a
  marketplace copy takes precedence over the copy here, and it would bring back
  the pre-approved `Bash` access this copy removes.

OpenCode does not run Claude Code hooks, so nothing guards scope in an OpenCode
session. Use it for source review and reading, and send live traffic from
Claude Code (including `claude-via`), where the hook runs.
