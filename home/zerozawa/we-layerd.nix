{
  pkgs,
  config,
  lib,
  ...
}:
let
  weLayerdDmsFrame = pkgs.writeShellApplication {
    name = "we-layerd-dms-frame";
    runtimeInputs = with pkgs; [
      coreutils
      ffmpeg
      jq
    ];
    text = ''
      set -euo pipefail

      seek_seconds="''${1:-10}"
      output="''${WE_LAYERD_OUTPUT:-}"
      source_dir="''${WE_LAYERD_SOURCE:-}"
      wallpaper_type="''${WE_LAYERD_TYPE:-}"

      [[ -n "$output" && -n "$source_dir" ]] || exit 0
      [[ "$seek_seconds" =~ ^[0-9]+([.][0-9]+)?$ ]] || seek_seconds=10

      frame_dir="''${XDG_CACHE_HOME:-''${HOME:-/tmp}/.cache}/we-layerd/dms-frames"
      mkdir -p "$frame_dir"
      wallpaper_id="''${WE_LAYERD_WALLPAPER_ID:-unknown}"
      generation="''${WE_LAYERD_GENERATION:-0}"
      frame_stem="$output-$wallpaper_id-$generation"
      output_file="$frame_dir/$frame_stem.jpg"
      temp_file="$frame_dir/.$frame_stem.$$.tmp.jpg"
      trap 'rm -f "$temp_file"' EXIT

      extract_frame() {
          local seek="$1"
          local input="$2"
          local seek_args=()
          rm -f "$temp_file"
          if [[ "$seek" != "0" && "$seek" != "0.0" ]]; then
              seek_args=(-ss "$seek")
          fi
          ffmpeg -hide_banner -loglevel error "''${seek_args[@]}" -i "$input" \
              -frames:v 1 -y "$temp_file" >/dev/null 2>&1 || true
          [[ -s "$temp_file" ]]
      }

      if [[ "$wallpaper_type" == "video" ]]; then
          project_file="$source_dir/project.json"
          [[ -f "$project_file" ]] || exit 0
          video_rel="$(jq -r '.file // empty' "$project_file" 2>/dev/null || true)"
          [[ -n "$video_rel" ]] || exit 0
          video_path="$source_dir/$video_rel"
          [[ -f "$video_path" ]] || exit 0
          if ! extract_frame "$seek_seconds" "$video_path"; then
              extract_frame 0 "$video_path" || exit 0
          fi
      elif [[ -n "''${WE_LAYERD_PREVIEW:-}" && -f "''${WE_LAYERD_PREVIEW}" ]]; then
          extract_frame 0 "''${WE_LAYERD_PREVIEW}" || exit 0
      else
          exit 0
      fi

      mv -f "$temp_file" "$output_file"
      trap - EXIT

      dms_bin="$(command -v dms || true)"
      if [[ -z "$dms_bin" ]]; then
          for candidate in \
              "/etc/profiles/per-user/''${USER:-}/bin/dms" \
              "''${HOME:-}/.nix-profile/bin/dms" \
              "/run/current-system/sw/bin/dms"
          do
              if [[ -x "$candidate" ]]; then
                  dms_bin="$candidate"
                  break
              fi
          done
      fi
      [[ -n "$dms_bin" ]] || exit 0

      dms_ready=0
      for _ in $(seq 1 30); do
          if "$dms_bin" ipc call wallpaper setFor "$output" "$output_file" >/dev/null 2>&1; then
              dms_ready=1
              break
          fi
          sleep 1
      done
      [[ "$dms_ready" -eq 1 ]] || exit 0

      for old_frame in "$frame_dir/$output-"*.jpg; do
          if [[ "$old_frame" != "$output_file" ]]; then
              rm -f "$old_frame"
          fi
      done
    '';
  };

  weLayerdHookSync = pkgs.writers.writePython3Bin "we-layerd-hook-sync" { } ''
    import os
    import sys
    import tempfile

    config_path = sys.argv[1]
    hook_path = sys.argv[2]
    if not os.path.isfile(config_path):
        sys.exit(0)

    with open(config_path, "r", encoding="utf-8") as handle:
        original = handle.read()
    lines = original.splitlines(keepends=True)
    nl = chr(10)
    hook_line = 'command = "' + hook_path + '"' + nl


    def header_name(line):
        stripped = line.strip()
        if not stripped.startswith("["):
            return None
        return stripped.split("#", 1)[0].strip()


    def is_command_key(line):
        stripped = line.strip()
        if stripped.startswith("#") or "=" not in stripped:
            return False
        return stripped.split("=", 1)[0].strip() == "command"


    start = None
    for idx, line in enumerate(lines):
        if header_name(line) == "[hooks.wallpaper_applied]":
            start = idx
            break

    if start is None:
        if lines and not lines[-1].endswith(nl):
            lines[-1] += nl
        if lines and lines[-1].strip():
            lines.append(nl)
        lines.extend(["[hooks.wallpaper_applied]" + nl, hook_line])
    else:
        end = len(lines)
        for idx in range(start + 1, len(lines)):
            if header_name(lines[idx]) is not None:
                end = idx
                break
        for idx in range(start + 1, end):
            if is_command_key(lines[idx]):
                lines[idx] = hook_line
                break
        else:
            lines.insert(start + 1, hook_line)

    updated = "".join(lines)
    if updated != original:
        directory = os.path.dirname(config_path) or "."
        fd, temp_path = tempfile.mkstemp(prefix=".config.toml.", dir=directory)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write(updated)
            os.chmod(temp_path, os.stat(config_path).st_mode & 0o7777)
            os.replace(temp_path, config_path)
        except BaseException:
            try:
                os.unlink(temp_path)
            except FileNotFoundError:
                pass
            raise
  '';
in
{
  home.packages = [
    weLayerdDmsFrame
    weLayerdHookSync
  ];
  home.activation.updateWeLayerdHook = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${weLayerdHookSync}/bin/we-layerd-hook-sync "${config.home.homeDirectory}/.config/we-layerd/config.toml" "${weLayerdDmsFrame}/bin/we-layerd-dms-frame"
  '';
}
