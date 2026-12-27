# Traceway (github.com/tracewayapp/traceway): errors, logs, metrics and alerts,
# as the single-process build upstream ships as `traceway:duckdb`. Telemetry
# lives in DuckDB, settings in SQLite, and the frontend is embedded in the
# binary. Upstream publishes containers only, so this follows Dockerfile.duckdb.
#
# The storage backend is a BUILD tag, not a setting: without
# `telemetry_duckdb` the same source silently builds the SQLite backend, and
# DUCKDB_MEMORY_LIMIT is then ignored.
{
  lib,
  buildGo127Module,
  buildNpmPackage,
  fetchFromGitHub,
  nodejs_26,
}:

let
  version = "2.2.1";

  src = fetchFromGitHub {
    owner = "tracewayapp";
    repo = "traceway";
    tag = "backend/v${version}";
    hash = "sha256-R7rHRJjTg9OCSSpi7UxSYJMMm3psChL2niMrUgFAXeQ=";
  };

  frontend = buildNpmPackage {
    pname = "traceway-frontend";
    inherit version src;
    sourceRoot = "${src.name}/frontend";
    nodejs = nodejs_26;
    npmDepsHash = "sha256-fay77DiGweEaL3q2NtvRtCtSSLl5TNDRCJnXiILY+4I=";
    env.CLOUD_MODE = "false";
    installPhase = ''
      runHook preInstall
      cp -r build $out
      runHook postInstall
    '';
  };
in
buildGo127Module {
  pname = "traceway";
  inherit version src;

  modRoot = "backend";
  # `go mod vendor` drops the prebuilt static libraries the DuckDB bindings
  # link, because they sit in directories without Go files.
  proxyVendor = true;
  vendorHash = "sha256-lERNqJBWMYvxhiEMzddlDmme2OqvMmyTJIdAAchOw2U=";

  subPackages = [ "cmd/traceway" ];
  tags = [ "telemetry_duckdb" ];
  ldflags = [
    "-s"
    "-w"
  ];

  # The repo carries a committed frontend build for people who embed the
  # backend as a library; it is not guaranteed to match this release.
  preBuild = ''
    rm -rf static/frontend
    cp -r ${frontend} static/frontend
    chmod -R u+w static/frontend
  '';

  passthru = { inherit frontend; };

  meta = {
    description = "Error tracking, logs, metrics and alerting in one process";
    homepage = "https://tracewayapp.com";
    license = lib.licenses.mit;
    mainProgram = "traceway";
    platforms = [ "x86_64-linux" ];
  };
}
