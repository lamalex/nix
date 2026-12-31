{
  inputs,
  lib,
  pkgs,
  username,
  stateVersion,
  hostName,
  ...
}:
# Shared by every NixOS host: the owner's account, post-quantum SSH,
# Tailscale, a personal Rex server and an Amp runner.
{
  imports = [
    ./ssh.nix
    ./amp-runner.nix
  ];

  networking = {
    inherit hostName;
    networkmanager.enable = true;
  };

  hardware.enableRedistributableFirmware = true;

  users.users.${username} = {
    isNormalUser = true;
    uid = 1000;
    linger = true;
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
  };

  services.tailscale.enable = true;
  services.fstrim.enable = true;

  environment.systemPackages = with pkgs; [
    git
    helix
    pciutils
    ripgrep
  ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs hostName; };
    users.${username} = {
      home = {
        inherit stateVersion;
        username = username;
        homeDirectory = "/home/${username}";
      };
      imports = [ ../../home/alexlauni.nix ];
      services.rex = {
        enable = true;
        tailscale = {
          enable = true;
          hostname = "rex-${lib.toLower hostName}";
        };
      };
      programs = {
        git.settings.user = {
          name = "Alex Launi";
          email = "dev@launi.me";
        };
        jujutsu.settings.user = {
          name = "Alex Launi";
          email = "dev@launi.me";
        };
      };
    };
  };

  system.stateVersion = stateVersion;
}
