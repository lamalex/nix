{
  description = "Launi's system flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    tangled.url = "git+https://tangled.org/tangled.org/core?rev=5b2ec021026acb95fea1efdcab10e9300b47bfa3&shallow=1";

    # OpenCode v2 branch
    opencode.url = "github:anomalyco/opencode/c310ef82f4688225d06e84d682a1871f5b6a2600";

    nix-darwin = {
      url = "https://flakehub.com/f/nix-darwin/nix-darwin/0.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    rex.url = "https://pkgs.superlogical.com/rex/nix/stable.tar.gz";

    nix-homebrew.url = "github:zhaofengli-wip/nix-homebrew";

    # Determinate Nix <-> nix-darwin integration: manages nix.enable = false,
    # /etc/nix/nix.custom.conf and /etc/determinate/config.json
    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/3";

    # devenv CLI (cotu's dev environment needs >= 2.3 for portless).
    # Deliberately NO `inputs.nixpkgs.follows` — devenv pins its own nixpkgs, and
    # overriding it changes every store path in its closure, which would throw
    # away the devenv.cachix.org cache hit and make this build pingora's Rust
    # crate tree from source (~1100 derivations) instead of a 110 MiB download.
    devenv.url = "github:cachix/devenv/v2.4.0";
  };

  outputs = inputs@{ self, nixpkgs, nix-darwin, home-manager, nix-homebrew, disko, ... }:
    let
      username = "alexlauni";
      system = "aarch64-darwin";
      stateVersion = "24.11";
      darwinPkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };

      # The Rex flake unpacks its tarball into the build directory itself
      # (sourceRoot = "."), and stdenv then chmods its source root. On macOS's
      # Linux builder the build user doesn't own the build directory or the
      # builder.json in it, so those chmods fail. Unpack into a directory of
      # our own instead.
      linuxRex = inputs.rex.packages.x86_64-linux.rex.overrideAttrs {
        sourceRoot = "source";
        unpackCmd = ''mkdir source && tar -xzf "$curSrc" -C source'';
      };

      # Every directory under hosts/darwin is a host; its name becomes the host name.
      darwinHosts = builtins.attrNames (
        nixpkgs.lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./hosts/darwin)
      );

      mkDarwinConfiguration = hostName: nix-darwin.lib.darwinSystem {
        inherit system;

        specialArgs = {
          inherit inputs username stateVersion system;
        };

        modules = [
          # Determinate compatibility: this module disables nix-darwin's Nix
          # management for us (sets nix.enable = false)
          inputs.determinate.darwinModules.default

          ({ ... }: {
            determinateNix.enable = true;
            nixpkgs.overlays = [ ];

            networking.hostName = hostName;
            networking.localHostName = hostName;
            networking.computerName = hostName;
          })

          # Common macOS / nix-darwin settings
          ./hosts/common/darwin-common.nix
          ./hosts/common/common-packages.nix
          ./hosts/common/darwin-system-tweaks.nix

          # Homebrew
          nix-homebrew.darwinModules.nix-homebrew
          ./hosts/common/nix-homebrew.nix

          # Host-specific overrides
          ./hosts/darwin/${hostName}

          # Home Manager as a nix-darwin module
          home-manager.darwinModules.home-manager
          ({
            ... # (pkgs, lib, etc available if you want them)
          }: {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "backup";
            home-manager.extraSpecialArgs = { inherit inputs hostName; };

            home-manager.users.${username} = {
              home.stateVersion = stateVersion;
              imports = [ ./home/${username}.nix ];
            };
          })
        ];
      };
    in
    {
      darwinConfigurations = nixpkgs.lib.genAttrs darwinHosts mkDarwinConfiguration;

      checks.x86_64-linux.tailnet = self.packages.x86_64-linux.tailnet.tests;
      checks.aarch64-darwin.tailnet = self.packages.aarch64-darwin.tailnet.tests;

      checks.x86_64-linux.tangled-identity =
        nixpkgs.legacyPackages.x86_64-linux.callPackage ./tests/tangled-identity { };
      checks.x86_64-linux.tangled-services =
        nixpkgs.legacyPackages.x86_64-linux.callPackage ./tests/tangled-identity/services.nix { inherit inputs; };
      checks.x86_64-linux.ci-cache =
        nixpkgs.legacyPackages.x86_64-linux.callPackage ./tests/ci-cache.nix { };

      nixosConfigurations = {
        Pakled = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs username stateVersion;
            hostName = "Pakled";
            system = "x86_64-linux";
          };
          modules = [
            inputs.determinate.nixosModules.default
            disko.nixosModules.disko
            home-manager.nixosModules.home-manager
            {
              home-manager.sharedModules = [
                inputs.rex.homeManagerModules.default
                { programs.rex.package = linuxRex; }
              ];
            }
            ./hosts/nixos/Pakled
          ];
        };

        Tellar = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs username stateVersion;
            hostName = "Tellar";
            system = "x86_64-linux";
          };
          modules = [
            inputs.determinate.nixosModules.default
            disko.nixosModules.disko
            home-manager.nixosModules.home-manager
            {
              home-manager.sharedModules = [
                inputs.rex.homeManagerModules.default
                { programs.rex.package = linuxRex; }
              ];
            }
            ./hosts/nixos/Tellar
          ];
        };

        # Genesis: a live USB system that installs any host above.
        genesis = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          # The live user gets the same SSH keys and post-quantum settings.
          specialArgs = { inherit inputs self; username = "nixos"; };
          modules = [
            inputs.determinate.nixosModules.default
            "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal-combined.nix"
            ./hosts/nixos/genesis.nix
            { services.rex.package = linuxRex; }
          ];
        };
      };

      packages = {
        aarch64-darwin = {
          tailnet = darwinPkgs.callPackage ./pkgs/tailnet { };
          amp-cli = darwinPkgs.callPackage ./pkgs/amp-cli { };
          amp-desktop = darwinPkgs.callPackage ./pkgs/amp-desktop { };
          update-amp = darwinPkgs.callPackage ./pkgs/update-amp { };
          rex = darwinPkgs.callPackage ./pkgs/rex { };
          update-rex = darwinPkgs.callPackage ./pkgs/update-rex { };
        };

        x86_64-linux.tailnet = nixpkgs.legacyPackages.x86_64-linux.callPackage ./pkgs/tailnet { };
        x86_64-linux.genesis-iso =
          self.nixosConfigurations.genesis.config.system.build.isoImage;
      };
    };
}
