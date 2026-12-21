# kinect2pipe: Kinect v2 colour camera -> v4l2loopback device, as YUV420
# 1920x1080, so any webcam client (Discord, browsers, OBS) can use it. It
# starts the Kinect stream only while something has the device open. Takes the
# loopback device path as its one argument.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  pkg-config,
  libfreenect2,
  ffmpeg-headless,
}:

stdenv.mkDerivation {
  pname = "kinect2pipe";
  version = "0-unstable-2025-11-24";

  src = fetchFromGitHub {
    owner = "swedishborgie";
    repo = "kinect2pipe";
    rev = "d0b2644f85b225ca470618702e4a108277f10c81";
    hash = "sha256-SJ63cQymFhUFOWQZ0TOWHaRRBfM/Z/6v6ekxDHThmAk=";
  };

  nativeBuildInputs = [
    cmake
    pkg-config
  ];
  # Headless: it links only libswscale, and full ffmpeg's dev output drags
  # ffplay's GUI stack (SDL, GTK) into the build closure, on every CI run.
  buildInputs = [
    libfreenect2
    ffmpeg-headless
  ];

  # openDefaultDevice() returns NULL when the Kinect cannot be opened (held by
  # Protonect, or on a port without the isochronous bandwidth), and upstream
  # dereferences it. Fail like an unplugged Kinect instead, so the unit's
  # restart retries rather than dumping core.
  postPatch = ''
    substituteInPlace kinect2pipe.cpp --replace-fail \
      'dev = freenect2.openDefaultDevice();' \
      'dev = freenect2.openDefaultDevice(); if (!dev) { cerr << "unable to open the kinect2 device" << endl; return false; }'
  '';

  # Its CMake installs a system unit (all of $out/lib) hard-coded to
  # /usr/bin/kinect2pipe and /dev/video0. The host declares its own user unit.
  postInstall = ''
    rm -r $out/lib
  '';

  meta = {
    description = "Pipe the Kinect v2 colour camera into a v4l2loopback device";
    homepage = "https://github.com/swedishborgie/kinect2pipe";
    license = lib.licenses.mit;
    mainProgram = "kinect2pipe";
    platforms = lib.platforms.linux;
  };
}
