# nix-config

NixOS flake for the `wheezertbts` household homelab server, the `frame-automata`
desktop that administers it, the `frame-automobile` laptop, and `wonudesktop` —
the second desktop, someone else's daily driver.

**Status:** Phase 7 — safety net live: hourly btrbk snapshots of the media
pool, nightly restic backups of service state to a local repo on the
mirror (B2 offsite ready, pending credentials), Scrutiny SMART monitoring,
and ntfy failure alerts. On top of the earlier phases: household apps +
privacy model, VPN-confined download stack, AdGuard split DNS, wildcard
TLS + internal vhosts, agenix, flake + module skeleton.

## Rebuild

```sh
sudo nixos-rebuild build --flake .#wheezertbts   # dry build
sudo nixos-rebuild test --flake .#wheezertbts    # apply without making it the boot default
sudo nixos-rebuild switch --flake .#wheezertbts
sudo nixos-rebuild switch --flake .#frame-automata   # the desktop
sudo nixos-rebuild switch --flake .#frame-automobile # the laptop
sudo nixos-rebuild switch --flake .#wonudesktop      # the second desktop
sudo nixos-rebuild switch --rollback             # undo
```

## Structure

- `hosts/wheezertbts/` — server config + its agenix secrets; `tv.nix` is the
  living-room TV seat (sway on tty1 running Jellyfin Desktop and mpv-shim,
  with HDR, on the GTX 1650's HDMI)
- `hosts/frame-automata/` — desktop config + its own agenix secrets; also holds
  the `admin` key that edits *both* sets, so it is the recovery path if either
  host key rotates
- `hosts/frame-automobile/` — laptop config; no secrets and no key in `keys.nix`
- `hosts/wonudesktop/` — second desktop (5800X3D / RTX 2070 Super), someone
  else's daily driver; NVIDIA gaming layer in its own `gpu.nix`, no secrets yet
- `modules/common/` — host-agnostic base (locale, nix settings, ssh, gpu;
  `amdgpu.nix`, `intel-gpu.nix`, `nvidia.nix` and `audio.nix` are opt-in per
  host — `audio.nix` is the PipeWire stack the workstations and the TV seat share)
- `modules/workstation/` — interactive base: Plasma, gaming, nix gc (audio via
  `modules/common/audio.nix`).
  Five opt-in `dev-*.nix` layers sit on top, imported only by the hosts this
  repo is deployed from: `dev-tools.nix` (editors, `nixd`, `gh`, `claude-code`,
  `opencode`, direnv, the release check), `dev-databases.nix` (PostgreSQL + ClickHouse
  for Traceway), `dev-android.nix` (Android Studio, `adb`, a JDK — see
  [Android development](#android-development-the-two-admin-workstations)),
  `dev-security.nix` (bug bounty tooling — see
  [Bug bounty](#bug-bounty-the-two-admin-workstations)) and
  `dev-containers.nix` (Docker and Podman — see
  [Containers](#containers-the-two-admin-workstations)).
  Anything true of *every* interactive machine stays in
  `default.nix`. `surfshark.nix` is opt-in the same way: Surfshark as a
  NetworkManager WireGuard profile, toggled from the network applet
- `modules/homelab-client/` — the *using* side: tailnet, ntfy alerts, mounts
- `modules/notify.nix` — ntfy failure alerts, shared by server and clients
- `site.nix` — facts both sides need (domain, LAN IP, topic, timezone)
- `keys.nix` — the estate's public keys: the `admin` key and one host key each.
  A plain attrset at the root because the agenix CLI reads it outside the flake
- `modules/homelab/` — `homelab.*` options and service modules
  (`homelab.services.<name>`); services register their reverse-proxy vhost
  in `homelab.nginx.internal`, whose optional `dashboard` field doubles as
  the Homepage tile registry

## Household storage & privacy model

Three tiers on `/mnt/media` (`modules/homelab/household.nix`; the admin is
always a member, roommates are listed as agreed handles in
`homelab.household.members` — real names stay out of this public repo):

1. **`Private/<name>`** — one per member, mode `2770 <name>:<name>`, plus a
   non-browseable Samba share `[<name>]` restricted to that member. Samba
   auth and filesystem permissions each *independently* deny other members;
   `Private/` itself is `0711` and both household areas are vetoed out of
   the `[media]` share, so each area is reachable only through its own
   properly-scoped share.
2. **`Shared`** — communal drop zone, group `household`, mode `2775`,
   Samba share `[shared]`.
3. **`[media]`** — the media library, communal by design.

Member accounts have no shell; they exist for Samba and file ownership.
Samba passwords are manual: `sudo smbpasswd -a <name>`. FileBrowser serves
`/mnt/media` through per-account jails configured in its admin UI — **set a
member's scope to their `Private/<name>` before handing out credentials**
(a new FileBrowser account defaults to the whole root); its daemon user
sits in each personal group for that reason, which is why the app-layer
jail is the only member-vs-member barrier on the FileBrowser path.

**The honest admin caveat:** root on this box can technically read
everything on it *except* Vaultwarden vaults, which are end-to-end
encrypted. Backups (Phase 7) include private areas only opt-in, but
filesystem snapshots cover everything and retain deleted files for the
retention window. Anyone wanting admin-proof privacy should layer
client-side encryption (e.g. Cryptomator) over their private share.

## Millhand job boards (`wheezertbts`)

`homelab.services.millhand` serves every household member's
[Millhand](https://github.com/FrameAutomata/Millhand) board at one address,
`https://jobs.<baseDomain>` (tailnet/LAN only). People sign in with GitHub and
land on their own board — read the evaluations, move cards, Push and Refresh —
with nothing installed. Each person's daily search runs in GitHub Actions on
their own private copy; this box hosts the board, refreshes every board hourly
and fast-forwards every checkout nightly (`millhand-refresh`,
`millhand-update`; both push to ntfy when something needs a human). For a board
whose owner mode is on it also runs the AI features, on a provider key you
supply (see "AI features" below).

**Who has a board is runtime state, never this repo.** Boards are attached with
`millhand-attach` and live in `/var/lib/millhand-boards` (tokens, provider keys
and owner mode; root-only) and `/var/lib/private/millhand/<handle>`
(checkouts). Nothing here names a person, a GitHub login or a copy, and adding
someone needs no rebuild. Any GitHub account can sign in; one that is not
linked to a board gets a page saying so and nothing else.

### One-time setup

1. On GitHub: Settings → Developer settings → OAuth Apps → New OAuth App.
   Homepage `https://jobs.<baseDomain>`, callback
   `https://jobs.<baseDomain>/oauth2/callback`. Copy the client ID and
   generate a client secret. GitHub never calls this box (the browser follows
   the redirect), so a tailnet-only host works; oauth2-proxy only needs
   outbound HTTPS to github.com.
2. The secret, three lines:
   ```sh
   cd hosts/wheezertbts/secrets
   agenix -e millhand-oauth2.age
   # OAUTH2_PROXY_CLIENT_ID=<client ID>
   # OAUTH2_PROXY_CLIENT_SECRET=<client secret>
   # OAUTH2_PROXY_COOKIE_SECRET=<openssl rand -base64 32 | tr -- '+/' '-_'>
   ```
3. Commit, then `sudo nixos-rebuild test --flake .#wheezertbts` and `switch`.

### Adding a person (no rebuild)

1. New to the house? Add their handle to `homelab.household.members`, rebuild
   and run `sudo homelab-onboard <handle>`; the credential sheet and the
   welcome page point them at the board.
2. They need their own free GitHub account, with their own private Millhand
   copy in it, set up from a workstation (the Setup wizard, with `gh` signed in
   as them). Their daily then spends their account's Actions minutes, not
   yours — one account's 2,000 a month does not stretch to a household.
3. On that copy, a fine-grained token limited to the one repository: *Actions*,
   *Secrets* and *Variables* read and write, *Contents* read. Secrets and
   Variables are what the board's Setup wizard saves to; a token without one of
   them still attaches, with a warning saying what the board cannot do. Note its
   expiry: a lapsed token makes the hourly refresh page.
4. `sudo millhand-attach <handle> <github-login> <owner/repo>`. The token is
   read from a hidden prompt (or stdin), never argv. It checks the token can
   read the copy (and warns about any other grant it lacks), clones it, starts
   the board, and links the login once the board answers. They sign in at
   `https://jobs.<baseDomain>`.

Last, attach dispatches the copy's **Export Reports** workflow, a minute or two
of its account's Actions minutes. A copy that has run for days hands a new
board every tracker row but only the reports its newest daily made; the board
fills in the rest from that export at its next Refresh. Millhand itself never
dispatches one. A board that was down across two dailies misses the earlier
one's reports, so the hourly refresh dispatches another export when a board
reports more missing than the fewest it has reported since the last dispatch,
at most once a day per board. A backlog attach's export never filled (its run
failed, or the board had no Refresh within the artifact's 7 days) counts as
more missing, so it gets one more export a day after attach; a report the
export does not hold either stays missing without dispatching more. A dispatch
that fails, attach's or the refresh's, is one line in the output or the
journal and never a page, and the attach still succeeds; one GitHub does not
answer within a minute counts as made, since it may have started. To dispatch
one by hand: the copy's Actions tab → Export Reports → Run workflow.

A copy that still lives in someone else's account attaches the same way: the
login is linked explicitly, never inferred from the repo's owner.

`millhand-list` shows every board; `millhand-token <handle>` rotates a token;
`millhand-detach <handle>` unlinks the login and forgets the token, keeping the
checkout so that attaching the same copy again picks up where it left off.

A token made before boards asked for *Secrets* and *Variables* lacks them, so
the Setup wizard on that board cannot save to GitHub. To widen it, edit the
token's permissions on GitHub, or make a new one and run
`sudo millhand-token <handle>`. Attach and `millhand-token` check each grant and
warn about any that is missing, but for read only: write cannot be checked
without writing to the person's repository, so a grant left at read-only passes
the check and fails at the wizard's first save.

Reset, pipeline runs and the template update are refused through the proxy by
design (the boards trust no proxied peer); run those from a checkout on a
workstation. Owner mode is the one widening, for the board's own login only
(see "AI features").

### AI features

Owner mode turns a board's AI features on for its own GitHub login, spending the
provider key you set for that board; `sudo millhand-check <handle>` lists which
are ready. It also opens the board's Setup wizard to that login, which saves to
the copy's repository secrets and variables with the board's token (hence the
token's *Secrets* and *Variables* grants). Which features a board has depends on
its checkout (see "Keeping a board current"). Setting the key is the spending
decision, not owner mode: from `millhand-key` on, the key is in the board's
environment, where their copy's own code (theirs to change, brought here by the
nightly update) runs with owner mode on or off. Owner mode decides only whether
the board offers the features; `millhand-key … --remove` is what stops the
spending. With neither, a board does what it always did.

Per board, in order:

1. Seed their setup (CV, profile, search config) from a laptop clone of their
   copy. The archive holds their CV, which is why `--out` (owner-only, unlike a
   shell redirect) and why it is deleted after; sudo here asks for a password,
   which it cannot read through a pipe carrying the archive, so copy it over:
   ```sh
   python -m pipeline.hosted pack --out seed.tgz
   scp seed.tgz <admin>@<server>:
   ssh -t <admin>@<server> 'sudo millhand-seed <handle> < seed.tgz && rm -f seed.tgz'
   rm seed.tgz
   ```
   Where sudo asks no password it is one pipe:
   `python -m pipeline.hosted pack | ssh <admin>@<server> sudo millhand-seed <handle>`.
   A seed is all or nothing: if any file in the archive is already in the
   checkout, nothing is written and `seed.tgz` stays on the server. Run the
   same line with `--replace` after the handle to overwrite them, or delete it.
2. `sudo millhand-key <handle> GEMINI_API_KEY` (any `<NAME>_API_KEY`; the key
   on a hidden prompt or stdin, never argv; `--remove` drops it).
   `--also-cloud` also sets it as the copy's repository secret, which pays for
   their cloud daily too. That needs *Secrets* read and write on the board's
   token; without it, it refuses and changes nothing (widening a token is under
   "Adding a person"). `--remove --also-cloud` deletes the copy's repository
   secret of that name whoever set it, so a daily running on their own key
   stops evaluating.
3. `sudo millhand-check <handle>` says which features are ready, reading the
   same keys the board does.
4. `sudo millhand-owner <handle> on`; `millhand-list` shows it as OWNER.

`sudo millhand-owner <handle> off` turns it off (keys stay until
`millhand-key … --remove`). The board's GitHub token is unchanged by all of
this.

Every board start first runs `millhand-provision@<handle>` (career-ops at its
pinned commit, plus npm) as the board's own user and without its token; a
failure pushes to ntfy and the board starts anyway. A checkout older than this
feature (no `pipeline/hosted.py`, until their copy merges the Millhand template
update and the nightly fast-forward brings it here) skips provisioning and runs
as before; seed and check refuse on it.

Boards, and everything they start, have no IPv6 at all (the LAN's devices hold
global IPv6 addresses no fixed range can fence) and cannot reach LAN, tailnet,
link-local, multicast or broadcast addresses over IPv4: only loopback and the
internet. Loopback is the known hole: it reaches every internal vhost and every
service bound to loopback, Vaultwarden, Immich and FileBrowser among them.
Millhand's fetch of a pasted link refuses it, but node, LibreOffice, npm and git
do not. Closing it means serving the boards on unix sockets (the comment on
`privateNetworks` in `millhand.nix` has the steps).

By default each board is capped at 2 GB of memory and 512 tasks
(`homelab.services.millhand.boardMemoryMax` / `boardTasksMax`), so one board's
runaway résumé render cannot squeeze the rest of the server. Boards get no swap,
so past the memory cap the OOM killer acts inside that board, rather than the
board filling the server's swap, and systemd restarts it; if its journal shows
that during ordinary renders, raise the option.

### Keeping a board current

A new Millhand feature reaches a board only once the person's copy has merged
the Millhand template: the nightly fast-forward follows the copy's `main` and
nothing else. (One that also needs a new dependency waits for this repo's
`millhand` input too; see the comment on it in `flake.nix`.) A copy that opted
in (the Setup wizard's "Keep my copy updated weekly") merges on Mondays by
itself. Otherwise, with the person's say-so (it merges into their history),
dispatch the copy's **Update from Template** with the board's own token, then
fast-forward the board once that run is green rather than waiting for 03:30:

```sh
sudo sh -c 'GH_TOKEN=$(sed -n "s/^GH_TOKEN=//p" /var/lib/millhand-boards/<handle>.env) gh workflow run update-from-template.yml -R <owner/repo>'
sudo systemctl start millhand-update@<handle>
```

The token stays in the shell's environment, never on `gh`'s argv. That
workflow pushes with the copy's own Actions token, which GitHub never lets
change anything under `.github/workflows`, so a template change touching a
workflow fails there. Someone whose own GitHub credentials carry the
*workflow* scope (`gh auth refresh -s workflow`) has to merge it instead, from
a workstation checkout of the copy: its UI's **⬆ Update**, or a merge pushed by
hand. The board's token cannot merge it either, since it only reads the code,
and must never get *Contents* write or *Workflows*: either lets it change code
the copy's workflows run with every secret in the copy. Its *Variables* write
already reaches one secret: the daily sends the copy's `OPENAI_API_KEY` to
whatever the `OPENAI_BASE_URL` variable names, and `BATCH_PROVIDER` picks that
provider, so a leaked board token can redirect that key. (The fix, reading that
URL from a secret, is Millhand's.)

### Removing a board

1. Any provider key set with `--also-cloud`: remove it from their copy first,
   while the board still exists, or their daily keeps spending it:
   `sudo millhand-key <handle> <NAME>_API_KEY --remove --also-cloud`.
2. `sudo millhand-detach <handle>`: stops the board, unlinks the login, and
   deletes its registry file (token, internal password, provider keys) and its
   export record.
3. Revoke the board's token on GitHub; detach only forgets it here.
4. Delete the board's data (checkout, tracker, reports, the seeded CV); the
   second path is systemd's symlink to the first:
   ```sh
   sudo rm -rf /var/lib/private/millhand/<handle> /var/lib/millhand/<handle>
   ```
5. The restic backups still hold `/var/lib/private/millhand/<handle>` and
   `/var/lib/millhand-boards/<handle>.env` (login, copy, token, provider keys)
   until those snapshots age out (7 daily, 4 weekly, 6 monthly: about six
   months), in the local repo and in B2, which copies it nightly. To purge
   sooner, rewrite the local repo first (the nightly copy would otherwise put
   the old snapshots back in B2), then B2, then prune both:
   ```sh
   x="--exclude /var/lib/private/millhand/<handle> --exclude /var/lib/millhand-boards/<handle>.env"
   sudo restic-local rewrite --forget $x && sudo restic-local prune
   sudo restic-b2-prune rewrite --forget $x && sudo restic-b2-prune prune
   ```
   The board's log lines (`journalctl -u millhand-ui@<handle>`) stay until
   journald rotates them out.

Their copy, its secrets and its Actions history are theirs, in their GitHub
account; beyond the secret step 1 removes, nothing here touches them.

## Traceway and its SRE agent (`wheezertbts`)

[Traceway](https://github.com/tracewayapp/traceway) collects errors at
`https://traceway.<baseDomain>` (LAN and tailnet only). Three things report to
it, one project each: failed units on this box (the same hook that pushes to
ntfy), Traceway itself, and the Millhand boards, although nothing arrives from
the boards until Millhand has an error reporter and each copy has taken it
through the template update. Its
[AI SRE agent](https://github.com/tracewayapp/traceway-ai-sre-agent) polls it,
lets a coding tool investigate each new error in a git worktree, and opens a
**draft** pull request or an issue as a bot account. It deploys nothing.

Two agents, because one config takes one coding tool: `claude` (Claude Code on a
subscription) and `opencode` (OpenCode on an OpenRouter key). A project belongs
to exactly one of them; to move it, move its `projects` line.

**Neither is switched on by this repo yet.** Do the three parts below in order.
Part 2 has to be finished before the bot is invited anywhere: a collaborator can
merge, and both workstations switch to `main` as root every Monday.

### 1. Traceway

1. On frame-automata, make three project tokens (`nix shell nixpkgs#openssl -c
   openssl rand -hex 24`, like the passwords) and the four secrets. Each token
   goes in two of the files.
   ```sh
   cd hosts/wheezertbts/secrets
   agenix -e traceway-env.age
   # JWT_SECRET=<openssl rand -hex 32, the same way>
   # MONITORING_TRACEWAY_URL=<traceway token>@http://127.0.0.1:8090
   agenix -e traceway-notify.age
   # Authorization: Bearer <nix-config token>
   agenix -e traceway-millhand.age
   # OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer <millhand token>
   agenix -e traceway-bootstrap.age
   ```
   The last one, whose readonly users are the agents' (no mail is ever sent, so
   the addresses only have to look like one):
   ```yaml
   organization: { name: Homelab, timezone: America/Chicago }
   users:
     - { email: <you>, name: <you>, role: owner, password: <yours> }
     - { email: claude@sre.example, name: claude, role: readonly, password: <one> }
     - { email: opencode@sre.example, name: opencode, role: readonly, password: <another> }
   projects:
     - { name: nix-config, framework: opentelemetry, token: <nix-config token> }
     - { name: millhand, framework: opentelemetry, token: <millhand token> }
     - { name: traceway, framework: custom, token: <traceway token> }
   ```
   Only an empty database reads it. Later changes are made in the UI, except a
   project's token (see "Living with it").
2. In **one** commit, because `main` does not evaluate with only half of it: the
   four `.age` files and, in `hosts/wheezertbts/default.nix`,
   ```nix
   age.secrets.traceway-env.file = ./secrets/traceway-env.age;
   age.secrets.traceway-bootstrap.file = ./secrets/traceway-bootstrap.age;
   age.secrets.traceway-notify.file = ./secrets/traceway-notify.age;
   age.secrets.traceway-millhand.file = ./secrets/traceway-millhand.age;
   # and under homelab.services:
   traceway.enable = true;
   ```
3. Build the packages on frame-automata and carry them over. Nothing upstream or
   in a cache has them, and the server would compile Go, Node and Rust on 8 GB:
   ```sh
   out=$(nix build --no-link --print-out-paths .#traceway .#traceway-cli .#traceway-sre-agent)
   nix copy --to file:///tmp/traceway-store $out
   rsync -a /tmp/traceway-store <admin>@<server>:/tmp/
   echo $out        # then, on the server, with those three paths:
   sudo nix copy --no-check-sigs --from file:///tmp/traceway-store <paths>
   nixos-rebuild dry-build --flake .#wheezertbts   # must not want to build them
   ```
   **Again after every `nixpkgs` bump** and every change to these packages,
   before the server's `test`: either one makes them new builds.
4. On the server: `test`, a fresh ssh session, `curl
   https://<baseDomain>/version` (Headscale), then `switch`.
5. Sign in as the owner. In **each** project: Notifications → a webhook channel
   to `http://127.0.0.1:2586/traceway?template=traceway`, press Test, then two
   rules on it, *New Issue* and *Error Regression*. The agent works from the
   alerts these rules send, so without them it sees nothing. Subscribe the phone
   to the ntfy topic `traceway`.
6. Sign in once as each readonly user: Account → new access token, read-only,
   no expiry. Keep both for part 3.
7. Check it by reporting a unit that does not exist, twice: `sudo systemctl start
   homelab-notify@try-one`. That must give two pushes on `homelab`, one on
   `traceway`, and **one** issue with two occurrences.

### 2. GitHub, before the bot exists

`REPOS` are nix-config, Millhand and the Traceway fork, all under one owner.

1. A deploy key, so that the Sunday update workflow can still push to `main`.
   The environment is limited to `main` *before* the key goes in, or any branch's
   workflow could read it. It must be the repo's only deploy key with write
   access (`gh repo deploy-key list`), since the rules below let all of them pass:
   ```sh
   R=FrameAutomata/nix-config
   echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
     | gh api -X PUT repos/$R/environments/main-push --input -
   gh api -X POST repos/$R/environments/main-push/deployment-branch-policies -f name=main
   ssh-keygen -t ed25519 -N "" -C main-push -f ~/main-push
   gh repo deploy-key add ~/main-push.pub -R $R --allow-write --title main-push
   gh secret set MAIN_DEPLOY_KEY -R $R --env main-push < ~/main-push
   rm ~/main-push ~/main-push.pub
   ```
2. Two rulesets on every repo. Only the bot's own branches stay open; an admin
   passes, and on nix-config the deploy key does too. Requiring an approval
   instead would not do: the bot's own review would count.
   ```sh
   RULES='[{"type":"creation"},{"type":"update"},{"type":"deletion"},{"type":"non_fast_forward"}]'
   ADMIN='{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}'
   KEY=',{"actor_id":null,"actor_type":"DeployKey","bypass_mode":"always"}'   # nix-config; elsewhere KEY=
   echo '{"name":"closed branches","target":"branch","enforcement":"active",
     "conditions":{"ref_name":{"include":["~ALL"],"exclude":["refs/heads/traceway-sre/**"]}},
     "bypass_actors":['"$ADMIN$KEY"'],"rules":'"$RULES"'}' | gh api -X POST repos/$R/rulesets --input -
   echo '{"name":"closed tags","target":"tag","enforcement":"active",
     "conditions":{"ref_name":{"include":["~ALL"],"exclude":[]}},
     "bypass_actors":['"$ADMIN"'],"rules":'"$RULES"'}' | gh api -X POST repos/$R/rulesets --input -
   gh api -X PUT repos/$R/actions/permissions/workflow \
     -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
   ```
   Then see whether a Claude Code session can still push its `claude/…` branch.
   If not, add the Claude GitHub App to the bypass list. Do not exempt those
   branches: the bot could then add a commit to a pull request about to be merged.
3. Prove the deploy key: `gh workflow run update-workstations.yml -f
   test_push=true`, and see the empty commit arrive on `main`. An ordinary run
   proves nothing, since one with nothing to update pushes nothing and is green.
4. The fork: sync it with upstream, enable Issues (off by default on a fork, and
   without them no job starts) and enable Actions.
5. Create the bot's GitHub account with two-factor login, invite it with write
   access, and **accept each invitation as the bot**. Its token is a *classic*
   one with an expiry and only the `public_repo` scope (GitHub has no
   fine-grained token for a collaborator on a personal account's repos). Never
   `workflow`: CI runs on its pull requests.
6. As the bot, on nix-config, confirm that it **cannot** merge a harmless pull
   request or push to a `claude/…` branch.

### 3. The agent

1. Room first: with the TV playing and a job board open, `free -m` should show
   about 3500 available. If not, run one agent instead of two. Each one also
   takes 6 GB of `/` for good (`df -h /`), as a disk of its own, and does not
   start if that would leave less than 5.
2. Two more secrets on frame-automata, one per agent. `claude setup-token`
   prints the first tool's token; give the OpenRouter key a credit limit, which
   is the only cap on what OpenCode spends:
   ```sh
   agenix -e traceway-sre-claude.age
   # GH_TOKEN=<the bot's token>
   # TRACEWAY_TOKEN=<the claude user's token>
   # CLAUDE_CODE_OAUTH_TOKEN=<from claude setup-token>
   agenix -e traceway-sre-opencode.age
   # GH_TOKEN=<the bot's token>
   # TRACEWAY_TOKEN=<the opencode user's token>
   # OPENROUTER_API_KEY=<key>
   ```
3. In one commit with the `.age` files:
   ```nix
   age.secrets.traceway-sre-claude.file = ./secrets/traceway-sre-claude.age;
   age.secrets.traceway-sre-opencode.file = ./secrets/traceway-sre-opencode.age;
   # and under homelab.services:
   traceway-sre-agent = {
     enable = true;
     git.name = "<bot>";
     git.email = "<id>+<bot>@users.noreply.github.com";
     instances.claude = {
       tool = "claude-code";
       projects.nix-config.repo = "FrameAutomata/nix-config";
     };
     instances.opencode = {
       tool = "opencode";
       model = "openrouter/<provider>/<model>";
       # The fork's tests start on this label, and a second label would start
       # them again and cancel the first run.
       labels = [ "ci" ];
       projects.traceway.repo = "FrameAutomata/traceway";
     };
   };
   ```
   Start with nix-config alone, then the fork, then
   `projects.millhand.repo = "FrameAutomata/Millhand"`.
4. If `nixpkgs` moved since part 1, copy the packages again (part 1, step 3).
   This changes the firewall, so again `test`, a fresh ssh session, Headscale's
   `/version`, then `switch`.
5. `sudo systemctl start traceway-sre-check-claude` must pass. It runs daily and
   pages when a login has expired, the tool does not start or a push was refused;
   the agent itself only logs those.

### Living with it

- **Read the whole diff** of a bot pull request, CI-green or not, and check that
  its last commit is one you expect. The tool reads error text, which can carry
  instructions somebody else wrote.
- **Archive the issue in Traceway after merging.** A new occurrence alerts again
  only for an archived issue.
- A Traceway fix lands in the fork. It reaches this box only as an upstream
  release or as a patch in `pkgs/traceway`.
- *Pause*: `sudo systemctl stop traceway-sre-claude`. A job that is running is
  dropped, and errors of the last 12 hours are picked up at the next start.
  **The next switch or reboot starts it again**; to keep it off, take the
  instance out of the config and switch.
- *Read a run*: `/var/lib/traceway-sre-claude/logs`, kept 30 days. Why a push was
  refused: the `refused` files beside it.
- *It gave up* (one page, unit failed): five starts in six hours, manual ones
  included. Read its journal, then `sudo systemctl reset-failed
  traceway-sre-claude` and start it. Any switch does both as well.
- *Its disk is nearly full* (the daily check says so): restart the agent, which
  clears old jobs and, if that is not enough, the evidence kept beside the logs.
  Still full: delete old files in `logs`. Everything it writes is in
  `/var/lib/traceway-sre-<name>.img`, so it cannot fill the server's disk.
- *Rotate a token of the agent, or `JWT_SECRET`*: change the `.age`, switch, then
  `sudo systemctl restart traceway-sre-claude` (or `traceway`): a switch does not
  restart a unit for a changed secret.
- *Rotate a project's token*: the database holds it too, and the UI cannot change
  it. Change it in its two `.age` files and switch. Then `sudo systemctl stop
  traceway`, open `sudo nix shell nixpkgs#sqlite -c sqlite3
  /var/lib/private/traceway/traceway.db`, run `UPDATE projects SET
  token='<new>' WHERE name='<project>';`, and start Traceway (it reports with
  its own token, and the boards need a restart for theirs). A wrong token pages
  nobody, the errors just stop arriving, so check the three deployed ones. This
  must print 200 three times (nix-config, millhand, traceway):
  ```sh
  for t in $(sudo grep -hoE '\b[0-9a-f]{48}\b' /run/agenix/traceway-{notify,millhand,env}); do
    curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $t" \
      -H 'Content-Type: application/json' -d '{}' http://127.0.0.1:8090/api/otel/v1/logs
  done
  ```
- *Revoke at once*: delete the bot's token on GitHub, the access token in
  Traceway (Account, as that user), or the key at the model provider. Any one
  stops that agent. After a run that looks hijacked, delete the last two: the
  coding tool can read both.
- *Remove*: drop the enable line, switch and reboot. The firewall rules and the
  mounted images stay until then. State stays in `/var/lib/traceway-sre-*.img`
  and `/var/lib/private/traceway`.
- A restore from backup brings back users, projects, tokens and rules but no
  issues: the telemetry database is not backed up.

### What it can and cannot do

The module's header lists the controls. Tested in a VM: the coding tool cannot
see the bot's GitHub token, `/run`, or the server's data, cannot change git's own
files, and reaches Traceway and the public internet but nothing at home. A push
is refused when it adds a second repository or a submodule, carries one of the
agent's credentials, or names a private path (`/mnt/media/Private/…`, a person's
`/home/…`, a job board's folder) that `main` does not already have. The last two
catch accidents; a determined model could encode either.

A misled tool can still send out its own model credential, its read-only Traceway
token (useless from outside the house), and anything in Traceway, all projects
included. So nothing private goes in: a failed unit is reported without its
instance name (which can be a person's handle) and without journal text, except
for `btrbk`, the scrub and `influxdb2`. Add a unit to `journalUnits` in
`services/ntfy.nix` only if its log may be public.

## Living-room TV (`wheezertbts` → HDMI)

The server's GTX 1650 has an HDMI port and the living-room TV is on the other
end of it. `hosts/wheezertbts/tv.nix` makes the box boot straight into
Jellyfin: `sway` takes tty1 as the dedicated locked user `tv` and starts two
Jellyfin clients — Jellyfin Desktop in its 10-foot layout for browsing, and
`jellyfin-mpv-shim`, which opens a window only when a phone casts to it. No
desktop, no login screen, nothing else on the panel. It is host-local because
there is one TV: a `modules/homelab/services/` module would parameterise the
user, the clients, sink ranking, output name, both modes and the VT for no
second consumer, and hand anyone enabling it a unit that seizes tty1. It is
deliberately *not* `modules/workstation` either, which is a desktop for a
person at a desk. The one thing both need, PipeWire, moved to
`modules/common/audio.nix`.

**Two clients because neither does both jobs.** Jellyfin Desktop is the only
one that browses the library *on* the TV and carries the Bonfire profile gate,
but it cannot output HDR (upstream #523). mpv-shim cannot browse, but its
window is plain mpv with `vo=gpu-next`, which can. So browsing is Jellyfin
Desktop and HDR playback is a cast — see "HDR" below. This replaced `cage`,
which drove the TV until 2026-09-17: cage has no colour-management code at
all, so nothing under it could ever reach HDR.

Jellyfin Desktop loads the web client **from the server** (its bundled page is
only a server-address prompt), and that is what makes the Netflix-style "Who's
watching?" gate possible: the Bonfire (JellyProfiles) plugin injects its script
into the web client the server serves, so it appears on the TV, in the phone
app and in a browser alike — everywhere except the native TV apps. Playback is
mpv with NVDEC, and the session is an ordinary Jellyfin client, so a phone's
**Play on** target works as a remote with no hardware at all.

What a deploy does and does not do. `tv-seat` is `restartIfChanged = false`,
so a switch never kills a viewing session: new clients arrive at the next
`sudo systemctl restart tv-seat` (when nobody is watching) or reboot. Deploy
**over ssh, never from tty1** — activation starts `tv-seat`, which takes tty1
from `getty`; the console is on tty2. `graphical.target` becomes the default
target, an admin ssh login now gets PipeWire's user sockets (the daemon
itself stays socket-activated and does not spawn), and logind
ignores the power button: roommates are within reach of the box now, the TV's
remote is the off switch, and ssh administers the server. Immediate escape
without a rollback:

```sh
sudo systemctl stop tv-seat && sudo systemctl start getty@tty1

# and if it gave up after ten failed starts in an hour (ntfy will have said so):
sudo systemctl reset-failed tv-seat && sudo systemctl start tv-seat
```

After a deploy: `systemctl status tv-seat` (if inactive, `sudo systemctl start
tv-seat` — `graphical.target` only becomes the default at boot);
`journalctl -u tv-seat -b`, where `Error on line N` quotes a bad sway config
line, `Cannot enable HDR on output ...` names which half refused (the renderer
or the output), and "could not load the Qt platform plugin" means Jellyfin
Desktop's Wayland QPA did not come up (swap `QT_QPA_PLATFORM` for `--platform
xcb` on its exec line in `tv.nix`); `loginctl list-sessions` shows `tv` on
seat0. What the compositor thinks of the output, from ssh:

```sh
cd ~/nix-config
# swaymsg is on the UNIT's path, not an admin shell's. Take it from the same
# package the seat runs rather than putting a compositor in systemPackages.
SWAYMSG=$(nix build --no-link --print-out-paths \
  .#nixosConfigurations.wheezertbts.pkgs.sway)/bin/swaymsg
TVUID=$(id -u tv)
SOCK=$(sudo find /run/user/$TVUID -name 'sway-ipc.*.sock' | head -1)
sudo -u tv env XDG_RUNTIME_DIR=/run/user/$TVUID SWAYSOCK=$SOCK \
  $SWAYMSG -t get_outputs | grep -iE '"name"|"hdr"|"refresh"'
```

`"hdr"` inside `features` is whether the output *can*; the top-level one is
whether it *is*. Audio:

```sh
sudo -u tv env XDG_RUNTIME_DIR=/run/user/$(id -u tv) wpctl status
```

should list the HDMI node as the default sink. It exists only while the TV is
on, and if the onboard HDA turns out to expose an HDMI sink of its own the
regex in `tv.nix` matches both — narrow it to the name `wpctl` shows. Knobs if
the compositor will not start on the proprietary driver, in order:
`WLR_NO_HARDWARE_CURSORS=1` in the unit's `environment`, `--disable-gpu` on
Jellyfin Desktop's exec line, and `hardware.nvidia.open = true` (Turing is on
upstream's recommended side; it needs a reboot). Dropping `WLR_RENDERER` back
to the GLES2 default will start sway but costs HDR: only the Vulkan renderer
implements output colour transforms.

### First run — none of this is declarative

**1. A Jellyfin account for the TV.** Dashboard → Users → add `livingroom`:
not an administrator, password set, "Allow remote connections" unticked (it
only ever connects from `127.0.0.1`), optionally hidden from login pages. If
the TV is an OLED, set a screensaver in its display settings — the box never
sends "no signal", so the TV will not switch itself off.

**2. On the TV.** Server `http://127.0.0.1:8096`, straight to Jellyfin. The
`jellyfin.` vhost resolves on this box too (`nginx.nix` pins every internal
name to the LAN IP), but that path goes through the proxy's TLS and ACL for
nothing. Log in as `livingroom`, remember. Client state lives in
`/home/tv/.local/share/jellyfin-desktop/`; it is not backed up, and re-entering
the URL is the whole recovery.

**3. Bonfire.** Dashboard → Plugins → Repositories → add
`https://ahouseofbards.github.io/Bonfire-JellyProfiles/manifest.json` →
Catalog → install → `sudo systemctl restart jellyfin`. Plugin and config land
in `/var/lib/jellyfin/plugins`, already inside `backup.statePaths`.

**4. Profiles.** Set `livingroom`'s switcher to the full-screen "Who's
Watching?" mode, one profile per roommate, PINs optional. Leave "bypass PIN on
own network" **off**: the TV always connects from `127.0.0.1`, so bypass would
make every PIN moot on the TV. Write the emergency disable code down somewhere
safe. Check on first run that the gate renders inside the `--tv` layout — both
Bonfire and Jellyfin Desktop inject JS; Bonfire lists Jellyfin Media Player as
supported.

**5. Music.** Dashboard → Libraries → Add → content type Music, folder
`/mnt/media/Music`. Lidarr writes that tree and Navidrome reads it, both in
group `media`, and the `jellyfin` user is already in `media`, so nothing in
the config changes. Turn the internet metadata fetchers **off** for this
library: Lidarr already tags files and drops folder art, and Jellyfin must only
ever read here. Give `livingroom` access; Bonfire's per-profile library access
decides which profiles see it. Jellyfin becomes a second catalog of the same
files — favourites, play counts and playlists do not sync with Navidrome,
which stays the music server for phones.

**6. Input, cheapest first.** Nothing, via **Play on** in the phone's Jellyfin
app; any USB / 2.4 GHz / Bluetooth keyboard or air-mouse (the TV layout is
arrow-key driven); an SDL2 gamepad; a Pulse-Eight USB-CEC adapter for the TV's
own remote (the 1650 has no CEC line; Jellyfin Desktop is built with libcec).
Whether the server has Bluetooth is unknown — if it does,
`hardware.bluetooth.enable = true` in `tv.nix` and pair over ssh.

**Future: an air-mouse — not bought yet.** Until it arrives, **Play on** is the
remote. A USB-dongle air-mouse is a plain HID keyboard and mouse and needs no
driver, but it does need one config change when it lands: this box has no
cursor theme, so the pointer falls back to libwayland-cursor's small built-in
arrow — invisible from the sofa. Add to the `tv-seat` unit's `environment` in
`tv.nix`:

```nix
XCURSOR_PATH = "${pkgs.adwaita-icon-theme}/share/icons";
XCURSOR_THEME = "Adwaita";
XCURSOR_SIZE = "72"; # a size Adwaita ships natively; 96 is the next one up
```

`XCURSOR_PATH` has to be spelled out because nothing on a server exports the
session variables a desktop would. A switch never restarts the seat, so follow
it with `sudo systemctl restart tv-seat`. Keep `WLR_LIBINPUT_NO_DEVICES`
regardless: a pulled dongle or a dead battery must not stop the TV coming up.

**7. The HDR player's login.** mpv-shim's settings are written from `tv.nix` on
every start, but its credentials are not: `cred.json` comes from one
interactive login and is the only part of this seat that cannot be declared.
It is not backed up; redoing it is the whole recovery.

```sh
cd ~/nix-config
sudo -u tv -H "$(nix build --no-link --print-out-paths \
  .#nixosConfigurations.wheezertbts.pkgs.jellyfin-mpv-shim)/bin/jellyfin-mpv-shim"
# Server URL: http://127.0.0.1:8096 — then the livingroom account, then Ctrl-C
```

Do this with `tv-seat` stopped, or the two instances fight over the same
config directory. It appears on phones as **Living Room TV** in **Play on**.
Note the login prompt only exists because `enable_gui = false` is declared:
with the GUI enabled the shim loads a tray and a preferences window, which on
a machine with no X display die and take the prompt down with them.

### The trade-offs, stated once

- **Profiles under one shared account** keep TV watch history separate from a
  roommate's personal Jellyfin account (phones, the Jellyseerr login). The
  alternative — each roommate signing their own account in on the TV — gives
  one history but no gate.
- **HDR works, but only through a cast, and only per film.** Verified on this
  box on 2026-09-17, which is why any of this is written down: sway 1.12 on
  wlroots' **Vulkan** renderer enabled HDR on the proprietary NVIDIA
  595.71.05 driver (`swaymsg -t get_outputs` reported the output both
  HDR-capable and HDR-enabled), and a 4K HDR10 remux played correctly. The
  GLES2 default cannot — it has no output colour transforms — so
  `WLR_RENDERER=vulkan` is load-bearing. Jellyfin Desktop still cannot output
  HDR under any compositor (#523: its mpv is composited through Qt Quick), so
  HDR titles are cast from a phone to **Living Room TV** and played by mpv,
  while browsing on the TV stays SDR. Casting is not a workaround for a
  missing remote — it is the only path that reaches mpv directly.
- **Why HDR is not just left on.** The TV's input carries 600 MHz. 10-bit 4K
  needs 371 MHz at 24/30 Hz but 743 MHz at 60 Hz, and 8-bit 4K60 needs 594.
  So the seat idles at 4K60 SDR for a responsive UI and mpv-shim's own event
  hooks (`pre_media_cmd`, `stop_cmd`, `media_ended_cmd` in `tv.nix`) drop the
  output to 4K24 + HDR for the length of a film and put it back afterwards —
  they run synchronously, before playback starts and on both stop and
  end-of-file. Expect a few seconds of black while the panel re-syncs.
- **The TV must be told to accept it.** Samsung gates full HDMI bandwidth
  behind a per-input setting (*General → External Device Manager → Input
  Signal Plus*, "HDMI UHD Color" on older sets). With it off the input
  advertises HDMI 1.4 and 300 MHz, and no 10-bit 4K mode fits at all —
  `edid-decode` on `/sys/class/drm/card0-HDMI-A-1/edid` shows `Maximum TMDS
  clock: 300 MHz` and no HDMI Forum block. **It resets when you switch
  inputs**, so check it first when HDR stops working. The panel also
  advertises HDR10+ and HLG; this path signals static HDR10 only, and the set
  has no Dolby Vision.
- **Jellium, not taken.** The CEF rewrite of Jellyfin Desktop does HDR *and*
  browses on the TV, which would collapse the two clients into one. It left
  the Jellyfin org in July 2026 and continues as an unofficial one-developer
  project with no tagged releases and no nixpkgs package, so it stays a
  candidate rather than a dependency. Kodi is out regardless: HDR only on its
  GBM backend, no NVDEC, and its own community calls NVIDIA + GBM + HDR
  unsupported.

## IPv6 record for the apex (`wheezertbts`)

The Spectrum gateway refuses IPv4 hairpin: a LAN device that resolves
`wheezertbts.duckdns.org` through the gateway's DNS gets the WAN address,
and the connection is refused at once. That is why `tailscale up` on a
fresh machine at home could not reach Headscale. The DuckDNS updater
therefore also publishes this box's own IPv6 address (the stable /64 SLAAC
one on `enp3s0`). LAN devices hold addresses in the same /64, prefer IPv6,
and reach the box directly. DuckDNS gives every subdomain the same records.

What changes for whom:

- **On the tailnet / using AdGuard:** nothing. AdGuard's rewrite returns
  the LAN IPv4 address and an empty AAAA.
- **At home, not using AdGuard:** the apex (Headscale) and
  `smb://<baseDomain>` work over IPv6. The internal web vhosts answer
  **403**, because their allowlist is the LAN's IPv4, the tailnet and
  loopback, and the LAN's IPv6 prefix belongs to the ISP and moves. Today
  those connections fail outright, so this is a different error, not a
  regression.
- **Away, on an IPv6 network:** clients try the AAAA first, the gateway
  blocks it, and they fall back to IPv4.
- **SSH:** passwords are accepted only from the LAN's IPv4, the tailnet and
  loopback. Keys work from anywhere. Password login from the laptop at
  `wheezertbts@192.168.1.239` is unchanged.

### After deploying — checks, in order

1. `journalctl -u duckdns -n 12`: every run with an IPv6 address makes two
   calls (a run without one makes one, then looks up the AAAA). The first reply
   shows `OK`, the WAN IPv4 and a status (its IPv6 line is blank, and the
   journal drops blank lines); the second lists the WAN IPv4 and the
   server's IPv6, with `UPDATED` the first time and `NOCHANGE` after. Then
   from anywhere,
   `dig +short AAAA wheezertbts.duckdns.org @1.1.1.1` shows the address and
   `dig +short A ...` still shows the WAN address.
2. **Let's Encrypt staging, before the apex cert's next renewal.** The
   cert expires 2027-02-15 and renews about 30 days before that. Headscale's
   cert is HTTP-01, and Let's Encrypt connects over IPv6 first when an AAAA
   exists. It falls back to IPv4 **only when the IPv6 attempt times out**.
   A gateway that drops inbound IPv6 is fine; one that refuses it fails the
   renewal. On the server:

   ```bash
   lego=$(nix build --no-link --print-out-paths nixpkgs#lego)/bin/lego
   sudo -u acme "$lego" --accept-tos \
     --server https://acme-staging-v02.api.letsencrypt.org/directory \
     --path /tmp/lego-staging --domains wheezertbts.duckdns.org \
     --http --http.webroot /var/lib/acme/acme-challenge run
   sudo rm -rf /tmp/lego-staging
   ```

   It writes the challenge where nginx already serves it and touches
   nothing under `/var/lib/acme/wheezertbts.duckdns.org`. If lego asks for
   an email, add `--email` with the one in `security.acme.defaults.email`.
   A certificate at the end means the fallback works. An IPv6 connection
   error means roll back (below) before the renewal date.
3. **From outside, on IPv6** (phone hotspot on cellular, from the laptop):
   `curl -6 -m 10 -sv https://wheezertbts.duckdns.org/ -o /dev/null`
   should time out (dropped), not be refused. The same check against `:22`
   and `:445` (`nc -6 -zv -w 5 <address> 22`) re-confirms that the gateway
   still blocks inbound IPv6. Last confirmed 2026-07-27; the address is in
   public DNS now.
4. **A Tailscale client away from home on IPv6** (a phone on cellular):
   turn Tailscale off and on, and it should reconnect.

### If ntfy reports no IPv6

A `wheezertbts: duckdns.service failed` push whose body says "no stable
global IPv6" means `enp3s0` has had no usable IPv6 address for 10 to 15
minutes (the updater notices within 5, then waits 10) while the AAAA
still names the old one. It comes once per outage,
and again after a reboot if the address is still missing. The A record
keeps updating throughout.

1. On the server: `ip -6 addr show dev enp3s0 scope global`. An ISP or
   gateway IPv6 outage usually ends by itself, and then nothing needs doing:
   the next run publishes the address again, or leaves the record if it is
   unchanged.
2. If IPv6 is not coming back (turned off on the gateway, a replacement
   gateway without it), clear the stale record, so Let's Encrypt and IPv6
   clients stop trying it. With no address the updater refreshes only the A
   record, so no config change is needed first, unlike the rollback below:

   ```bash
   sudo sh -c '. /run/agenix/duckdns-token && curl -4 -fsS "https://www.duckdns.org/update?domains=wheezertbts&token=$DUCKDNS_TOKEN&clear=true"'
   sudo systemctl start duckdns
   ```

   Between those two commands the apex has no A record, so do it when nobody
   is mid-login. With the AAAA empty the alert stays quiet, and when an
   address comes back the updater publishes the AAAA again by itself.

### Rolling it back

Reverting the code does not remove the record: DuckDNS documents no way to
clear the AAAA alone (`clear=true` clears both). So switch to a config
without the IPv6 half first, then clear, then let the updater put the A
record back straight away:

```bash
sudo sh -c '. /run/agenix/duckdns-token && curl -4 -fsS "https://www.duckdns.org/update?domains=wheezertbts&token=$DUCKDNS_TOKEN&clear=true"'
sudo systemctl start duckdns
```

Between those two commands the apex has no A record, so do it when nobody
is mid-login.

## Credits

Module patterns (wireguard-netns, socket-proxy, the `homelab.services.*`
option layout) are adapted from
[notthebee's nix-config](https://git.notthebe.ee/notthebee/nix-config) (MIT).

## Desktop (`frame-automata`)

Builds from the `nixpkgs-workstation` input, which it shares with the laptop: a
server-side pin exists for server reasons and must not gate a workstation. The
split is server-vs-workstation, not desktop-vs-laptop, so one command moves both
workstations and they never drift apart.

```sh
nix flake update nixpkgs-workstation   # both workstations
nix flake update nixpkgs-unstable      # zed-editor and opencode only, on the two dev-tools hosts
nix flake update nixpkgs               # server only
```

Zed and OpenCode are the exceptions to that input: 26.05 takes no Zed feature
releases and stays on OpenCode 1.x, so `flake.nix`'s `fromUnstable` overlay hands
this host and the laptop nixos-unstable's cached builds of `zed-editor` and
`opencode`, and nothing else from unstable.

It auto-upgrades weekly from `github:FrameAutomata/nix-config#frame-automata`,
so deploying is pushing and the running system always matches a commit.

Updates arrive by that same path: every Sunday the `update workstation inputs`
workflow bumps `claude-desktop`, then `nixpkgs-workstation`, then
`nixpkgs-unstable`, then Burp Suite's pin, each in its own job that gates it
(builds what nixpkgs' CI never built, evaluates every host) and pushes the bump
to `main`, ahead of Monday's upgrade on the workstations. The nixpkgs job also refuses to put the
workstations on a newer Tailscale minor than the server's; when it fails for
that, bump `nixpkgs` and switch the server, and the next run goes through. The
unstable job fails, holding its bump, while Hydra has no cached `zed-editor`
or `opencode` for it, rather than letting Monday's upgrade compile them. The server's
`nixpkgs` stays a manual bump. For a Claude Desktop release mid-week, run it from the Actions tab (or
`gh workflow run update-workstations.yml`), then `git pull` and rebuild. The
app's own updater cannot work here; the Nix store is read-only.

### First boot — none of this is declarative

**1. Hardware scan.** `hosts/frame-automata/hardware-configuration.nix` is a
`throw` placeholder. Generate it, then **commit and push** — `system.autoUpgrade`
builds from `github:FrameAutomata/nix-config`, so an uncommitted scan means a
local rebuild works while every weekly upgrade dies on the placeholder. It also
keeps `nix flake check` red for the whole repo.

```sh
nixos-generate-config --show-hardware-config > hosts/frame-automata/hardware-configuration.nix
nix fmt   # generate-config output is NOT nixfmt-clean; checks.formatting gates it
```

**2. A password for `frame-automata`.** The account sets none of
`hashedPassword`/`hashedPasswordFile`/`initialPassword` (a public repo is no
place for either of the first two), so a fresh install leaves it locked and SDDM
rejects every password. From a root TTY:

```sh
passwd frame-automata
```

**3. Join the tailnet.** There is deliberately no `authKeyFile` — pre-auth keys
expire in 24h. Mint one on the server (`headscale preauthkeys create`), then:

```sh
sudo tailscale up --login-server https://wheezertbts.duckdns.org --auth-key <key> --accept-routes
```

**4. The Samba login.** Set the password on the server with
`sudo smbpasswd -a wheezertbts`, then encrypt it for this host. The desktop's
host key is in `keys.nix`, so it decrypts the secret itself at activation:

```sh
cd hosts/frame-automata/secrets
agenix -e samba-client.age
```

with exactly these two lines — an editor rather than a heredoc, which
would put the password into your shell history:

```
username=wheezertbts
password=<the smbpasswd password>
```

Commit the resulting `.age` file, then rebuild. Shares mount on demand under
`/mnt/homelab/`; a secret that is missing or cannot be decrypted shows up as a
mount error on first access, not at build time.

If this host is ever reinstalled its host key changes, so the secret becomes
undecryptable: enroll the new `/etc/ssh/ssh_host_ed25519_key.pub` in `keys.nix`
and rekey with `agenix -r` from that directory. The `admin` key is what makes
that recoverable.

**5. The Surfshark key**, through agenix — see
[Surfshark](#surfshark-the-three-workstations).

## Laptop (`frame-automobile`)

Acer Aspire A14-52MT — Core Ultra 5 226V "Lunar Lake", BE200 Wi-Fi 7. Same
module set as the desktop (`modules/workstation` + `modules/homelab-client`)
and the same `nixpkgs-workstation` input, so both workstations move together.
Two pieces are its own:

- `hosts/frame-automobile/power.nix` — battery and idle-power tuning, every
  value measured on this chassis: power-profiles-daemon kept over TLP so
  Plasma's profile switcher keeps working, an ASPM policy that matches what
  firmware shipped, runtime PM for the devices that came with it off, and Wi-Fi
  and HDA power saving. It also gates `nixos-upgrade`, `nix-gc` and
  `nix-optimise` on AC, so unattended maintenance never spends battery.
- `modules/common/intel-gpu.nix` — the Intel sibling of `amdgpu.nix`; adds the
  iHD VA-API driver so video decode happens on the GPU rather than the CPU.

It auto-upgrades weekly from `github:FrameAutomata/nix-config#frame-automobile`,
which resolves against the **default branch** — the config has to be merged for
the weekly upgrade to find it.

### No secrets on this host, deliberately

It holds no `secrets/` dir and no key in `keys.nix`, so it mounts no Samba
shares. The disk is unencrypted: a host key on it would be a standing
decryption capability for anyone who picks the laptop up, and `keys.nix` is the
one place where widening access is the mistake that is hard to walk back.

To change that, encrypt the disk first, then enroll
`/etc/ssh/ssh_host_ed25519_key.pub` in `keys.nix`, add
`hosts/frame-automobile/secrets/` with its own `secrets.nix`, and set
`homelabClient.mounts` the way `hosts/frame-automata/default.nix` does.

The Surfshark key in `/etc/surfshark/wireguard.env` is not an exception to
this, though it is a credential on the same unencrypted disk. It decrypts
nothing in this repo and reaches nothing in the house: whoever holds the laptop
gets to use a VPN subscription until that one key is deleted in the Surfshark
dashboard. That is the class of thing already on this disk — the Wi-Fi
passwords in `/etc/NetworkManager/system-connections`, the tailnet node key in
`/var/lib/tailscale` — and it is why the key is this machine's alone.

### Swap and hibernation

The unencrypted disk shapes swap too, and there the tradeoff went the other
way. The machine has 16 GiB of RAM and shipped with none, and there is no free
partition space (`nvme0n1` is `/boot` plus one full-disk ext4 root, and ext4
cannot be shrunk while mounted), so `hosts/frame-automobile/default.nix` adds
a 16 GiB **swapfile** at `/var/lib/swapfile`. On ext4 that is not a
compromise: the kernel resolves the file's extents once at `swapon` and then
writes straight to the block device, so a partition would buy nothing but a
risky offline repartition.

`randomEncryption` was the first cut — a fresh key per boot, so nothing paged
out stayed readable on a disk that travels — but it is mutually exclusive with
hibernation, and hibernation won. This chassis offers only `s2idle`, no S3
(`cat /sys/power/mem_sleep`), so a closed lid drains overnight in a way
hibernate avoids. **The accepted cost is that swap, and the full RAM image
hibernation writes, sit in plaintext on an unencrypted disk.** Encrypting the
disk is the change that would get both; until then this is the weakest point on
this host.

Hibernation needs two things. `boot.resumeDevice` names the filesystem holding
the swapfile and is read from `fileSystems."/"`, so a fresh hardware scan
carries it. The second is `resume_offset`, the block offset of the file itself,
which cannot be known until the file exists. It lives in the
`swapfileResumeOffset` binding at the top of the host config; `null` there is
legal and simply drops the kernel param, which is the right state whenever the
file's location is unknown. Re-measure after any switch that recreates the
swapfile:

```
sudo filefrag -v /var/lib/swapfile |
  awk '$1=="0:" {print substr($4, 1, length($4) - 2); exit}'
```

ext4 blocks and kernel pages are both 4096 here, so that number goes in
verbatim. Re-measure if the file is ever recreated (changing `size` does that);
a stale offset corrupts nothing, but resume finds no valid image and boots
fresh, silently losing the session.

Closing the lid is wired to suspend-then-hibernate in
`hosts/frame-automobile/power.nix`: suspend first, then hibernate after
`HibernateDelaySec=30min`, so a short close resumes from RAM and a long one
settles at roughly zero draw. On external power it stays plain suspend.

**One half of this is manual, and without it the lid does nothing new.**
`services.logind.settings.Login.HandleLidSwitch` only reaches the lid when
nothing holds logind's `handle-lid-switch` inhibitor — the SDDM login screen, a
TTY. Inside a Plasma session PowerDevil takes that inhibitor as a *block* and
owns the lid itself (`systemd-inhibit --list` shows it, as `KDE handles power
events`). PowerDevil 6.6 does support the mode — it calls logind's
`SuspendThenHibernate`, which reports `yes` on this host — but the setting is
per-user Plasma state and this repo runs no home-manager, so it cannot be
declared here:

> System Settings → Power Management → **Sleep mode** → **"Standby, then
> hibernate"**, leaving the lid-close action itself on "Sleep".

Plasma 6.6 restructured this: the per-trigger dropdowns no longer each list
suspend/hibernate/hybrid. There is now one **Sleep mode** selector defining what
"Sleep" means, and the triggers just say "Sleep". The entry is called *Standby,
then hibernate* — not "sleep" — which is easy to look straight past. It is
`SleepMode` in `~/.config/powerdevilrc` once set, so the value can be read back
and promoted to a system default in `/etc/xdg/` later if that is worth doing.

`HibernateDelaySec` governs the gap whoever invokes the sleep, so the
declarative half is still doing work once that is set.

### It came off channels

This host ran a channel-based `/etc/nixos` config until 2026-08-23. Two
consequences worth remembering:

- `nix-channel --update` no longer affects the system. Upgrades come from the
  committed `flake.lock`, and a release hop is a change to the input URL.
- A bare `sudo nixos-rebuild switch` would rebuild the **old** channel config
  from `/etc/nixos/configuration.nix`. Always pass `--flake`.

### First boot — none of this is declarative

**1. A password.** The account sets none of
`hashedPassword`/`hashedPasswordFile`/`initialPassword` (a public repo is no
place for the first two), so a fresh install leaves it locked and SDDM rejects
every password. From a root TTY:

```sh
passwd frame-automobile
```

**2. Join the tailnet.** There is deliberately no `authKeyFile` — pre-auth keys
expire in 24h. Mint one on the server (`headscale preauthkeys create`), then:

```sh
sudo tailscale up --login-server https://wheezertbts.duckdns.org --auth-key <key> --accept-routes
```

**3. A new hardware scan.** `hosts/frame-automobile/hardware-configuration.nix`
is a committed scan of this machine. Regenerate it on a reinstall, and note that
a scan taken with no USB storage attached drops `usb_storage`/`sd_mod` — which
is why `default.nix` adds them back.

**4. The Surfshark key**, hand-placed — see [Surfshark](#surfshark-the-three-workstations).

## Second desktop (`wonudesktop`)

The old AM4 box — Ryzen 7 5800X3D, RTX 2070 Super — rebuilt as somebody else's
daily driver: gaming and productivity, no Windows license, and a user who has
used Windows and macOS but never a machine that did not come in one piece from
a manufacturer. That last fact is what shaped this config. It is the only host
in the estate that is not administered by the person sitting at it, so where a
choice trades a little of the admin's convenience for a machine that does not
surprise its user, it goes that way — and the reason is in the file.

Same `nixpkgs-workstation` input as the other two workstations, so all three
move together and a bad revision is never true on one and false on another.

What differs from `frame-automata`, which is otherwise the same class of
machine:

- **`modules/workstation`, but none of the `dev-*.nix` layers.** The Plasma / audio
  / Steam / browser / LibreOffice base is shared by every interactive machine;
  the editors, terminals, `nixd`, `gh`, `claude-code`, `opencode`, `headroom`, direnv and
  the NixOS-release check live in `dev-tools.nix`, the Traceway databases
  in `dev-databases.nix`, Android Studio / `adb` in `dev-android.nix`, the
  bug bounty tooling in `dev-security.nix`, and Docker / Podman in
  `dev-containers.nix`. All
  are imported per host, by the two machines this repo is deployed from. The split is admin-vs-not, not desktop-vs-laptop, so
  there is still exactly one place to edit anything true of all three
  workstations.
- **The LTS kernel** (`pkgs.linuxPackages`, 6.18) rather than
  `linuxPackages_latest` (7.2). The other two hosts have in-tree GPU drivers,
  so tracking mainline is free there. Here the NVIDIA module is an out-of-tree
  build that has to catch up to each kernel release, and the window where it
  has not is a machine that boots to a black screen.
- **Open NVIDIA kernel modules** (`hardware.nvidia.open = true`, in
  `hosts/wonudesktop/gpu.nix`). Turing is exactly where upstream's own advice
  flips — the nvidia module says to use the open modules on Turing and later,
  the closed ones below it — and open is also what enables the driver's kernel
  suspend-notifier path on 595+. The server keeps the closed module;
  `modules/common/nvidia.nix` now says `open = lib.mkDefault false` so that is
  a per-card decision rather than a house rule. Paired with
  `powerManagement.enable`, which preserves VRAM across suspend: without it
  NVIDIA documents the contents as undefined after a wake, and "the desktop
  came back corrupted" is the failure this machine's user is least equipped to
  deal with.
- **The weekly upgrade applies at the next boot**, `operation = "boot"` rather
  than `"switch"`. A switch that lands a new NVIDIA release swaps the userspace
  libraries under a running session while the loaded kernel module stays where
  it was, and nothing can open a GL context until a reboot. On an admin's
  machine that is a recognisable annoyance; here it is a computer that broke
  itself mid-afternoon with nobody to explain why.
- **Flatpak and Discover.** Enabling `services.flatpak` is what makes Plasma
  ship Discover at all (its PackageKit backend has no Nix support). A
  `flathub-remote` oneshot registers Flathub, since remotes have no NixOS
  option; it is deliberately *not* ordered after `network-online.target`,
  which is on the path to the login screen, and instead fails fast and retries.
  The trade is explicit: apps installed this way are not declarative and not in
  this repo. On a machine whose user cannot be expected to open a pull request
  to get Spotify, the alternative is not a tidier config — it is a person who
  cannot install anything.
- **SSH reachable on `tailscale0` only, plus an `admin` account.** This is the
  first workstation in the estate that opens :22, because "walk over and look
  at it" is not a support path for someone else's computer. The tailscale
  module does not put its own interface in `trustedInterfaces`, so nothing is
  implied by the tailnet being up; the port never appears on the LAN. The
  `admin` account carries the `admin` key from `keys.nix` and exists so that
  the user can change their own password without cutting off support.
- **Windows-refugee ergonomics**: metric-compatible fonts (Liberation, Carlito,
  Caladea) so a `.docx` in Arial or Calibri does not reflow, CUPS + Avahi for
  driverless network printers, zram instead of an OOM kill, and
  `/etc/xdg/kdeglobals` setting `SingleClick=false` — a system *default*, not a
  lock, so the moment they change it in System Settings their own config wins.

### First boot — none of this is declarative

**1. Hardware scan.** `hosts/wonudesktop/hardware-configuration.nix` is a
`throw` placeholder, so the host does not evaluate at all until it is replaced
(and `nix flake check` is red for the repo meanwhile — that is this file
talking, not a broken config; the other three hosts are separate evals and are
unaffected). Install in **UEFI mode**: `modules/common` uses systemd-boot.

```sh
nixos-generate-config --root /mnt          # from the installer
# copy /mnt/etc/nixos/hardware-configuration.nix to hosts/wonudesktop/
nix fmt   # generate-config output is NOT nixfmt-clean; checks.formatting gates it
nixos-install --flake .#wonudesktop
```

**Commit and push the scan.** `system.autoUpgrade` builds from
`github:FrameAutomata/nix-config`, so an uncommitted scan means local rebuilds
work while every weekly upgrade dies on the placeholder.

**2. Two passwords.** No account sets `hashedPassword`/`initialPassword` — a
public repo is no place for either — so a fresh install leaves both locked and
SDDM rejects every password. From a root TTY:

```sh
passwd wonu     # theirs; hand it over and let them change it
passwd admin    # Thomas's, for sudo after an SSH login
```

The `admin` account is key-only over SSH (`PasswordAuthentication = false`),
but it still needs a local password, because sudo asks for one.

**3. Check the username before installing, not after.** The account is `wonu`
because the host is `wonudesktop`; every other host in this repo names its user
after the machine, which works only because those accounts are all Thomas's. A
username owns the home directory, the Steam library and the Plasma config, so
changing it later is real work — and if this person is ever given a homelab
share, life is simplest when this handle matches their
`homelab.household.members` handle.

**4. Join the tailnet.** No `authKeyFile`; pre-auth keys expire in 24h. Mint one
on the server (`headscale preauthkeys create`), then:

```sh
sudo tailscale up --login-server https://wheezertbts.duckdns.org --auth-key <key> --accept-routes
```

Until this is done, SSH has no route in and `nixos-upgrade` failures have
nowhere to publish.

**5. Plasma settings that cannot be declared.** This repo runs no home-manager,
so per-user Plasma state is manual — same limitation as the laptop's lid
behaviour. Worth doing with them on day one:

> - The SDDM session picker offers **Plasma (Wayland)** and **Plasma (X11)**.
>   Wayland is the default and is the right one on this driver; X11 is the
>   fallback if something specific misbehaves.
> - Discover → Settings → check Flathub is listed (the `flathub-remote` unit
>   registers it; `systemctl status flathub-remote` if it is not).
> - Steam → Settings → Compatibility → enable Proton for all titles.

**6. The Surfshark key**, hand-placed — see [Surfshark](#surfshark-the-three-workstations).

### Deliberately not wired up yet

- **No Samba mounts and no agenix secrets.** This host has no key in `keys.nix`, so it
  cannot decrypt a `samba-client` secret of its own. Unlike the laptop, that is
  not a standing decision — it is just a machine that does not exist yet. To
  change it: enroll `/etc/ssh/ssh_host_ed25519_key.pub` in `keys.nix`, add
  `hosts/wonudesktop/secrets/` with its own `secrets.nix` naming only `admin`
  and this host, add `agenix.nixosModules.default` to its module list in
  `flake.nix`, and set `homelabClient.mounts` the way
  `hosts/frame-automata/default.nix` does.
- **No household membership.** A private share on the server means a handle in
  `homelab.household.members` (server-side, their agreed nickname, `smbpasswd
  -a` and the onboarding sheet from `sudo homelab-onboard <handle>`). That is
  their decision to make, not something to do on their behalf.
- **Nothing on this machine is backed up.** The homelab's restic and btrbk jobs
  cover server state only. Documents saved to this desktop's home directory
  exist in exactly one place until the two items above are done and they start
  saving to their share.

### What Linux will not do, and it is better to say so first

Steam plus Proton covers the large majority of a modern library, and this
machine has the hardware for it. The exceptions are worth naming before someone
is disappointed by them:

- **Games with kernel-level anti-cheat** — Valorant, Fortnite, Destiny 2, and
  others — do not run and will not be made to. Check a library against
  [ProtonDB](https://www.protondb.com) and
  [areweanticheatyet.com](https://areweanticheatyet.com) *before* promising
  anything.
- **Adobe's desktop apps** (Photoshop, Lightroom, Premiere) have no supported
  path here.
- **Desktop Microsoft Office** does not install. Office on the web works in a
  browser, LibreOffice is installed, and OnlyOffice
  (`pkgs.onlyoffice-desktopeditors`, or the Flathub build) is the closest match
  for `.docx` fidelity if LibreOffice's rendering ever grates.

## Android development (the two admin workstations)

`modules/workstation/dev-android.nix` — imported by `frame-automata` and
`frame-automobile`, not `wonudesktop` — installs Android Studio, `adb` /
`fastboot` (`android-tools`) and `jdk21`. Kotlin support, the debugger, the
profiler and the emulator front end are all Studio's own; nothing else is
needed for Kotlin.

The **SDK is not declared**: Studio downloads it into `~/Android/Sdk`, and
`ANDROID_HOME` already points there. That is deliberate — an `androidenv` SDK
lives in the read-only store, so Gradle could never fetch a build-tools or
platform version a project asks for, and every `compileSdk` bump would become a
commit here. The module's header says the same.

### First run — none of this is declarative

1. **Start Android Studio** from the menu (or `android-studio`) and take the
   "Standard" setup. It installs the SDK, platform-tools and the emulator into
   `~/Android/Sdk` and asks you to accept the licences.
2. **A phone for debugging**: enable Developer options → USB debugging, plug it
   in, and accept the RSA-fingerprint prompt on the phone. `adb devices` must
   say `device`, not `unauthorized`. There is no group to join — systemd's
   uaccess rule hands the device to whoever is logged in at the seat, which
   means a graphical session, not an ssh one.
3. **The emulator** wants `/dev/kvm`, which is `root:kvm` mode 0666 on NixOS, so
   nothing to do. Memory is the real limit: Studio, a Gradle daemon and an
   emulator together are several GiB, and the laptop has 15 GiB and was already
   swapping a desktop session's worth. Prefer a physical device there.
4. **From a terminal**, `./gradlew assembleDebug` / `installDebug` runs on
   `jdk21` with `ANDROID_HOME` set. It needs a fresh login first, since
   `ANDROID_HOME` is set at session start. The `aapt2` Gradle downloads is a
   generic-Linux binary, which is why the module enables `programs.nix-ld`.

### A rootable emulator

Whether an AVD can be rooted is fixed by the system image it was created from;
nothing in this repo changes that, and an existing AVD cannot be converted.
Google's docs say images with the Play Store are release-signed so you cannot
get root on them, and that AOSP images support `adb root` / `adb unroot`. They
say nothing either way about Google APIs images. The Play image Studio
installed on the laptop (`google_apis_playstore_ps16k`) has
`ro.build.type=user` in its `build.prop`, which is what makes `adb root`
refuse.

1. **SDK Manager → SDK Platforms → Show Package Details**, and install a
   non-Play x86_64 image: *Google APIs* (`system-images;android-37.0;google_apis;x86_64`)
   keeps Google Play services; *AOSP* (`...;default;x86_64`) is the one the docs
   promise root on. Before booting anything, read its type:
   `grep ro.build.type ~/Android/Sdk/system-images/android-37.0/google_apis/x86_64/build.prop`
   — `userdebug` is rootable, `user` is not.
2. **Device Manager → Create Virtual Device**, and pick that image, not one
   whose Services column says Google Play.
3. `adb root` restarts adbd as root; `adb shell id` should show `uid=0`, and
   `adb unroot` goes back.
4. **A writable `/system`** is a separate step: start the AVD with
   `-writable-system` and run `adb remount` (Google's wording). The docs do not
   say whether to `adb root` first or whether verity needs disabling; if the
   remount refuses, those are the two things to try. Start it from Studio's
   integrated terminal, which runs inside its FHS env —
   `~/Android/Sdk/emulator/emulator -avd <name> -writable-system` — because the
   emulator is another generic-Linux binary that a plain shell here may not
   run. None of this was run on these hosts.

### Claude Code and OpenCode beside Studio

Both are ordinary terminal tools from `dev-tools.nix`, and Studio's integrated
terminal runs inside the FHS env, where `claude` and `opencode` resolve from
`/run/current-system/sw/bin` (checked: `android-studio-fhs-env -c 'command -v
claude'`). Anything that works in a terminal works there with no further setup.

- **Claude Code** has an official JetBrains plugin, *Claude Code [Beta]*, and
  Anthropic's docs list Android Studio among the supported IDEs. Settings →
  Plugins → Marketplace, install, restart. Then `claude` run in Studio's
  terminal connects by itself (diffs open in the IDE, the selection is shared);
  from any other terminal, `/ide` connects. If the plugin says "Cannot launch
  Claude Code", set Settings → Tools → Claude Code [Beta] → Claude command to
  `/run/current-system/sw/bin/claude`. Not verified: that the plugin's build
  range covers Studio 2025.3.
- **OpenCode** documents VS Code, Cursor and "any IDE that supports a terminal",
  and names no JetBrains plugin; run `opencode` in Studio's terminal. Its ACP
  route into JetBrains goes through the *AI Assistant* plugin's `acp.json`
  (`agent_servers` → `OpenCode` → `command: /run/current-system/sw/bin/opencode`,
  `args: ["acp"]`; JetBrains wants an absolute path). Studio 2025.3 does not
  bundle that plugin, and whether it installs into Android Studio is
  unverified. Community OpenCode plugins exist on the Marketplace; their
  vendors and compatibility were not checked.
- **Native agent support** — Android Studio's "Bring Your Own Agent" over ACP,
  with Claude and OpenCode-style agents picked from Settings → Tools → AI →
  Agents — arrived in **Rabbit 2** (2026.2). `nixos-26.05` still has Panda 4
  (2025.3.4.7) as stable and Quail (2026.1) as beta/canary; Rabbit 2 is only on
  nixpkgs master. It reaches this repo when the release branch bumps it and
  `nix flake update nixpkgs-workstation` picks that up; check with
  `nix eval --raw .#nixosConfigurations.frame-automobile.pkgs.android-studio.version`.

## Bug bounty (the two admin workstations)

`modules/workstation/dev-security.nix` — imported by `frame-automata` and
`frame-automobile`, not `wonudesktop` — puts the binaries an agent shells out
to on PATH: recon (`subfinder`, `dnsx`, `httpx`, `katana`, `gau`, `ffuf`,
`arjun`, `nuclei`, `interactsh-client`), source review (`semgrep`, `codeql`,
`trufflehog`, `gitleaks`), Burp Suite (Community unless you hold a licence;
versioned here, below),
`jq`, `python3`, SecLists at `/run/current-system/sw/share/wordlists/seclists`,
ZAP and `claude-via`.

MCP registrations, ZAP's add-on and nuclei's templates are **not declared**:
each tool installs and updates its own copy under `~/.claude`, `~/.ZAP` or
`~/nuclei-templates`, and a store copy would be read-only to it.

**Burp Suite's version is this repo's**, not nixpkgs': `pkgs/burpsuite` pins
PortSwigger's current Stable release and runs it on Java 25, the version
PortSwigger bundles, because 26.05 stays on 2026.4.3 and Java 21. The Sunday
workflow moves the pin; mid-week, run `pkgs/burpsuite/update.sh`, commit
`pin.json` and rebuild. Burp's own updater is off, since the store is read-only,
and so is its "not been fully tested on this platform" notice, which objects to
any Java built by nixpkgs whatever its version. Nothing here says when
PortSwigger changes the Java it bundles; its release notes do, and the match is
`jdk25` in `pkgs/burpsuite/default.nix`.

### First run — none of this is declarative

1. **ZAP MCP.** ZAP → Marketplace → *MCP Integration* → Install; Options → MCP
   Integration → Enable, Generate a key. Then:
   ```
   claude mcp add --scope user --transport http zap https://localhost:8282 \
     --header "Authorization: <key>"
   ```
   *Secure Only* is on by default and rejects plain HTTP; if the handshake
   fails over https, untick it and use `http://`. Never expose 8282 beyond
   localhost — its CORS policy allows any origin. Not yet run against this
   ZAP.
2. **Burp MCP.** Burp → Extensions → BApp Store → *MCP Server*; enable it in
   its MCP tab (listens on `127.0.0.1:9876`). Register it the same way with
   `claude mcp add --scope user --transport http burp http://127.0.0.1:9876/mcp`
   (or SSE at the root URL, per the extension tab). This is the one that can
   send a single edited request; ZAP's tool set cannot.
3. **HackerOne.** Read-only, OAuth:
   ```
   claude mcp add-json hackerone --scope user '{"type":"http","url":"https://hackerone.com/-/v1/mcp","oauth":{"clientId":"d5HEIsfrQSO7rK_z7a0fXDBbKei7VxKj7df3GOQBQ5I","callbackPort":9384}}'
   ```
   then `/mcp` → hackerone → authenticate. Documented for organizations;
   whether a researcher account gets in is unverified.
4. **nuclei templates.** `nuclei -update-templates` once; nuclei keeps them in
   `~/nuclei-templates` and updates them itself, which is why no store copy is
   installed.

### Other models: `claude-via`

```
claude-via openrouter z-ai/glm-5.2
claude-via opencode-go kimi-k3
claude-via opencode claude-sonnet-5-5 --print "..."
```

Put each API key in `~/.config/claude-via/openrouter.token` or
`~/.config/claude-via/opencode.token` (`chmod 600`; the `*.token` gitignore rule
is for this repo, these live outside it). The wrapper pins the main model,
every alias and the subagent model to the one ID, so a session measures one
model, and blanks `ANTHROPIC_API_KEY` so a stray key never goes to a gateway.
OpenCode Go needs its own subscription; the Zen key alone does not grant it.

For Claude tiers per task no wrapper is needed: `claude --model opusplan`
(Opus while planning, Sonnet executing), or `model:` in a subagent's
frontmatter.

### Things that will bite

- Anthropic does not support Claude Code on non-Claude models; expect tool,
  thinking and context-window quirks. MCP tool search turns itself off on a
  non-Anthropic host.
- Several OpenCode free models retain prompts or train on them, and free chat
  models only work from OpenCode itself. Keep private-program data off them.
- Burp Community throttles Intruder and has no Collaborator; the MCP extension
  degrades accordingly.

## Local models (the two admin workstations)

[Magnitude](https://github.com/magnitudedev/magnitude) (`pkgs/magnitude`,
pinned; its self-updater is removed) runs open models and serves them over
OpenAI and Anthropic compatible APIs. `frame-automata` runs `magnitude serve` as
a user unit; the laptop uses that over the tailnet.

### First run — none of this is declarative

On the desktop:

1. Open <http://127.0.0.1:10100>, or use the CLI: `magnitude models recommend`,
   then `magnitude models pull <model id>`. Models land in `~/.magnitude/models`.
2. For the laptop: **Settings → Network → Network access** on, and copy the API
   key. Then `systemctl --user restart magnitude-serve`.

On the laptop, point the agent at `http://<desktop's tailnet IP>:10100`
(`tailscale ip -4` on the desktop). Use the IP: Magnitude rejects host names it
does not know, and headscale's MagicDNS names are not `.ts.net`. For OpenCode,
in `~/.config/opencode/opencode.json`:

```json
{
  "provider": {
    "magnitude": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Magnitude",
      "options": { "baseURL": "http://<ip>:10100/inference/v1", "apiKey": "<key>" },
      "models": { "<model id>": { "name": "<model id>" } }
    }
  }
}
```

### Things that will bite

- **Connections → Claude Code** rewrites `~/.claude/settings.json` so that
  *all* Claude Code traffic, hosted models included, goes through Magnitude. If
  `serve` is down, so is Claude Code, until you disconnect.
- A loaded model keeps its VRAM until it has been idle for an hour. Before a
  game: **Models → Stop**, or `systemctl --user stop magnitude-serve`.
- `magnitude` is this repo's pin. To update, see the top of
  `pkgs/magnitude/default.nix`.

## Containers (the two admin workstations)

`modules/workstation/dev-containers.nix` — imported by `frame-automata` and
`frame-automobile`, not `wonudesktop` — installs both engines, for different jobs:

| | Docker | Podman |
| --- | --- | --- |
| Runs as | root, through the `docker` group | you, no daemon |
| Use it for | a project's own compose files and scripts | an image you do not trust |
| Ports below 1024 | yes | no |
| Compose | `docker compose` | `podman compose` |

Being in the `docker` group is root without a password, for you and for
anything running as you, agents included. The two engines keep separate images
and containers. Both run and build arm64
(`docker buildx build --platform linux/arm64 .`) through qemu, slowly.

**Log out and back in after the first switch**, or `docker` answers
`permission denied` on the socket: group membership is read at login.

### Things that will bite

- **Published ports answer on 127.0.0.1 only.** Docker's rules bypass the NixOS
  firewall, so a bare `80:80` would otherwise be open to every network the
  laptop joins. To reach a container from a phone, write `0.0.0.0:80:80`.
  Podman's ports do go through the firewall, so they need it opened instead.
- **A container cannot reach a service on the host**, `host.docker.internal`
  included: the firewall drops it. Use `--network host`.
- **The Saturday prune deletes stopped containers**, unused networks, dangling
  images and build cache, in both engines. Volumes and tagged images stay.
- **`restart: unless-stopped` waits after a reboot** until the first `docker`
  command, because the daemon starts on demand.
- **An upgrade that moves Docker stops running containers.** Only those with a
  restart policy come back by themselves.

## Surfshark (the three workstations)

`modules/workstation/surfshark.nix` gives a workstation Surfshark as a
NetworkManager WireGuard profile to Kansas City. It is a **toggle**: off after
every boot, on when someone clicks **Surfshark** in Plasma's network applet.
From a terminal:

```sh
nmcli connection up Surfshark
nmcli connection down Surfshark
sudo wg show surfshark        # "latest handshake" is the proof the far end answered
```

No password prompt either way — every workstation user is in `networkmanager`.
Imported per host, and the host says where its key is: `surfshark.environmentFile`
has no default.

Not the official app: nixpkgs has no Surfshark package, and the server already
runs Surfshark's manual WireGuard for the download stack. Not `nmcli connection
import` of the dashboard's `.conf` either — that file routes IPv4 only, so on a
dual-stack network IPv6 keeps leaving by the Wi-Fi with the tunnel up. Run in a
VM against a v4-only WireGuard server, the stock config showed the web server
the client's real v6 address; this profile does not.

### What it does while it is on

- **IPv4 leaves through the tunnel**, by policy routing: the tunnel's default
  route sits in its own table, so the main table — and with it the LAN — is
  untouched. Printers, the NAS and `192.168.1.239` stay reachable.
- **IPv6 is refused, not tunnelled.** Surfshark carries none, so the profile
  installs an `unreachable ::/0` for as long as it is up. A v6 connect fails at
  once and the application falls back to v4; nothing waits out a timeout. The
  route goes away with the profile.
- **The tailnet keeps working.** NetworkManager's two rules land at priority
  30766–31766, behind Tailscale's 5210–5270, so tailnet peers and the server's
  advertised routes still go to `tailscale0`, and `tailscaled`'s own packets
  still leave by the physical NIC rather than riding inside Surfshark.
- **DNS depends on the tailnet.** While it is up, `tailscaled` owns
  `resolv.conf` exclusively, so names keep resolving through AdGuard at home —
  ad-blocking and the internal vhosts survive, and the lookups leave from the
  house, not from Kansas City. With the tailnet down, `resolv.conf` holds
  Surfshark's two resolvers and nothing else.
- **It stays on** across suspend and across a change of network. It does not
  stay on across a reboot, and there is no kill switch beyond that: this is a
  switch somebody flips, not a guarantee.

### First run — none of this is declarative

The repo carries everything except the private key. **One key pair per
machine**: two machines sharing a pair fight over one peer slot on Surfshark's
server, and separate pairs are what let a lost laptop be cut off by deleting
its key alone.

**The laptop and `wonudesktop`** keep the key in a root-only file. Do this
before the first rebuild that imports the module where that is possible; on a
fresh install (`wonudesktop`) it is not, so expect the unit red from first boot
until its first-boot step 6. The unit that writes the profile,
`NetworkManager-ensure-profiles`, fails for as long as the file is missing or
does not define the variable, and the applet then has no Surfshark entry. A
failed unit also makes `nixos-rebuild switch` exit non-zero: a manual switch
reads as a failed deploy, and on the laptop the weekly upgrade would fail and
push to ntfy. `wonudesktop`'s weekly upgrade uses `boot`, which starts nothing,
so there it is only a red unit.

```sh
sudo install -d -m 700 /etc/surfshark
key=$(nix shell nixpkgs#wireguard-tools -c wg genkey)
printf 'SURFSHARK_PRIVATE_KEY=%s\n' "$key" | sudo install -m 600 /dev/stdin /etc/surfshark/wireguard.env
printf '%s\n' "$key" | nix shell nixpkgs#wireguard-tools -c wg pubkey   # register THIS one
unset key
```

Register the printed public key at my.surfshark.com → VPN → Manual setup →
WireGuard → *I have a key pair*, named after the host. (Letting the dashboard
generate the pair works too: put the `PrivateKey` from the `.conf` it hands you
in the file instead.) The `.conf` it offers for Kansas City is also the
cross-check for the two constants at the top of `surfshark.nix`: its `Endpoint`
and `PublicKey` should match them.

Then rebuild, or if the module is already live:

```sh
sudo systemctl restart NetworkManager-ensure-profiles
```

**`frame-automata`** has an agenix identity, so its key is a secret like any
other, and the host is deliberately **not wired yet**: `age.secrets.*.file`
must exist at evaluation time, so the `.age` and the wiring are one commit,
authored there. The rule is already in `hosts/frame-automata/secrets/secrets.nix`.

```sh
wg genkey     # prints the private key
wg pubkey     # paste it, Enter, Ctrl-D — prints the public key to register
cd hosts/frame-automata/secrets
agenix -e surfshark-env.age      # one line: SURFSHARK_PRIVATE_KEY=<the private key>
```

(`wg` there needs `nix shell nixpkgs#wireguard-tools` until the module is in.)
Then, in `hosts/frame-automata/default.nix`:

```nix
imports = [ … ../../modules/workstation/surfshark.nix ];

age.secrets.surfshark-env.file = ./secrets/surfshark-env.age;
surfshark.environmentFile = config.age.secrets.surfshark-env.path;
```

### Checking it

```sh
nmcli connection up Surfshark
curl -4 https://ifconfig.co          # a Kansas City address, not yours
curl -6 -m 5 https://ifconfig.co     # fails at once: "Could not connect"
tailscale ping wheezertbts           # the tailnet is still there
```

### Things that will bite

- **Do not edit the profile in Plasma's connection editor.** It is rendered to
  `/run` on every boot and switch; editing it makes NetworkManager save a copy
  under `/etc` that shadows the declared one from then on. If that happens,
  delete the copy in `/etc/NetworkManager/system-connections/` and restart
  `NetworkManager-ensure-profiles`.
- **Another city** is the two constants at the top of `surfshark.nix`, changed
  together: each location has its own public key, and both come from the entry
  for that city in `https://api.surfshark.com/v4/server/clusters/generic`
  (`connectionName`, `pubKey`). The machine's own key pair does not change.
- **Discord's desktop app refuses some Surfshark servers**: a splash screen,
  then "Network Error", and `journalctl --user | grep Discord` shows
  `err-403-status-403`. Each city hostname is a pool that hands out a
  different server per connect, and the block is per server, so it comes and
  goes between connects. That is why this is Kansas City and not Dallas: on
  2026-11-19, 10 of 25 Dallas servers were blocked and 0 of 14 here. If it
  comes back, `nmcli connection down Surfshark && nmcli connection up Surfshark`
  rolls another server; if it sticks, move city.
- **A new key** is a new file and a restart of `NetworkManager-ensure-profiles`.
  On `frame-automata` it is a new `.age`, then a `nixos-rebuild switch` BEFORE
  that restart: agenix decrypts only at activation, so a restart alone renders
  the old key again. Delete the old key in the dashboard once the new one has
  handshaked.
- **A network that blocks UDP** blocks this. WireGuard has no TCP fallback, and
  the official app's OpenVPN-over-TCP mode is the thing this does not have.
