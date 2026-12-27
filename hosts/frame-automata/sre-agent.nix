# The Traceway SRE agent for the server, wheezertbts. It runs here because the
# server's 16 GB are the household's, and so that it can still look into a
# server that is struggling.
{ config, ... }:

let
  site = import ../../site.nix;
in
{
  imports = [ ../../modules/workstation/traceway-sre-agent.nix ];

  age.secrets = {
    sre-claude-token.file = ./secrets/sre-claude-token.age;
    sre-github-app-key.file = ./secrets/sre-github-app-key.age;
    sre-traceway-token.file = ./secrets/sre-traceway-token.age;
  };

  tracewaySreAgent = {
    autoStart = true;
    serverUrl = "https://traceway.${site.baseDomain}";
    project = "wheezertbts";
    githubRepo = "FrameAutomata/nix-config";
    githubAppId = "Iv23liW1lWcFgGOKFdVb";
    commitName = "wheezertbts-sre[bot]";
    commitEmail = "374401360+wheezertbts-sre[bot]@users.noreply.github.com";
    claudeTokenFile = config.age.secrets.sre-claude-token.path;
    githubAppKeyFile = config.age.secrets.sre-github-app-key.path;
    tracewayTokenFile = config.age.secrets.sre-traceway-token.path;
  };

  homelabClient.notifyOnFailure = [
    "traceway-sre-agent"
    "traceway-sre-egress"
  ];
}
