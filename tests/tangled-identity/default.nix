{ callPackage, runCommand, bluesky-pds, nodejs_24, postgresql_16, iproute2, fetchgit, gitMinimal,
  bun, caddy, coredns, util-linux, chromium, nssTools, makeFontsConf, dejavu_fonts }:

let
  plc = callPackage ../../pkgs/plc-directory { };
  pocket = callPackage ./pocket.nix { };
  tangled = fetchgit {
    url = "https://tangled.org/tangled.org/core";
    rev = "5b2ec021026acb95fea1efdcab10e9300b47bfa3";
    hash = "sha256-LHnIziZFzFl2votL2+DB9c+xjZ6wjhBHM+WmE+AhwTg=";
  };
  forge = callPackage ./forge.nix { inherit tangled; };
  # Same Hydrant revision as Tangled's local stack. It also serves Slingshot's MiniDoc API.
  hydrantSrc = builtins.fetchTree {
    type = "git";
    url = "https://tangled.org/ptr.pet/hydrant";
    rev = "0128352f6b73d26e7ffaa5a79446ef556e452617";
    narHash = "sha256-fm0cuIyHjJTSvleJyLbT4E5KugtanuysL/oMOnGhN3I=";
  };
  hydrant = (callPackage "${hydrantSrc}/default.nix" { }).overrideAttrs {
    dontCargoUseSystemLibs = true;
    cargoBuildType = "debug";
    CARGO_PROFILE_DEV_DEBUG = 0;
    CARGO_PROFILE_DEV_OPT_LEVEL = 0;
    cargoBuildFlags = [ "--bin" "hydrant" "--no-default-features" "--features" "indexer_stream,firehose-diagnostics" ];
    # No resolv.conf in the sandbox. Resolve handles only via the real local PDS,
    # skipping DNS, HTTPS discovery and the hardcoded Bluesky fallback.
    postPatch = ''
      substituteInPlace src/resolver.rs \
        --replace-fail 'https://public.api.bsky.app/' 'http://127.0.0.1:3000/' \
        --replace-fail '        HandleSource::HttpsWellKnown,' ' ' \
        --replace-fail 'SystemHandleDns::new()' 'NoHandleDns' \
        --replace-fail $'#[cfg(test)]\nstruct NoHandleDns' 'struct NoHandleDns' \
        --replace-fail $'#[cfg(test)]\nimpl HandleDns for NoHandleDns' 'impl HandleDns for NoHandleDns'
    '';
  };
  probe = callPackage ./web { inherit tangled; };
  web = callPackage ./web/app.nix { inherit tangled; };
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
  cp -r ${bluesky-pds}/lib/pds server
  # Permit exactly the private web metadata URL, without following redirects.
  context=server/node_modules/@atproto/pds/dist/context.js
  chmod u+w "$(dirname "$context")" "$context"
  substituteInPlace "$context" --replace-fail '                safeFetch,' '
                safeFetch: (request, init) =>
                    request.method === "GET" && request.url === process.env.PILOT_CLIENT_ID
                      ? fetch(request.url, { redirect: "error", signal: request.signal })
                      : safeFetch(request, init),'
  pocket --init-db --db pocket.sqlite
  unshare -Urnm bash ${./network.sh} ${probe} ${plc}/lib/server.cjs
  touch "$out"
''
