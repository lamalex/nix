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
  probe = callPackage ./web { inherit tangled; };
in
runCommand "tangled-identity" {
  nativeBuildInputs = [ nodejs_24 postgresql_16 iproute2 pocket forge gitMinimal ];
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
  # Pin one web client's metadata locally. Keep the PDS network guard for
  # every other URL, including alternate paths on the same hostname.
  cp -r ${bluesky-pds}/lib/pds server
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
