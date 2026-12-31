{ extraRoots ? [ ], extraSources ? [ ], guestMemory ? 1536 }:
{ inputs, pkgs, ... }:
let
  inherit (pkgs.callPackage ../../../pkgs/ci-tools.nix { }) hello;
in
{
  imports = [
    ./garage.nix
    (import ../../../modules/nixos/ci-cache.nix {
      roots = [ hello.path ] ++ extraRoots;
      sources = [ "file://${hello.seed}" ] ++ extraSources;
    })
  ];
  systemd.services."container@tangled".after = [ "ci-cache.service" ];
  systemd.tmpfiles.rules = [ "d /var/lib/ci-cache/public 0755 ci-cache ci-cache -" ];
  # No veth, host networking or forwarding. These pilot services trust local
  # addresses and must never share Pakled's LAN or tailnet namespace.
  containers.tangled = {
    autoStart = true;
    privateNetwork = true;
    bindMounts."/srv/ci-cache" = { hostPath = "/var/lib/ci-cache/public"; isReadOnly = true; };
    bindMounts."/dev/kvm" = { hostPath = "/dev/kvm"; isReadOnly = false; };
    allowedDevices = [ { node = "/dev/kvm"; modifier = "rw"; } ];
    config = {
      imports = [ ./tangled-system.nix ];
      _module.args.guestMemory = guestMemory;
      _module.args.spindlePackages = inputs.tangled.packages.x86_64-linux;
    };
  };
}
