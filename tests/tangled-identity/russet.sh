#!/usr/bin/env bash
# Run from the nix checkout with a reviewed Git pack and its tip commit.
# Keep private source outside the flake, Nix store and cache.
set -euo pipefail
source_pack=$(realpath "${1:?expected a Russet Git pack}")
revision=${2:?expected a full Russet commit ID}
[[ $revision =~ ^[a-f0-9]{40}$ ]]
export RUSSET_FIXTURE
RUSSET_FIXTURE=$(mktemp -d)
trap 'chmod -R u+w "$RUSSET_FIXTURE" && rm -rf "$RUSSET_FIXTURE"' EXIT

# Runtime paths from Russet's devenv.lock, not the host nixpkgs revision.
export node=/nix/store/3kfmdqn711fqcc2y1qnjssancqf7b36l-nodejs-24.22.2
export bun=/nix/store/0gk371kgjyv7s0az07hxjrl8g9k0pf3m-bun-1.4.4
export postgres=/nix/store/q7mwxyrid5jd1p0xrnphb4qjvwsx6lpv-postgresql-17.12
export temporalCli=/nix/store/wacq6kxm2g421fmyyjdafan2fxznq9yz-temporal-cli-1.10.0
(
  cd "$RUSSET_FIXTURE"
  cp "$source_pack" source.pack
  git init -q --bare mirror
  git -C mirror index-pack --stdin < source.pack
  git -C mirror cat-file commit "$revision" > headers
  sed -n '/^$/q; s/^parent //p' headers > mirror/shallow
  git -C mirror fsck --connectivity-only "$revision"
  echo "$revision" > revision
  mkdir -p .github/workflows
  for file in package.json bun.lock bunfig.toml .github/workflows/ci.yml; do
    git -C mirror cat-file blob "$revision:$file" > "$file"
  done
  sha256sum -c <<'EOF'
85a08b0150142b4f725578e721da9a50633e0a6e3a8d9b951c35ca9e7680fa96  package.json
42ca695d8745d85648f43b50bafc1f725060d116f2a2363dee26962759d9ac08  bun.lock
e1fd61b7505e8bf30a45b8fccabed4cadff05d66c7bdd72d3bad89cc2a682fc4  bunfig.toml
b61f666786ce91652d6988b3689464c52488a3d08d32f49052a29a423225ef46  .github/workflows/ci.yml
EOF
  nix-store --realise "$bun" --option substituters https://cache.nixos.org
  env -i HOME="$PWD" PATH="$bun/bin" "$bun/bin/bun" install --ignore-scripts --frozen-lockfile
  # Bun's package index symlinks point into this disposable home. A frozen
  # install uses the versioned directories directly.
  find .bun/install/cache -type l -delete
  tar -C .bun/install/cache --sort=name --mtime=@1 --owner=0 --group=0 -cf - . | gzip -1n > packages.tar.gz
  # Pin the SDK's time-skipping server instead of resolving "default" in CI.
  curl -fsSL --proto '=https' --proto-redir '=https' -o temporal.tar.gz \
    https://temporal.download/assets/temporalio/sdk-java/releases/download/v1.42.0/temporal-test-server_1.42.0_linux_amd64.tar.gz
  echo 'ccef8814fe9207483ffd21db3588455f85f5cbf47b53c43e66e87d7afd0fd334  temporal.tar.gz' | sha256sum -c -
  store="local?root=$PWD/staging"
  nix store add-file --store "$store" packages.tar.gz > packages.path
  nix store add-file --store "$store" temporal.tar.gz > temporal.path
  nix copy --from "$store" --to "file://$PWD/tools?compression=none" "$(cat packages.path)" "$(cat temporal.path)"
  # Preserve upstream signatures even when the build host has local builds.
  nix copy --from https://cache.nixos.org --to "file://$PWD/tools?compression=zstd" "$node" "$bun" "$postgres" "$temporalCli"
  nix store verify --store "file://$PWD/tools" --all --sigs-needed 1
)
export packages temporal
packages=$(cat "$RUSSET_FIXTURE/packages.path")
temporal=$(cat "$RUSSET_FIXTURE/temporal.path")
driver=$(nix build --no-link --print-out-paths --impure --expr '
  let
    inherit (builtins.getFlake (toString ./.)) inputs;
    pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  in (pkgs.callPackage ./tests/tangled-identity/services.nix {
    inherit inputs;
    russet = pkgs.lib.genAttrs [ "node" "bun" "packages" "temporal" "postgres" "temporalCli" ] builtins.getEnv;
  }).driver')
cd "$RUSSET_FIXTURE"
"$driver/bin/nixos-test-driver"
