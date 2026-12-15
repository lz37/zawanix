{
  config,
  lib,
  ...
}:
lib.mkIf config.zerozawa.away-from-home {
  services = {
    zerotierone = {
      enable = true;
      joinNetworks = [ config.zerozawa.zerotier.id ];
    };
  };
}
