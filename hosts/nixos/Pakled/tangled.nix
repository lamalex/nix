{
  # No veth, host networking or forwarding. These pilot services trust local
  # addresses and must never share Pakled's LAN or tailnet namespace.
  containers.tangled = {
    autoStart = true;
    privateNetwork = true;
    config = ./tangled-system.nix;
  };
}
