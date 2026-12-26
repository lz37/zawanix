moduleArgs@{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
(
  {
    osConfig ? null,
    ...
  }:
  let
    systemConfig = if osConfig != null then osConfig else config;
    hw = systemConfig.zerozawa.hardware;
    system = pkgs.stdenv.hostPlatform.system;
    nixpkgsConfig = {
      allowInsecurePredicate = pkgs: builtins.stringLength (lib.getName pkgs) <= 20;
      allowUnfree = true;
      cudaSupport = hw.isNvidiaGPU;
      rocmSupport = hw.isAmdGPU;
    };
    overrides = import ./nixpkgs-overrides.nix {
      inherit inputs system;
    };
  in
  {
    nixpkgs = {
      config = nixpkgsConfig;
      overlays = [
        inputs.nix-vscode-extensions.overlays.default
        inputs.nix-alien.overlays.default
        inputs.nix4vscode.overlays.default
        inputs.nix-cachyos-kernel.overlays.pinned
        # 让 pkgs.hyprland / xdg-desktop-portal-hyprland 全局来自 hyprland flake，
        # grimblast 等传递依赖也随之同源（closure 里只有一个 hyprland）。
        inputs.hyprland.overlays.default
        # 连 hypr* 依赖一起换成 flake 锁的版本：aquamarine / hyprutils / hyprgraphics /
        # hyprlang / hyprcursor / hyprtoolkit / hyprwire / hyprland-protocols /
        # hyprland-guiutils / hyprwayland-scanner。插件与本体 ABI 因此同源。
        inputs.hyprland.overlays.hyprland-packages
        # 长期自定义 overlay；临时修复与 multiverse pin 在 nixpkgs-overrides.nix。
        (
          final: prev:
          let
            pkgs = prev;
          in
          rec {
            # 启用 NUR。zerozawa 仓库必须用它自己的 nixpkgs rev 实例化，才能对上
            # NUR CI 推到 zerozawa.cachix.org 的产物（用 prev 会换 stdenv → 全部 miss）。
            # 但 `legacyPackages` 的 config 写死在 NUR flake 里（只有 allowUnfree），
            # 消费侧 nixpkgs.config 到不了它，带 knownVulnerabilities 的包直接 refuse。
            # 这里用同一个 rev 重建实例、config 与 CI 一致，只补上放行项；
            # config 不参与 drv 哈希，缓存口径不变。
            nur = import inputs.nur {
              nurpkgs = prev;
              pkgs = prev;
              repoOverrides = {
                zerozawa = import inputs.zerozawa-nur {
                  pkgs = import inputs.zerozawa-nur.inputs.nixpkgs {
                    inherit system;
                    config = {
                      allowUnfree = true;
                      inherit (nixpkgsConfig) permittedInsecurePackages;
                    };
                  };
                };
              };
            };
            nogpu = import inputs.nixpkgs {
              inherit system;
              config = nixpkgsConfig // {
                cudaSupport = false;
                rocmSupport = false;
              };
              overlays = [
                (final: prev: {
                  nur = import inputs.nur {
                    nurpkgs = prev;
                    pkgs = prev;
                  };
                })
              ]
              ++ overrides.nogpuOverlays;
            };
            vscode-selected = prev.vscode.override {
              # commandLineArgs = "--disable-features=WaylandWpColorManagerV1";
            };
            vscode-selected-extensionsCompatible =
              let
                vscodeVersion = lib.getVersion vscode-selected;
              in
              ((pkgs.usingFixesFrom pkgs).forVSCodeVersion vscodeVersion)
              // {
                forVscode = pkgs.nix4vscode.forVscodeVersion vscodeVersion;
                forVscodePrerelease = pkgs.nix4vscode.forVscodeVersionPrerelease vscodeVersion;
                forOpenVsx = pkgs.nix4vscode.forOpenVsxVersion vscodeVersion;
                forOpenVsxPrerelease = pkgs.nix4vscode.forOpenVsxVersionPrerelease vscodeVersion;
              };
            intel-vaapi-driver = pkgs.intel-vaapi-driver.override { enableHybridCodec = true; };
            nix_version_search_cli = inputs.nix_version_search_cli.packages.${system}.default;
            vivaldi = prev.vivaldi.override {
              proprietaryCodecs = true;
              enableWidevine = true;
              vivaldi-ffmpeg-codecs = prev.vivaldi-ffmpeg-codecs;
            };
          }
        )
      ]
      ++ overrides.overlays;
    };
  }
)
  moduleArgs
