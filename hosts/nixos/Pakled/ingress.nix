{ address, interface, testCA ? null }:
{ config, lib, pkgs, ... }:
let
  domain = "jj.launi.me";
  aliases = [ "index.jj.launi.me" "knot.jj.launi.me" "plc.jj.launi.me" "id.launi.me" "mill.jj.launi.me" "s3.jj.launi.me" ];
  names = [ domain ] ++ aliases;
  cert = "/var/lib/acme/${domain}";
  trust = if testCA == null then "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt" else testCA;
  pin = "/var/lib/tangled-ingress";
  # s3 has its own server block: S3 methods and log-sized uploads.
  nginx = pkgs.replaceVars ./nginx.conf {
    inherit address;
    names = lib.concatStringsSep " " (lib.remove "s3.jj.launi.me" names);
  };
  listener = {
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" "firewall.service" "container@tangled.service" "tailscaled.service" ];
    requires = [ "firewall.service" ];
    unitConfig = { ConditionPathExists = "${pin}/dns.conf"; StartLimitIntervalSec = 0; };
    serviceConfig = {
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Restart = "on-failure";
      RestartSec = 10;
    };
  };
in {
  options.services.tangledIngress.enable = lib.mkEnableOption "Pakled's private Tangled gateway";
  config = lib.mkIf config.services.tangledIngress.enable {
    security.acme = lib.mkIf (testCA == null) {
      acceptTerms = true;
      certs.${domain} = {
        email = "dev@launi.me";
        extraDomainNames = aliases;
        # P-256 is on the accelerated post-quantum migration list; P-384 is not.
        keyType = "ec384";
        group = "tangled-edge";
        dnsProvider = "cloudflare";
        # The tailnet resolver deliberately cannot resolve public ACME TXT records.
        dnsResolver = "1.1.1.1:53";
        credentialFiles.CF_DNS_API_TOKEN_FILE = "/var/lib/secrets/tangled-cloudflare-token";
        reloadServices = [ "tangled-https.service" ];
      };
    };

    networking.firewall = {
      interfaces.${interface} = { allowedTCPPorts = [ 53 443 ]; allowedUDPPorts = [ 53 ]; };
      # Linux can accept traffic for a local address on a different interface.
      extraCommands = ''
        iptables -I INPUT ! -i ${interface} -d ${address} -p tcp -m multiport --dports 53,443 -j REJECT
        iptables -I INPUT ! -i ${interface} -d ${address} -p udp --dport 53 -j REJECT
      '';
      extraStopCommands = ''
        iptables -D INPUT ! -i ${interface} -d ${address} -p tcp -m multiport --dports 53,443 -j REJECT || true
        iptables -D INPUT ! -i ${interface} -d ${address} -p udp --dport 53 -j REJECT || true
      '';
    };

    users.groups.tangled-edge.gid = 941;
    users.users.tangled-edge = { isSystemUser = true; group = "tangled-edge"; };
    systemd.tmpfiles.rules = [ "d /run/tangled-bridge 0750 root tangled-edge -" ];
    containers.tangled = {
      bindMounts."/run/tangled-bridge" = { hostPath = "/run/tangled-bridge"; isReadOnly = false; };
      config = { pkgs, ... }: {
        users.groups.tangled-edge.gid = 941;
        systemd.sockets.bridge = {
          wantedBy = [ "sockets.target" ];
          socketConfig = {
            ListenStream = "/run/tangled-bridge/https";
            SocketMode = "0660";
            SocketGroup = "tangled-edge";
            RemoveOnStop = true;
          };
        };
        systemd.services.bridge = {
          after = [ "tangled-tls.service" ];
          serviceConfig = {
            DynamicUser = true;
            ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:443";
          };
        };
      };
    };

    # Explicit once, after bootstrap. Never silently trust a new container CA.
    systemd.services.tangled-pin = {
      after = [ "container@tangled.service" ];
      requires = [ "container@tangled.service" ];
      unitConfig.ConditionPathExists = "!${pin}/dns.conf";
      serviceConfig = { Type = "oneshot"; StateDirectory = "tangled-ingress"; WorkingDirectory = pin; };
      script = ''
        run() { /run/current-system/sw/bin/nixos-container run tangled -- "$@"; }
        admin=$(run cat /var/lib/tangled-keys/admin)
        [[ $admin =~ ^KNOT_ADMINS=(did:plc:[a-z2-7]{24})$ ]] || exit 1
        echo "txt-record=_atproto.alex.launi.me,did=''${BASH_REMATCH[1]}" > dns.tmp
        run cat /run/tangled/root.crt > ca.tmp
        ${pkgs.openssl}/bin/openssl x509 -in ca.tmp -out upstream.crt
        mv dns.tmp dns.conf
      '';
    };

    systemd.services.tangled-https = lib.mkMerge [ listener {
      preStart = ''
        for host in ${lib.escapeShellArgs names}; do
          ${pkgs.openssl}/bin/openssl verify -purpose sslserver -verify_hostname "$host" \
            -CAfile ${trust} -untrusted ${cert}/chain.pem ${cert}/fullchain.pem
        done
      '';
      serviceConfig = {
        User = "tangled-edge";
        StateDirectory = "tangled-edge";
        WorkingDirectory = "/var/lib/tangled-edge";
        ExecStart = "${pkgs.nginx}/bin/nginx -p /var/lib/tangled-edge/ -c ${nginx} -e stderr";
      };
    } ];
    systemd.services.tangled-dns = lib.mkMerge [ listener {
      serviceConfig = {
        DynamicUser = true;
        ExecStart = "${pkgs.dnsmasq}/bin/dnsmasq --no-daemon --no-hosts --no-resolv --bind-interfaces --listen-address=${address} --conf-file=${pin}/dns.conf --host-record=${lib.concatStringsSep "," names},${address}";
      };
    } ];
  };
}
