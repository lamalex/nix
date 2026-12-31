{ config, lib, username, ... }:

# Post-quantum SSH as far as 1Password's agent allows. Sessions use ML-KEM
# key exchange only, and hosts prove themselves with an ML-DSA-44+Ed25519
# key and a certificate from the offline host CA.
#
# Logins still use the Ed25519 keys in 1Password, whose agent signs only
# Ed25519 and RSA today (ML-DSA targeted for Q1 2027). Hosts already trust
# ML-DSA-44+Ed25519 user certificates from the user CA; once 1Password can
# hold those keys, sign them and empty `userKeys`.
let
  cfg = config.launi.ssh;
  userCA = ../../keys/ssh-user-ca.pub;
  hostKey = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
in
{
  options.launi.ssh = {
    userKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Ed25519 login keys from 1Password, accepted until it holds ML-DSA keys.";
    };
    ed25519HostKey = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep offering the Ed25519 host key, for clients that still pin it.";
    };
  };

  config = {
    launi.ssh.userKeys = lib.mkDefault [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIATI6SmHL4hl4jN2vryj8ec//GxEDdvvFr45Kg+hUdBU" # rubicuniii
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIAAFThFqJMUPBTzhNAQ5XdVTWKEyoG9aiSZezfHxPFz" # andoria
    ];

    services.openssh = {
      enable = true;
      hostKeys = [ { type = "mldsa44-ed25519"; path = hostKey; } ]
        ++ lib.optional cfg.ed25519HostKey { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; };
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
        KexAlgorithms = [ "mlkem768x25519-sha256" ];
        PubkeyAcceptedAlgorithms = lib.concatStringsSep ","
          ([ "ssh-mldsa44-ed25519-cert" ] ++ lib.optional (cfg.userKeys != [ ]) "ssh-ed25519");
        # The plain key lets a new host be reached once, by fingerprint, to
        # sign its certificate. Clients pin the host CA and require the cert.
        HostKeyAlgorithms = lib.concatStringsSep ","
          ([ "ssh-mldsa44-ed25519-cert" "ssh-mldsa44-ed25519" ] ++ lib.optional cfg.ed25519HostKey "ssh-ed25519");
      };
      extraConfig = ''
        HostCertificate ${hostKey}-cert.pub
      '' + lib.optionalString (builtins.pathExists userCA) ''
        TrustedUserCAKeys ${userCA}
      '';
    };

    users.users.${username}.openssh.authorizedKeys.keys = cfg.userKeys;
  };
}
