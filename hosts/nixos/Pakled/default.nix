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

  # The Macs pin this key until they trust the host CA. Remove after both
  # connect with Pakled's host certificate.
  launi.ssh.ed25519HostKey = true;
}
