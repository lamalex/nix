{
  config,
  inputs,
  lib,
  pkgs,
  self,
  ...
}:
# Genesis: one live USB system for installing any NixOS host in this flake.
let
  flake = "/etc/nix-config";
  install = pkgs.writeShellApplication {
    name = "install-host";
    runtimeInputs = [
      inputs.disko.packages.x86_64-linux.disko
      pkgs.coreutils
      pkgs.git
      pkgs.jq
      pkgs.nixos-install-tools
      pkgs.util-linux
    ];
    text = ''
      if [[ "$EUID" -ne 0 ]]; then
        exec sudo "$0" "$@"
      fi

      source=${flake}
      if [[ "''${1:-}" == "--github" ]]; then
        source=github:lamalex/nix
        shift
      fi
      host=''${1:-}
      hosts=$(nix eval --json "$source#nixosConfigurations" --apply builtins.attrNames \
        | jq -r '.[] | select(. != "genesis")')
      if [[ -z "$host" ]] || ! grep -qx "$host" <<< "$hosts"; then
        echo "Usage: install-host [--github] HOST" >&2
        echo "Hosts in $source: $(tr '\n' ' ' <<< "$hosts")" >&2
        exit 1
      fi

      disk=$(nix eval --raw "$source#nixosConfigurations.$host.config.disko.devices.disk.main.device")
      if [[ ! -b "$disk" ]]; then
        echo "$disk does not exist; refusing to install." >&2
        exit 1
      fi

      if [[ "$(lsblk -dn -o TRAN "$disk" | tr -d ' ')" == "usb" ]]; then
        echo "$disk is a USB device; refusing to erase the installer." >&2
        exit 1
      fi

      echo "This will permanently erase $disk and install $host from $source."
      read -r -p "Type 'erase $disk' to continue: " confirmation
      if [[ "$confirmation" != "erase $disk" ]]; then
        echo "Installation cancelled."
        exit 1
      fi

      disko --mode disko --flake "$source#$host"
      nixos-install --flake "$source#$host" --no-root-passwd

      checkout=/mnt/home/alexlauni/Code/nix
      install -d -m 0755 "$(dirname "$checkout")"
      if [[ "$source" == github:* ]]; then
        git clone https://github.com/lamalex/nix "$checkout"
      else
        install -d -m 0755 "$checkout"
        cp -R ${flake}/. "$checkout/"
        chmod -R u+w "$checkout"
      fi
      chown -R 1000:users /mnt/home/alexlauni/Code

      echo "Set alexlauni's console password. SSH key login is already configured."
      nixos-enter --root /mnt -c 'passwd alexlauni'

      echo "$host is installed. Remove the USB drive, then reboot."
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

  # Named for a planet made in a day that did not last, like this system.
  networking.hostName = "genesis";

  # Keep node state in memory: the node is ephemeral and leaves the tailnet
  # after shutdown. No auth key is baked into the image. --state=mem: leaves
  # tailscaled no directory for the HTTPS certificate Serve needs, so name
  # one; on the live system /var/lib is in RAM too.
  services.tailscale = {
    enable = true;
    extraDaemonFlags = [ "--state=mem:" "--statedir=/var/lib/tailscale" ];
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

    Run `install-host HOST` to install a host, or `join-tailnet` to reach this
    system over Tailscale with SSH or Rex.
  '';

  # Work around nixpkgs#550124 when building the ISO through macOS's Linux builder.
  boot.initrd.systemd.contents."/etc/terminfo/l/linux".source =
    lib.mkForce "${pkgs.ncurses}/share/terminfo/l~nix~case~hack~1/linux";

  networking.networkmanager.enable = true;
  networking.wireless.enable = pkgs.lib.mkForce false;

  environment = {
    etc.nix-config.source = self.outPath;
    systemPackages = [ install join ];
  };

  isoImage.volumeID = "GENESIS";
}
