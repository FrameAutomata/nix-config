# Traceway's AI SRE agent (tracewayapp/traceway-ai-sre-agent): polls Traceway
# for new errors, runs a coding tool in a git worktree and opens a PR or an
# issue. Bare on purpose: git, gh, the Traceway CLI and the coding tool come
# from the unit's PATH, where modules/homelab/services/traceway-sre-agent.nix
# puts its own wrappers around two of them.
#
# To bump: nix-update --flake traceway-sre-agent
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  cacert,
  gitMinimal,
  versionCheckHook,
}:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "traceway-sre-agent";
  version = "0.0.7";

  src = fetchFromGitHub {
    owner = "tracewayapp";
    repo = "traceway-ai-sre-agent";
    tag = "v${finalAttrs.version}";
    hash = "sha256-OhhnJwdRvG2gCozq53Msztv75gFKSkq8sG621Kfwras=";
  };

  cargoHash = "sha256-HxeQwZjqblTQoXy53nrUIYpxHRaImtZTpdsecX3FtF4=";

  # Upstream's only workflow builds releases and never runs the tests.
  nativeCheckInputs = [ gitMinimal ];
  preCheck = ''
    export HOME=$(mktemp -d) SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  meta = {
    description = "Agent that investigates Traceway errors and opens pull requests";
    homepage = "https://github.com/tracewayapp/traceway-ai-sre-agent";
    license = lib.licenses.mit;
    mainProgram = "traceway-sre-agent";
    platforms = lib.platforms.linux;
  };
})
