{ testers, callPackage, lib }:

let
  inherit (callPackage ../pkgs/ci-tools.nix { }) hello busybox;
  cache = import ../modules/nixos/ci-cache.nix;
  publisher = address: tool: {
    imports = [ (cache {
      roots = [ tool.path ];
      sources = [ "file://${tool.seed}" ];
      peer = { inherit address; interface = "eth1"; };
    }) ];
    networking.interfaces.eth1.ipv4.addresses = [ { inherit address; prefixLength = 24; } ];
  };
in testers.runNixOSTest {
  name = "ci-cache";
  nodes.first = publisher "192.0.2.1" hello;
  nodes.second = publisher "192.0.2.2" busybox;
  nodes.worker = {
    imports = [ (cache {
      roots = [ hello.path busybox.path ];
      sources = [ "http://192.0.2.1:5050" "http://192.0.2.2:5050" ];
    }) ];
    networking.interfaces.eth1.ipv4.addresses = [ { address = "192.0.2.3"; prefixLength = 24; } ];
    systemd.services.ci-cache.wantedBy = lib.mkForce [ ];
  };
  testScript = ''
    start_all()
    root = "/var/lib/ci-cache/public/current"
    worker.wait_for_unit("multi-user.target")
    for ip in ["192.0.2.1", "192.0.2.2"]:
        worker.wait_until_succeeds(f"curl -fsS http://{ip}:5050/nix-cache-info", timeout=60)
        worker.fail(f"curl -fsS -X PUT -d bad http://{ip}:5050/nix-cache-info")
    worker.fail("curl -fsS http://192.0.2.1:5050/${builtins.substring 0 32 (baseNameOf busybox.path)}.narinfo")
    second.succeed(f"cd {root} && cp *.narinfo /tmp/original && sed -i '/^Sig:/d' *.narinfo")
    worker.fail("systemctl start ci-cache")
    worker.fail(f"test -e {root}")
    second.succeed(f"cd {root} && cat /tmp/original > $(echo *.narinfo) && mv nar missing")
    worker.fail("systemctl start ci-cache")
    worker.fail(f"test -e {root}")
    second.succeed(f"cd {root} && mv missing nar")
    worker.succeed("systemctl reset-failed ci-cache && systemctl start ci-cache")
    first.shutdown()
    second.shutdown()
    worker.shutdown()
    worker.start()
    worker.wait_for_unit("multi-user.target")
    worker.succeed("systemctl start ci-cache")
    worker.succeed(f"nix-store --store 'local?root=/tmp/guest' --option substituters file://{root} --realise ${hello.path} ${busybox.path}")
    assert worker.succeed("/tmp/guest${hello.path}/bin/hello").strip() == "Hello, world!"
    assert worker.succeed("/tmp/guest${busybox.path}/bin/busybox expr 13 + 29").strip() == "42"
  '';
}
