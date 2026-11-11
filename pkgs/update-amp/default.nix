{ lib, writeShellApplication, python3, curl }:

writeShellApplication {
  name = "update-amp";
  runtimeInputs = [ curl ];
  text = ''
    exec ${python3}/bin/python3 ${./update_amp.py} "$@"
  '';

  meta = {
    description = "Update and verify this flake's pinned Amp releases";
    mainProgram = "update-amp";
    platforms = lib.platforms.darwin;
  };
}
