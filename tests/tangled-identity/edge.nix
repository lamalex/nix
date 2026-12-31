{ pkgs, ... }:

# VM-only ingress. eth1 represents traffic already admitted by Tailscale;
# eth2 represents the LAN. No tailnet credentials or public DNS are used.
{
  imports = [ ../../hosts/nixos/Pakled/tangled.nix ];
  virtualisation = { memorySize = 3072; cores = 3; diskSize = 4096; vlans = [ 1 2 ]; };
  networking.interfaces.eth1.ipv4.addresses = [ { address = "192.0.2.1"; prefixLength = 24; } ];
  networking.interfaces.eth2.ipv4.addresses = [ { address = "198.51.100.1"; prefixLength = 24; } ];
  networking.firewall.interfaces.eth1 = { allowedTCPPorts = [ 53 443 ]; allowedUDPPorts = [ 53 ]; };
  networking.firewall.extraCommands = ''
    iptables -I INPUT ! -i eth1 -d 192.0.2.1 -p tcp -m multiport --dports 53,443 -j REJECT
    iptables -I INPUT ! -i eth1 -d 192.0.2.1 -p udp --dport 53 -j REJECT
  '';

  users.groups.edge.gid = 941;
  users.users.edge = { isSystemUser = true; group = "edge"; };
  systemd.tmpfiles.rules = [ "d /run/bridge 0750 root edge -" ];
  containers.tangled = {
    bindMounts."/run/bridge" = { hostPath = "/run/bridge"; isReadOnly = false; };
    config = { pkgs, ... }: {
      users.groups.edge.gid = 941;
      systemd.sockets.bridge = {
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          ListenStream = "/run/bridge/https";
          SocketMode = "0660";
          SocketGroup = "edge";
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

  # Start explicitly after bootstrap. Keep the CA pin and edge key on the
  # VM disk across boots, separate from the container's TLS state.
  systemd.services.edge = {
    path = [ pkgs.openssl ];
    serviceConfig = {
      User = "edge";
      StateDirectory = "edge";
      WorkingDirectory = "/var/lib/edge";
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      ExecStart = "${pkgs.nginx}/bin/nginx -p /var/lib/edge/ -c ${./nginx.conf} -e stderr";
    };
    preStart = ''
      umask 077
      if [ ! -e server.crt ]; then
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 \
          -subj /CN=VM-issuer -keyout ca.key -out ca.crt -addext basicConstraints=critical,CA:TRUE
        openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=git.launi.me \
          -keyout server.key -out server.csr \
          -addext subjectAltName=DNS:git.launi.me,DNS:index.git.launi.me,DNS:knot.git.launi.me,DNS:plc.git.launi.me,DNS:id.launi.me
        openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -copy_extensions copy -days 1 -out server.crt
      fi
    '';
  };
  systemd.services.edge-dns = {
    serviceConfig = {
      DynamicUser = true;
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      ExecStart = "${pkgs.dnsmasq}/bin/dnsmasq --no-daemon --no-hosts --no-resolv --bind-interfaces --listen-address=192.0.2.1 --conf-file=/run/edge-dns.conf --host-record=git.launi.me,index.git.launi.me,knot.git.launi.me,plc.git.launi.me,id.launi.me,192.0.2.1";
    };
  };
}
