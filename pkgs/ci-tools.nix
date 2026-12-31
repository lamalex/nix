{ fetchurl, runCommand }:

# Pin the original signed metadata as well as the compressed bytes. A NixOS
# image's store registration alone doesn't preserve upstream signatures.
let
  tool = { name, path, metadataHash, archive, archiveHash }:
    let
      metadata = builtins.substring 0 32 (baseNameOf path) + ".narinfo";
      fetch = file: sha256: fetchurl { url = "https://cache.nixos.org/${file}"; inherit sha256; };
    in {
      inherit path;
      seed = runCommand "ci-${name}" { } ''
        # file:// substituters expect these directories even on read-only media.
        mkdir -p "$out"/{nar,log,build-trace-v2}
        echo 'StoreDir: /nix/store' > "$out/nix-cache-info"
        ln -s ${fetch metadata metadataHash} "$out/${metadata}"
        ln -s ${fetch archive archiveHash} "$out/${archive}"
      '';
    };
in {
  hello = tool {
    name = "hello";
    path = "/nix/store/gdkz68hk72ppphhvmxm78373ndpmjaaq-hello-static-x86_64-unknown-linux-musl-2.12.3";
    metadataHash = "sha256-4y++5t+3vAh0mNYTllOAVM4MQIZENeWJayQ+bIB203A=";
    archive = "nar/1s5l3874hcxcd569jf75s1609nygs76dyaa8ha672jywkwgywlrm.nar.zst";
    archiveHash = "0pz0aicha76rld88bvn39y66d0ldz694nx7c5p1x7xb8c3hywlqd";
  };
  busybox = tool {
    name = "busybox";
    path = "/nix/store/wjzkdanyml4wamy3g2npb87fcy92a35q-busybox-static-x86_64-unknown-linux-musl-1.37.0";
    metadataHash = "sha256-vqiVQi7e52zj3KAmLQZSveNeCa8Qq6NPZsf3Rvoc6Fs=";
    archive = "nar/0rsmww2gcqqix0pzpy9qvmjgrsh4abvmy5dmhi4mwginzj4ni59g.nar.zst";
    archiveHash = "1qc9xa4kam9gvcr05140wcf9rmhpd2ypxmvbm3l6q6jqk6g4jj6w";
  };
}
