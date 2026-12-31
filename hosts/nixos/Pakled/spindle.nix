{ pkgs, spindlePackages, guestMemory, origin, directory, ca }:

let
  bin = "${spindlePackages.spindle}/bin/spindle";
  # Cloud Hypervisor maps guest connections to host port P to <socket>_P
  # in the per-job directory Spindle creates and removes with the VM.
  hypervisor = pkgs.writeShellScriptBin "cloud-hypervisor" ''
    set -eu
    for arg in "$@"; do
      case "$arg" in
        cid=*,socket=*)
          socket=''${arg#*,socket=}
          ln -s /run/spindle-ca.sock "''${socket}_8444"
          ln -s /run/tangled/checkout.sock "''${socket}_8443"
          ;;
      esac
    done
    exec ${pkgs.cloud-hypervisor}/bin/cloud-hypervisor "$@"
  '';
  # The upstream init script exits before starting shuttle if eth0 is absent.
  # Keep loopback setup, but omit the three commands for the removed NIC.
  alpine = spindlePackages.spindle-alpine-image-ch.overrideAttrs (old: {
    buildCommand = builtins.replaceStrings [ "mksquashfs rootfs" ] [ ''
      substituteInPlace rootfs/sbin/spindle-system-init \
        --replace-fail 'busybox ip link set eth0 up' 'socat -u VSOCK-CONNECT:2:8444 - >> /etc/ssl/certs/ca-certificates.crt' \
        --replace-fail 'busybox ip addr add 10.0.3.15/24 dev eth0' 'echo "127.0.0.1 knot.jj.launi.me" >> /etc/hosts' \
        --replace-fail 'busybox ip route add default via 10.0.3.2' 'socat TCP4-LISTEN:443,bind=127.0.0.1,reuseaddr,fork VSOCK-CONNECT:2:8443 &'
      install -m755 ${pkgs.pkgsStatic.socat}/bin/socat rootfs/usr/bin/socat
      mksquashfs rootfs'' ] old.buildCommand;
  });
  # No NIC. The guest's Git client uses the normal HTTPS origin and verifies TLS.
  images = pkgs.runCommand "pakled-spindle-images" { } ''
    mkdir -p $out/alpine
    ln -s ${alpine}/{kernel,initrd,store-disk} $out/alpine/
    ${pkgs.jq}/bin/jq '.networkInterfaces = [] | .memoryMiB = ${toString guestMemory} | .volumes[0].sizeMiB = 2048' \
      ${alpine}/spec.json > $out/alpine/spec.json
  '';
  shared = {
    SPINDLE_MILL_ARTIFACT_STORE = "disk";
    SPINDLE_ARTIFACT_STORES_DISK_DIR = "/var/lib/spindle-artifacts";
    SPINDLE_SERVER_LOG_DIR = "logs";
    SPINDLE_SERVER_MAX_JOB_COUNT = "1";
    SPINDLE_SERVER_PLC_URL = directory;
    SPINDLE_SERVER_JETSTREAM_ENDPOINT = "ws://127.0.0.1:3002/subscribe";
  };
in {
  spindle = {
    after = [ "knot.service" "hydrant.service" ];
    unitConfig.ConditionPathExists = "/var/lib/tangled-keys/admin";
    path = [ pkgs.gitMinimal pkgs.openssl ];
    environment = shared // {
      SPINDLE_ROLE = "mill";
      SPINDLE_SERVER_HOSTNAME = "mill.jj.launi.me";
      SPINDLE_SERVER_LISTEN_ADDR = "127.0.0.1:6555";
      SPINDLE_SERVER_ADMISSION = "closed";
      SPINDLE_SERVER_KEY_PATH = "/var/lib/spindle/signing.pem";
      SPINDLE_CONTACT_EMAIL = "dev@launi.me";
      SPINDLE_SERVER_CORS_ORIGINS = origin;
      # Only the mill must resolve Knot and the private PDS on loopback.
      SPINDLE_SERVER_DEV = "true";
      IDRESOLVER_DEV = "1";
      GIT_SSL_CAINFO = ca;
    };
    serviceConfig = {
      EnvironmentFile = "/var/lib/tangled-keys/admin";
      ReadWritePaths = [ "/var/lib/spindle-artifacts" ];
    };
    preStart = ''
      if [ ! -e signing.pem ]; then
        openssl ecparam -name prime256v1 -genkey -noout -out signing.tmp
        mv signing.tmp signing.pem
      fi
      if [ ! -e executor.token ]; then
        ${bin} mill executor token generate > executor.tmp
        test -s executor.tmp
        mv executor.tmp executor.token
      fi
      ${bin} mill executor add --token-file executor.token --label linux pakled
    '';
    script = ''
      export SPINDLE_SERVER_OWNER="''${KNOT_ADMINS:?}"
      exec ${bin} run
    '';
  };

  spindle-executor = {
    after = [ "spindle.service" "spindle-ca.socket" ];
    wants = [ "spindle.service" "spindle-ca.socket" ];
    unitConfig.ConditionPathExists = "/var/lib/tangled-keys/admin";
    path = [ hypervisor pkgs.e2fsprogs pkgs.gitMinimal pkgs.zstd ];
    environment = shared // {
      SPINDLE_ROLE = "executor";
      SPINDLE_NIX_CACHE_READ_URLS = "http://127.0.0.1:5050";
      SPINDLE_SERVER_HOSTNAME = "pakled";
      SPINDLE_SERVER_LISTEN_ADDR = "127.0.0.1:6556";
      SPINDLE_SERVER_METRICS_LISTEN_ADDR = "127.0.0.1:9092";
      SPINDLE_MILL_URL = "ws://127.0.0.1:6555/mill";
      SPINDLE_MILL_LABELS = "linux";
      SPINDLE_MILL_SEATS = "1";
      SPINDLE_MICROVM_PIPELINES_IMAGE_DIR = "${images}";
      SPINDLE_MICROVM_PIPELINES_DEFAULT_IMAGE = "alpine";
      SPINDLE_MICROVM_PIPELINES_OVERLAY_DIR = "/var/lib/spindle-executor";
      SPINDLE_MICROVM_PIPELINES_SNAPSHOTS = "false";
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_MEMORY_MIB = toString (guestMemory + 512);
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_VCPUS = "2";
      SPINDLE_MICROVM_PIPELINES_MAX_TOTAL_DISK_MIB = "4096";
    };
    serviceConfig = {
      LoadCredential = "token:/var/lib/spindle/executor.token";
      SupplementaryGroups = [ "kvm" ];
      InaccessiblePaths = [ "/var/lib/spindle" ];
      ReadWritePaths = [ "/var/lib/spindle-artifacts" ];
    };
    script = ''
      ${pkgs.curl}/bin/curl -fsS http://127.0.0.1:5050/nix-cache-info >/dev/null
      export SPINDLE_MILL_SHARED_SECRET="$(cat "$CREDENTIALS_DIRECTORY/token")"
      exec ${bin} run
    '';
  };
}
