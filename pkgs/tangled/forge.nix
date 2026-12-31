{ rustPlatform, tangled, pkg-config, aws-lc, sqlite, zstd, libwebp, protobuf, rust-jemalloc-sys }:

rustPlatform.buildRustPackage {
  pname = "tangled-forge-pilot";
  version = "unstable-5b2ec02";
  src = tangled;
  cargoHash = "sha256-pgpbnTXGxlm0v6WSmk+AfmDKB7A5M4+RpYJOcI8SL28=";
  nativeBuildInputs = [ pkg-config protobuf ];
  buildInputs = [ aws-lc sqlite zstd libwebp (rust-jemalloc-sys.override { unprefixed = true; }) ];
  cargoBuildFlags = [ "-p" "bobbin" "-p" "knot-server" ];
  buildType = "debug";
  CARGO_PROFILE_DEV_DEBUG = 0;
  postPatch = ''
    substituteInPlace Cargo.toml --replace-fail 'opt-level = 1' 'opt-level = 0'
  '';
  doCheck = false;
}
