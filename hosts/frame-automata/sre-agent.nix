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
    sre-anthropic-key.file = ./secrets/sre-anthropic-key.age;
    sre-github-app-key.file = ./secrets/sre-github-app-key.age;
    sre-traceway-token.file = ./secrets/sre-traceway-token.age;
  };

  tracewaySreAgent = {
    serverUrl = "https://traceway.${site.baseDomain}";
    project = "wheezertbts";
    githubRepo = "FrameAutomata/nix-config";
    githubAppId = "TODO";
    commitName = "TODO[bot]";
    commitEmail = "TODO";
    anthropicKeyFile = config.age.secrets.sre-anthropic-key.path;
    githubAppKeyFile = config.age.secrets.sre-github-app-key.path;
    tracewayTokenFile = config.age.secrets.sre-traceway-token.path;
  };

  homelabClient.notifyOnFailure = [
    "traceway-sre-agent"
    "traceway-sre-egress"
  ];
}
