# The Xbox One Kinect (Kinect v2): a webcam for calls and OBS, plus raw
# colour/depth/IR through libfreenect2 (Protonect) for tinkering. Its mic
# array needs nothing here: snd-usb-audio already binds it.
#
# Keep it on a port of the CPU's own USB controller (AMD Matisse 1022:149c,
# buses 3/4), where it enumerates at SuperSpeed. The 500-series chipset
# controller is reportedly ASMedia-based, which libfreenect2 lists as not
# working.
{ config, pkgs, ... }:

{
  services.udev.packages = [ pkgs.libfreenect2 ];

  # Two loopback devices: video10 is the Kinect (fed by kinect2pipe), video11
  # is OBS's virtual camera. Not programs.obs-studio.enableVirtualCamera: it
  # writes its own one-device modprobe options, which would conflict with
  # these. exclusive_caps makes a device with a writer advertise capture only,
  # which Chromium-based apps (Discord, browsers) need before they list it.
  boot.extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];
  boot.kernelModules = [ "v4l2loopback" ];
  boot.extraModprobeConfig = ''
    options v4l2loopback devices=2 video_nr=10,11 card_label=Kinect2,OBS-Virtual-Camera exclusive_caps=1,1
  '';

  # A user unit: uaccess hands the logged-in user both the Kinect and the
  # loopback node, so no group is needed. It holds video10 from login, which
  # keeps OBS's virtual camera off it, but streams from the Kinect only while
  # a client is reading. ConditionUser keeps it out of SDDM's greeter session,
  # whose instance would hold video10 against the real user's.
  # LIBFREENECT2_PIPELINE=cpu: only colour is used, and the default GL depth
  # pipeline would try to open a window from a unit with no display.
  systemd.user.services.kinect2pipe = {
    description = "Kinect v2 colour camera on /dev/video10";
    wantedBy = [ "default.target" ];
    unitConfig.ConditionUser = "!@system";
    environment.LIBFREENECT2_PIPELINE = "cpu";
    serviceConfig = {
      ExecStart = "${pkgs.kinect2pipe}/bin/kinect2pipe /dev/video10";
      Restart = "always";
      RestartSec = 5;
    };
  };

  # obs-kinect (depth-based green screen) needs OBS 33; nixpkgs has 32. Until
  # then the Kinect is a plain V4L2 source here, and backgroundremoval does
  # ML segmentation instead.
  programs.obs-studio = {
    enable = true;
    plugins = [ pkgs.obs-studio-plugins.obs-backgroundremoval ];
  };

  environment.systemPackages = [
    pkgs.libfreenect2
    pkgs.v4l-utils
  ];
}
