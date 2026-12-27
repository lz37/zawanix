{
  config,
  lib,
  pkgs,
  ...
}:
let
  client = config.services.netbird.clients.netbird;
  # Keep the outer WireGuard socket, ICE and relay traffic out of Mihomo's TUN.
  # NetBird's LAN and overlay rules run at 105/110, Mihomo's start at 9000.
  transportMark = "0x1bd00";
  transportRules =
    action:
    map
      (
        family:
        "${pkgs.iproute2}/bin/ip -${family} rule ${action} priority 120 fwmark ${transportMark} lookup main"
      )
      [
        "4"
        "6"
      ];
in
lib.mkIf config.zerozawa.away-from-home {
  services.netbird = {
    useRoutingFeatures = "client";
    ui.enable = false;
    clients.netbird = {
      interface = "wt0";
      port = 51820;
      hardened = true;
      environment = {
        # Merge NixOS settings into the active profile without replacing its identity.
        NB_CONFIG = lib.mkForce "${client.dir.state}/default.json";
        NB_FWMARK_BASE = transportMark;
      };
      config = {
        ManagementURL = {
          Scheme = "https";
          Host = config.zerozawa.netbird.managementHost;
        };
        DisableDNS = true;
        DisableClientRoutes = false;
        DisableServerRoutes = true;
        BlockInbound = false;
        ServerSSHAllowed = false;
        NetworkMonitor = true;
      };
    };
  };

  systemd.services.netbird.serviceConfig = {
    ExecStartPre = lib.mkAfter (transportRules "add");
    ExecStopPost = transportRules "del";
  };
}
