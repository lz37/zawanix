{
  pkgs,
  osConfig,
  config,
  lib,
  ...
}:
let
  inherit (pkgs) anime4k;
  hw = osConfig.zerozawa.hardware;
  renderOption =
    option:
    rec {
      int = toString option;
      float = int;
      bool = lib.hm.booleans.yesNo option;
      string = option;
    }
    .${builtins.typeOf option};
  renderOptionValue =
    value:
    let
      rendered = renderOption value;
      length = toString (builtins.stringLength rendered);
    in
    "%${length}%${rendered}";
  renderOptions = lib.generators.toKeyValue {
    mkKeyValue = lib.generators.mkKeyValueDefault { mkValueString = renderOptionValue; } "=";
    listsAsDuplicateKeys = true;
  };
  renderProfiles = lib.generators.toINI {
    mkKeyValue = lib.generators.mkKeyValueDefault { mkValueString = renderOptionValue; } "=";
    listsAsDuplicateKeys = true;
  };
  renderDefaultProfiles = profiles: renderOptions { profile = lib.concatStringsSep "," profiles; };
  mpv-common = {
    config =
      let
        yes = "yes";
        no = "no";
      in
      {
        # https://hooke007.github.io/index.html
        input-ipc-server = "/tmp/mpvsocket";
        autoload-files = yes;
        target-colorspace-hint = yes;
        osc = no;
        border = no;
        hwdec = "auto-copy";
        hwdec-codecs = "all";
        hr-seek-framedrop = no;
        cache = yes;
        demuxer-max-bytes = "128MiB";
        cache-on-disk = no;
        cache-secs = 8;
        # icc-profile-auto = yes;
        # video-sync = "display-resample";
        # interpolation = yes;
        # vf-append = "format=gamma=gamma2.2";
        # icc-cache-dir = "~~/icc_cache";
        # gpu-shader-cache-dir = "~~/shaders_cache";
        # audio-file-auto = "fuzzy";
        # audio-pitch-correction = yes;
        # audio-exclusive = no;
        # audio-device = "auto";
        volume = 100;
        volume-max = 200;
        glsl-shaders =
          if hw.isNvidiaGPU then
            "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_VL.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"
          else
            "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl";
      };
    defaultProfiles = [ "gpu-hq" ];
    profiles = { };
  };

  # shim 专属覆盖；其余键沿用 mpv-common（vo/gpu-api 不写，仍由 mpv 选 Vulkan/waylandvk）。
  # 2026-12-13 实测（dgpu primary，遥控起播、不走界面）：hint=auto 时 VO 刚建立就
  # VK_ERROR_SURFACE_LOST_KHR、窗口不出现（hyprland.log: eglCreateImageKHR EGL_BAD_MATCH /
  # createImageFromDmaBufs failed）；同一配置只把 hint 置 no，连续 3 次起播都正常。
  shim-mpv = mpv-common // {
    config = mpv-common.config // {
      target-colorspace-hint = "no";
    };
  };

  # conf.json 的两类声明值：
  #   base  —— 只在 conf.json 不存在时播种（首次运行 / 被删）；
  #   force —— 每次 switch、以及每次登录都硬掰回去的值，已存在也照样覆盖这些键。
  # 其余键（窗口几何/最大化、记住的音轨字幕、按库 shader profile）是 shim 的运行态，
  # settings.save() 用 os.replace 整文件重写，不纳入声明。
  shim-conf-force = {
    write_logs = true;
    log_decisions = true;
  };
  # 只在 conf.json 不存在时播种。base 是 force 的超集；其余键之后交给 shim 自己维护。
  shim-conf-base = shim-conf-force // {
    # 首次运行想给、但允许用户在 UI 里改的默认值放这里。
  };
  # 幂等：缺文件 → 播种 base；随后只合并 force 的键，其他键原样保留。
  shim-conf-sync = pkgs.writeShellScript "jellyfin-mpv-shim-conf-sync" ''
    set -eu
    dir="${config.xdg.configHome}/jellyfin-mpv-shim"
    cfg="$dir/conf.json"
    tmp="$cfg.new"
    base=${lib.escapeShellArg (builtins.toJSON shim-conf-base)}
    force=${lib.escapeShellArg (builtins.toJSON shim-conf-force)}

    ${pkgs.coreutils}/bin/mkdir -p "$dir"
    if [ ! -e "$cfg" ]; then
      printf '%s\n' "$base" > "$cfg"
      ${pkgs.coreutils}/bin/chmod 644 "$cfg"
    fi
    # 历史遗留的声明式软链先落成普通文件，别把 jq 的输出写进 store。
    if [ -L "$cfg" ]; then
      ${pkgs.coreutils}/bin/cp --remove-destination "$(${pkgs.coreutils}/bin/readlink -f "$cfg")" "$cfg"
    fi
    if ! ${pkgs.jq}/bin/jq --indent 4 --sort-keys --argjson force "$force" '. + $force' "$cfg" > "$tmp" 2>/dev/null; then
      echo "jellyfin-mpv-shim: conf.json 无法解析，备份为 .broken.* 后按 base 重建"
      ${pkgs.coreutils}/bin/cp -a "$cfg" "$cfg.broken.$(${pkgs.coreutils}/bin/date +%s)"
      printf '%s\n' "$base" > "$tmp"
      ${pkgs.jq}/bin/jq --indent 4 --sort-keys --argjson force "$force" '. + $force' "$tmp" > "$tmp.new"
      ${pkgs.coreutils}/bin/mv "$tmp.new" "$tmp"
    fi
    ${pkgs.coreutils}/bin/mv "$tmp" "$cfg"
  '';
in
{
  xdg.configFile =
    let
      mpv-scripts = pkgs.buildEnv {
        name = "mpv-scripts";
        paths = with pkgs.mpvScripts; [
          mpris
          modernx
          memo
          mpv-notify-send
          thumbfast
        ];
      };
      mpv-scripts-for-jellyfin-mpv-shim = pkgs.buildEnv {
        name = "mpv-scripts-for-jellyfin-mpv-shim";
        paths = with pkgs.mpvScripts; [
          mpris
          mpv-notify-send
          thumbfast
        ];
      };
    in
    {
      "mpv/scripts".source = "${mpv-scripts}/share/mpv/scripts";
      "mpv/fonts".source = "${mpv-scripts}/share/fonts/truetype";
      "jellyfin-mpv-shim/scripts".source = "${mpv-scripts-for-jellyfin-mpv-shim}/share/mpv/scripts";
      "jellyfin-mpv-shim/mpv.conf".text = ''
        ${lib.optionalString (shim-mpv.defaultProfiles != [ ]) (
          renderDefaultProfiles shim-mpv.defaultProfiles
        )}
        ${lib.optionalString (shim-mpv.config != { }) (renderOptions shim-mpv.config)}
        ${lib.optionalString (shim-mpv.profiles != { }) (renderProfiles shim-mpv.profiles)}
      '';
      "jellyfin-mpv-shim/script-opts".source =
        config.lib.file.mkOutOfStoreSymlink "${config.xdg.configHome}/mpv/script-opts";
      "jellyfin-mpv-shim/input.conf".source =
        config.lib.file.mkOutOfStoreSymlink "${config.xdg.configHome}/mpv/input.conf";
    };
  home = {
    packages = with pkgs; [
      jellyfin-mpv-shim
      vapoursynth
    ];
  };

  # 每次 switch 都跑：force 里的键被改过就当场掰回去。
  home.activation.syncJellyfinMpvShimConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] /* bash */ ''
    ${shim-conf-sync}
  '';

  # 登录时也跑一次（oneshot），不必等下一次 switch，也不用记着执行什么。
  systemd.user.services.jellyfin-mpv-shim-conf = {
    Unit.Description = "Enforce jellyfin-mpv-shim pinned conf.json values";
    Service = {
      Type = "oneshot";
      ExecStart = "${shim-conf-sync}";
    };
    Install.WantedBy = [ "default.target" ];
  };

  programs.mpv = {
    inherit (mpv-common) defaultProfiles profiles;
    enable = true;
    package = pkgs.mpv;
    config = mpv-common.config // {
      vo = "gpu-next";
      gpu-api = "vulkan";
      gpu-context = "waylandvk";
    };
    bindings =
      if hw.isNvidiaGPU then
        {
          "CTRL+1" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_VL.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode A (HQ)"'';
          "CTRL+2" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_VL.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode B (HQ)"'';
          "CTRL+3" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Upscale_Denoise_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode C (HQ)"'';
          "CTRL+4" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_VL.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_VL.glsl:${anime4k}/Anime4K_Restore_CNN_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode A+A (HQ)"'';
          "CTRL+5" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_VL.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode B+B (HQ)"'';
          "CTRL+6" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Upscale_Denoise_CNN_x2_VL.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Restore_CNN_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl"; show-text "Anime4K: Mode C+A (HQ)"'';
          "CTRL+0" = ''no-osd change-list glsl-shaders clr ""; show-text "GLSL shaders cleared"'';
        }
      else
        {
          "CTRL+1" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode A (Fast)"'';
          "CTRL+2" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode B (Fast)"'';
          "CTRL+3" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Upscale_Denoise_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode C (Fast)"'';
          "CTRL+4" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl:${anime4k}/Anime4K_Restore_CNN_S.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode A+A (Fast)"'';
          "CTRL+5" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_M.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Restore_CNN_Soft_S.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode B+B (Fast)"'';
          "CTRL+6" =
            ''no-osd change-list glsl-shaders set "${anime4k}/Anime4K_Clamp_Highlights.glsl:${anime4k}/Anime4K_Upscale_Denoise_CNN_x2_M.glsl:${anime4k}/Anime4K_AutoDownscalePre_x2.glsl:${anime4k}/Anime4K_AutoDownscalePre_x4.glsl:${anime4k}/Anime4K_Restore_CNN_S.glsl:${anime4k}/Anime4K_Upscale_CNN_x2_S.glsl"; show-text "Anime4K: Mode C+A (Fast)"'';
          "CTRL+0" = ''no-osd change-list glsl-shaders clr ""; show-text "GLSL shaders cleared"'';
        };
  };
}
