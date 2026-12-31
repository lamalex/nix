{ callPackage, runCommand, nodejs_24, postgresql_16, iproute2, gitMinimal,
  bun, caddy, coredns, util-linux, chromium, nssTools, makeFontsConf, dejavu_fonts }:

let
  inherit (callPackage ../../pkgs/tangled { }) plc pocket tangled forge hydrant web pds;
  probe = callPackage ./web { inherit tangled; };
in
runCommand "tangled-identity" {
  WEB_ROOT = web;
  CHROMIUM = "${chromium}/bin/chromium";
  FONTCONFIG_FILE = makeFontsConf { fontDirectories = [ dejavu_fonts ]; };
  nativeBuildInputs = [ nodejs_24 postgresql_16 iproute2 pocket forge hydrant gitMinimal bun caddy coredns util-linux nssTools ];
  preferLocalBuild = true;
} ''
  # Only run the test inside a Linux build sandbox with loopback alone.
  test "$(ip -o link show | cut -d: -f2)" = ' lo'
  mkdir data blocks repositories lfs keys
  ln -s ${pds} server
  cp ${../../pkgs/tangled/Caddyfile} Caddyfile
  cp ${../../pkgs/tangled/Corefile} Corefile
  pocket --init-db --db pocket.sqlite
  unshare -Urnm bash ${./network.sh} ${probe} ${plc}/lib/server.cjs
  touch "$out"
''
