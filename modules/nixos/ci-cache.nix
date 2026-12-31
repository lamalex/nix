{ roots, sources, peer ? null }:
{ pkgs, lib, config, ... }:

let
  dir = "/var/lib/ci-cache";
  generation = builtins.hashString "sha256" (builtins.toJSON roots);
  server = pkgs.writeText "ci-cache.Caddyfile" ''
    {
      admin off
      auto_https off
    }
    http://:5050 {
      bind ${peer.address}
      root * ${dir}/public/current
      file_server
    }
  '';
in {
  users.groups.ci-cache = { };
  users.users.ci-cache = { isSystemUser = true; group = "ci-cache"; };
  systemd.services.ci-cache = {
    description = "Prepare the signed Spindle tool cache";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ config.nix.package ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "ci-cache";
      StateDirectory = "ci-cache";
      WorkingDirectory = dir;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      InaccessiblePaths = [ "-/nix/var/nix/daemon-socket" ];
      TimeoutStartSec = 120;
    };
    script = ''
      set -eu
      export HOME="$PWD" XDG_CACHE_HOME="$PWD/tmp/cache" NIX_CONF_DIR=/dev/null
      export NIX_CONFIG='experimental-features = nix-command
      trusted-public-keys = cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
      require-sigs = true
      fallback = false
      connect-timeout = 3
      download-attempts = 1'
      set -- ${lib.escapeShellArgs roots}
      cleanup() {
        if test -d tmp; then chmod -R u+w tmp; rm -rf tmp; fi
      }
      cleanup
      mkdir tmp
      trap cleanup EXIT
      mkdir -p public
      if ! test -d public/${generation}; then
        store="local?root=$PWD/tmp/store"
        sources=${lib.escapeShellArg (lib.concatStringsSep " " sources)}
        if test -d public/current; then sources="file://$PWD/public/current?priority=1 $sources"; fi
        nix-store --store "$store" --option substituters "$sources" --realise "$@"
        nix store verify --store "$store" --all --sigs-needed 1
        nix copy --from "$store" --to "file://$PWD/tmp/export?compression=zstd" "$@"
        mv tmp/export public/${generation}
      fi
      nix store verify --store "file://$PWD/public/${generation}" --sigs-needed 1 --recursive "$@"
      ln -s ${generation} tmp/ready
      mv -Tf tmp/ready public/current
    '';
  };
  # Only explicitly enrolled publishers get a network listener. Never forward
  # misses or expose the staging store to an HTTP client.
  systemd.services.ci-cache-http = lib.mkIf (peer != null) {
    wantedBy = [ "multi-user.target" ];
    after = [ "ci-cache.service" ];
    requires = [ "ci-cache.service" ];
    serviceConfig = {
      DynamicUser = true;
      ExecStart = "${pkgs.caddy}/bin/caddy run --adapter caddyfile --config ${server}";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
  networking.firewall.interfaces = lib.mkIf (peer != null) {
    ${peer.interface}.allowedTCPPorts = [ 5050 ];
  };
}
