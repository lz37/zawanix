{
  inputs,
  lib,
  config,
  pkgs,
  ...
}:
let
  hw = config.zerozawa.hardware;
in
{
  systemd.services.nix-daemon.serviceConfig.KillMode = "control-group";
  nix = {
    package = pkgs.master.nix;
    # for nixd
    extraOptions = /* ini */ ''
      access-tokens = github.com=${config.zerozawa.github.access-token.pat}
    '';
    settings = {
      nix-path = [ "nixpkgs=${inputs.nixpkgs}" ];
      # 实验性功能
      experimental-features = [
        "nix-command"
        "flakes"
        "pipe-operators"
      ];
      system-features = [
        "big-parallel"
        "gccarch-${lib.strings.replaceStrings [ "_" ] [ "-" ] hw.amd64Microarchs}"
      ];
      # USTC connlimit=12/IP，默认 25 并发容易触发 TCP Reset / 429；
      # 8 并发也降低 narinfo 突发请求速率
      http-connections = 8;
      substituters = lib.mkForce [
        # 清华 TUNA（首选，实测 ~7.4 MB/s）
        "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store?priority=10"
        # 上交 SJTUG（直连后端，避免 mirror.sjtu.edu.cn 每次 302 到 ftp.sjtu.edu.cn）
        "https://ftp.sjtu.edu.cn/nix-channels/store?priority=11"
        # 中科大（降为备选：限流严格，容易 429/Reset）
        "https://mirrors.ustc.edu.cn/nix-channels/store?priority=20"
        # 校园网 mirrorz：302 跳转到成员站，本机出口会 302 到 USTC，绕不开限流
        # "https://mirrors.cernet.edu.cn/nix-channels/store?priority=12"
        # 中科院
        # "https://mirror.iscas.ac.cn/nix-channels/store?priority=12"
        # 南大（实测部分 narinfo 404，未启用）
        # "https://mirror.nju.edu.cn/nix-channels/store?priority=12"
        # 重庆邮电
        # "https://mirrors.cqupt.edu.cn/nix-channels/store?priority=12" # 这玩意儿有雷池 咋用？

        # 回退
        "https://cache.nixos.org"

        "https://zerozawa.cachix.org"
        "https://mio.cachix.org"
        "https://nix-community.cachix.org"
        "https://hyprland.cachix.org"
        "https://nix-gaming.cachix.org"
        "https://nixpkgs-wayland.cachix.org"
        "https://watersucks.cachix.org"
        # devenv CI 的 rust_* 依赖：neorocks/zerozawa 上的这些包只有 devenv 签名
        "https://devenv.cachix.org"
        "https://forkprince.cachix.org"
        # "https://zed.cachix.org"
        "https://neorocks.cachix.org"
        # pkgs.nur.repos.xddxdd._meta.atticUrl
        # 其 nix-cache-info 自报 Priority: 30，高于 cache.nixos.org(40) 与 cachix(41)，
        # 必须用 ?priority= 显式覆盖并放到最后；数值越大优先级越低。
        "https://cache.numtide.com?priority=100"
        "https://deepseek-harness-nix.cachix.org"
        # pwndbg 官方 cache：不加这条，pwndbg 输入会退化成从源码编译 gdb
        "https://pwndbg.cachix.org"
      ];
      trusted-public-keys = [
        # pkgs.nur.repos.xddxdd._meta.atticPublicKey
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        # "zed.cachix.org-1:/pHQ6dpMsAZk2DiP4WCL0p9YDNKWj2Q5FL20bNmw1cU="
        "zerozawa.cachix.org-1:9jPl+Xq6S4va32gPNJXTApDafDUwa5zjgFX65QfJ1CQ="
        "mio.cachix.org-1:FlupyyLPURqwdRqtPT/LBWKsXY7JKsDkzZQo2K6LeMM="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc="
        "nix-gaming.cachix.org-1:nbjlureqMbRAxR1gJ/f3hxemL9svXaZF/Ees8vCUUs4="
        "nixpkgs-wayland.cachix.org-1:3lwxaILxMRkVhehr5StQprHdEo4IrE8sRho9R9HOLYA="
        "watersucks.cachix.org-1:6gadPC5R8iLWQ3EUtfu3GFrVY7X6I4Fwz/ihW25Jbv8="
        "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
        "forkprince.cachix.org-1:9cN+fX492ZKlfd228xpYAC3T9gNKwS1sZvCqH8iAy1M="
        "neorocks.cachix.org-1:WqMESxmVTOJX7qoBC54TwrMMoVI1xAM+7yFin8NRfwk="
        "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
        "deepseek-harness-nix.cachix.org-1:5NrkwLN9veNMhiINtU5ZeV4isXFhFsOwn6Ms7J1M+TA="
        "pwndbg.cachix.org-1:HhtIpP7j73SnuzLgobqqa8LVTng5Qi36sQtNt79cD3k="
      ];
      trusted-users = [
        "zerozawa"
      ];
    };
    # gc
    gc = {
      # programs.nh.clean.enable and nix.gc.automatic are both enabled. Please use one or the other to avoid conflict.
      automatic = false;
      dates = "03:00";
      options = "--delete-older-than 5d";
    };
    optimise = {
      automatic = true;
      dates = [ "03:45" ];
    };
  };
}
