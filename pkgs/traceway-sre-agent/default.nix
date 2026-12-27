# The Traceway AI SRE Agent (github.com/tracewayapp/traceway-ai-sre-agent):
# turns Traceway alerts into draft pull requests, with Claude Code doing the
# investigation. modules/workstation/traceway-sre-agent.nix is the service.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  cacert,
  git,
}:

rustPlatform.buildRustPackage rec {
  pname = "traceway-sre-agent";
  version = "0.0.7";

  src = fetchFromGitHub {
    owner = "tracewayapp";
    repo = "traceway-ai-sre-agent";
    tag = "v${version}";
    hash = "sha256-OhhnJwdRvG2gCozq53Msztv75gFKSkq8sG621Kfwras=";
  };

  cargoHash = "sha256-HxeQwZjqblTQoXy53nrUIYpxHRaImtZTpdsecX3FtF4=";

  patches = [
    # GitHub reports no viewerPermission for a GitHub App, and `--check` then
    # failed on the null. Drop once a release has it.
    ./github-app-permission.patch
  ];

  # Only the unit tests. The end-to-end ones depend on timing and on today's
  # date (one began failing on 2026-12-26, a month after the dates in it), and a
  # desktop rebuilds this at every nixpkgs bump. checks.sre-agent-vm covers them.
  cargoTestFlags = [ "--bins" ];
  nativeCheckInputs = [
    cacert
    git
  ];

  meta = {
    description = "Opens fix pull requests for Traceway alerts";
    homepage = "https://github.com/tracewayapp/traceway-ai-sre-agent";
    license = lib.licenses.mit;
    mainProgram = "traceway-sre-agent";
    platforms = lib.platforms.linux;
  };
}
