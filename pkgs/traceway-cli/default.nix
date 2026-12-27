# `traceway`, the read-only Traceway command line client, and the investigation
# skill written for it (share/traceway/skills/traceway). The SRE agent uses both.
#
# A different edition, `traceway-write`, is the same source built with
# `-tags write`. It is left out: nothing here changes Traceway from the outside
# except traceway-alerts, which a person runs with their own login.
{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule rec {
  pname = "traceway-cli";
  version = "2.2.1";

  src = fetchFromGitHub {
    owner = "tracewayapp";
    repo = "traceway";
    tag = "cli/v${version}";
    hash = "sha256-R7rHRJjTg9OCSSpi7UxSYJMMm3psChL2niMrUgFAXeQ=";
  };

  modRoot = "cli";
  vendorHash = "sha256-aFZlHLvqWx5XUQpQUDCl8+T5SJzZFOtB4jCtVBsTjbs=";

  subPackages = [ "cmd/traceway" ];
  env.CGO_ENABLED = 0;
  ldflags = [
    "-s"
    "-w"
    "-X main.version=${version}"
  ];

  postInstall = ''
    mkdir -p $out/share/traceway/skills
    cp -r ../skills/traceway $out/share/traceway/skills/traceway
  '';

  meta = {
    description = "Read-only command line client for Traceway";
    homepage = "https://tracewayapp.com";
    license = lib.licenses.mit;
    mainProgram = "traceway";
    platforms = [ "x86_64-linux" ];
  };
}
