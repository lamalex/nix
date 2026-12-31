{ config, pkgs, ... }:

# Shared Spindle log store. Garage listens only on a unix socket, which the
# Tangled container serves as https://s3.jj.launi.me. The mill, Pakled's
# executor and remote executors all use the one bucket.
#
# The bucket name contains a dot so the AWS SDK uses path-style requests;
# a dash would send it to <bucket>.s3.jj.launi.me, which does not exist.
let
  bucket = "spindle.logs";
  secrets = "/var/lib/garage-secrets";
  out = "/var/lib/spindle-s3";
  garage = "${config.services.garage.package}/bin/garage";
in
{
  services.garage = {
    enable = true;
    package = pkgs.garage_2;
    environmentFile = "${secrets}/rpc.env";
    settings = {
      replication_factor = 1;
      db_engine = "sqlite";
      metadata_dir = "/var/lib/garage/meta";
      data_dir = "/var/lib/garage/data";
      rpc_bind_addr = "127.0.0.1:3901";
      rpc_public_addr = "127.0.0.1:3901";
      s3_api = {
        s3_region = "garage";
        api_bind_addr = "/run/garage/s3.sock";
      };
    };
  };

  systemd.services.garage = {
    after = [ "garage-secrets.service" ];
    requires = [ "garage-secrets.service" ];
    # Kept across restarts: the Tangled container bind-mounts this directory.
    serviceConfig = {
      RuntimeDirectory = "garage";
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = true;
    };
  };

  systemd.services.garage-secrets = {
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      StateDirectory = "garage-secrets";
      StateDirectoryMode = "0700";
      UMask = "0077";
    };
    script = ''
      cd ${secrets}
      test -s rpc.env || echo "GARAGE_RPC_SECRET=$(${pkgs.openssl}/bin/openssl rand -hex 32)" > rpc.env
    '';
  };

  # One bucket and one key per Spindle node. Keys are generated here, never
  # in Git or the Nix store. Copy tellar.env to Tellar once.
  systemd.services.garage-setup = {
    after = [ "garage.service" ];
    requires = [ "garage.service" ];
    wantedBy = [ "multi-user.target" ];
    environment.GARAGE_CONFIG_FILE = "/etc/garage.toml";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      EnvironmentFile = "${secrets}/rpc.env";
      StateDirectory = "spindle-s3 spindle-s3/container";
      StateDirectoryMode = "0700";
      UMask = "0077";
    };
    path = [ pkgs.openssl ];
    script = ''
      set -eu
      until ${garage} status >/dev/null 2>&1; do sleep 1; done
      if ${garage} layout show | grep -q 'No nodes currently have a role'; then
        ${garage} layout assign -z pakled -c 100G "$(${garage} node id -q | cut -d@ -f1)"
        ${garage} layout apply --version 1
      fi
      ${garage} bucket info ${bucket} >/dev/null 2>&1 || ${garage} bucket create ${bucket}
      key() {
        file=$1 name=$2
        if [ ! -s "$file" ]; then
          id="GK$(openssl rand -hex 12)" secret="$(openssl rand -hex 32)"
          ${garage} key import --yes -n "$name" "$id" "$secret"
          ${garage} bucket allow --read --write ${bucket} --key "$id"
          printf '%s\n' \
            "AWS_ACCESS_KEY_ID=$id" "AWS_SECRET_ACCESS_KEY=$secret" \
            "AWS_ENDPOINT_URL_S3=https://s3.jj.launi.me" \
            "SPINDLE_ARTIFACT_STORES_S3_BUCKET=${bucket}" \
            "SPINDLE_ARTIFACT_STORES_S3_REGION=garage" > "$file.tmp"
          mv "$file.tmp" "$file"
        fi
      }
      # Read by the mill and Pakled's executor inside the container.
      key ${out}/container/spindle.env pakled
      key ${out}/tellar.env tellar
    '';
  };

  systemd.services."container@tangled" = {
    after = [ "garage-setup.service" ];
    wants = [ "garage-setup.service" ];
  };
  containers.tangled.bindMounts = {
    "/run/garage" = { hostPath = "/run/garage"; isReadOnly = false; };
    "/var/lib/spindle-s3" = { hostPath = "${out}/container"; isReadOnly = true; };
  };
}
