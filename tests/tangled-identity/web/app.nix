{ stdenvNoCC, pnpm_11, nodejs_24, bun, fetchPnpmDeps, fetchurl, pnpmConfigHook, tangled }:

let
  upstream = builtins.getFlake "git+https://tangled.org/tangled.org/core?rev=${tangled.rev}";
  assets = upstream.packages.x86_64-linux.web-static-files;
  timelineImage = fetchurl {
    url = "https://assets.tangled.network/yearbook/2026/lines.webp";
    hash = "sha256-3HAKSemkeUEdX9hat0FKba0XM7xzTZCG6H6tFMvgmJE=";
  };
in
stdenvNoCC.mkDerivation (final: {
  pname = "tangled-web-pilot";
  version = "unstable-${builtins.substring 0 7 tangled.rev}";
  src = tangled;
  sourceRoot = "${tangled.name}/web";
  nativeBuildInputs = [ nodejs_24 pnpm_11 pnpmConfigHook bun ];
  pnpmDeps = fetchPnpmDeps {
    inherit (final) pname version src sourceRoot;
    pnpm = pnpm_11;
    fetcherVersion = 5;
    hash = "sha256-P2A5xHSXCalZYg63MKUbVD1zmxjET3n2uDfDtc9t/dc=";
  };
  env = {
    VITE_FRONTEND_COMMIT = tangled.rev;
    VITE_OAUTH_CLIENT_ID = "https://git.example.org/oauth-client-metadata.json";
    VITE_OAUTH_REDIRECT_URI = "https://git.example.org/oauth/callback";
    VITE_PLC_DIRECTORY_URL = "https://plc.example.com";
    VITE_HANDLE_RESOLVER_URL = "https://identity.example.com";
  };
  buildPhase = ''
    cp -r --no-preserve=mode ${assets}/* static/
    # The signed-in timeline otherwise loads this image from the public CDN.
    cp --no-preserve=mode ${timelineImage} static/lines.webp
    substituteInPlace src/lib/components/timeline/YearbookInvite.svelte \
      --replace-fail 'yearbookAsset("lines.webp")' '"/lines.webp"'
    # No Deliberi in this pilot. Don't request newsletter or notification grants.
    substituteInPlace src/lib/oauth-client-metadata.ts \
      --replace-fail 'if (!service) return [];' 'if (!service || service === "deliberi") return [];'
    # The PDS cannot proxy to loopback. Use the existing direct service-token
    # path for Bobbin, keeping the same pinned audience as the OAuth grant.
    substituteInPlace src/lib/api/client.ts \
      --replace-fail 'const aud = notificationAudience ??' 'const aud = (service === "bobbin" ? proxy : undefined) ?? notificationAudience ??' \
      --replace-fail '!privateNotification &&' 'service !== "bobbin" && !privateNotification &&'
    pnpm run build
  '';
  installPhase = ''
    mkdir -p $out
    # pnpm links this workspace package outside the web directory.
    unlink node_modules/@tangled-org/icons
    cp -r build node_modules package.json $out/
    cp -r --no-preserve=mode ../icons $out/node_modules/@tangled-org/icons
  '';
})
