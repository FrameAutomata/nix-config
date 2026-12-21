# nixpkgs' discord with Krisp working. Overlaid in place of `discord` by the
# flake's ourPackages, so every workstation that installs discord gets it.
#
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
# Past that check, krispGlobalInit creates its working directory at
# <module dir>/KMS (the module's own dladdr path) and KMS/logs under it. In
# the store that is read-only, so init fails with KRISP_INIT_ERROR_GLOBAL_INIT
# ("Failed to initialize THz SDK" in discord_krisp.log) unless BOTH already
# exist. Nothing is written there in normal use (strace, 1.0.159): logs/ only
# ever receives kms-assert-dump.txt, on an SDK assertion.
#
# Done in postInstall, on the module as unpacked, before fixup's autoPatchelf
# (which rewrites the dynamic section, never .text bytes).
#
# A missing module or symbol only WARNS. A hard failure would fail the weekly
# autoUpgrade on all three workstations, wonudesktop included, over noise
# suppression; the cost is that a Discord bump that moves either brings the
# log line above back silently. Hence `|| true` under stdenv's errexit and
# pipefail, and no early `exit` in awk, which could SIGPIPE nm mid-write.
{ discord }:

discord.overrideAttrs (old: {
  postInstall = (old.postInstall or "") + ''
    krisp=$out/opt/Discord/modules/discord_krisp/discord_krisp.node
    sym=$(nm "$krisp" 2>/dev/null \
      | awk '!s && $3 ~ /^_ZN7discord4util17IsSignedByDiscord/ { s = $1 } END { print s }') || true
    if [ -n "$sym" ]; then
      read -r vma off < <(objdump -h "$krisp" | awk '$2 == ".text" { print $4, $6; exit }')
      chmod u+w "$krisp"
      printf '\xb8\x01\x00\x00\x00\xc3' \
        | dd of="$krisp" bs=1 seek=$((0x$sym - 0x$vma + 0x$off)) conv=notrunc status=none
      mkdir -p "$(dirname "$krisp")/KMS/logs"
    else
      echo "WARNING: IsSignedByDiscord not found in discord_krisp.node; Krisp stays unavailable" >&2
    fi
  '';
})
