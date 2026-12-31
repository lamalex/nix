{ writeShellApplication, writeText, python3, runCommand }:

let
  policy = writeText "tailnet.json" (builtins.toJSON (import ./policy.nix));
in
writeShellApplication {
  name = "tailnet";
  text = ''
    exec ${python3}/bin/python3 ${./tailnet.py} ${policy} "$@"
  '';
  passthru.tests = runCommand "tailnet-tests" { } ''
    cp ${./tailnet.py} tailnet.py
    cp ${./test_tailnet.py} test_tailnet.py
    cp ${policy} policy.json
    ${python3}/bin/python3 -m unittest -v
    touch "$out"
  '';
}
