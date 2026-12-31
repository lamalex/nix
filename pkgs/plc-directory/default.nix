{ stdenvNoCC, fetchzip, fetchYarnDeps, yarnConfigHook, nodejs, esbuild }:

# Same directory revision as Tangled's localinfra/pc/bin/setup.
stdenvNoCC.mkDerivation (final: {
  pname = "plc-directory";
  version = "0-unstable-f2ab751";
  src = fetchzip {
    url = "https://codeload.github.com/did-method-plc/did-method-plc/tar.gz/f2ab7516bac5bc0f3f86842fa94e996bd1b3815b";
    extension = "tar.gz";
    hash = "sha256-k8fReyh0HDmfHLZJ8VDt0T1JtMiZBRw161eoKrQcAqE=";
  };
  yarnOfflineCache = fetchYarnDeps {
    yarnLock = "${final.src}/yarn.lock";
    hash = "sha256-nUh+O1mgfIX/BoMJ0RuPmDTE+c4JsnKUngarXQQYOzs=";
  };
  nativeBuildInputs = [ yarnConfigHook nodejs esbuild ];
  buildPhase = ''
    esbuild packages/server/src/bin.ts --bundle --platform=node --external:pg-native \
      --alias:@did-plc/lib=./packages/lib/src/index.ts --outfile=server.cjs
  '';
  installPhase = ''
    install -Dm644 server.cjs "$out/lib/server.cjs"
  '';
})
