{ ... }:
{
  imports = [
    ../common.nix
    ./disk-config.nix
    ./github-actions-runner.nix
    (import ./tangled.nix { })
    (import ./ingress.nix { address = "100.121.105.37"; interface = "tailscale0"; })
  ];

  # Requires the owner-only tailnet policy and the DNS-01 token on Pakled.
  services.tangledIngress.enable = true;

  boot.loader.grub.enable = true;
}
