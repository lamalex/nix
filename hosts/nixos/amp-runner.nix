{ config, lib, pkgs, hostName, ... }:

let
  home = "/var/lib/amp-runner";
  workspace = "${home}/workspace";
  settings = pkgs.writeText "amp-runner-settings.json" (builtins.toJSON {
    "amp.updates.mode" = "disabled";
  });
in
{
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "amp-cli";
  environment.systemPackages = [ pkgs.amp-cli ];

  users.groups.amp-runner = { };
  users.users.amp-runner = {
    isSystemUser = true;
    group = "amp-runner";
    inherit home;
    createHome = true;
    homeMode = "0700";
  };

  systemd.services.amp-runner = {
    description = "Personal Amp runner for ${hostName}";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    # The operator creates the workspace after logging in as amp-runner.
    unitConfig.ConditionPathIsDirectory = workspace;
    path = with pkgs; [ config.nix.package git openssh ripgrep curl jq bash findutils gnutar gzip ];
    environment = {
      HOME = home;
      SHELL = "${pkgs.bash}/bin/bash";
    };
    serviceConfig = {
      User = "amp-runner";
      WorkingDirectory = workspace;
      ExecStart = "${lib.getExe pkgs.amp-cli} --no-tui --runner-id ${lib.toLower hostName} --settings-file ${settings}";
      Restart = "always";
      RestartSec = 15;
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ home ];
    };
  };
}
