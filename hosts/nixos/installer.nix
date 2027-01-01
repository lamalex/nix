{
  config,
  inputs,
  lib,
  pkgs,
  self,
  hostName,
  ...
}:
let
  name = lib.toLower hostName;
  disk = self.nixosConfigurations.${hostName}.config.disko.devices.disk.main.device;
  install = pkgs.writeShellApplication {
    name = "install-${name}";
    runtimeInputs = [
      inputs.disko.packages.x86_64-linux.disko
      pkgs.coreutils
      pkgs.nixos-install-tools
      pkgs.util-linux
    ];
    text = ''
      if [[ "$EUID" -ne 0 ]]; then
        exec sudo "$0" "$@"
      fi

      disk=${disk}
      if [[ ! -b "$disk" ]]; then
        echo "$disk does not exist; refusing to install." >&2
        exit 1
      fi

      if [[ "$(lsblk -dn -o TRAN "$disk" | tr -d ' ')" == "usb" ]]; then
        echo "$disk is a USB device; refusing to erase the installer." >&2
        exit 1
      fi

      echo "This will permanently erase $disk and install ${hostName}."
      read -r -p "Type 'erase $disk' to continue: " confirmation
      if [[ "$confirmation" != "erase $disk" ]]; then
        echo "Installation cancelled."
        exit 1
      fi

      disko --mode disko --flake /etc/${name}#${hostName}
      nixos-install --flake /etc/${name}#${hostName} --no-root-passwd

      install -d -m 0755 /mnt/home/alexlauni/Code/nix
      cp -R /etc/${name}/. /mnt/home/alexlauni/Code/nix/
      chmod -R u+w /mnt/home/alexlauni/Code/nix
      chown -R 1000:users /mnt/home/alexlauni/Code

      echo "Set alexlauni's console password. SSH key login is already configured."
      nixos-enter --root /mnt -c 'passwd alexlauni'

      echo "${hostName} is installed. Remove the USB drive, then reboot."
    '';
  };
  # One login puts the live system on the tailnet as an ephemeral, tagged
  # node. --qr shows the login link as a QR code for a phone.
  join = pkgs.writeShellApplication {
    name = "join-tailnet";
    runtimeInputs = [ config.services.tailscale.package ];
    text = ''
      sudo tailscale up --advertise-tags=tag:installer --qr "$@"
      echo "Reach this system as $(tailscale status --json | ${lib.getExe pkgs.jq} -r .Self.DNSName):"
      echo "  ssh nixos@genesis   or   rex --server genesis"
    '';
  };
in
{
  imports = [
    ./ssh.nix
    inputs.rex.nixosModules.default
  ];

  # Genesis: a planet made in a day that did not last, like this system.
  networking.hostName = "genesis";

  # Keep node state in memory: the node is ephemeral and leaves the tailnet
  # after shutdown. No auth key is baked into the image.
  services.tailscale = {
    enable = true;
    extraDaemonFlags = [ "--state=mem:" ];
  };

  # Terminals for the live user, through this node's Tailscale Serve. A tagged
  # node has no owner, so admit identified callers; the tailnet policy lets
  # only the owner reach tag:installer.
  services.rex = {
    enable = true;
    user = "nixos";
    group = "users";
    tailscaleServe.enable = true;
    tailnetAllowIdentified = true;
  };

  services.getty.helpLine = lib.mkAfter ''

    Run `join-tailnet` to reach this system over Tailscale with SSH or Rex.
  '';

  # Work around nixpkgs#550124 when building the ISO through macOS's Linux builder.
  boot.initrd.systemd.contents."/etc/terminfo/l/linux".source =
    lib.mkForce "${pkgs.ncurses}/share/terminfo/l~nix~case~hack~1/linux";

  networking.networkmanager.enable = true;
  networking.wireless.enable = pkgs.lib.mkForce false;

  environment = {
    etc.${name}.source = self.outPath;
    systemPackages = [ install join ];
  };

  isoImage.volumeID = lib.toUpper hostName;
}
