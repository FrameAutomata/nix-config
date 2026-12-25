# The host key decrypts at activation; the admin key edits via `agenix -e`.
# If the host key ever rotates (OS reinstall), secrets must be rekeyed from
# the desktop (the admin key is the recovery path): agenix -r from this dir.
let
  keys = import ../../../keys.nix;
  # Same two keys this file has always named, so nothing here needs rekeying:
  # the desktop's host key is enrolled in keys.nix but deliberately not added
  # to these — it has no business decrypting restic or B2 credentials.
  all = [
    keys.admin
    keys.hosts.wheezertbts
  ];
in
{
  "duckdns-token.age".publicKeys = all;
  # Surfshark WireGuard config in `wg setconf` format (see wireguard-netns.nix)
  "surfshark-wg.age".publicKeys = all;
  # EnvironmentFile with ADMIN_TOKEN=... for Vaultwarden's /admin page
  "vaultwarden-admin.age".publicKeys = all;
  # restic repo password (shared by the local and B2 repos)
  "restic-password.age".publicKeys = all;
  # EnvironmentFile with AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY for the B2
  # application key (restic talks to B2 over its S3-compatible API)
  "b2-env.age".publicKeys = all;
  # oauth2-proxy EnvironmentFile for the job boards' GitHub sign-in
  # (modules/homelab/services/millhand.nix): OAUTH2_PROXY_CLIENT_ID,
  # OAUTH2_PROXY_CLIENT_SECRET, OAUTH2_PROXY_COOKIE_SECRET
  "millhand-oauth2.age".publicKeys = all;
  # Traceway (modules/homelab/services/traceway.nix; README "Traceway and its
  # SRE agent" has each file's exact contents). The server's EnvironmentFile:
  # JWT_SECRET, MONITORING_TRACEWAY_URL
  "traceway-env.age".publicKeys = all;
  # The first users and projects, read once by an empty database
  "traceway-bootstrap.age".publicKeys = all;
  # One `Authorization: Bearer ...` line for the failure hook
  "traceway-notify.age".publicKeys = all;
  # EnvironmentFile with OTEL_EXPORTER_OTLP_HEADERS for the job boards
  "traceway-millhand.age".publicKeys = all;
  # One EnvironmentFile per SRE agent instance: GH_TOKEN, TRACEWAY_TOKEN and
  # that tool's model credential
  "traceway-sre-claude.age".publicKeys = all;
  "traceway-sre-opencode.age".publicKeys = all;
}
