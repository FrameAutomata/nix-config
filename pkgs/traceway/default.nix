# Traceway (tracewayapp/traceway): self-hosted error tracking, traces and logs.
# Not in nixpkgs, and upstream publishes the server only as Docker images.
#
# The default build, with SQLite for both stores. `telemetry_duckdb` is
# upstream's recommendation for one node, but it wants 2 GB of RAM where this
# runs in 512 MB, and wheezertbts has 8 GB for everything.
#
# To bump, from `nix develop`, with the database backed up first (migrations
# run at start and there is no way back):
#   nix-update --flake traceway --version-regex 'backend/v(.*)' --subpackage frontend
#   nix-update --flake traceway-cli --version=skip
# Always a release tag: between releases main carries migrations no release has,
# and the web UI committed there is stale.
{
  lib,
  buildGo127Module,
  buildNpmPackage,
  fetchFromGitHub,
  nodejs_26,
  curl,
}:

buildGo127Module (finalAttrs: {
  pname = "traceway";
  version = "2.1.21";

  src = fetchFromGitHub {
    owner = "tracewayapp";
    repo = "traceway";
    tag = "backend/v${finalAttrs.version}";
    hash = "sha256-bq/xayk7iF1UfnBUAXfAAXryudRimqebAUXTfGLW8j4=";
  };

  # Built rather than taken from the copy committed under static/frontend, which
  # is right only on a release tag: a patched or fork build would ship an old UI.
  frontend = buildNpmPackage {
    pname = "traceway-frontend";
    inherit (finalAttrs) version src;
    sourceRoot = "${finalAttrs.src.name}/frontend";
    nodejs = nodejs_26;
    npmDepsHash = "sha256-NcvgR0x+ia8/XKcqMPHv4HfOsE2fedsyOtp0vz0fC/w=";
    env.CLOUD_MODE = "false";
    installPhase = ''
      runHook preInstall
      cp -r build $out
      runHook postInstall
    '';
  };

  # Pointed at itself so that its own errors become issues, it also sends 500
  # metric points a minute with no setting to stop them: about 190 MB a day,
  # kept for 30 days. Errors travel as traces, so drop only the metrics.
  postPatch = ''
    substituteInPlace backend/app/traceway/setup.go --replace-fail \
      'sdkmetric.WithReader(sdkmetric.NewPeriodicReader(metricExporter, sdkmetric.WithInterval(exportInterval))),' ""
  '';

  # modRoot, not a source cut down to backend/: go.mod replaces the CLI module
  # with ../cli.
  modRoot = "backend";
  # A vendor tree would hold DuckDB's prebuilt libraries for five platforms
  # (560 MB) although this build links none of them.
  proxyVendor = true;
  vendorHash = "sha256-lERNqJBWMYvxhiEMzddlDmme2OqvMmyTJIdAAchOw2U=";
  # The module download inherits preBuild and would pull in the frontend build.
  overrideModAttrs = _: { preBuild = ""; };

  env.CGO_ENABLED = 0;
  subPackages = [ "cmd/traceway" ];
  ldflags = [
    "-s"
    "-w"
  ];

  preBuild = ''
    rm -rf static/frontend
    cp -r ${finalAttrs.frontend} static/frontend
  '';

  # The CLI is called `traceway` too, and the SRE agent runs that from PATH.
  postInstall = ''
    mv $out/bin/traceway $out/bin/traceway-server
  '';

  doCheck = false;
  # The server has no version flag to check, so prove that it migrates a fresh
  # database and serves the UI built above.
  doInstallCheck = true;
  nativeInstallCheckInputs = [ curl ];
  installCheckPhase = ''
    runHook preInstallCheck
    state=$(mktemp -d)
    (
      cd $state
      exec env GIN_MODE=release PORTS=18090 SQLITE_CACHE_SIZE_MB=16 \
        JWT_SECRET=install-check-only-0123456789abcdef \
        SQLITE_PATH=$state/traceway.db STORAGE_PATH=$state/storage \
        $out/bin/traceway-server
    ) > $state/log 2>&1 &
    server=$!
    if ! curl -fsS --retry 60 --retry-delay 1 --retry-connrefused http://127.0.0.1:18090/health; then
      cat $state/log
      exit 1
    fi
    curl -fsS http://127.0.0.1:18090/ | grep -q '<html'
    kill $server
    wait $server || true
    runHook postInstallCheck
  '';

  meta = {
    description = "Self-hosted error tracking, traces, logs and alerting";
    homepage = "https://tracewayapp.com";
    license = lib.licenses.mit;
    mainProgram = "traceway-server";
    platforms = [ "x86_64-linux" ];
  };
})
