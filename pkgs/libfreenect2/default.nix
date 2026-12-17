# libfreenect2: userspace driver for the Kinect v2 (Xbox One Kinect, Kinect for
# Windows v2). No kernel driver exists for its camera interfaces.
#
# Not in nixpkgs. NixOS/nixpkgs#576303 adds it as `freenect2`; switch to that
# and delete this once it lands, but check its VAAPI first (see below). Named
# `libfreenect2` so it cannot silently shadow that attribute.
#
# Upstream is dormant: v0.2.1 (2020) is still master.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  pkg-config,
  libusb1,
  libjpeg_turbo,
  glfw,
  libGL,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "libfreenect2";
  version = "0.2.1";

  src = fetchFromGitHub {
    owner = "OpenKinect";
    repo = "libfreenect2";
    tag = "v${finalAttrs.version}";
    hash = "sha256-v+NQiR9LTQOwr1kgVpGmFSSemiPw4rmdQE/B6ycoLpU=";
  };

  nativeBuildInputs = [
    cmake
    pkg-config
  ];
  buildInputs = [
    libusb1
    libjpeg_turbo
    glfw
    libGL
  ];

  # VAAPI off: its colour decode crashes on radeonsi (upstream #1206), and it
  # is used whenever it initialises, with no runtime switch to TurboJPEG.
  # OpenCL off: the rusticl path is unproven, and enabling it needs a patch for
  # CL_ICDL_VERSION, which current OpenCL headers define as a macro.
  # OpenGL on: Protonect's viewer and the GL depth pipeline.
  cmakeFlags = [
    (lib.cmakeBool "ENABLE_VAAPI" false)
    (lib.cmakeBool "ENABLE_OPENCL" false)
    (lib.cmakeBool "ENABLE_CUDA" false)
    (lib.cmakeBool "ENABLE_TEGRAJPEG" false)
    (lib.cmakeBool "BUILD_OPENNI2_DRIVER" false)
    (lib.cmakeBool "ENABLE_CXX11" true)
    # CMake 4 rejects its cmake_minimum_required(2.8.12.1).
    "-DCMAKE_POLICY_VERSION_MINIMUM=3.5"
  ];

  # Upstream installs Protonect (the test viewer) only on Windows.
  #
  # The udev rules are our own, not upstream's 90-kinect2.rules: that one is
  # MODE="0666", which hands the camera and mic to every local user. uaccess
  # grants only the logged-in seat user, and it must sort before
  # 73-seat-late.rules, which applies the tag; 90- or extraRules' 99- is too
  # late.
  postInstall = ''
    install -Dm755 bin/Protonect $out/bin/Protonect
    patchelf --set-rpath "$out/lib:$(patchelf --print-rpath $out/bin/Protonect \
      | tr : '\n' | grep -v "^$NIX_BUILD_TOP" | paste -sd:)" $out/bin/Protonect

    mkdir -p $out/lib/udev/rules.d
    cat > $out/lib/udev/rules.d/70-kinect2.rules <<'EOF'
    SUBSYSTEM=="usb", ATTR{idVendor}=="045e", ATTR{idProduct}=="02c4", TAG+="uaccess"
    SUBSYSTEM=="usb", ATTR{idVendor}=="045e", ATTR{idProduct}=="02d8", TAG+="uaccess"
    SUBSYSTEM=="usb", ATTR{idVendor}=="045e", ATTR{idProduct}=="02d9", TAG+="uaccess"
    EOF
  '';

  meta = {
    description = "Userspace driver for the Kinect v2 (Xbox One Kinect)";
    homepage = "https://github.com/OpenKinect/libfreenect2";
    license = with lib.licenses; [
      asl20
      gpl2Only
    ];
    mainProgram = "Protonect";
    platforms = lib.platforms.linux;
  };
})
