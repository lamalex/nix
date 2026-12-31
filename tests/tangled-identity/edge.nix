{ russet }:
{ lib, pkgs, ... }:

# eth1 represents traffic already admitted by Tailscale; eth2 is the LAN.
{
  imports = [
    (import ../../hosts/nixos/Pakled/tangled.nix (lib.optionalAttrs (russet != null) {
      extraRoots = builtins.attrValues russet;
      extraSources = [ "file:///srv/ci-tools" ];
      guest.memoryMiB = 4096;
      # SWC probes /usr/bin/ldd before Node's runtime report. Keep Alpine's
      # musl ldd on PATH without misidentifying Nix's glibc Node as musl.
      guest.prepareRoot = ''
        mv rootfs/usr/bin/ldd rootfs/bin/ldd
      '';
    }))
    (import ../../hosts/nixos/Pakled/ingress.nix {
      address = "192.0.2.1";
      interface = "eth1";
      testCA = "/var/lib/acme/jj.launi.me/ca.crt";
    })
  ];
  services.tangledIngress.enable = true;
  # Nested KVM runs the build, lint and Temporal suites in one offline guest.
  containers.tangled.config = lib.mkIf (russet != null) {
    systemd.services.spindle-executor.environment.SPINDLE_MICROVM_PIPELINES_WORKFLOW_TIMEOUT = "12m";
  };
  systemd.services.ci-cache.serviceConfig.BindReadOnlyPaths = lib.mkIf (russet != null) [
    "/tmp/shared/tools:/srv/ci-tools"
  ];
  virtualisation = { memorySize = if russet == null then 5120 else 7168; cores = 3; diskSize = 6144; vlans = [ 1 2 ]; };
  networking.interfaces.eth1.ipv4.addresses = [ { address = "192.0.2.1"; prefixLength = 24; } ];
  networking.interfaces.eth2.ipv4.addresses = [ { address = "198.51.100.1"; prefixLength = 24; } ];

  # Stand in for ACME without credentials or public DNS.
  systemd.services.test-cert = {
    path = [ pkgs.openssl ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "acme/jj.launi.me";
      WorkingDirectory = "/var/lib/acme/jj.launi.me";
    };
    script = ''
      umask 077
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 \
        -subj /CN=VM-issuer -keyout ca.key -out ca.crt -addext basicConstraints=critical,CA:TRUE
      openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=jj.launi.me \
        -keyout key.pem -out server.csr \
        -addext subjectAltName=DNS:jj.launi.me,DNS:index.jj.launi.me,DNS:knot.jj.launi.me,DNS:plc.jj.launi.me,DNS:id.launi.me,DNS:mill.jj.launi.me,DNS:s3.jj.launi.me
      openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -copy_extensions copy -days 1 -out fullchain.pem
      cp ca.crt chain.pem
      chgrp tangled-edge ca.crt chain.pem fullchain.pem key.pem
      chmod 640 ca.crt chain.pem fullchain.pem key.pem
    '';
  };
}
