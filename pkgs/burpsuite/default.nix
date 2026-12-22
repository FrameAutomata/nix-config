# nixpkgs' burpsuite at PortSwigger's current Stable release, on the Java version
# that release bundles. nixos-26.05 holds 2026.4.3 and runs it on Java 21.
#
# An override rather than a copy, so the FHS library list and desktop entry stay
# nixpkgs'. The version and jar are `let` bindings there, out of reach of
# overrideAttrs, hence going through the functions the package is called with.
#
# jdk25 because PortSwigger bundles Java 25.0.5.1 (Corretto, since 2026.11.2).
#
# --suppress-jre-check because "has not been fully tested on this platform" goes
# by who built the Java, not its version: on 2026.12.4 Temurin 21 and Corretto 25
# pass, while nixpkgs' OpenJDK 21 and 25, whose java.vendor is "N/A", do not. NOT
# solved by switching to 26.05's corretto25 or temurin-bin-25: at 25.0.1 and
# 25.0.3 both lack the fix for CVE-2026-114938, which jdk25 has.
#
# pin.json is written by ./update.sh, weekly from update-workstations.yml. That
# is why Burp's own updater is off; it could not write to the store anyway.
{
  lib,
  burpsuite,
  buildFHSEnv,
  fetchurl,
  jdk25,
}:

let
  inherit (lib.importJSON ./pin.json) version hash;
in
burpsuite.override {
  jdk = jdk25;

  fetchurl =
    _:
    fetchurl {
      name = "burpsuite.jar";
      urls = [
        "https://portswigger-cdn.net/burp/releases/download?product=desktop&version=${version}&type=Jar"
        "https://portswigger.net/burp/releases/download?product=desktop&version=${version}&type=Jar"
      ];
      inherit hash;
    };

  buildFHSEnv =
    args:
    buildFHSEnv (
      args
      // {
        inherit version;
        runScript = "${args.runScript} --suppress-jre-check --disable-auto-update --disable-check-for-updates-dialog";
        meta = args.meta // {
          changelog = "https://portswigger.net/burp/releases/professional-community-${
            lib.replaceStrings [ "." ] [ "-" ] version
          }";
        };
      }
    );
}
