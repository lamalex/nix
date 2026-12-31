{ callPackage, runCommand, bluesky-pds, nodejs_24, postgresql_16, iproute2, fetchgit, gitMinimal, cacert }:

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
in
runCommand "tangled-identity" {
  nativeBuildInputs = [ nodejs_24 postgresql_16 iproute2 pocket forge hydrant gitMinimal ];
  SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  preferLocalBuild = true;
} ''
  # Only run the test inside a Linux build sandbox with loopback alone.
  test "$(ip -o link show | cut -d: -f2)" = ' lo'
  export PGDATA="$TMPDIR/postgres" PGHOST="$TMPDIR"
  initdb -U plc --locale=C --encoding=UTF8 --auth=trust >/dev/null
  pg_ctl -o "-k $PGHOST -h 127.0.0.1" -l "$TMPDIR/postgres.log" start
  trap 'pg_ctl -m fast stop' EXIT
  createdb -U plc plc
  mkdir data blocks repositories lfs keys
  cp -r ${bluesky-pds}/lib/pds server
  # Advertise the sandbox PDS transport for backfills while retaining its HTTPS OAuth issuer.
  createAccount=server/node_modules/@atproto/pds/dist/api/com/atproto/server/createAccount.js
  chmod u+w "$(dirname "$createAccount")" "$createAccount"
  substituteInPlace "$createAccount" --replace-fail 'pds: ctx.cfg.service.publicUrl,' 'pds: "http://127.0.0.1:3000",'
  # Pin one web client's metadata locally. Keep the PDS network guard for
  # every other URL, including alternate paths on the same hostname.
  context=server/node_modules/@atproto/pds/dist/context.js
  chmod u+w "$(dirname "$context")" "$context"
  substituteInPlace "$context" --replace-fail '                safeFetch,' '
                safeFetch: (request, init) =>
                    request.method === "GET" && request.url === process.env.PILOT_CLIENT_ID
                      ? Promise.resolve(Response.json(JSON.parse(process.env.PILOT_METADATA)))
                      : safeFetch(request, init),'
  pocket --init-db --db pocket.sqlite
  node ${probe} ${plc}/lib/server.cjs
  touch "$out"
''
