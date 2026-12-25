# The Traceway CLI, read-only edition: what the SRE agent polls and
# investigates with. Same source and version as the server on purpose. Upstream
# builds the edition that can change things from the same code with `-tags
# write`; nothing here needs it, and leaving it out keeps it off the server.
{
  lib,
  buildGo127Module,
  versionCheckHook,
  traceway,
}:

buildGo127Module {
  pname = "traceway-cli";
  inherit (traceway) version src;

  modRoot = "cli";
  vendorHash = "sha256-aFZlHLvqWx5XUQpQUDCl8+T5SJzZFOtB4jCtVBsTjbs=";

  env.CGO_ENABLED = 0;
  subPackages = [ "cmd/traceway" ];
  # The agent refuses a CLI older than 2.0.11 but lets an unstamped "dev" pass.
  ldflags = [
    "-s"
    "-w"
    "-X main.version=${traceway.version}"
  ];

  # The investigation skill of the same release; the SRE agent hands it to the
  # coding tool. From here, so its closure does not hold the whole source tree.
  postInstall = ''
    mkdir -p $out/share/traceway
    cp -r ../skills/traceway $out/share/traceway/skill
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  meta = {
    description = "Read-only command line client for Traceway";
    homepage = "https://docs.tracewayapp.com/learn/cli-auth";
    license = lib.licenses.mit;
    mainProgram = "traceway";
    platforms = lib.platforms.linux;
  };
}
