{ callPackage, runCommand, bluesky-pds, fetchgit }:

let
  plc = callPackage ../plc-directory { };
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
    cargoBuildFlags = [ "--bin" "hydrant" "--no-default-features" "--features" "indexer_stream,jetstream,firehose-diagnostics" ];
    # Resolve handles only via the real local PDS,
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
  web = callPackage ./web.nix { inherit tangled; };
  pds = runCommand "tangled-pds" { } ''
    cp -r ${bluesky-pds}/lib/pds "$out"
    # Permit exactly the private web metadata URL, without following redirects.
    context=$out/node_modules/@atproto/pds/dist/context.js
    chmod u+w "$(dirname "$context")" "$context"
    substituteInPlace "$context" --replace-fail '                safeFetch,' '
                  safeFetch: (request, init) =>
                      request.method === "GET" && request.url === process.env.PILOT_CLIENT_ID
                        ? fetch(request.url, { redirect: "error", signal: request.signal })
                        : safeFetch(request, init),'
  '';
in
{ inherit plc pocket tangled forge hydrant web pds; }
