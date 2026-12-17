# Microphone noise suppression for every workstation: Discord's own Krisp, plus
# an RNNoise-filtered virtual mic that any other app can pick.
{ pkgs, ... }:

let
  # Krisp refuses to start on NixOS with KRISP_INIT_ERROR_UNSIGNED, and the
  # option then vanishes from Discord's settings. discord_krisp.node calls
  # discord::util::IsSignedByDiscord(<own executable>) from DoKrispInitialize,
  # and the executable it checks is the one autoPatchelfHook has rewritten.
  # Stubbing that function to `mov eax,1; ret` skips the check; it has one
  # caller (checked on 1.0.159). Patching the function rather than the branch
  # after it needs no disassembler and survives call-site changes; the
  # community krisp-patcher scans only KrispInitialize, which stopped
  # containing the call. Same fix the NixOS community uses: a local client
  # patch, and nixpkgs already rewrites this binary.
  #
  # Done in postInstall, on the module as unpacked, before fixup's autoPatchelf
  # (which rewrites the dynamic section, never .text bytes).
  #
  # A missing symbol only WARNS. A hard failure would fail the weekly
  # autoUpgrade on all three workstations, wonudesktop included, over noise
  # suppression; the cost is that a Discord bump that renames the symbol brings
  # the log line above back silently.
  discord = pkgs.discord.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      krisp=$out/opt/Discord/modules/discord_krisp/discord_krisp.node
      sym=$(nm "$krisp" | awk '$3 ~ /^_ZN7discord4util17IsSignedByDiscord/ { print $1; exit }')
      if [ -n "$sym" ]; then
        read -r vma off < <(objdump -h "$krisp" | awk '$2 == ".text" { print $4, $6; exit }')
        chmod u+w "$krisp"
        printf '\xb8\x01\x00\x00\x00\xc3' \
          | dd of="$krisp" bs=1 seek=$((0x$sym - 0x$vma + 0x$off)) conv=notrunc status=none
      else
        echo "WARNING: IsSignedByDiscord not found in discord_krisp.node; Krisp stays unavailable" >&2
      fi
    '';
  });
in

{
  environment.systemPackages = [ discord ];

  # An extra source, "Noise Canceling source", fed from whatever the default
  # mic is, so no device name lives here. Passive: it reads the mic only while
  # something records from it, and nothing is rerouted. Not in
  # modules/common/audio.nix because the server's TV seat imports that.
  # deepfilternet ships a LADSPA plugin too: higher quality, heavier, a drop-in
  # swap here if RNNoise sounds robotic.
  services.pipewire.extraConfig.pipewire."99-input-denoising" = {
    "context.modules" = [
      {
        name = "libpipewire-module-filter-chain";
        args = {
          "node.description" = "Noise Canceling source";
          "media.name" = "Noise Canceling source";
          "filter.graph" = {
            nodes = [
              {
                type = "ladspa";
                name = "rnnoise";
                plugin = "${pkgs.rnnoise-plugin.ladspa}/lib/ladspa/librnnoise_ladspa.so";
                label = "noise_suppressor_mono";
                control = {
                  "VAD Threshold (%)" = 50.0;
                  "VAD Grace Period (ms)" = 200;
                  "Retroactive VAD Grace (ms)" = 0;
                };
              }
            ];
          };
          "capture.props" = {
            "node.name" = "capture.rnnoise_source";
            "node.passive" = true;
            "audio.rate" = 48000;
          };
          "playback.props" = {
            "node.name" = "rnnoise_source";
            "media.class" = "Audio/Source";
            "audio.rate" = 48000;
          };
        };
      }
    ];
  };
}
