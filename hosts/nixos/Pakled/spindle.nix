{ pkgs, spindlePackages, spindleGuest, origin, directory, ca }:

let
  guestMemory = spindleGuest.memoryMiB or 1536;
  bin = "${spindlePackages.spindle}/bin/spindle";
  inherit (import ../../../pkgs/tangled/spindle-guest.nix {
    inherit pkgs spindlePackages;
    memory = guestMemory;
    prepareRoot = spindleGuest.prepareRoot or "";
    caSocket = "/run/spindle-ca.sock";
    checkoutSocket = "/run/tangled/checkout.sock";
  }) hypervisor images;
  shared = {
    # Garage on Pakled, shared with remote executors. The environment
    # file holds this node's key, the endpoint and the bucket.
    SPINDLE_MILL_ARTIFACT_STORE = "s3";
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
      EnvironmentFile = [ "/var/lib/tangled-keys/admin" "/var/lib/spindle-s3/spindle.env" ];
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
      # Tellar dials in over the tailnet. Copy this token to Tellar once.
      if [ ! -e tellar.token ]; then
        ${bin} mill executor token generate > tellar.tmp
        test -s tellar.tmp
        mv tellar.tmp tellar.token
      fi
      ${bin} mill executor add --token-file tellar.token --label linux tellar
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
      EnvironmentFile = "/var/lib/spindle-s3/spindle.env";
      InaccessiblePaths = [ "/var/lib/spindle" ];
    };
    script = ''
      ${pkgs.curl}/bin/curl -fsS http://127.0.0.1:5050/nix-cache-info >/dev/null
      export SPINDLE_MILL_SHARED_SECRET="$(cat "$CREDENTIALS_DIRECTORY/token")"
      exec ${bin} run
    '';
  };
}
