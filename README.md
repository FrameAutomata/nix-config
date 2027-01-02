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
  host key rotates — except for its two `bounty-*` secrets, which only its host
  key opens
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
  `traceway-sre-agent.nix`, on the desktop only, investigates the server's
  failures and opens draft pull requests here — see
  [Traceway SRE agent](#traceway-sre-agent-frame-automata--wheezertbts).
  `bounty-scope.nix`, on the desktop only too, keeps bug bounty rules where no
  agent can edit them — see
  [Bug bounty scope service](#bug-bounty-scope-service-frame-automata)
- `modules/homelab-client/` — the *using* side: tailnet, ntfy alerts, mounts
- `modules/notify.nix` — ntfy failure alerts, shared by server and clients
- `tests/` — VM tests, run by hand (`nix build -L .#checks.x86_64-linux.telemetry-vm`)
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
`millhand-key … --remove`), and packets and form filling wait until it is on
again. The board's GitHub token is unchanged by all of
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

The Nix daemon's and tailscaled's sockets, which would be a way around that, are
closed to a board as well.

By default each board is capped at 2 GB of memory and 512 tasks
(`homelab.services.millhand.boardMemoryMax` / `boardTasksMax`), so one board's
runaway résumé render cannot squeeze the rest of the server. Boards get no swap,
so past the memory cap the OOM killer acts inside that board, rather than the
board filling the server's swap, and systemd restarts it; if its journal shows
that during ordinary renders, raise the option.

### A few applications ready each day

For a board with owner mode on, Millhand can get its best few roles ready to
apply to by hand once a day and send that person one Discord message: a count and
a link to their board, never a company or a role.

```sh
sudo millhand-packets <handle> on 12     # any time after 12:00; asks for the webhook
sudo millhand-packets <handle> now       # build and send once, to try it
sudo millhand-packets <handle> off
```

Pick an hour after their cloud daily has usually finished. The webhook is made in
Discord (a channel only they can read: Edit Channel → Integrations → Webhooks).
Each new application spends the board's provider key; one already prepared costs
nothing. Turning it on also lets the hourly refresh send that board's card moves
to their copy, so nobody has to press Push; each time some are waiting costs about
2 of that account's Actions minutes. `millhand-list` shows the hour as PACKETS. A
failed build pushes to ntfy without saying what it was building; the names stay in
the board's checkout (`career-ops/output/packets.log`).

To read that log from another computer without the admin's login, give the board a key
that can do nothing else. On that computer, then on the server:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/millhand-log
sudo millhand-log <handle> on "<the line in ~/.ssh/millhand-log.pub>"
```

From then on `ssh -i ~/.ssh/millhand-log millhand-log@<server>` prints when the
last build was, how it went and that log, whatever else it is asked for: the account has
no shell, and the log is read under the board's own identity. It names employers and roles, so give
the key only to somebody (or an AI agent) that person is happy to show them to. A board
has one key, and a new one replaces it. `sudo millhand-log <handle> off` ends it, as
does `millhand-detach`; `millhand-list` shows it as LOG.

### Filling in application forms

Millhand can fill in an employer's own application form for a person to look over on
their board, and send it once they approve it. The browser that does so is a service of
its own (`millhand-forms@`, `modules/homelab/services/millhand-forms.nix`): a user with
no keys, that can open no file of this machine's and connect to no address on it or the
home network. It does share the network stack, so a page that broke out of the browser
could still read which addresses the server is talking to. Per board, off until you turn
it on:

1. Their settings have to be on the board: who they never want to apply to, and how
   careful to be. In their own copy's `config/search.yml`:
   ```yaml
   filter:
     never_apply: [Initech]     # [] for nobody; without the line no form is filled in
   applications:
     hidden_check: send         # most of these forms check for bots out of sight
     prepare: true              # fill in the best ones every day; needs millhand-packets
   ```
   Send that one file (it replaces the searches saved on the board too), then remove it:
   ```sh
   tar -czf seed.tgz config/search.yml
   scp seed.tgz <admin>@<server>:
   ssh -t <admin>@<server> 'sudo millhand-seed <handle> --replace < seed.tgz && rm -f seed.tgz'
   rm seed.tgz
   ```
2. **Send from one place only.** What was sent is on record only in the checkout that
   sent it. In every other copy of theirs run `python -m pipeline.apply_form stop`, and
   mark what those have already sent as Applied on this board. (A Push from another copy
   reaches this board only with the next daily run on GitHub.)
3. `sudo millhand-forms <handle> on` (owner mode has to be on), then
   `sudo millhand-check <handle>`, which asks the service itself.

`sudo millhand-forms <handle> off` turns it off, and `millhand-list` shows it as FORMS.
While owner mode is off, nobody could approve a form, so none is filled in.
The person has a switch of their own on the board, **⏸ Stop applications**.

Do not rebuild, or turn this on or off, while an application is being sent, which can take
a quarter of an hour when it waits for a code the employer emailed the person. A restarted
board can no longer say whether it arrived, so it calls it unconfirmed and leaves the
person to check; one that was still waiting for its code wasn't sent, and is theirs to do
by hand. After restoring an older backup, throw the Stop switch first and compare
the board with the confirmation emails, since the record of what was sent is older too.

If a form filler dies, `systemctl --failed` lists it and
`journalctl -u 'millhand-forms@*'` says why, without an answer in it. Its test is a VM
with a made-up employer, and another has a board beside it:
`nix build .#checks.x86_64-linux.form-filler-vm .#checks.x86_64-linux.millhand-board-vm -L`.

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
2. If form filling was on, have them press Push on the board: until then, what it
   sent is marked Applied nowhere else.
3. `sudo millhand-detach <handle>`: stops the board, unlinks the login, and
   deletes its registry file (token, internal password, provider keys), its
   export record and its log key.
4. Revoke the board's token on GitHub; detach only forgets it here.
5. Delete the board's data (checkout, tracker, reports, the seeded CV, the record
   of what was sent); the second path is systemd's symlink to the first:
   ```sh
   sudo rm -rf /var/lib/private/millhand/<handle> /var/lib/millhand/<handle>
   ```
6. The restic backups still hold `/var/lib/private/millhand/<handle>` and
   `/var/lib/millhand-boards/<handle>.env` (login, copy, token, provider keys, Discord webhook)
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

## Traceway (`wheezertbts`)

`https://traceway.<baseDomain>` (tailnet/LAN only) shows the server's metrics
and part of its journal, kept for 14 days. `homelab.services.otel-collector`
collects them and `homelab.services.traceway` stores them, both on the server:
nothing is sent to Traceway Cloud.

**Why so little of the journal is there.** An AI agent will read this data and
open pull requests on this public repo, so private data is dropped before it is
stored. Only the units in `journalUnits` (`otel-collector.nix`) are read, plus
systemd's own warnings and kernel errors, and addresses, emails, tokens, names
and home paths are then replaced in what is left. The second step is pattern
matching and will miss things. Before adding a unit, read its log:
`journalctl -u <unit>`.

### One-time setup

1. The three secrets. Run this in the repo on `frame-automata`; it asks for the
   login's email and password, and prints neither the token nor the key. Keep
   the outer brackets: they make it safe to paste in one go:
   ```sh
   (
   cd hosts/wheezertbts/secrets
   hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }
   TOKEN=$(hex 16)
   printf 'Login email: '; read -r EMAIL
   HASH=$(mkpasswd -m bcrypt -R 12)
   printf 'JWT_SECRET=%s\n' "$(hex 32)" | agenix -e traceway-env.age
   printf 'TRACEWAY_TOKEN=%s\n' "$TOKEN" | agenix -e otel-collector-env.age
   agenix -e traceway-bootstrap.age <<EOF
   organization: { name: Home, timezone: America/Chicago }
   users:
     - { email: '$EMAIL', role: owner, passwordHash: '$HASH' }
   projects:
     - { name: wheezertbts, framework: opentelemetry, token: $TOKEN }
   EOF
   )
   ```
2. Commit the three files, then `sudo nixos-rebuild test --flake .#wheezertbts`
   on the server, the checks below, and `switch`.

`traceway-bootstrap.age` is read only while the database is empty. Changing the
password or the token later is done in Traceway; a new token then also goes into
`otel-collector-env.age`.

### Checking it

```sh
systemctl status traceway opentelemetry-collector
journalctl -u opentelemetry-collector -b     # "401" here means the two tokens differ
curl -m 5 http://100.64.0.1:8790/health      # from another machine: must fail
```

In Traceway, Metrics has `system.memory.usage`, and Logs has a `duckdns` line
within a few minutes. To see the redaction work on the real server, plant a fake
kernel error; it must show up as `canary <email> <ip> token=<redacted>`:

```sh
echo '<3>canary someone@example.org 203.0.113.9 token=abc123' | sudo tee /dev/kmsg
```

### Alerts

| Problem | Noticed by | Goes to |
|---|---|---|
| A unit in `ntfy.notifyOnFailure` failed | `homelab-notify@`, as before, with its last log lines (left out for `ntfy.privateUnits`: Millhand's and its sign-in's) | ntfy `homelab` |
| The same, for the SRE agent | a Traceway Issue, one per unit | ntfy `homelab-sre` |
| Any other service, or a disk's mount, failed | Traceway, within about two minutes | ntfy `homelab` |
| A disk is over 80% (`/boot`: 75%) | Traceway | ntfy `homelab` |
| No metrics for 30 minutes | Traceway | ntfy `homelab` |
| The server, its internet or the power is down | a monitor on Traceway Cloud | email |

Phones only need `homelab`: everything on `homelab-sre` was already pushed there.
An Issue alerts once, and again only after you archive it or it has been quiet
for 14 days; the push repeats on every failure. The other alerts repeat daily
while the problem lasts and say "Over:" when it ends (an hour later for a unit
that systemd has unloaded meanwhile). "No metrics" repeats every 6 hours and
never says it is over.

**What none of this notices: a job that never starts.** A backup whose timer is
broken does not fail, so nothing fires.

The rules are declared in `traceway-alerts.nix` but live in Traceway's database.
After changing that file, switch and then run this on the server. It asks for
your Traceway login, and running it again is harmless:

```sh
traceway-alerts --test      # --test also sends a message through each channel
```

A rule you remove from the file stays in Traceway until you delete it there; the
command names it.

To test the whole path, start the unit that exists to fail. Expect one push on
each topic, and an Issue named "alert-test.service failed":

```sh
sudo systemctl start alert-test; sudo systemctl reset-failed alert-test
```

**The monitor for the server itself** has to live outside the house. On
https://cloud.tracewayapp.com, in a project of its own:

1. Alerts → Channels → New Channel: type Email, your address. Send a test.
2. Monitors → New Monitor: HTTP, `GET https://wheezertbts.duckdns.org/health`,
   every minute, 3 failures before down.
3. Alerts → Rules → New Rule: type Monitor Down, that channel.
4. Prove it: change the monitor's path to `/does-not-exist`, wait for the email,
   and change it back.

It only requests a page that is public anyway. No logs or metrics go there.

### Things that will bite

- Traceway stops during the nightly backup (04:15). The collector queues on disk
  (up to 128 MiB) and catches up, so the gap fills in afterwards.
- After changing `otel-collector.nix`, run
  `nix build -L .#checks.x86_64-linux.telemetry-vm`. It boots a VM, plants
  private data in the log and fails if any of it is stored. After changing that
  or `traceway-alerts.nix`, run `alerts-vm` the same way. CI runs neither.
- Restores bring back accounts, alert rules and channels, not the telemetry.
- A wrong setting in the collector fails the build, not the service: its config
  is validated when it is built.

## Traceway SRE agent (`frame-automata` → `wheezertbts`)

When a watched unit on the server fails, Traceway opens an Issue (see
[Alerts](#alerts)). The [Traceway AI SRE Agent](https://github.com/tracewayapp/traceway-ai-sre-agent)
picks that up on the desktop, has Claude Code investigate it in a checkout of this
repo, and opens a **draft pull request** with a fix, or an issue with what it found.
It never deploys: a person reviews, merges and switches.

The module is `modules/workstation/traceway-sre-agent.nix`; which repo, project and
account is in `hosts/frame-automata/sre-agent.nix`.

### What it can and cannot do

Claude reads log lines, and some of those can be written by strangers. So its
own rules are not relied on, and it runs in a sandbox where there is nothing to
take:

| | Claude | the agent around it |
|---|---|---|
| GitHub | no access | one-hour tokens for this repo: branches, issues, pull requests |
| `main`, workflows, settings | no access | refused by GitHub (ruleset, App permissions) |
| Your Claude login | never sees it; a relay outside adds it | no access |
| Traceway | read-only, through the same relay | read-only token |
| This machine's files, secrets, Docker, Nix daemon | not visible | not readable |
| Network | Anthropic's two message endpoints and Traceway's API | open |
| Usage | your Claude plan; stops at $5 a run by its own estimate, one run per alert | |

Claude can run two commands of ours besides reading and searching:
`sre-fmt-check` (what `nix fmt` would change) and `sre-dry-build` (evaluates
`checks.x86_64-linux.host-wheezertbts` offline, builds nothing). A fix is
therefore checked for mistakes in Nix, **not** for whether it works.

What it publishes is public the moment it is pushed, draft or not. Private data is
removed when the server collects its logs ([Traceway](#traceway-wheezertbts)), and
the agent redacts the text of pull requests and issues again. The changed files
themselves are not redacted.

### One-time setup

Do these in order. Nothing here is a value to paste into a chat or a commit,
except the App's ID and name.

1. **Claude login.** It runs on your Claude subscription. First
   [turn off](https://claude.ai/settings/data-privacy-controls) the use of your data for
   training, since the agent sends log lines.
   Then, in a terminal of its own and not inside a Claude Code session, which would
   record the token:

   ```sh
   claude setup-token
   ```

   Copy the token as one line. It works for a year.
2. **Traceway token.** In Traceway: Account → Personal Access Tokens → New, access
   **Read only**, no expiration. It starts with `twp_`.
3. **GitHub App.** [This link](https://github.com/settings/apps/new?name=wheezertbts-sre&url=https%3A%2F%2Fgithub.com%2FFrameAutomata%2Fnix-config&public=false&webhook_active=false&contents=write&issues=write&pull_requests=write)
   fills in the form: Contents, Issues and Pull requests read and write, nothing
   else, no webhook. Create it, note the **Client ID**, press *Generate a private
   key* (it downloads a `.pem`), then *Install App* → *Only select repositories* →
   `nix-config`.
4. **Encrypt the three**, on the desktop. Each file holds only the value:

   ```sh
   cd ~/nix-config/hosts/frame-automata/secrets
   agenix -e sre-claude-token.age
   agenix -e sre-traceway-token.age
   EDITOR='cp /dev/stdin' agenix -e sre-github-app-key.age < ~/Downloads/<app>.*.private-key.pem
   rm ~/Downloads/<app>.*.private-key.pem
   ```
5. **Name the App** in `hosts/frame-automata/sre-agent.nix`: `githubAppId` is the
   Client ID, `commitName` is `<app>[bot]`, and the number in `commitEmail` comes from
   `gh api '/users/<app>[bot]' --jq .id`.
6. Close `main` ([below](#protecting-main)), then switch and run the checks.

### Checking it

```sh
sudo sre-agent check
```

goes through every program, login and setting and ends with "0 failed". It asks
Claude for one word. It says it did not check push
access: GitHub does not tell an App.

```sh
echo 'Which systemd units failed on the server in the last 7 days, and is anything in this repo the cause?' > /tmp/task.md
sudo sre-agent task /tmp/task.md
```

is a full run that publishes nothing. It prints the answer and `cost_usd` (what the run
would have cost with an API key; on a subscription it uses up plan limits), and names
the folder with everything Claude did.

Do both before setting `tracewaySreAgent.autoStart = true;` on a new setup. To test
the whole path, archive the "alert-test.service failed" Issue in Traceway (an Issue
alerts once), then on the server:

```sh
sudo systemctl start alert-test; sudo systemctl reset-failed alert-test
```

An issue here should follow about three minutes later, saying that nothing is broken.
Close it as "not planned".

### Running it

- `journalctl -fu traceway-sre-agent` follows it.
- `sudo sre-agent trigger <hash>` works on one Issue now; the hash is in the
  Issue's URL. Stop the service first: the two share their records.
- **It does the same problem once.** Close its issue as "not planned" and it stays
  quiet about it.
- **To stop it at once:** `sudo systemctl stop traceway-sre-agent`. To cut it off from
  GitHub from anywhere, suspend the App in GitHub → Settings → Applications.
- After changing one of the three secrets, switch and then
  `sudo systemctl restart traceway-sre-egress traceway-sre-agent`.
- It looks back 60 minutes, so an alert raised while the desktop was off for longer
  is not picked up. Use `trigger` for those.

### Protecting `main`

A merge to `main` deploys to the workstations every Monday, so nothing but its
owner may write there. The weekly update workflow does too, and gets its own key.
In this order, or its next run fails:

1. **A deploy key**, kept as a secret that only runs on `main` can read:

   ```sh
   cd "$(mktemp -d)" && ssh-keygen -q -t ed25519 -N "" -C "update-workstations" -f key
   R=FrameAutomata/nix-config
   gh repo deploy-key add key.pub -R $R --allow-write --title update-workstations
   echo '{"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
     | gh api -X PUT repos/$R/environments/main --input -
   gh api -X POST repos/$R/environments/main/deployment-branch-policies -f name=main
   gh secret set MAIN_DEPLOY_KEY -R $R --env main < key
   rm key key.pub
   ```
2. **Prove it**: merge the workflow change, then
   `gh workflow run update-workstations.yml`. At least one job must have pushed; a week
   with no updates proves nothing. A job that stops at its own gate, such as OpenCode
   not being in the cache yet, says nothing about the key.
3. **Close the branch** to everyone but you and that key:

   ```sh
   gh api -X POST repos/FrameAutomata/nix-config/rulesets --input - <<'EOF'
   { "name": "main", "target": "branch", "enforcement": "active",
     "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
     "rules": [ { "type": "update", "parameters": { "update_allows_fetch_and_merge": false } },
                { "type": "deletion" }, { "type": "non_fast_forward" } ],
     "bypass_actors": [
       { "actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always" },
       { "actor_id": null, "actor_type": "DeployKey", "bypass_mode": "always" } ] }
   EOF
   ```

From then on, `gh pr merge` needs `--admin`, and the website asks you to confirm that
you bypass the rule. To undo it: GitHub → Settings → Rules.

### Things that will bite

- **"refusing to run git"** in the journal means Claude left a repository of its own
  inside its working copy. That is how a hijacked run would try to get out, so the
  job stops there. Read the log in `/var/lib/traceway-sre/logs` before running it again.
- **"dry build failed: could not fetch an input"**: `flake.lock` on `main` is newer than
  the desktop's last upgrade. It fixes itself on Monday.
- It shares your plan's usage limits. With those used up a run fails and is not tried
  again: use `trigger` later. The Claude token also ends after a year; make a new one
  and encrypt it again. If someone may have it, remove it in claude.ai → Settings →
  Claude Code, or log out of all sessions there, which ends every token.
- The desktop has to be on. Nothing is lost while it is off, since every failure
  still reaches ntfy directly.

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

What a deploy does and does not do. `tv-seat` is `restartIfChanged = false`
and nothing asks for a login prompt on tty1, so a switch never kills a viewing
session: new clients arrive at the next `sudo systemctl restart tv-seat` (when
nobody is watching) or reboot. Deploy **over ssh, never from tty1** —
activation starts `tv-seat` if it is not running, which ends a login there; the
console is on tty2. `graphical.target` becomes the default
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

With the TV off, `tv-seat` runs with nothing in it: Jellyfin and the cast
target start within a few seconds of the TV coming on. `sway` aborts if a window
opens while no screen is connected, so they wait for one. To see whether the
server sees the TV: `cat /sys/class/drm/card*-HDMI-A-1/status`.

After a deploy: `systemctl status tv-seat` (if inactive, `sudo systemctl start
tv-seat` — `graphical.target` only becomes the default at boot);
`journalctl -u tv-seat -b`, where `Error on line N` quotes a bad sway config
line, `Cannot enable HDR on output ...` names which half refused (the renderer
or the output), and "could not load the Qt platform plugin" means Jellyfin
Desktop's Wayland QPA did not come up (swap `QT_QPA_PLATFORM` for `--platform
xcb` on its line in `startClients` in `tv.nix`); `loginctl list-sessions` shows `tv` on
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
that recoverable. The two `bounty-*` files are not encrypted to it: delete them
first and create them again as in
[Bug bounty scope service](#bug-bounty-scope-service-frame-automata).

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

## Bug bounty scope service (`frame-automata`)

`modules/workstation/bounty-scope.nix` turns a HackerOne program into rules that
Claude Code cannot step around: which hosts and paths may be tested, how fast, and
with which methods. The tools and guards come from the
[bug bounty template](https://github.com/FrameAutomata/bug-bounty-template). Here they
get tokens the agent never sees, and hooks it cannot edit.

| | the agent, as you | the service | you, with your password |
|---|---|---|---|
| HackerOne's token, Claude's token | not readable | one unit each, which sees nothing else | in agenix |
| The rules, `/var/lib/bounty-scope` | readable | writes them | |
| Your decisions, `/var/lib/bounty-decisions` | readable | readable | `program-rules` writes them |
| The hooks, `/etc/claude-code` | readable | | this repo |

What a program writes is read by a Claude with no tools and no network but a relay to
Anthropic. It can only point at lines; the rules are made from those lines without it.

In use:

- `sync-program <handle>` fetches a program. Claude Code runs it by itself when a session
  starts in an imported folder. The agent may run it too.
- `sudo /run/current-system/sw/bin/program-rules import <handle> <folder>` binds a hunting
  folder to a program, and `… approve <handle>` answers what waits. Always the full path:
  something in your shell's PATH could stand in front of it. It asks for your password
  every time.
- `sudo /run/current-system/sw/bin/program-rules reader <handle> off` keeps a program's text
  away from Claude. For a program that does not want its data in an AI, run it **before
  the first sync**, which would send the text. A "never" to AI tools, or a ban in the
  policy, does the same for all later texts, until you say yes to one of the two.
- `program-rules show` and `check-scope <url> <bug type> <method>` only read.

In a folder that was never imported, the hooks do nothing. `bountyScope.requireImport`
changes that for folders that hold the template's guards.

### One-time setup

1. **HackerOne token.** hackerone.com → Settings → API Token → Generate API token. It
   works together with your HackerOne username. Each new token ends the one before.
2. **Claude token.** In a terminal of its own, not inside a Claude Code session, which
   would record it: `claude setup-token`. Not the SRE agent's: revoking one should not
   stop the other. It works for a year. The texts of private programs go to Claude with
   it, unless you turn that off for one, so your account should not allow training on them.
3. **Encrypt both** in that same terminal, and commit the two files. Each `read` waits
   for a paste and shows nothing:

   ```sh
   cd ~/nix-config/hosts/frame-automata/secrets
   read -rs T && printf '%s\n' "$T" | agenix -e bounty-hackerone-token.age; unset T   # username:token
   read -rs T && printf '%s\n' "$T" | agenix -e bounty-claude-token.age; unset T
   ```
4. **Switch, then reboot.** Until then your sessions keep the old groups: no access to
   the rules, and still to docker.

To change a token, delete its file first: only this host's key opens the old one.

### Checking it

```sh
sync-program <handle>        # ends with "ok" and counts
journalctl -u 'bounty-scope*' --since -10min
```

In an imported folder, ask Claude Code to `curl` a host that is out of scope: the hook
has to refuse, and in any other folder it has to stay silent.
`nix build .#checks.x86_64-linux.bounty-scope-vm` tries all of it against stand-ins.

### Things that will bite

- **"testing is stopped"** names its reason. Data older than 24 hours, a failed fetch or
  a text that nobody has read yet all stop testing until the next good `sync-program`.
- **`fetch-failed: program: status 401`**: HackerOne refuses the username or the token.
- **`reader-failed`** names its reason. With 401 the Claude token is old or wrong, and
  with 429 the plan's limit is used up.
- **`reader-off`**: you, or a ban on AI tools, keep the program's text from Claude. A sync
  does not help; `sudo … program-rules reader <handle> on` does, and then a sync.
- **A folder that is copied or moved** is blocked. Work in the imported one, or import
  the new one.
- **The guards are the version in `flake.lock`.** After a fix in the template:
  `nix flake update bug-bounty-template`, run the check above, switch.
- **`sudo program-rules` is only as good as your shell.** The agent runs as you and could
  put a fake `sudo` in your shell's files. This stops mistakes and most tricks, not
  somebody who is after your password.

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
| Runs as | root: `sudo docker` on the desktop, the `docker` group on the laptop | you, no daemon |
| Use it for | a project's own compose files and scripts | an image you do not trust |
| Ports below 1024 | yes | no |
| Compose | `docker compose` | `podman compose` |

Being in the `docker` group is root without a password, for you and for
anything running as you, agents included. That is why the desktop's user is not
in it: it would be the way around the
[bug bounty scope service](#bug-bounty-scope-service-frame-automata). A script
that calls `docker` itself needs `sudo` there. The two engines keep separate images
and containers. Both run and build arm64
(`docker buildx build --platform linux/arm64 .`) through qemu, slowly.

**On the laptop, log out and back in after the first switch**, or `docker`
answers `permission denied` on the socket: group membership is read at login.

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
