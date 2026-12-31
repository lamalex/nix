{ rustPlatform, fetchgit, pkg-config, openssl, sqlite }:

rustPlatform.buildRustPackage {
  pname = "pocket";
  version = "0.1.0-unstable-ac655c7";
  # Same revision as Tangled's localinfra/pc/services/pocket/setup.
  src = fetchgit {
    url = "https://tangled.org/ptr.pet/microcosm-rs";
    rev = "ac655c7624a67b87e5cd062f8bedd5ef3b4baaa2";
    hash = "sha256-vqoWaPLZ5Wbe17uHtTiMr2I1JqaqREupSh59NHTYCJA=";
  };
  cargoHash = "sha256-iZ87Ol0V3WFYYjaeU6SEcE5Rz5IbGvjKKa5lE2OZ0SM=";
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ openssl sqlite ];
  cargoBuildFlags = [ "-p" "pocket" ];
  buildType = "debug";
  CARGO_PROFILE_DEV_DEBUG = 0;
  doCheck = false;
}
