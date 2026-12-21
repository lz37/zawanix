{
  lib,
  pkgs,
  config,
  inputs,
  ...
}:
let
  hw = config.zerozawa.hardware;
  host = config.zerozawa.host;
  weLayerdBase = inputs.we-layerd.packages.${pkgs.stdenv.hostPlatform.system}.default;
  weLayerdPackage = pkgs.symlinkJoin {
    name = "we-layerd-gpu-gui";
    paths = [ weLayerdBase ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      rm -f $out/bin/we-gui
      makeWrapper ${weLayerdBase}/bin/we-gui $out/bin/we-gui \
        --prefix LD_LIBRARY_PATH : "${
          lib.makeLibraryPath [
            pkgs.vulkan-loader
            pkgs.libglvnd
          ]
        }"
    '';
  };
in
{
  systemd = {
    user = {
      services = {
        we-layerd = {
          # 仅 ThinkBook 按 OCuLink 模式决定是否自启动：无 OCuLink 的 Arc 内显模式保持不启动；
          # 其他主机不覆盖上游默认。
          wantedBy = lib.mkIf (config.networking.hostName == "zawanix-thinkbook") (
            lib.mkForce (lib.optionals hw.isOculink [ "graphical-session.target" ])
          );
          # 必须等 graphical-session.target 到达后再启动：uwsm 在 target 之前
          # 通过 wayland-session-waitenv 才把 WAYLAND_DISPLAY 导入 systemd 环境，
          # 否则会以 “failed to connect to Wayland display” 空跑。
          after = [ "graphical-session.target" ];
        };
      };
    };
  };
  services = {
    we-layerd = {
      enable = true;
      package = weLayerdPackage;
    };
    hardware.openrgb = {
      enable = host.isGameMachine && !hw.isLaptop;
      motherboard =
        if hw.isIntelCPU then
          "intel"
        else if hw.isAMDCPU then
          "amd"
        else
          null;
      package = pkgs.openrgb-with-all-plugins;
    };
    scx-loader = {
      enable = true;
      package = pkgs.master.scx-loader;
      schedsPackages = [ pkgs.master.scx.rustscheds ];
      # scx_loader 1.1.2 拒绝空配置；仅设置模式可保持配置有效且不自动启动调度器。
      config = {
        default_mode = "Auto";
        default_sched = null;
      };
    };
    xrdp = {
      enable = true;
      audio.enable = true;
      defaultWindowManager = "openbox-session";
    };
    rustdesk-server =
      lib.mkIf (!config.networking.networkmanager.enable && !config.networking.useDHCP)
        {
          enable = true;
          openFirewall = true;
          signal.relayHosts = [
            "localhost"
          ]
          ++ builtins.concatLists (
            lib.mapAttrsToList (
              _: iface: map (addr: addr.address) (iface.ipv4.addresses or [ ])
            ) config.networking.interfaces
          );
        };
    printing = {
      enable = true;
      drivers = with pkgs; [
        gutenprint
        hplip
        splix
      ];
    };
    glances = {
      enable = true;
      openFirewall = true;
    };
    avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
    };
    ipp-usb.enable = true;
    udisks2.enable = true;
    fwupd.enable = true;
    gnome = {
      at-spi2-core.enable = true;
      gnome-keyring.enable = false;
    };
    dbus = {
      apparmor = "disabled";
    };
    desktopManager.plasma6 = {
      enable = true;
      enableQt5Integration = true;
    };
    spice-vdagentd.enable = true;
    xserver = {
      enable = true;
      xkb = {
        layout = "cn";
        variant = "";
      };
      windowManager = {
        openbox.enable = true;
      };
      desktopManager = {
        xfce = {
          enable = true;
          enableWaylandSession = true;
        };
      };
    };
    openssh = {
      enable = true;
      openFirewall = true;
      settings = {
        GatewayPorts = "yes";
        PermitRootLogin = "no";
        X11Forwarding = true;
      };
      allowSFTP = true;
      extraConfig = ''
        AllowTcpForwarding yes
        TCPKeepAlive yes
      '';
    };
    sunshine = {
      enable = true;
      autoStart = true;
      openFirewall = true;
      capSysAdmin = true;
      # package = pkgs.sunshine.override {
      #   boost = pkgs.boost187;
      # };
    };
  };
}
