# An RNNoise-filtered virtual mic on every workstation, for apps without
# their own suppression. Discord's Krisp is fixed in pkgs/discord.
{ pkgs, ... }:

{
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
