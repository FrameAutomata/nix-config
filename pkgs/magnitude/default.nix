# Magnitude (magnitudedev/magnitude): local inference engine with OpenAI and
# Anthropic compatible APIs. Upstream's own binaries, pinned: the `cli-only`
# release plus the `icn-base` engine it would otherwise download on first run.
#
# To bump: change `version`, both hashes and `nativeBuild`, all of which are in
# the release's magnitude-release.json (artifacts cli-only-linux-x64-gnu and
# icn-base-linux-x64-gnu).
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  vulkan-loader,
}:

let
  version = "0.3.51";
  nativeBuild = "0.1.0+src.09936debc868d802e541c384";

  release =
    artifact: hash:
    fetchurl {
      url = "https://github.com/magnitudedev/magnitude/releases/download/%40magnitudedev%2Fcli%40${version}/magnitude-${artifact}-linux-x64-gnu.tar.gz";
      inherit hash;
    };
  cli = release "cli-only" "sha256-+E05NtmshgyOa2Iv8BGDnTtGqvNAKo7H1jyCrFDuBlE=";
  engine = release "icn-base" "sha256-KpoZ3Y9kqjhPFyi9f1WFr9gAp1K5H/SNW5Sd525Svls=";
in
stdenv.mkDerivation {
  pname = "magnitude";
  inherit version;

  dontUnpack = true;
  # magnitude and magnitude-service are Bun executables. Stripping drops the
  # embedded program and any RPATH edit makes them segfault at start, so they
  # get an interpreter and nothing else; autoPatchelf runs on the engine only.
  dontStrip = true;
  dontPatchELF = true;
  dontAutoPatchelf = true;

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];
  buildInputs = [ stdenv.cc.cc.lib ];

  # Both are dlopened: Vulkan for AMD and pre-Ampere NVIDIA, the driver's CUDA
  # for newer NVIDIA.
  runtimeDependencies = [ vulkan-loader ];
  appendRunpaths = [ "/run/opengl-driver/lib" ];

  # The cli/<version>/ path is how Magnitude recognises a complete install.
  # Removing update-configuration.json turns its self-updater off: Nix owns
  # the version, and `serve` would otherwise fetch new releases on its own.
  installPhase = ''
    runHook preInstall

    root=$out/libexec/magnitude
    mkdir -p $root/cli/${version} $root/inference
    tar -xzf ${cli} -C $root/cli/${version}
    tar -xzf ${engine} -C $root/inference
    rm $root/cli/${version}/update-configuration.json
    echo '${
      builtins.toJSON {
        schemaVersion = 1;
        inherit nativeBuild;
      }
    }' > $root/inference/installation.json

    makeWrapper $root/cli/${version}/magnitude $out/bin/magnitude \
      --set-default MAGNITUDE_ICN_PATH $root/inference/installation.json

    runHook postInstall
  '';

  postFixup = ''
    root=$out/libexec/magnitude
    patchelf --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" \
      $root/cli/${version}/magnitude{,-service,-command}
    autoPatchelf $root/inference
  '';

  meta = {
    description = "Local inference engine that serves open models to coding agents";
    homepage = "https://github.com/magnitudedev/magnitude";
    license = with lib.licenses; [
      asl20
      unfreeRedistributable # the bundled NVIDIA NVRTC
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "magnitude";
  };
}
