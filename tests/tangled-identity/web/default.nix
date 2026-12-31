{ fetchgit, importNpmLock, nodejs_24, runCommand, esbuild }:

let
  tangled = fetchgit {
    url = "https://tangled.org/tangled.org/core";
    rev = "5b2ec021026acb95fea1efdcab10e9300b47bfa3";
    hash = "sha256-LHnIziZFzFl2votL2+DB9c+xjZ6wjhBHM+WmE+AhwTg=";
  };
  deps = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    nodejs = nodejs_24;
  };
in
runCommand "tangled-web-probe.mjs" { nativeBuildInputs = [ esbuild ]; } ''
  export NODE_PATH=${deps}/node_modules
  esbuild ${../.}/probe.mjs --alias:#lib=${tangled}/web/src/lib \
    --tsconfig-raw='{}' --platform=node --format=esm --bundle --outfile="$out"
''
