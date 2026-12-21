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

  # Two loopback devices: video10 is OBS's virtual camera, video11 the Kinect
  # (fed by kinect2pipe). That order is load-bearing: OBS takes the FIRST
  # loopback device it can write to, in version order, so with its own device
  # first it never lands on the Kinect's, even during kinect2pipe's restarts.
  # Not programs.obs-studio.enableVirtualCamera: it writes its own one-device
  # modprobe options, which would conflict with these. exclusive_caps makes a
  # device with a writer advertise capture only, which Chromium-based apps
  # (Discord, browsers) need before they list it.
  boot.extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];
  boot.kernelModules = [ "v4l2loopback" ];
  boot.extraModprobeConfig = ''
    options v4l2loopback devices=2 video_nr=10,11 card_label=OBS-Virtual-Camera,Kinect2 exclusive_caps=1,1
  '';

  # A user unit: uaccess hands the logged-in user both the Kinect and the
  # loopback node, so no group is needed. It streams from the Kinect only
  # while a client is reading, and EXITS after every such session (upstream's
  # workaround for a libfreenect2 leak), so it restarts after 1 s and is never
  # rate-limited: systemd's default 5 starts in 10 s would leave it dead after
  # a few quick camera toggles. The same 1 s paces retries when a client
  # opens video11 while the Kinect is unplugged. ConditionUser keeps it out
  # of SDDM's greeter session, whose instance would hold video11 against the
  # real user's. ConditionPathExists stops it, instead of failing once a
  # second forever, while v4l2loopback is not loaded (a switch or `test`
  # that adds the module); once it is, `systemctl --user start kinect2pipe`.
  # LIBFREENECT2_PIPELINE=cpu: only colour is used, and the default GL depth
  # pipeline would try to open a window from a unit with no display.
  systemd.user.services.kinect2pipe = {
    description = "Kinect v2 colour camera on /dev/video11";
    wantedBy = [ "default.target" ];
    unitConfig = {
      ConditionUser = "!@system";
      ConditionPathExists = "/dev/video11";
      StartLimitIntervalSec = 0;
    };
    environment.LIBFREENECT2_PIPELINE = "cpu";
    serviceConfig = {
      ExecStart = "${pkgs.kinect2pipe}/bin/kinect2pipe /dev/video11";
      Restart = "always";
      RestartSec = 1;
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
