{ inputs, pkgs, ... }:

# A remote Spindle executor for Pakled's mill. Jobs run in KVM microVMs with
# no NIC. Guests reach only this host's filtered Knot relay, its local CA and
# its read-only tool cache, each over a per-job VSOCK socket.
let
  spindlePackages = inputs.tangled.packages.x86_64-linux;
  bin = "${spindlePackages.spindle}/bin/spindle";
  run = "/run/spindle-checkout";
  ca = "${run}/root.crt";
  inherit (import ../../../pkgs/tangled/spindle-guest.nix {
    inherit pkgs spindlePackages;
    caSocket = "/run/spindle-ca.sock";
    checkoutSocket = "${run}/checkout.sock";
  }) hypervisor images;
  inherit (pkgs.callPackage ../../../pkgs/ci-tools.nix { }) hello;

  # The guest's Git trusts only this listener's local CA. It forwards the two
  # read-only Git requests to Pakled's gateway, which presents a public
  # certificate, so Tellar never holds a key for a jj.launi.me name.
  caddyfile = pkgs.writeText "spindle-checkout.Caddyfile" ''
    {
      admin off
      local_certs
      skip_install_trust
      auto_https disable_redirects
    }
    https://knot.jj.launi.me:8443 {
      bind unix/${run}/checkout.sock|0666
      @refs {
        method GET
        path_regexp refs ^/did:plc:[a-z2-7]+/info/refs$
        query service=git-upload-pack
      }
      @fetch {
        method POST
        path_regexp fetch ^/did:plc:[a-z2-7]+/git-upload-pack$
      }
      route {
        reverse_proxy @refs https://knot.jj.launi.me {
          rewrite {path}?service=git-upload-pack
        }
        reverse_proxy @fetch https://knot.jj.launi.me
        respond 403
      }
    }
  '';

  # Copied by hand from Pakled, never in Git or the Nix store:
  #   token: the `tellar` executor token from the mill's state.
  #   artifacts: Tellar's Garage key, endpoint and bucket (garage-setup).
  token = "/var/lib/secrets/spindle-executor.token";
  artifacts = "/var/lib/secrets/spindle-artifacts.env";
in
{
  # Build the same signed tool replica Pakled serves, and serve it on loopback
  # only. Spindle's guest proxy is the only client.
  imports = [ (import ../../../modules/nixos/ci-cache.nix {
    roots = [ hello.path ];
    sources = [ "file://${hello.seed}" ];
    peer = { address = "127.0.0.1"; interface = "lo"; };
  }) ];

  users.groups.spindle = { };
  users.users.spindle = { isSystemUser = true; group = "spindle"; };

  systemd.tmpfiles.rules = [ "d /var/lib/secrets 0700 root root -" ];

  systemd.services.spindle-checkout = {
    description = "Filtered Knot checkout relay for Spindle guests";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" "tailscaled.service" ];
    environment.XDG_DATA_HOME = "/var/lib/spindle-checkout";
    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "spindle-checkout";
      StateDirectoryMode = "0700";
      RuntimeDirectory = "spindle-checkout";
      RuntimeDirectoryMode = "0755";
      ExecStart = "${pkgs.caddy}/bin/caddy run --adapter caddyfile --config ${caddyfile}";
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
    };
    postStart = ''
      root=/var/lib/spindle-checkout/caddy/pki/authorities/local/root.crt
      until test -s "$root"; do sleep 0.1; done
      install -m 0644 "$root" ${ca}
    '';
  };

  # Deliver only the relay's public CA, never its key.
  systemd.sockets.spindle-ca = {
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "/run/spindle-ca.sock";
      SocketUser = "spindle";
      SocketMode = "0600";
      Accept = true;
    };
  };
  systemd.services."spindle-ca@".serviceConfig = {
    DynamicUser = true;
    StandardInput = "socket";
    StandardOutput = "inherit";
    ExecStart = "${pkgs.coreutils}/bin/cat ${ca}";
  };

  systemd.services.spindle-executor = {
    description = "Spindle executor for Pakled's mill";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" "spindle-checkout.service" "spindle-ca.socket" ];
    after = [ "network-online.target" "tailscaled.service" "ci-cache-http.service" "spindle-checkout.service" "spindle-ca.socket" ];
    requires = [ "ci-cache-http.service" ];
    unitConfig = {
      ConditionPathExists = [ token artifacts ];
      StartLimitIntervalSec = 0;
    };
    path = [ hypervisor pkgs.e2fsprogs pkgs.gitMinimal pkgs.zstd ];
    environment = {
      HOME = "/var/lib/spindle-executor";
      SPINDLE_ROLE = "executor";
      SPINDLE_SERVER_HOSTNAME = "tellar";
      SPINDLE_SERVER_LISTEN_ADDR = "127.0.0.1:6556";
      SPINDLE_SERVER_METRICS_LISTEN_ADDR = "127.0.0.1:9092";
      SPINDLE_SERVER_LOG_DIR = "logs";
      SPINDLE_SERVER_MAX_JOB_COUNT = "1";
      SPINDLE_MILL_URL = "wss://mill.jj.launi.me/mill";
      SPINDLE_MILL_LABELS = "linux";
      SPINDLE_MILL_SEATS = "1";
      # The mill reads finished logs from Garage on Pakled, so every
      # executor uploads them there.
      SPINDLE_MILL_ARTIFACT_STORE = "s3";
      SPINDLE_NIX_CACHE_READ_URLS = "http://127.0.0.1:5050";
      SPINDLE_MICROVM_PIPELINES_IMAGE_DIR = "${images}";
      SPINDLE_MICROVM_PIPELINES_DEFAULT_IMAGE = "alpine";
      SPINDLE_MICROVM_PIPELINES_OVERLAY_DIR = "/var/lib/spindle-executor";
      SPINDLE_MICROVM_PIPELINES_SNAPSHOTS = "false";
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_MEMORY_MIB = "2048";
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_VCPUS = "2";
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_DISK_MIB = "4096";
    };
    serviceConfig = {
      User = "spindle";
      Group = "spindle";
      SupplementaryGroups = [ "kvm" ];
      StateDirectory = "spindle-executor";
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/spindle-executor";
      EnvironmentFile = artifacts;
      LoadCredential = "token:${token}";
      UMask = "0077";
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      InaccessiblePaths = [ "-/var/lib/secrets" ];
    };
    script = ''
      ${pkgs.curl}/bin/curl -fsS http://127.0.0.1:5050/nix-cache-info >/dev/null
      export SPINDLE_MILL_SHARED_SECRET="$(cat "$CREDENTIALS_DIRECTORY/token")"
      exec ${bin} run
    '';
  };
}
