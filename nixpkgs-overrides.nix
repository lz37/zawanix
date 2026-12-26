{
  inputs,
  system,
}:
# 临时修复与版本 pin 集中处。
# 本文件只放绕过当前上游/nixpkgs 回归的 workaround；问题消失后应逐项删除。
# 长期自定义请看 nixpkgs.nix。
let
  multiverse = inputs.nixpkgs-multiverse.lib.mkMultiverse {
    inherit system;
    config = {
      allowUnfree = true;
    };
  };
  # [TEMP] multiverse 版本 pin：本轮 unstable 升级出问题的普通顶层包。
  versionPins = {
    mission-center = "1.1.0";
    nix-du = "1.2.3";
    glances = "4.5.9";
    television = "0.15.7";
    mcp-nixos = "3.0.0";
    drawio = "32.6.1";
    binwalk = "2.4.3";
  };
  # 逐包走 mv.version：各自取“最新包含该版本的 nixpkgs revision”，
  # 不用 solvePins 的跨包 revision 合并（避免落入同版本更早的 build）。
  multiversePins =
    _final: _prev: builtins.mapAttrs (attr: ver: multiverse.version attr ver) versionPins;

  # 同时应用到主 pkgs 和 nogpu pkgs 的临时修复。
  sharedOverlay = _final: prev: {
    # [TEMP] clang 23 下 gnustep-base 1.29.0 的 constant-string 检测和
    # ObjC ivar __block 编译失败；强制走 NSConstantString 路径并去掉 ivar 上的 __block。
    gnustep-base = prev.gnustep-base.overrideAttrs (old: {
      preConfigure = (old.preConfigure or "") + ''
        export gs_cv_objc_compiler_supports_constant_string_class=yes
      '';
      postPatch = (old.postPatch or "") + ''
        substituteInPlace Headers/GNUstepBase/GSBlocks.h \
          --replace-fail "#define BLOCK_SCOPE __block" "#define BLOCK_SCOPE"
      '';
    });

    # [TEMP] MuPDF 1.28.5 的 wrapper 生成脚本假设 libclang 的 get_declaration()
    # 返回 struct 定义；clang 23 返回 forward declaration，导致 .refs 探测和
    # 嵌套 union 成员查找失败。这里改用 Cursor.get_definition()，并让
    # get_members 对 FIELD_DECL 先取字段类型再遍历。
    mupdf = prev.mupdf.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace scripts/wrap/parse.py \
          --replace-fail "base_type_cursor = base_type.get_declaration()" "base_type_cursor = base_type.get_declaration().get_definition() or base_type.get_declaration()" \
          --replace-fail "cursor = type_or_cursor.get_declaration()" "cursor = type_or_cursor.get_declaration().get_definition() or type_or_cursor.get_declaration()" \
          --replace-fail "cursor2 = cursor.underlying_typedef_type.get_declaration()" "cursor2 = cursor.underlying_typedef_type.get_declaration().get_definition() or cursor.underlying_typedef_type.get_declaration()" \
          --replace-fail "base_type_cursor = get_base_type( type_).get_declaration()" "base_type_cursor = get_base_type( type_).get_declaration().get_definition() or get_base_type( type_).get_declaration()" \
          --replace-fail "result_cursor = result_type.get_declaration()" "result_cursor = result_type.get_declaration().get_definition() or result_type.get_declaration()"
        sed -i 's/^    if isinstance( type_or_cursor, clang.cindex.Type):$/    if isinstance( type_or_cursor, clang.cindex.Cursor) and type_or_cursor.kind == clang.cindex.CursorKind.FIELD_DECL:\n        type_or_cursor = type_or_cursor.type\n    if isinstance( type_or_cursor, clang.cindex.Type):/' scripts/wrap/parse.py
      '';
    });

    # [TEMP] Sphinx 9.2 从当前目录解析 html_search_scorer；Python 文档的 conf.py
    # 写的是相对 Doc/ 的路径。给系统 python env 的 doc 输出挂这个修补版。
    python3DocPatched = prev.python3.doc.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace Doc/conf.py \
          --replace-fail 'html_search_scorer = "tools/static/search_scorer.js"' \
            'html_search_scorer = "Doc/tools/static/search_scorer.js"'
      '';
    });
  };

  # 仅主 pkgs 需要的临时修复。
  mainOverlay = _final: prev: {
    # [TEMP] deal 的测试 import docstring_parser.tests，而 docstring-parser 0.18.0 的包
    # 剔除了 tests 目录 → pytest 收集期报错（依赖链 nix-alien → pylddwrap → icontract）。
    # nix-alien 的 overlay 用 `pkgs = prev` 独立求值，改全局 python3Packages 到不了它，
    # 只能直接替换它的 python3。
    nix-alien = prev.nix-alien.override {
      python3 = prev.python3.override {
        packageOverrides = pfinal: pprev: {
          # deal 的测试套件在新工具链下已不可用：收集期 import
          # docstring_parser.tests（该包剔除了 tests 目录）、typeguard 4 移除
          # CallMemo、test_offline 需要访问 httpbin.org（沙箱无网）。
          # 另外 deal 4.24.6 的 build-system 仍写 flit_core<4，但 nixpkgs 已到
          # flit-core 4.2.0，pypaBuildPhase 会直接拒绝；放宽上限。
          deal = pprev.deal.overridePythonAttrs (old: {
            doCheck = false;
            postPatch = (old.postPatch or "") + ''
              substituteInPlace pyproject.toml \
                --replace-fail 'flit_core >=3.2,<4' 'flit_core >=3.2'
            '';
          });
        };
      };
    };

    # [TEMP] nixpkgs 已切到 nettle 4.0（libhogweed.so.7 / libnettle.so.9），
    # 但 QQ 内置 avsdk/librtmp.so 仍依赖 nettle 3.x 的 libhogweed.so.6 / libnettle.so.8。
    # 把 nixpkgs 自带的 nettle_3 加入 buildInputs，让 autoPatchelf 补齐 RPATH。
    qq = prev.qq.overrideAttrs (old: {
      buildInputs = (old.buildInputs or [ ]) ++ [ prev.nettle_3 ];
    });

    # [TEMP] sumneko.lua 4.0.4 改了 languageserver.js 的实现，旧 remove-chmod.patch
    # 不再适用；Nix store 里的 lua-language-server 本来就是只读 0555，chmod 分支不会触发。
    vscode-marketplace =
      let
        marketplace = prev.vscode-marketplace;
      in
      marketplace
      // {
        sumneko = marketplace.sumneko // {
          lua = marketplace.sumneko.lua.overrideAttrs (_: {
            patches = [ ];
          });
        };
      };

    vscode-selected-extensionsCompatible =
      let
        orig = prev.vscode-selected-extensionsCompatible;
        marketplace = orig.vscode-marketplace;
      in
      orig
      // {
        vscode-marketplace = marketplace // {
          sumneko = marketplace.sumneko // {
            lua = marketplace.sumneko.lua.overrideAttrs (_: {
              patches = [ ];
            });
          };
        };
      };
  };

  # 仅 nogpu python 需要的临时修复。
  nogpuOverlay = _final: prev: {
    python3 = prev.python3.override {
      packageOverrides = pfinal: pprev: {
        # [TEMP] tables 3.11.1 在 HDF5/新工具链下测试大面积失败；关闭测试。
        tables = pprev.tables.overridePythonAttrs (_: {
          doCheck = false;
        });
      };
    };
  };
in
{
  inherit multiversePins;
  overlays = [
    sharedOverlay
    mainOverlay
    multiversePins
  ];
  nogpuOverlays = [
    sharedOverlay
    nogpuOverlay
    multiversePins
  ];
}
