{ pkgs, callPackage, testers }:

let
  inherit (callPackage ../../pkgs/tangled { }) tangled web;
  probe = callPackage ./web { inherit tangled; entry = "persistent.mjs"; };
  check = pkgs.writeShellScript "check-tangled" ''
    set -eu
    export PATH=${pkgs.lib.makeBinPath [ pkgs.gitMinimal pkgs.nodejs_24 pkgs.nssTools ]}:$PATH
    export NODE_EXTRA_CA_CERTS=/root/ca.crt GIT_SSL_CAINFO=/root/ca.crt
    export WEB_ROOT=${web} CHROMIUM=${pkgs.chromium}/bin/chromium HOME=/root
    cd /root
    umask 077
    if [ "$1" = create ]; then
      mkdir -p .pki/nssdb .local/share/pki
      ln -s /root/.pki/nssdb .local/share/pki/nssdb
      certutil -N --empty-password -d sql:/root/.pki/nssdb
      certutil -A -d sql:/root/.pki/nssdb -n pilot -t 'C,,' -i ca.crt
    fi
    node ${probe} "$1"
  '';
in
testers.runNixOSTest {
  name = "tangled-services";
  nodes.machine = ./edge.nix;
  nodes.client = {
    virtualisation = { memorySize = 2048; cores = 2; vlans = [ 1 ]; };
    networking.interfaces.eth1.ipv4.addresses = [ { address = "192.0.2.2"; prefixLength = 24; } ];
    networking.nameservers = [ "192.0.2.1" ];
    networking.useDHCP = false;
    environment.systemPackages = [ pkgs.dig ];
    system.extraDependencies = [ check ];
  };
  nodes.lan = {
    virtualisation.vlans = [ 2 ];
    networking.interfaces.eth1.ipv4.addresses = [ { address = "198.51.100.2"; prefixLength = 24; } ];
    environment.systemPackages = [ pkgs.dig ];
  };
  testScript = ''
    start_all()
    lan.wait_for_unit("network.target")
    lan.succeed("ip route replace 192.0.2.1 via 198.51.100.1")
    client.wait_for_unit("network.target")
    run = "nixos-container run tangled -- "
    for phase in ["create", "restore"]:
        machine.wait_for_unit("container@tangled.service")
        machine.wait_until_succeeds(run + "curl -fsS --cacert /run/tangled/root.crt https://id.launi.me/xrpc/_health", timeout=90)
        links = machine.succeed(run + "ip -o link show").splitlines()
        assert [link.split(":")[1].strip() for link in links] == ["lo"], links
        if phase == "create":
            machine.fail(run + "systemctl is-active knot")
            machine.fail("systemctl is-active tangled-https tangled-dns")
            machine.succeed(run + "systemctl start tangled-bootstrap")
            machine.succeed("systemctl start tangled-pin test-cert")
            cert = "/var/lib/acme/git.launi.me"
            machine.succeed(f"mv {cert}/ca.crt {cert}/saved && cp /var/lib/tangled-ingress/upstream.crt {cert}/ca.crt")
            machine.fail("systemctl start tangled-https")
            machine.succeed(f"mv {cert}/saved {cert}/ca.crt && systemctl restart tangled-https tangled-dns")
            machine.succeed(run + "cat /var/lib/tangled-keys/pilot.json > /tmp/shared/pilot.json")
            client.succeed("install -m600 /tmp/shared/pilot.json /root/pilot.json && rm /tmp/shared/pilot.json")
            checksums = machine.succeed(run + "sh -c 'cd /var/lib/tangled-keys && sha256sum pds knot bobbin admin pilot.json'")
        machine.succeed(run + "stat -c %a /var/lib/tangled-keys | grep -x 700")
        assert checksums == machine.succeed(run + "sh -c 'cd /var/lib/tangled-keys && sha256sum pds knot bobbin admin pilot.json'")
        machine.wait_for_unit("tangled-dns.service")
        machine.wait_for_unit("tangled-https.service")
        client.succeed("dig +tcp +short @192.0.2.1 git.launi.me | grep -Fx 192.0.2.1")
        machine.fail("curl -ksS --connect-timeout 2 --resolve git.launi.me:443:192.0.2.1 https://git.launi.me/")
        client.wait_for_open_port(443, addr="192.0.2.1", timeout=20)
        if phase == "create":
            machine.succeed(f"cp {cert}/ca.crt /tmp/shared/ca.crt")
            client.succeed("cp /tmp/shared/ca.crt /root/")
        lan.succeed("ping -c1 198.51.100.1")
        for ip in ["198.51.100.1", "192.0.2.1"]:
            lan.fail(f"curl -ksS --connect-timeout 2 --resolve git.launi.me:443:{ip} https://git.launi.me/")
            lan.fail(f"dig +time=1 +tries=1 @{ip} git.launi.me")
            lan.fail(f"dig +tcp +time=1 +tries=1 @{ip} git.launi.me")
        curl = "curl -sS --cacert /root/ca.crt -o /dev/null -w '%{http_code}' "
        for url in ["id.launi.me/xrpc/com.atproto.server.createAccount", "plc.git.launi.me/did:plc:test", "index.git.launi.me/xrpc/_health"]:
            assert client.succeed(curl + "-X POST https://" + url) == "403"
        assert client.succeed(curl + "-H 'Host: id.launi.me' https://git.launi.me/") == "421"
        print(client.succeed("${check} " + phase, timeout=150))
        if phase == "create":
            machine.shutdown()
            machine.start()
  '';
}
