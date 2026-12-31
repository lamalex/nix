{ pkgs, lib, spindlePackages, guestMemory, ... }:

let
  packages = ../../../pkgs/tangled;
  inherit (pkgs.callPackage packages { }) plc pds forge hydrant pocket web;
  origin = "https://jj.launi.me";
  index = "https://index.jj.launi.me";
  identity = "https://id.launi.me";
  directory = "https://plc.jj.launi.me";
  ca = "/run/tangled/root.crt";
  # A separate listener so a guest cannot reach the other virtual hosts,
  # even by changing the TLS server name or HTTP Host header.
  caddyfile = pkgs.writeText "Caddyfile" (builtins.readFile (packages + "/Caddyfile") + ''
    http://127.0.0.1:5050 {
      root * /srv/ci-cache/current
      file_server
    }
    https://knot.jj.launi.me:8443 {
      bind unix//run/tangled/checkout.sock|0666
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
        reverse_proxy @refs 127.0.0.1:5555 {
          rewrite {path}?service=git-upload-pack
        }
        reverse_proxy @fetch 127.0.0.1:5555
        respond 403
      }
    }
  '');
  services = (import ./spindle.nix { inherit pkgs spindlePackages guestMemory origin directory ca; }) // {
    plc = {
      after = [ "postgresql-setup.service" ];
      requires = [ "postgresql-setup.service" ];
      environment = {
        DATABASE_URL = "postgresql://plc@localhost/plc?host=/run/postgresql";
        PORT = "2582";
      };
      serviceConfig.ExecStart = "${pkgs.nodejs_24}/bin/node ${plc}/lib/server.cjs";
    };
    pds = {
      after = [ "plc.service" ];
      environment = {
        PDS_HOSTNAME = "id.launi.me";
        PDS_SERVICE_HANDLE_DOMAINS = ".launi.me";
        PDS_PORT = "3000";
        PDS_DATA_DIRECTORY = "/var/lib/pds/data";
        PDS_BLOBSTORE_DISK_LOCATION = "/var/lib/pds/blocks";
        PDS_DID_PLC_URL = directory;
        PDS_INVITE_REQUIRED = "true";
        PILOT_CLIENT_ID = "${origin}/oauth-client-metadata.json";
        LOG_ENABLED = "false";
      };
      preStart = "mkdir -p data blocks";
      serviceConfig = {
        EnvironmentFile = "/var/lib/tangled-keys/pds";
        ExecStart = "${pkgs.nodejs_24}/bin/node ${pds}/index.ts";
      };
    };
    hydrant = {
      after = [ "pds.service" ];
      environment = {
        HYDRANT_API_BIND = "127.0.0.1:3002";
        HYDRANT_DATABASE_PATH = "/var/lib/hydrant/hydrant.db";
        HYDRANT_PLC_URL = directory;
        HYDRANT_RELAY_HOSTS = "pds::${identity}";
        HYDRANT_CRAWLER_URLS = "list_repos::${identity}";
        HYDRANT_ALLOW_PRIVATE_NETWORKS = "true";
        HYDRANT_VERIFY_SIGNATURES = "full";
        HYDRANT_FILTER_COLLECTIONS = "org.tangled.*";
      };
      serviceConfig.ExecStart = "${hydrant}/bin/hydrant";
    };
    pocket = {
      preStart = ''
        if [ ! -e pocket.sqlite ]; then ${pocket}/bin/pocket --init-db --db pocket.sqlite; fi
      '';
      serviceConfig.ExecStart = "${pocket}/bin/pocket --db pocket.sqlite --addr 127.0.0.1:3001 --domain pocket.example.org --minidoc-url ${index}/xrpc/blue.microcosm.identity.resolveMiniDoc";
    };
    bobbin = {
      after = [ "hydrant.service" "pocket.service" ];
      environment = {
        BOBBIN_BIND = "127.0.0.1:8090";
        BOBBIN_SERVICE_DID = "did:web:index.jj.launi.me";
        BOBBIN_PRIVATE_SYNC_SERVICE_ENDPOINT = index;
        BOBBIN_SLINGSHOT_URL = "http://127.0.0.1:3002";
        BOBBIN_HYDRANT_URL = "http://127.0.0.1:3002";
        BOBBIN_POCKET_URL = "http://127.0.0.1:3001";
        BOBBIN_POCKET_SERVICE_DID = "did:web:jj.launi.me";
        BOBBIN_VIEWER_ORIGINS = origin;
        BOBBIN_CORS_ORIGINS = origin;
        BOBBIN_LOG = "warn";
      };
      serviceConfig = {
        EnvironmentFile = "/var/lib/tangled-keys/bobbin";
        ExecStart = "${forge}/bin/bobbin";
      };
    };
    knot = {
      after = [ "plc.service" ];
      # No default administrator. The operator registers the first account
      # and supplies its DID before starting Knot.
      unitConfig.ConditionPathExists = "/var/lib/tangled-keys/admin";
      path = [ pkgs.gitMinimal ];
      preStart = "mkdir -p repositories lfs keys";
      environment = {
        KNOT_HOSTNAME = "knot.jj.launi.me";
        KNOT_CONTACT_EMAIL = "admin@example.org";
        KNOT_LISTEN_ADDR = "127.0.0.1:5555";
        KNOT_SSH_LISTEN_ADDR = "127.0.0.1:2222";
        KNOT_INTERNAL_LISTEN_ADDR = "127.0.0.1:5444";
        KNOT_TLS_HTTP3 = "false";
        KNOT_SCAN_PATH = "/var/lib/knot/repositories";
        KNOT_LFS_STORE_PATH = "/var/lib/knot/lfs";
        KNOT_SSH_HOST_KEY_FILE = "/var/lib/knot/keys/host";
        KNOT_SEALED_KEY_FILE = "/var/lib/knot/keys/sealed";
        KNOT_MASTER_KEY_ENV = "KNOT_MASTER_KEY";
        KNOT_APPVIEW_ENDPOINT = origin;
        KNOT_GIT_OBJECT_FORMAT = "sha1";
        KNOT_CRAWLERS = "";
        KNOT_SYNC_INDEXERS = "[]";
        KNOT_ADMISSION = "closed";
        KNOT_SOCIAL_FOSTER_URL = "";
        KNOT_PLC_DIRECTORY = directory;
        KNOT_HTTP_BLOCK_PRIVATE_ADDRESSES = "false";
      };
      serviceConfig = {
        EnvironmentFile = [ "/var/lib/tangled-keys/knot" "/var/lib/tangled-keys/admin" ];
        ExecStart = "${forge}/bin/knot-server";
      };
    };
    tangled-web = {
      after = [ "bobbin.service" ];
      environment = {
        HOST = "127.0.0.1";
        PORT = "18464";
        ORIGIN = origin;
        NODE_ENV = "production";
        BOBBIN_URL = index;
        PRIMARY_KNOT = "knot.jj.launi.me";
        PRIMARY_SPINDLE = "mill.jj.launi.me";
        BLOB_URL = origin;
        AVATAR_URL = origin;
        CAMO_URL = origin;
        OGRE_URL = origin;
        ACTIVITY_URL = origin;
        POCKET_SERVICE_DID = "did:web:jj.launi.me";
        DELIBERI_URL = "https://notify.jj.launi.me";
        MIGRATOR_URL = "https://import.jj.launi.me";
        TANGLED_SITES_URL = "https://sites.jj.launi.me";
        HYDRANT_SUBSCRIBE_URL = "ws://127.0.0.1:3002/subscribe";
        LOOKUP_CACHE_TTL_MS = "0";
      };
      serviceConfig.ExecStart = "${pkgs.bun}/bin/bun ${web}/build/index.js";
    };
  };
in
{
  system.stateVersion = "26.05";
  # Pakled builds and updates the container. It needs no package manager.
  nix.enable = false;
  networking.useHostResolvConf = false;
  networking.nameservers = [ "127.0.0.1" ];
  services.coredns = { enable = true; config = builtins.readFile (packages + "/Corefile"); };
  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_16;
    ensureDatabases = [ "plc" ];
    ensureUsers = [ { name = "plc"; ensureDBOwnership = true; } ];
    settings.listen_addresses = lib.mkForce "";
  };

  # Spindle's disk store writes 0600 files. Both trusted daemons need the
  # same UID for log replay; workflow commands run only inside the guest.
  systemd.tmpfiles.rules = [ "d /var/lib/spindle-artifacts 0700 spindle spindle -" ];
  # Deliver only the current public CA, never its key or a host filesystem mount.
  systemd.sockets.spindle-ca.socketConfig = {
    ListenStream = "/run/spindle-ca.sock";
    SocketUser = "spindle";
    SocketMode = "0600";
    Accept = true;
  };
  users.groups = lib.mapAttrs (_: _: { }) (removeAttrs services [ "spindle-executor" ]);
  users.users = lib.mapAttrs (name: _: { isSystemUser = true; group = name; }) (removeAttrs services [ "spindle-executor" ]);
  systemd.services = lib.mapAttrs (name: unit: lib.mkMerge [ unit {
    wantedBy = [ "multi-user.target" ];
    after = [ "tangled-keys.service" "tangled-tls.service" "coredns.service" ];
    requires = [ "tangled-keys.service" ];
    wants = [ "tangled-tls.service" "coredns.service" ];
    environment = { SSL_CERT_FILE = ca; NODE_EXTRA_CA_CERTS = ca; HOME = "/var/lib/${name}"; };
    serviceConfig = {
      User = if name == "spindle-executor" then "spindle" else name;
      StateDirectory = name;
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/${name}";
      UMask = "0077";
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
    };
  } ]) services // {
    "spindle-ca@".serviceConfig = {
      DynamicUser = true;
      StandardInput = "socket";
      StandardOutput = "inherit";
      ExecStart = "${pkgs.coreutils}/bin/cat ${ca}";
    };
    # Explicit operator action only. Neither the password nor the admin DID
    # is baked into the system generation.
    tangled-bootstrap = {
      requires = [ "pds.service" "plc.service" ];
      after = [ "pds.service" "plc.service" ];
      unitConfig.ConditionPathExists = "!/var/lib/tangled-keys/admin";
      environment.NODE_EXTRA_CA_CERTS = ca;
      serviceConfig = {
        Type = "oneshot";
        WorkingDirectory = "/var/lib/tangled-keys";
        UMask = "0077";
        ExecStart = "${pkgs.nodejs_24}/bin/node ${./bootstrap.mjs}";
        ExecStartPost = "${pkgs.systemd}/bin/systemctl --no-block start knot.service spindle.service spindle-executor.service";
      };
    };
    tangled-keys = {
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "tangled-keys";
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/tangled-keys";
        UMask = "0077";
      };
      script = ''
        if [ -e initialized ]; then
          test -s pds && test -s knot && test -s bobbin || exit 1
          exit 0
        fi
        ${pkgs.python3.withPackages (p: [ p.base58 ])}/bin/python <<'PY'
        import base58, base64, secrets
        with open('pds', 'x') as f:
            for name in ['JWT_SECRET', 'ADMIN_PASSWORD', 'PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX']:
                print('PDS_' + name + '=' + secrets.token_hex(32), file=f)
        with open('knot', 'x') as f:
            print('KNOT_MASTER_KEY=' + base64.b64encode(secrets.token_bytes(32)).decode(), file=f)
        with open('bobbin', 'x') as f:
            print('BOBBIN_PRIVATE_SYNC_PRIVATE_KEY=z' + base58.b58encode(b'\x81\x26' + secrets.token_bytes(32)).decode(), file=f)
        PY
        touch initialized
      '';
    };
    tangled-tls = {
      environment.XDG_DATA_HOME = "/var/lib/tangled-tls";
      serviceConfig = {
        DynamicUser = true;
        StateDirectory = "tangled-tls";
        StateDirectoryMode = "0700";
        RuntimeDirectory = "tangled";
        AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
        ExecStart = "${pkgs.caddy}/bin/caddy run --adapter caddyfile --config ${caddyfile}";
        Restart = "always";
      };
      postStart = ''
        root=/var/lib/tangled-tls/caddy/pki/authorities/local/root.crt
        until test -s "$root"; do sleep 0.1; done
        install -m 0644 "$root" ${ca}
      '';
    };
  };
}
