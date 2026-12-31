# nix-config — wheezertbts homelab + frame-automata / frame-automobile / wonudesktop
NixOS 26.05 flake. Four hosts: `wheezertbts` (live server; roommates depend on
it), `frame-automata` (Thomas's desktop, admin workstation),
`frame-automobile` (Thomas's laptop, no secrets on it) and `wonudesktop`
(girlfriend's desktop — 5800X3D/RTX 2070 Super, gaming + productivity; the one
host NOT administered by the person using it, NOT yet installed).

## Code Style

- **No pointless comments**: Do not add comments that simply describe what the code does. The code should be self-explanatory. Only add comments when explaining non-obvious "why" decisions.

## Hard rules
- Never disable openssh / remove authorized keys / close port 22.
- Never break Headscale (apex vhost wheezertbts.duckdns.org → :8080, ports 80/443, DuckDNS timer).
- Secrets via agenix only; *File/environmentFile options, never inline.
- Build → test → switch; verify a fresh ssh session after network/firewall changes.
- Don't restructure /mnt/media data without explicit approval.

## Commands
- Rebuild: sudo nixos-rebuild switch --flake .#wheezertbts
  (or .#frame-automata, .#frame-automobile, .#wonudesktop)
- Safe try: sudo nixos-rebuild test --flake .#wheezertbts
  A test that ADDS an out-of-tree kernel module: plain modprobe searches
  /run/booted-system and fails. If the kernel is unchanged, use
  sudo modprobe -d /run/current-system/kernel-modules <module>; else switch
  and reboot (rebooting a test generation boots the old one).
- Rollback: sudo nixos-rebuild switch --rollback
- Format: nix fmt   <- run before every commit; CI gates it (checks.formatting).
  nixos-generate-config does NOT emit nixfmt-clean output, so a freshly
  regenerated hardware-configuration.nix fails the check until you run this.
- Build one package alone (the packaging loop): nix build .#aurral / .#headroom
- Contribution tooling (nixpkgs-review, nix-init, nurl, nix-update, nixfmt,
  nixpkgs-lint-community): nix develop, or `direnv allow` once and it is
  automatic. Do NOT nixpkgs-review on the server — it can mean thousands of
  rebuilds and roommates depend on that box.
- Checks: nix build .#checks.x86_64-linux.<name>
  (names: nix eval .#checks.x86_64-linux --apply builtins.attrNames)
  NOT `nix flake check` — it walks nixosConfigurations, so wonudesktop's throw
  makes it red, AND it builds every check. See the comment on `checks`.
- Secret edit (run from the secrets dir — the CLI resolves rules relative to cwd):
  cd hosts/wheezertbts/secrets      # server secrets
  cd hosts/frame-automata/secrets   # desktop secrets (samba-client.age)
  on the server (FILE must come right after -e, and sudo may drop $EDITOR):
    sudo EDITOR=nano agenix -e <name>.age -i /etc/ssh/ssh_host_ed25519_key
  on the desktop (admin key at ~/.ssh/id_ed25519): agenix -e <name>.age
  Keep the DUCKDNS_TOKEN=... env format when editing duckdns-token.age.

## Map
- hosts/wheezertbts/ — server config + its secrets
  tv.nix = the living-room TV seat: the `tv-seat` unit runs sway on tty1 as
  the locked user `tv` (no password, no groups, not a household member; do NOT
  `passwd tv` — the handle is reserved in household.nix), and sway starts BOTH
  `jellyfin-desktop --tv --fullscreen` (browsing + the Bonfire gate) and
  `jellyfin-mpv-shim` (HDR playback, cast from a phone). HDMI ranked as the
  default sink via a wireplumber rule, power key ignored, tv-seat registered
  for ntfy failure pushes. It was cage until 2026-09-17; cage has NO
  colour-management code, so HDR was unreachable under it. WLR_RENDERER=vulkan
  is load-bearing (GLES2 has no output colour transforms). HDR is NOT left on:
  10-bit 4K fits 24/30Hz but not 60Hz, so mpv-shim's pre_media_cmd/stop_cmd/
  media_ended_cmd hooks swap the output to 4K24+HDR per film and back.
  The unit owns its own PAM service (tv-seat, allowNullPassword+startSession)
  since cage's went with cage. mpv-shim's conf.json/mpv.conf are installed by
  ExecStartPre from the store on every start — its cred.json is NOT declarable
  (interactive login, README). That install wipes anything the shim saved in
  conf.json, so its client_uuid (= Jellyfin DeviceId) is PINNED in shimConf:
  unpinned, every seat start became a new Jellyfin device. mpv-shim is
  PATCHED (jellyfin-mpv-shim-reconnect.patch, a backport of upstream 3.x):
  2.9.0 never reconnects after a Jellyfin restart, which the 04:15 restic stop
  window causes every night, so unpatched the TV went deaf to casts daily.
  Drop the patch once nixpkgs ships 3.x. Its libmpv links a PATCHED
  libplacebo too (libplacebo-hdr-metadata.patch, scoped to that libmpv so
  nothing else rebuilds): releases whose MaxCLL exceeds their mastering peak
  (Godzilla Minus One) reach sway through NVIDIA's Vulkan WSI unclamped, sway
  kills the client with a colour-management protocol error, and the cast
  dies on its first frame. Drop it once libplacebo sanitises swapchain HDR
  metadata. logind
  KillOnlyUsers=tv is load-bearing too: the seat runs in a logind session
  scope (not tv-seat's cgroup) that logind otherwise abandons, so idle
  mpv-shims outlived every seat stop and kept taking casts. Host-local because
  there is ONE TV, not because it joins no registry: a service module would
  parameterise user/clients/sink/output/modes/VT for zero second consumers
  and hand anyone enabling it a unit that seizes tty1. NOT modules/workstation. tv-seat is restartIfChanged=false
  AND getty.target's wants are emptied: a switch never kills a viewing session.
  Both halves are needed: until 2026-12-26 only the first was there, and every
  switch also started getty@tty1, which conflicts with tv-seat, so the TV lost
  at random. Deploy OVER SSH, never from tty1 (activation starts tv-seat if it
  is down, which stops a getty there; console -> tty2). sway starts both
  clients through `tv-clients`, which waits for a connected screen: sway aborts
  if a window opens with none (swaywm/sway#9489), so a seat started with the TV
  off used to crash ten times and stay dead. Do NOT put the clients back on
  bare exec lines until that is fixed upstream
- hosts/frame-automata/ — desktop; modules/workstation + modules/homelab-client;
  has its own secrets/ dir. keys.nix (repo root) holds admin + one key per host;
  each host's secrets name only admin + that host, so neither can read the
  other's — widening them is the mistake to avoid.
  kinect.nix = the Xbox One Kinect (v2): pkgs/libfreenect2 (VAAPI OFF, it
  crashes on radeonsi; its udev rules are uaccess at 70-, NOT upstream's
  world-writable 0666, and NOT extraRules, whose 99- runs after uaccess is
  applied) + pkgs/kinect2pipe as a USER unit feeding /dev/video11 (it exits
  after every stream by design: keep its fast restart and no start limit;
  ConditionPathExists=/dev/video11 keeps it from looping while the module is
  unloaded, so start it by hand after a mid-session modprobe; its NULL-device
  postPatch turns a busy Kinect into a retry, not a segfault).
  v4l2loopback is configured by hand for TWO devices (10 = OBS's virtual
  camera, 11 = Kinect2; do NOT swap them, OBS takes the first writable
  loopback), so do NOT set programs.obs-studio.enableVirtualCamera: it writes
  a conflicting one-device modprobe line. obs-kinect waits on OBS 33 in nixpkgs.
  Keep the Kinect on the CPU's USB controller (Matisse, buses 3/4), not the
  chipset's. Drop pkgs/libfreenect2 once nixpkgs#576303 (`freenect2`) lands,
  if that package can be built with VAAPI off and its udev rules are uaccess
  (or keep ours in kinect.nix)
- hosts/frame-automobile/ — laptop; same module set as the desktop plus
  modules/common/intel-gpu.nix, a host-local power.nix and
  modules/workstation/surfshark.nix (the desktop does not import that one
  yet — phase note). NO secrets dir and no
  key in keys.nix, deliberately: its disk is unencrypted, so a host key there
  would be a decryption capability for anyone holding the laptop. Its one
  hand-placed credential is /etc/surfshark/wireguard.env — NOT an exception to
  that rule (it decrypts nothing here; README says why), so do not "fix" it by
  enrolling a host key
- hosts/wonudesktop/ — girlfriend's desktop; modules/workstation (NOT its
  dev-tools.nix / dev-databases.nix) + modules/common/nvidia.nix + host-local
  gpu.nix (RTX 2070 Super: open kernel modules, VRAM-preserving suspend) +
  modules/homelab-client + modules/workstation/surfshark.nix.
  hardware-configuration.nix is a `throw` PLACEHOLDER until the machine is
  installed, so this host does not eval and `nix flake check` is red — expected,
  not a bug. `nix flake check` walks nixosConfigurations on its own, so no
  flake output can suppress it; build checks by name instead (see Commands).
  When the real hardware scan lands: replace the file, `nix fmt` it, then add
  wonudesktop to checks.host-* — CI derives its host list from there, so that
  is the only edit. Do NOT "switch back to `nix flake check`": it BUILDS every
  check, and four NixOS closures do not fit a CI runner's disk. Today's split
  (evaluate hosts, build the rest) is the steady state.
  Users: `wonu` (theirs, wheel) + `admin` (Thomas's key from
  keys.nix, wheel) with :22 open on tailscale0 ONLY — the estate's only
  workstation that opens ssh, because remote support is the whole point.
  LTS kernel (out-of-tree NVIDIA module), autoUpgrade operation = "boot" (a
  live driver swap breaks GL until reboot), Flatpak+Discover so its user can
  install apps without a commit. NO secrets/keys.nix entry YET — pending, not
  principled (unlike the laptop): enrolling a host key is step 1 of samba
  mounts. Also pending: homelab.household.members handle if they want a share
- All three workstations share the nixpkgs-workstation input; the server has its own
  nixpkgs. Exception: zed-editor and opencode alone come from nixpkgs-unstable
  (flake.nix fromUnstable overlay, frame-automata + frame-automobile only —
  26.05 takes no Zed feature releases and stays on OpenCode 1.x); keep it an
  overlay of just those two, using unstable's own cached builds, not
  callPackage against our pkgs (Zed would compile from source).
  Never `nix flake update` bare — it moves everything. Update by name.
- modules/homelab/ — options + service modules (homelab.services.<name>)
- modules/homelab/services/millhand.nix — every household member's Millhand
  job board behind ONE vhost (jobs.<baseDomain>): oauth2-proxy signs people
  in with GitHub, an nginx map routes the login to that person's board
  (`millhand-ui@<handle>`, DynamicUser) and REPLACES the Authorization header
  with the board's internal password. Who has a board is RUNTIME state
  (`sudo millhand-attach`, like homelab-onboard's accounts): never name a
  person, login or copy here, and never add per-person Nix config. Never set
  UI_TRUST_LOOPBACK_PEER (behind nginx every peer is loopback). The map files
  are included by GLOB so nginx -t passes with none. The board runs Millhand's
  own `packages.<system>.board` from the `millhand` flake input (set for
  wheezertbts in flake.nix; the module stays input-agnostic): never bring back
  a hand-copied Python env. `millhand-provision@` runs before every board start
  under the board's identity but WITHOUT the registry EnvironmentFile (npm must
  never see the GitHub token), and the board only Wants it, so a failed
  provision never downs a board. UI_REMOTE_OWNER (owner mode: the AI routes
  and the Setup wizard) is written only by `millhand-owner` into the registry
  file (the app ignores it from a checkout's .env and refuses it beside
  UI_TRUST_LOOPBACK_PEER); its messages name no feature list, pointing at
  `millhand-check` instead, because the features arrive with the checkout.
  The board's token is fine-grained on the one copy with Actions, Secrets and
  Variables read/write and Contents read (the hosted Setup wizard writes the
  copy's secrets and variables with it), and never Contents write or
  Workflows: either changes code a workflow runs with every secret, so a
  template change touching .github/workflows is merged by a person, never by
  this token or the update-from-template it dispatches. Variables write
  already steers one secret (the daily sends OPENAI_API_KEY to
  vars.OPENAI_BASE_URL); the fix is Millhand's (that URL from a secret), not
  dropping the grant the wizard needs.
  check_access fails only on the clone; every other grant probe is a GET that
  warns on a 403 and never fails an attach or a rotation, and must never be
  made to prove write by writing to the person's repository.
  Every unit with a board's identity, and the transient seed/check units
  rendered from the same attrset, carries the egress fence: NO IPv6 socket
  (RestrictAddressFamilies; the LAN's devices hold global v6 addresses from
  the ISP's prefix, which no range fences, and denying ::/0 instead hangs
  every connect to a dual-stack host) plus IPAddressDeny on the IPv4
  LAN/tailnet/link-local/multicast/broadcast ranges. Loopback is open, so
  every internal vhost and loopback-bound service is reachable (the fix is
  unix sockets, see the comment on privateNetworks); DNS is left alone only
  because the host's resolvers are public. SystemCallErrorNumber=EPERM there
  is load-bearing: without it LibreOffice's chown is SIGSYS and every résumé
  render dies. Root never runs checkout code: it edits registry files and
  starts units, and what a checkout prints to root's terminal goes through
  run_scrubbed. A board's Refresh fills in missing reports from its copy's
  newest export-reports.yml run, which the app NEVER dispatches (a run spends
  the account's Actions minutes); this side does: millhand-attach once, and
  millhand-refresh again only when a board's missing_reports has GROWN past
  the fewest it reported since the last dispatch AND that dispatch is 24 h
  old (root-only record in /var/lib/millhand-refresh; attach records 0, so a
  backlog its export never filled is retried once). Keep both halves, or a
  report missing from the export too re-dispatches daily forever. Every call
  in millhand-refresh stays time-capped (gh has no timeout of its own, and a
  oneshot that never ends never pages), and a timed-out dispatch is recorded
  as made, or a slow GitHub breaks the once-a-day bound. The jobs vhost's
  clientMaxBodySize stays explicit and above the app's own résumé cap, so
  nginx's bare 413 never meets a résumé the app would take.
  `millhand-packets@` builds a board's daily applications under the board's
  identity; the hourly `millhand-packets` sweep starts it once a day after the
  hour in that board's registry file (runtime state, so no person's schedule is
  in this repo) and never relays its output, which reaches the household topic.
  MemoryMax/TasksMax sit on `millhand-ui@` and `millhand-packets@`, as options
  (boardMemoryMax/boardTasksMax) an admin raises rather than hard-coded
  numbers; the 2G default is an eighth of the 16 GB server, and past it systemd
  restarts that one board (default OOMPolicy=stop). MemorySwapMax=0 beside
  them is load-bearing: the server has swap, and without it a board at its cap
  swaps into it and is OOM-killed only once that shared swap is full.
  The fence itself is millhand-fence.nix, shared with the form filler. A unix
  socket is a way around it, so InaccessiblePaths closes the Nix daemon's (it
  builds a derivation with the HOST's network for any user) and tailscaled's.
  That covers a directory only for as long as it is the same one, hence
  RuntimeDirectoryPreserve on tailscaled: without it a restart of tailscaled
  opened its socket to every running board.
  `millhand-log` gives ONE board's packets log to a key that can do nothing else: the
  `millhand-log` account's login shell is the reader (sshd passes it the key's
  command, the handle, never the client's), sudo lets that account run only the
  reader, and the file is read as the board, so a link the board put there opens
  nothing of another board's or the host's. Keep all three; the keys are runtime
  state in /var/lib/millhand-log.
  ::/0 is in the list because io_uring opens an IPv6 socket without the filtered
  call. access_log is off on the jobs vhost and request-logging in oauth2-proxy:
  the requests name companies and roles.
- modules/homelab/services/millhand-forms.nix — Millhand's form filler, the
  browser that fills in employers' forms: socket-activated, one process for each
  connection, `packages.<system>.form-filler` from the same input. It is NOT part
  of a board, whose process holds keys and reaches loopback. `millhand-forms
  <handle> on|off` writes FORM_RUNNER_SOCKET to the registry file; every board is
  in the socket's group, only a board that was turned on is told where it is.
  Never give it an EnvironmentFile, a state directory or a host path, and never
  turn Chromium's sandbox off: loosen the unit instead, as little as the VM test
  (checks.form-filler-vm) says it needs. That test checks each opened setting is
  still needed; checks.millhand-board-vm is a board's own: what it can reach, and
  the commands.
  restartIfChanged=false so a switch never cuts off an application being sent.
  Runbook: README "Millhand job boards"
- modules/homelab/services/{traceway,otel-collector}.nix — the server's metrics
  and a chosen part of its journal, collected and stored on the server
  (traceway.<baseDomain>, :8790). An AI agent will read this data and open PRs on
  this PUBLIC repo, so what is NOT stored is the point: journalUnits is an
  allowlist and adding a unit is a privacy decision (the header lists the units
  that must never join); `redactions` is only the net under it. After any change
  there run checks.telemetry-vm (tests/telemetry.nix): it plants private data
  and fails if any arrives. Load-bearing, each found by running it: the [GIN]
  filter (Traceway logs every request, so shipping those makes each delivery
  cause the next); dropping PID 1's "Failed to start <description>" for template
  units (it names no unit, and a Millhand board's description is a person);
  error_mode = propagate, spelled out (ignore, upstream's coming default, would
  send a line whose redaction failed); IPAddressAllow=localhost on Traceway (it has no bind
  setting, and tailscale0 is trusted, so the firewall does not hold its port);
  failed-state points sent with their ZEROS (a threshold rule never clears a
  series that just vanishes). A pattern in a '' string loses leading spaces:
  write \s. pkgs/traceway needs the telemetry_duckdb build tag; without it the
  same source builds the SQLite backend and ignores DUCKDB_MEMORY_LIMIT.
  Runbook: README "Traceway"
- modules/homelab/services/traceway-alerts.nix — Traceway's alert channels and
  rules, declared here but living in its database: `traceway-alerts` (run by a
  person, who types their Traceway login) puts them in through the API, matched
  by NAME, so renaming one here leaves the old one behind. Failed units arrive
  WITHOUT a hook: otel-collector.nix renames systemd's "Failed with result" line
  to an `exception` record, which is what Traceway makes Issues of (plain logs
  never become one). Only for units in ntfy.notifyOnFailure; the rest go through
  the systemd.unit.state rule, told apart by the homelab.hooked attribute, or a
  failure would push twice. exception.type is the unit name ALONE because
  Traceway groups by it. Keep modules/notify.nix free of all this: its pushes
  must work with Traceway down. `alert-test` is a unit that fails on purpose.
  After any change run checks.alerts-vm (tests/alerts.nix)
- modules/workstation/traceway-sre-agent.nix (frame-automata only, wired in
  hosts/frame-automata/sre-agent.nix) — the Traceway AI SRE Agent: a New Issue
  alert ends in a draft PR or an issue here. Log text is hostile input and the
  agent's own command allowlist runs anything (`rg --pre`), so the BUBBLEWRAP
  SANDBOX is the boundary: no credential goes into it, ever. The Claude
  subscription token and the Traceway token are added by traceway-sre-egress (Caddy on two unix sockets,
  the sandbox's whole network); GitHub tokens come one at a time from
  traceway-sre-github-token@ and only the agent outside can ask. Load-bearing: the
  agent runs git OUTSIDE the sandbox in the folder Claude edited, so .git is
  read-only in there, the job folder above it too (or it could be renamed away),
  and the `git` wrapper refuses a worktree with a nested repository (its
  core.fsmonitor would run with GitHub access). The sandbox sees a closure, not
  /nix/store, and never the Nix daemon (a fixed-output build has network): the dry
  build has its own store and database, which is why every flake input's source
  is in the closure. Allowed commands ignore their arguments because the agent
  allows any. `sre-agent` renders the unit's own settings for systemd-run: change
  agentUnit, never one of the two. After any change here run checks.sre-agent-vm
  (a hostile stand-in for Claude tries every way out). The App has no Workflows
  permission; do not add it. Runbook: README "Traceway SRE agent"
- modules/workstation/bounty-scope.nix (frame-automata only, wired in
  hosts/frame-automata/bounty-scope.nix) — keeps the rules of a HackerOne program
  where no agent can edit them. The tools and guards are the bug-bounty-template
  input's (flake = false): a fix there needs `nix flake update bug-bounty-template`.
  Load-bearing: the units with a token write nothing, and the one that writes the
  rules has no token and no network; the reader (real Claude Code, no tools) runs in
  systemd's confinement with loopback only, its token added by bounty-scope-egress; the
  user's decisions are root's, and `program-rules` asks for the password every time.
  The managed hooks run on EVERY Bash, WebFetch and MCP call of every Claude Code
  session on that machine, so an error in guardHook blocks all of them. The settings
  file is a copy, not a link, or Claude Code warns. The template's paths (/var/lib/bounty-*, the socket, the sudo
  command) are fixed in its code: change both or neither. requireImport puts
  an empty file `require-import` beside the packaged guards. The user is NOT in the docker group there, on purpose. The two secrets are
  encrypted to the host key only, so `agenix -r` needs it. After any change run
  checks.bounty-scope-vm. Runbook: README "Bug bounty scope service"
- main is closed by a GitHub ruleset to all but the admin and deploy keys (README
  "Protecting main"): update-workstations.yml pushes with MAIN_DEPLOY_KEY from the
  `main` environment, and `gh pr merge` needs --admin.
- modules/common/default.nix is the all-hosts base; the files beside it
  ({nvidia,intel-gpu,amdgpu,audio}.nix) are opt-in per host. audio.nix =
  PipeWire, imported by modules/workstation AND hosts/wheezertbts/tv.nix —
  edit once, not in both
- Packages: modules/common = all four hosts; modules/workstation = all three
  workstations (the shared interactive app set — edit once, not thrice);
  the dev-*.nix layers = the two hosts Thomas administers from, opt-in per
  host: dev-tools.nix (editors, nixd, gh, claude-code, opencode, headroom, direnv,
  nixos-release-check), dev-databases.nix (postgres/clickhouse for
  Traceway, neither wantedBy multi-user) and dev-android.nix (android-studio,
  android-tools, jdk21, nix-ld, ANDROID_HOME; the SDK itself is Studio-managed in
  ~/Android/Sdk, NOT androidenv — read-only store SDK can't satisfy a project's
  compileSdk) and dev-security.nix (bug bounty: recon/SAST binaries, burpsuite, zap,
  seclists, `claude-via` for running Claude Code on OpenRouter/OpenCode models;
  MCP registrations are per-user ~/.claude state, NOT declared — a store copy
  would be read-only to the tool that updates them; API keys live in
  ~/.config/claude-via/*.token, read at run time, never in the store) and
  dev-containers.nix (rootful docker, socket-activated, `docker` group = passwordless
  root, so only the laptop grants it in extraGroups; the desktop uses `sudo docker`;
  rootless podman;
  arm64 binfmt. Load-bearing: BOTH loopback keys in daemon.settings (`ip` covers
  only the default bridge, not compose's networks, and docker bypasses the NixOS
  firewall); compose reaches podman via containers.conf compose_providers, NOT
  podman.extraPackages, which compiles podman from source at every bump; podman's
  prune is a USER timer because podman.autoPrune only sees root's storage;
  preferStaticEmulators, or arm64 works on the host and fails in builds) — keep ALL
  off wonudesktop;
  a host's own systemPackages is for that machine alone (laptop:
  keyd; power.nix: powertop/turbostat; wonudesktop: heroic/lutris/protonup-qt).
  Not in nixpkgs -> pkgs/<name>/ + a line in the flake's `ourPackages` overlay.
  That is the ONLY edit: packages, checks and CI all derive their lists from it.
  Exception: one a workstation installs also joins update-workstations.yml's
  gate list, which builds the workstations' copies.
- pkgs/magnitude — Magnitude's `cli-only` release plus its `icn-base` engine,
  both pinned, for the two dev hosts (dev-tools.nix). Load-bearing: the two
  Bun executables get an interpreter and NO RPATH edit (either segfaults at
  start otherwise, so no plain autoPatchelf); update-configuration.json is
  deleted, which turns the self-updater off; the cli/<version>/ path is how it
  recognises an install. No auto-bump yet. hosts/frame-automata/magnitude.nix =
  the user unit (`magnitude-serve`; never name it `magnitude`, see the file) +
  :10100 on tailscale0 ONLY; API key and models are ~/.magnitude state. README
  "Local models"
- modules/workstation/surfshark.nix — Surfshark on the workstations: a
  NetworkManager WireGuard profile via ensureProfiles, autoconnect OFF, so the
  profile is the toggle (Plasma's network applet / `nmcli connection up
  Surfshark`). Opt-in by import, and the importing host MUST set
  `surfshark.environmentFile` (no default, so a host with an agenix identity
  cannot land on a hand-placed key by omission). NOT the server's
  wireguard-netns (that confines one service; this is a whole desktop) and NOT
  the official app (not in nixpkgs). One key pair PER MACHINE, read from
  `surfshark.environmentFile`: a hand-placed /etc/surfshark/wireguard.env on
  the hosts with no agenix identity, an agenix secret on frame-automata. The
  ensure-profiles unit FAILS while that file is missing. Three details are
  load-bearing and were each found by RUNNING it in a VM: the `unreachable
  ::/0` route (Surfshark's own AllowedIPs=0.0.0.0/0 leaks IPv6, and so does
  `::/0` with v6 disabled on the profile; `::/0` plus an invented address
  seals it but hangs every v6 connect for its full timeout),
  addr-gen-mode=stable-privacy (a keyfile defaults to eui64, WireGuard has no
  MAC, and NM then warns every 10 s while connected), and the key living IN the
  profile rather than in KWallet (plasma-nm never prompts for a WireGuard key,
  so an agent-owned key fails silently on first click). Do NOT add
  checkReversePath for it — a strict-rpfilter host was run: 0 drops. Do NOT
  edit the profile in Plasma's editor: NM saves an /etc copy that shadows it
- pkgs/discord — nixpkgs' discord with Krisp PATCHED back to life, an
  overrideAttrs function applied to prev.discord by ourPackages (`nix build
  .#discord`; NOT callPackage, which breaks discord.override). TWO parts, both
  needed: stub IsSignedByDiscord (else -3, KRISP_INIT_ERROR_UNSIGNED), and
  pre-create discord_krisp/KMS AND KMS/logs, the SDK's working dirs under
  its own read-only store path (else -4, KRISP_INIT_ERROR_GLOBAL_INIT).
  Mechanism in the file. A missing symbol only warns, deliberately (a hard
  fail would block every workstation's autoUpgrade). If Krisp vanishes after
  a nixpkgs bump, read ~/.config/discord/logs/discord_krisp.log (the SDK's
  own messages; renderer_js.log only has the code). The addon is N-API, so
  plain node reproduces init without Discord: require() the store's
  discord_krisp.node, call _initialize({logDirectory: <tmp dir>}) under
  `strace -f -e trace=%file`; the failing syscall is the cause.
  modules/workstation/noise-suppression.nix = an RNNoise filter-chain source,
  "Noise Canceling source", passive, following the default mic; kept out of
  common/audio.nix because the TV seat imports that
- site.nix + modules/notify.nix — shared by all four hosts; edit once, not four times
- .github/workflows/ci.yml — three jobs (nixfmt, evaluate the three installed
  hosts, build every ourPackages entry). Each drives the flake's `checks`, so the rules
  live in flake.nix and not in YAML. It does NOT build host closures: three
  NixOS closures do not fit a GitHub runner's disk, so that stays a local gate
  on frame-automata before a switch
- pkgs/burpsuite — nixpkgs' burpsuite re-pinned to PortSwigger's current Stable
  (pin.json, written by update.sh) and run on jdk25, the version PortSwigger
  bundles. An override of the functions the package is CALLED with, because its
  version and jar are `let` bindings. --suppress-jre-check is there because
  Burp's "not been fully tested" check goes by java.vendor, not version (nixpkgs'
  OpenJDK says "N/A"); do NOT swap in 26.05's corretto25/temurin-bin-25 to
  satisfy it, both lack the CVE-2026-114938 fix. Drop it if nixpkgs' release
  branch starts following Burp's releases
- .github/workflows/update-workstations.yml — Sundays, four jobs in sequence,
  each with its own gate and push: `nix flake update claude-desktop` (build
  the host's pkgs.claude-desktop + evaluate every host), then `nix flake update
  nixpkgs-workstation` (build the workstations' claude-desktop, claude-code,
  headroom and the other non-Hydra packages they install: patched discord,
  burpsuite, libfreenect2, kinect2pipe, plus frame-automata's out-of-tree v4l2loopback
  on linuxPackages_latest; a new workstation pkgs/ entry joins that list;
  evaluate every host, and FAIL if the workstations' Tailscale minor
  would pass the server's), then `nix flake update nixpkgs-unstable` (zed-editor
  and opencode only; its gate is a cache.nixos.org lookup, NOT a build — either
  one uncached holds the bump, since building Zed would compile Rust on the
  runner and on both workstations), then pkgs/burpsuite/update.sh (commits pin.json, not the
  lock; builds the workstations' burpsuite, which checks the jar against
  PortSwigger's published checksum). Pushes to main as github-actions[bot]; Monday's
  autoUpgrade then deploys it. Pushes straight to main with a deploy key, so it gates
  itself before the push (ci.yml runs too, but afterwards) and its actions are
  SHA-pinned.
  The server's `nixpkgs` is deliberately NOT bumped there (no autoUpgrade; a
  lock it is not running would ride along on its next unrelated switch).
  Expect those bot commits on main; pull before bumping other inputs
  locally
- The flake exports overlays.default, packages, checks, formatter and
  devShells alongside nixosConfigurations. pkgs/* rides `ourPackages`, one
  named overlay consumed both by `shared` (the hosts) and by overlays.default
  (anyone else) — so there is no second definition to drift
- Plan & rationale: claude-code-homelab-plan.md / service-plan.md (Claude project)

## Current phase note
Bug bounty scope service (modules/workstation/bounty-scope.nix, branch bounty-scope):
written, NOT switched on frame-automata, and its two secrets do not exist yet, so
the host evaluates only with them. Built for frame-automata with dummy secrets.
Verified in a VM (checks.bounty-scope-vm) with the template's tools and the real Claude
Code as reader and as agent, HackerOne and Anthropic played by fakes: a sync, the
import and approval at a terminal, the hooks in an imported folder, a copy and an
unrelated one, what each unit and user can reach. NOT verified: the real HackerOne
API and a real reading by Claude, Claude Desktop's sessions, and the switch itself.

Traceway (telemetry -> alerts -> SRE agent). Phase 1, telemetry, is merged (#61)
and was started on the server on 2026-12-26: both units active, port 8790
refused from the desktop, and a planted kernel line arrived redacted. Phase 2,
alerts (#63): started on the server with `nixos-rebuild test` and applied there
on 2026-12-27; `alert-test` gave the usual push at once and the Traceway alert
on homelab-sre 5 s later. Verified in a VM (checks.alerts-vm, against a real
ntfy): a watched unit's failure gives the usual push plus one Issue and one
alert, and later failures join that Issue; any other failed service or disk
mount alerts once, instance name removed, and says when it is over; so does a
full disk; a stopped collector is noticed; ntfy still pushes with Traceway
stopped, and the Issue catches up. Also run once, with the real 60 s poll: a
45-minute backup stop raises no false "No metrics". Seen since on the server:
the filesystem chart by mount. Thomas switched the server to it on 2026-12-27. NOT
verified: the Traceway Cloud monitor and its email, and how long the 04:15 stop
really is.
Phase 3, the agent (#64): frame-automata RUNS it, switched 2026-12-27, and it starts
by itself. Run there that day with the real accounts: `sre-agent check` 15 passed, a
`task` run took 71 s, and `alert-test` on the server became issue #65 in under three
minutes, with nothing private in it. It runs on Thomas's Claude subscription
(`claude setup-token`; the plan's monthly API credits do not cover Claude Code);
those two runs came to $1.23 and $0.88 by Claude Code's estimate. Verified in a VM
(checks.sre-agent-vm): a failing unit becomes a redacted commit and a draft PR; a
hostile stand-in for Claude reaches no key, token, private file, network or Nix
daemon and cannot touch .git; a planted repository stops the job. The stand-ins once
hid a real failure (gh prints an empty viewerPermission for an App, not null), so
check them against the real program. main is closed since that day: the deploy key
pushed two bumps before the ruleset existed, and with it active GitHub refused an
empty commit pushed to main with the App's own token (HTTP 422). NOT verified: a
real draft PR (the VM's was against a stand-in for gh), and the deploy key's push
WITH the ruleset active, which the next Sunday run shows. Found by its first run:
Jellyfin had 15 s to stop, and the 04:15 backup's stop ended in SIGKILL on
2026-12-27. It has 90 s now (jellyfin.nix), NOT verified on the server: another
SIGKILL at 04:15 means it hangs rather than being slow.

Magnitude (#58): 0.3.51. The unit as merged was named `magnitude` and never
started; renamed `magnitude-serve` (branch magnitude-unit-name). A NixOS VM with
the module reproduced the failure under the old name and served on loopback,
with no restarts, under the new one; NOT switched on frame-automata yet. Run on
frame-automata from the store with a throwaway home: the RX 9070 XT is used
through Vulkan, and a downloaded Gemma 4 E2B answered a chat request (~139
tok/s). NOT verified: the unit on the real desktop, access from the laptop, the
browser app, a model that fills the VRAM, agent connections, and NVIDIA. Server
not done: its GTX 1650 (4 GB, Vulkan) and 16 GB RAM are shared with Jellyfin and the TV seat.

Burp Suite pin (pkgs/burpsuite, branch burpsuite-pin): 2026.12.4 on jdk25,
built for frame-automata and frame-automobile (one store path), NOT switched on
either. Run headless on frame-automata with a throwaway home: the packaged
wrapper reaches the licence prompt with no JRE notice, and the bundled Chromium
159 finds every library in the FHS env. update.sh was run against an older, a
current and a newer pin and two bad responses. NOT verified: the GUI, the
bundled browser actually opening, and the workflow's burpsuite job.

Docker + Podman (modules/workstation/dev-containers.nix, branch
docker-and-podman, supersedes the unmerged workstation-docker): written and
built for frame-automata and frame-automobile, NOT switched on either. Run in
NixOS VMs with the module as written (Docker 29.10.1, Podman 5.8.11, the hosts'
linuxPackages_latest): a bare `-p` and a bare compose port listen on 127.0.0.1
only and a second VM is refused, while 0.0.0.0 gets past the closed firewall;
port 80 and --privileged; rootless podman, `podman compose`, podman's ports held
by the firewall; both prunes (stopped containers go, volumes and running ones
stay); restart policies waiting for the socket after a reboot; arm64 in docker,
podman and a buildx build. A control VM with default-network-opts removed
exposed the compose port, and without preferStaticEmulators it failed
arm64 in a container, so neither line is decoration. NOT verified: anything on
the real machines, i.e. Traceway's compose files and test-backend-pgch.sh,
container DNS with the tailnet up, and containers behind Surfshark (laptop).

Krisp / RNNoise / Kinect (branch krisp-xcom-kinect): frame-automata RUNS it,
switched and rebooted 2026-12-21 (nixpkgs-workstation 12-18, kernel 7.3.9).
Verified there after the reboot: v4l2loopback loads at boot (video10
OBS-Virtual-Camera, video11 Kinect2); the Kinect works as a camera (one
1920x1080 YU12 frame read off video11) and so does OBS's virtual camera; the
"Noise Canceling source" works; Krisp is listed in Discord's settings and
suppressed noise in a mic test (discord_krisp.log: "Initialized Krisp SDK
successfully"). kinect2pipe's NULL guard was exercised with Protonect holding
the Kinect: "unable to open the kinect2 device", a retry a second, no core
dump. NOT verified: its ConditionPathExists on the real unit (needs the module
unloaded; a throwaway unit showed systemd skipping it with 0 restarts), the
patched discord on the laptop and wonudesktop (same derivation, never run
there), and body/face tracking (not attempted). XCOM 2's 60 fps cap was
Feral's frame smoothing in a user INI, outside this repo; it now runs above 60.

nixpkgs bump for Headscale 0.28.0 -> 0.29.8 (2026-12): both nixpkgs inputs on
nixos-26.05 02c2b5b, for 0.29.8's fix that Tailscale 1.106 clients (the current
macOS app) need to reach older peers. The server RUNS it: generation 66,
switched by 2026-12-05 and the boot default, is the closure this commit
evaluates to; /version reports 0.29.8 and the 1.106 Mac now connects. The
workstations get it (Tailscale 1.104.5) at the first Monday upgrade after it
reaches main. /var/lib/headscale.pre-0.29 on the server is the copy taken with
headscale stopped before the migration -- 0.29 refuses to downgrade, so it is
the only rollback; delete it once the roommates' devices have been seen
connecting. 26.05 now marks immich-2.7.5 insecure; wheezertbts permits it (the
version it was already running) until the move to 26.11 / Immich 3.x, which is
due before 26.05 goes end-of-life.

IPv6 apex record (branch duckdns-ipv6): DEPLOYED 2026-12-13, the AAAA is
public. duckdns.nix also publishes the server's stable /64 SLAAC address as
the AAAA, so LAN devices that don't use AdGuard reach Headscale directly. The
gateway's IPv4 hairpin is refused within 1 ms. From the laptop on Big Sauce
after deploy, the AAAA answered /version with 0.29.8, while AdGuard still
answers the apex with the LAN IPv4 and an empty AAAA. Passing ipv6= switches
off DuckDNS's IPv4 detection, hence the two-call updater. The same change
limits sshd passwords to LAN IPv4/tailnet/loopback (Match Address, checked
with sshd -T). sshd -T cannot see PAM: nixpkgs builds sshd's PAM stack from
the GLOBAL PasswordAuthentication, so #42 shipped it pam_deny-only and every
password failed from everywhere (found 2026-12-13, laptop over the tailnet).
The fix forces security.pam.services.sshd.unixAuth; a password login from
the laptop over the tailnet worked with it, and the server is switched to it
(2026-12-13). After any sshd auth change, test a real password login, not
only sshd -T. Samba is deliberately NOT source-limited: the welcome page's
smb://<apex> now arrives over the ISP's moving IPv6 prefix. README "IPv6 record for
the apex" step 2 (Let's Encrypt staging over HTTP-01 with the AAAA up)
PASSED on the server, so the apex cert's renewal (it expires 2027-02-15)
is safe. That pass does NOT show that inbound IPv6 is still blocked: LE
succeeds either way. Still to verify: step 3 (:22/:445 from outside over
IPv6; last confirmed blocked 2026-07-27), step 4 (Tailscale on cellular),
Eli's MacBook logging in at home, `ip -6 addr` showing the published
address as mngtmpaddr, not temporary, and a real IPv6 loss paging once (the
alert below has only run against stub curl/ip).
Rollback needs clear=true (README), because reverting the code leaves the
AAAA up. With no stable IPv6 address the updater never clears the AAAA
itself (DuckDNS clears it only together with the A record): it pages once
instead (duckdns.nix says when, and why it times on /proc/uptime), and
README "If ntfy reports no IPv6" says when to clear it by hand. DuckDNS's
update reply never carries the stored AAAA (its IPv6 line echoes the
request, blank without ipv6=), so the alert reads the record from
DuckDNS's nameservers. What the server runs since 2026-12-14 still reads the
reply, so it would not page; this version is NOT yet deployed.

Android dev layer (modules/workstation/dev-android.nix, imported by
frame-automata and frame-automobile): written and built, NOT switched on either
host. Both host closures eval; the laptop's builds. Checked in
that build: ANDROID_HOME renders in /etc/pam/environment and set-environment,
android-studio 2025.3.4.7 / adb 1.0.41 / jdk 21.0.12 are on sw/bin, and Studio's
bundled JBR is 21.0.10 (so jdk21 matches it). NOT verified: Studio's GUI and
setup wizard, the emulator, a real device over adb (the systemd uaccess rule was
read, not exercised -- no phone was attached), and a terminal ./gradlew -- aapt2
9.5.1 needs only glibc libs (readelf), but it was never executed.

Surfshark on the workstations: the module is IN and imported by
frame-automobile and wonudesktop, NOT by frame-automata -- deliberately. Its
key there is surfshark-env.age, which this laptop cannot create (no admin key),
and age.secrets.*.file has to exist at eval time, so the import and the
age.secrets wiring are one commit authored on frame-automata (the agenix rule
is already in hosts/frame-automata/secrets/secrets.nix; the exact lines are in
README "Surfshark"). The laptop has its key and is RUNNING the module, which
merged in #25. Its auto-upgrade switches to github main, so a profile change
that lives only in a working tree lasts just until that next runs.

Verified 2026-10-07 in a five-VM NixOS test against a v4-only WireGuard server
that NATs (a stand-in, NOT Surfshark), with the module exactly as committed: an
unprivileged networkmanager-group user toggles it both ways; v4 leaves by the
tunnel; a v6 connect is refused in ~25 ms and the server never sees the
client's v6 address; resolv.conf swaps to the two Surfshark resolvers and back;
Tailscale's rule set (copied from this laptop's live `ip rule`) still wins for
tailnet and subnet routes, and its exclusive resolvconf entry
(`resolvconf -m 0 -x -a tailscale`, from tailscaled's source) keeps DNS on the
tailnet while both are up; the tunnel survives NM's sleep/wake and the underlay
dropping; a reboot comes back OFF; nothing is left behind on disconnect; and a
key file that is missing, or present without the variable, fails the unit and
renders no profile.

Verified on the laptop against Surfshark itself the same day, with the profile
this commit renders byte for byte (the unit's empty-key check came later and
has only run in the VM): the dashboard's
us-dal.conf matches the module's endpoint, public key, address and resolvers;
with the profile up ifconfig.co saw a Dallas address on Datacamp (Surfshark's
host), resolv.conf held only the two Surfshark resolvers, NM's rules sat
behind tailscaled's live ones, NM logged no warnings, and disconnecting left
no rule, route or interface behind.

City moved Dallas -> Kansas City on 2026-11-19: Discord's desktop app got a
403 from some Dallas servers (the hostname is a per-connect pool; 10 of 25
sampled blocked, 0 of 14 Kansas City). Only the two constants changed; the
Kansas City pubKey is from the clusters API, NOT yet cross-checked against the
dashboard's us-kan.conf. The Dallas verification above still covers
everything else in the profile. The laptop runs it: generation 40, switched
2026-11-19, is the closure this commit evaluates to, and on 2026-11-27 nmcli
showed the tunnel up with endpoint us-kan.prod.surfshark.com.

Still unverified: the Plasma applet click (nmcli is what ran); a LOGGED-IN
tailscaled beside it (the laptop's was logged out that day -- its rules were
live, its DNS push and tailnet routes were not, so those two rest on the VM
emulation); and the IPv6 refusal on a real dual-stack network (that Wi-Fi had
no v6 route, so only the VM has seen a leak prevented). PENDING MANUAL, in
README "Surfshark": a key pair for each of the other two hosts.

Living-room TV: the sway seat IS deployed (generation 59, 2026-09-18; it
replaced the cage kiosk deployed 2026-09-14). The libplacebo patch was verified
on the box: before it (2026-11-17) a 4K 10-bit cast lost its window 68 ms in
with mpv's "vo/gpu-next/wayland: Error occurred on the display fd"; from
generation 61 on, 4K and 1080p 10-bit casts played through. Structure and deploy rules are in the Map entry; the runbook, the
fallback-knob ladder and the trade-offs are README "Living-room TV" and are
not repeated here. HDR was PROVEN on the box on 2026-09-17 before any of it
was written: sway 1.12 + wlroots Vulkan on the proprietary NVIDIA 595.71.05
enabled HDR on the output and played a 4K HDR10 remux. The README's spike is
therefore spent — do not re-run it, and do not "simplify" WLR_RENDERER away.
PENDING MANUAL (all in that README section): Jellyfin account `livingroom`,
first-run server URL, the Bonfire install, profiles with "bypass PIN on own
network" OFF, a read-only Music library on /mnt/media/Music, and mpv-shim's
interactive login (cred.json, step 7 — do it with tv-seat stopped).
The TV's own gate: Samsung "Input Signal Plus" must be ON for that input or
the link caps at 300 MHz and no 10-bit 4K mode fits — and it RESETS when
inputs are switched, so check it first when HDR stops working.
FUTURE, not bought: an air-mouse — until then Play on is the remote; do NOT
pre-add cursor config for it, the cursor-theme lines tv.nix needs on arrival
are in README step 6. Jellium (the unofficial CEF client) would merge the two
clients into one and does HDR, but it has no releases and no nixpkgs package:
a candidate, not a plan. Post-deploy tuning left open deliberately: tv-seat
has no MemoryMax and no CPUWeight, because the right numbers need a running
seat to measure.

Phase 7 complete: btrbk hourly snapshots of the pool root (subvolume ".",
ladder 24h/7d/4w) into /mnt/media/.snapshots; restic nightly (04:15,
deliberately non-Persistent — no catch-up stop window at boot) to the
local repo /mnt/media/Backups/restic. The backup manifest is a registry:
service modules register homelab.services.backup.{statePaths,
quiesceUnits,excludePaths} inside their own mkIf; audit with nix eval
.#...backup.statePaths. Quiesced services stop-copy-start via
prepare/cleanup (cleanup is postStop, runs even on failure); adguardhome,
headscale, qbittorrent, samba stay up (live-copied). DynamicUser state
paths must be the /var/lib/private/* REAL paths (restic stores symlinks
as symlinks): prowlarr, seerr, uptime-kuma, AdGuardHome. Restore verified
end-to-end (restic-local dump + diff). Pruning runs in separate weekly
prune-only restic jobs (local-prune Sun, b2-prune Mon — outside the stop
window, with --retry-lock). /mnt/media/Backups must be a REAL btrfs
subvolume or snapshots pin superseded repo packs — tmpfiles 'v' degrades
to 'd' on this ext4-root box, so it was created manually. Pool root is
tmpfiles-pinned 1775 root:media (sticky: members can't rename Backups/
.snapshots away); both are also samba-vetoed. B2 offsite: a restic COPY
of the local repo (05:15, Persistent) — no second stop window; backup.b2
sub-options ready, waiting on Thomas's bucket + key -> b2-env.age.
Scrutiny at disks. (port 8085; its influxdb2 is memory-capped
GOMEMLIMIT/MemoryHigh/MemoryMax in scrutiny.nix). ntfy at ntfy. with
homelab-notify@ OnFailure hooks: restic (backup+prunes), btrbk, duckdns,
scrub, influxdb2, and every ACME cert auto-derived in ntfy.nix from
security.acme.certs — BOTH unit families (acme-<cert> AND
acme-order-renew-<cert>, the timers trigger the latter). Verified:
failure push arrives on topic "homelab". Onboarding of ALL users
deliberately deferred to the end (Thomas's call).

Onboarding tooling: welcome. static vhost (services/welcome.nix — member
self-guide; sections render only for enabled services;
homelab.nginx.internal now takes `root` as an alternative to proxyPass)
+ `sudo homelab-onboard <handle>` (onboard.nix): smbpasswd enroll,
FileBrowser account created WITH its /Private/<handle> jail (scope-
before-credentials by construction), headscale user + 24h pre-auth key,
prints a credential sheet. Re-runnable: existing accounts are left
unchanged. Media-app accounts (Jellyfin/Navidrome/ABS) stay manual until
their first-run wizards produce admin API tokens.

Music requests: Aurral at music-requests. (pkgs/aurral + services/aurral.nix,
port 3005 — 3001 is uptime-kuma). Seerr will NOT do music: both upstream
Lidarr PRs (#1226, #1238) were closed unmerged. Aurral has no approval
queue by design — per-user permissions are capability grants, so a member
with "add albums" writes straight to Lidarr, matching the auto-approve
policy Seerr already runs for video. PENDING MANUAL: its first-run wizard
(/api/onboarding/complete) REFUSES to finish without a reachable Lidarr URL
+ API key, so have those before first login; member accounts are then made
in Settings > Users (own login, not Jellyfin SSO). Packaging notes worth
keeping: sharp's npm prebuilt segfaults on dlopen even fully patchelfed, so
it is built from source against nixpkgs vips (SHARP_FORCE_GLOBAL_LIBVIPS);
node must be nodejs_22 (engine-strict + engines 22.23.x); the musl prebuilds
npm delivers must be deleted or autoPatchelfHook fails the build. Aurral
never writes the music library — only Lidarr does — so it needs no media
group; the optional yt-dlp/slskd download features would change that.

Phase 6 complete: Vaultwarden (vault., signups OPEN until roommates
register — then flip homelab.services.vaultwarden.allowSignups off),
Navidrome (music., library /mnt/media/Music — there is no Media/ parent
dir), FileBrowser (files., root /mnt/media, per-account jails are UI
state: ALWAYS scope an account before handing out credentials), Homepage
(home., tiles ride the `dashboard` field on homelab.nginx.internal
entries), Uptime Kuma (status., monitors pending in its UI — internal
vhost names resolve locally via the nginx.nix extraHosts pins). Household
model live: homelab.household.enable, members = roommate handles only
(admin auto-included, handles validated against reserved names);
Private/<name> 2770 + per-person share, Shared 2775 @household, [media]
vetoes /Private/Shared/. Samba shares go through the
homelab.services.samba.shares registry. FileBrowser runs UMask 0002 +
StateDirectoryMode 0700 (Bolt DB holds the JWT signing secret); its
upstream tmpfiles rule set is mkForce-replaced so it can't chown the
mount (the pool root is managed only by homelab default.nix: 1775
root:media). Pending manual (§8): smbpasswd -a per member, roommate web-UI
accounts, FileBrowser jails, Kuma monitors, AdGuard/qBittorrent UI
passwords, arr interconnect wizards. Next: Phase 7 (btrbk, restic→B2,
Scrutiny, ntfy).
