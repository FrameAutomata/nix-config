# The bug bounty scope service. Its template input is set in flake.nix, and the
# two tokens are encrypted to this host alone: see ./secrets/secrets.nix.
{ config, ... }:

{
  imports = [ ../../modules/workstation/bounty-scope.nix ];

  age.secrets = {
    bounty-hackerone-token.file = ./secrets/bounty-hackerone-token.age;
    bounty-claude-token.file = ./secrets/bounty-claude-token.age;
  };

  bountyScope = {
    user = "frame-automata";
    hackeroneTokenFile = config.age.secrets.bounty-hackerone-token.path;
    claudeTokenFile = config.age.secrets.bounty-claude-token.path;
  };
}
