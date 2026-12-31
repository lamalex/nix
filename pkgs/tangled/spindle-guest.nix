{ pkgs, spindlePackages, caSocket, checkoutSocket, memory ? 1536, prepareRoot ? "" }:

let
  # The upstream init script exits before starting shuttle if eth0 is absent.
  # Keep loopback setup, but omit the three commands for the removed NIC.
  alpine = spindlePackages.spindle-alpine-image-ch.overrideAttrs (old: {
    buildCommand = builtins.replaceStrings [ "mksquashfs rootfs" ] [ (prepareRoot + ''
      substituteInPlace rootfs/sbin/spindle-system-init \
        --replace-fail 'busybox ip link set eth0 up' 'socat -u VSOCK-CONNECT:2:8444 - >> /etc/ssl/certs/ca-certificates.crt' \
        --replace-fail 'busybox ip addr add 10.0.3.15/24 dev eth0' 'echo "127.0.0.1 knot.jj.launi.me" >> /etc/hosts' \
        --replace-fail 'busybox ip route add default via 10.0.3.2' 'socat TCP4-LISTEN:443,bind=127.0.0.1,reuseaddr,fork VSOCK-CONNECT:2:8443 &'
      install -m755 ${pkgs.pkgsStatic.socat}/bin/socat rootfs/usr/bin/socat
      mksquashfs rootfs'') ] old.buildCommand;
  });
in
{
  # Cloud Hypervisor maps guest connections to host port P to <socket>_P
  # in the per-job directory Spindle creates and removes with the VM.
  hypervisor = pkgs.writeShellScriptBin "cloud-hypervisor" ''
    set -eu
    for arg in "$@"; do
      case "$arg" in
        cid=*,socket=*)
          socket=''${arg#*,socket=}
          ln -s ${caSocket} "''${socket}_8444"
          ln -s ${checkoutSocket} "''${socket}_8443"
          ;;
      esac
    done
    exec ${pkgs.cloud-hypervisor}/bin/cloud-hypervisor "$@"
  '';

  # No NIC. The guest's Git client uses the normal HTTPS origin and verifies TLS.
  images = pkgs.runCommand "spindle-images" { } ''
    mkdir -p $out/alpine
    ln -s ${alpine}/{kernel,initrd,store-disk} $out/alpine/
    ${pkgs.jq}/bin/jq '.networkInterfaces = [] | .memoryMiB = ${toString memory} | .volumes[0].sizeMiB = 2048' \
      ${alpine}/spec.json > $out/alpine/spec.json
  '';
}
