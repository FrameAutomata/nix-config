# agenix rules for the desktop's own secrets. Separate from the server's set on
# purpose: each host decrypts only what it needs, and keeping them in different
# directories means enrolling this host required no rekey of the server's five.
#
# The host key decrypts at activation; the admin key edits. Run the CLI from
# this directory — it resolves rules relative to cwd:
#   cd hosts/frame-automata/secrets && agenix -e samba-client.age
#
# The two bounty-* files are the exception, so rekeying takes the host key:
#   sudo agenix -r -i /etc/ssh/ssh_host_ed25519_key && sudo chown $USER *.age
let
  keys = import ../../../keys.nix;
  all = [
    keys.admin
    keys.hosts.frame-automata
  ];
in
{
  # mount.cifs credentials for the homelab Samba shares — exactly two lines,
  # `username=` and `password=`, matching what smbpasswd was set to on the
  # server. Consumed by homelabClient.mounts.credentialsFile.
  "samba-client.age".publicKeys = all;
  # EnvironmentFile with SURFSHARK_PRIVATE_KEY=... — THIS host's WireGuard key
  # for modules/workstation/surfshark.nix, not the server's and not the
  # laptop's: one key pair per machine. Keep it to that one variable.
  "surfshark-env.age".publicKeys = all;
  # The three credentials of modules/workstation/traceway-sre-agent.nix, each
  # file holding nothing but the value: the token `claude setup-token`
  # prints, the GitHub App's private key as downloaded (PEM), and a read-only
  # Traceway token (twp_...).
  "sre-claude-token.age".publicKeys = all;
  "sre-github-app-key.age".publicKeys = all;
  "sre-traceway-token.age".publicKeys = all;
  # The two tokens of modules/workstation/bounty-scope.nix, each file holding
  # nothing but the value: a HackerOne API token as `identifier:token`, and
  # what `claude setup-token` prints. To the host key only: the admin key lies
  # in the home folder of the user whom these are kept from. That user can
  # write new ones, and not read them back.
  "bounty-hackerone-token.age".publicKeys = [ keys.hosts.frame-automata ];
  "bounty-claude-token.age".publicKeys = [ keys.hosts.frame-automata ];
}
