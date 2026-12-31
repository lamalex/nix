{ tangled, importNpmLock, nodejs_24, runCommand, esbuild }:

let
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
