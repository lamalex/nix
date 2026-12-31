{ ... }:
{
  imports = [
    ../common.nix
    ./disk-config.nix
    ./spindle-executor.nix
  ];

  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
  };
  boot.kernelModules = [ "kvm-intel" ];
  hardware.cpu.intel.updateMicrocode = true;

  # Enroll once with `sudo tailscale up --advertise-tags=tag:spindle-executor`.
  # The tag limits Tellar to Pakled's gateway and lets only the owner SSH in.
  # Rex joins the tailnet separately as rex-tellar.
}
