{
  lib,
  stdenvNoCC,
  fetchurl,
  undmg,
  sourceFile ? ./source.json,
}:

let
  source = lib.importJSON sourceFile;
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "rex";
  inherit (source) version;

  src = fetchurl {
    url = "https://blob.superlogical.com/public/rex-app/${source.channel or "snapshot"}/Rex-${finalAttrs.version}.dmg";
    inherit (source) hash;
  };

  nativeBuildInputs = [ undmg ];
  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  # Keep the signed app and its embedded server unchanged.
  dontFixup = true;

  installPhase = ''
    runHook preInstall

    appName=""
    for candidate in "Rex.app" "Rex Beta.app"; do
      if [[ -d "$candidate" ]]; then
        if [[ -n "$appName" ]]; then
          echo "Rex DMG contains multiple supported app bundles" >&2
          exit 1
        fi
        appName="$candidate"
      fi
    done
    if [[ -z "$appName" ]]; then
      echo "Rex DMG contains no supported app bundle" >&2
      exit 1
    fi

    mkdir -p "$out/Applications" "$out/bin"
    cp -a "$appName" "$out/Applications/"
    ln -s "$out/Applications/$appName/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex" "$out/bin/rex"

    runHook postInstall
  '';

  meta = {
    description = "Rex terminal workspace with a bundled local server and CLI";
    homepage = "https://www.superlogical.com/rex/docs/installation";
    license = lib.licenses.unfree;
    mainProgram = "rex";
    platforms = lib.platforms.darwin;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
})
