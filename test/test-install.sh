#!/bin/bash
# test-install.sh — install.sh 的安装/卸载回归测试（本地源码模式，不联网）
#
# 位置: <项目根>/test/test-install.sh
# 用法: bash test/test-install.sh
#
# 覆盖：
#   * 用户级安装（单文件自包含 CLI 直接装进 bin，不是符号链接）
#   * 安装元数据在 share/<app>/install/（旧 lib/ 布局不再产生）
#   * 安装清单 INSTALLED.json / INSTALLED.files 的内容
#   * --uninstall 按清单精确删除，且**不动**前缀里的无关文件与运行期数据
#   * --from-release 的参数解析（不实际下载：用 --no-deps-check + 非法版本快速失败）
set -uo pipefail

# 默认关闭 systemd 服务配置（避免测试机/开发机真的去动 systemd）；
# 服务相关用例在最后一节用 stub systemctl 单独验证。
export GOCRYPTFS_UI_SERVICE=0

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

INSTALL="$PROJECT_ROOT/install.sh"
BIN="$PROJECT_ROOT/target/release/gocryptfs-tui"

PASS=0
FAIL=0
check() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  ✅ $desc"
        PASS=$((PASS+1))
    else
        echo "  ❌ $desc"
        echo "     期望: $expected"
        echo "     实际: $actual"
        FAIL=$((FAIL+1))
    fi
}
exists() { [ -e "$1" ] && echo yes || echo no; }

if [ ! -x "$BIN" ]; then
    echo "错误: 未找到 $BIN，请先 make build" >&2
    exit 1
fi

echo "===== install.sh 回归测试 ====="
TMP="$(mktemp -d /tmp/gocryptfs-tui-install-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# ---- 1. 用户级安装（单文件 CLI 直接装进 bin，不再链接）----
P1="$TMP/user"
sh "$INSTALL" --prefix "$P1" --no-build --no-deps-check >/dev/null 2>&1
M1="$P1/share/gocryptfs-ui/install"
check "用户级安装: TUI 可执行" "yes" "$(exists "$P1/bin/gocryptfs-tui")"
check "用户级安装: CLI 是真实文件" "yes" \
    "$([ -f "$P1/bin/gocryptfs-cli" ] && [ ! -L "$P1/bin/gocryptfs-cli" ] && echo yes || echo no)"
check "用户级安装: CLI 可执行" "yes" "$([ -x "$P1/bin/gocryptfs-cli" ] && echo yes || echo no)"
check "用户级安装: 不再有 lib/ 目录" "no" "$(exists "$P1/lib/gocryptfs-ui")"
check "用户级安装: VERSION 存在" "yes" "$(exists "$M1/VERSION")"
check "用户级安装: Web 二进制存在" "yes" "$(exists "$P1/bin/gocryptfs-web")"
check "安装清单存在" "yes" "$(exists "$M1/INSTALLED.json")"
check "文件清单存在" "yes" "$(exists "$M1/INSTALLED.files")"
check "清单含 TUI 路径" "yes" \
    "$(grep -qx "$P1/bin/gocryptfs-tui" "$M1/INSTALLED.files" && echo yes || echo no)"
check "清单含 CLI 路径" "yes" \
    "$(grep -qx "$P1/bin/gocryptfs-cli" "$M1/INSTALLED.files" && echo yes || echo no)"
check "清单 source 为 local" "yes" \
    "$(grep -q '"source": "local:' "$M1/INSTALLED.json" && echo yes || echo no)"
check "清单含 Web 路径" "yes" \
    "$(grep -qx "$P1/bin/gocryptfs-web" "$M1/INSTALLED.files" && echo yes || echo no)"
check "CLI --version 报告 gocryptfs-cli 版本" "yes" \
    "$(env HOME="$TMP/home-cli" XDG_CONFIG_HOME="$TMP/home-cli/.config" "$P1/bin/gocryptfs-cli" --version 2>/dev/null | grep -q '^gocryptfs-cli ' && echo yes || echo no)"
check "CLI 可独立运行 (--help 含 --lang)" "yes" \
    "$(env HOME="$TMP/home-cli" XDG_CONFIG_HOME="$TMP/home-cli/.config" "$P1/bin/gocryptfs-cli" --help 2>/dev/null | grep -q -- '--lang' && echo yes || echo no)"

# ---- 1b. 旧布局升级（≤0.8：bin/gocryptfs-cli 是指向 lib/gocryptfs-ui 的符号链接）----
P8="$TMP/upgrade"
mkdir -p "$P8/bin" "$P8/lib/gocryptfs-ui/lib"
: > "$P8/lib/gocryptfs-ui/gocryptfs-cli"
ln -s "$P8/lib/gocryptfs-ui/gocryptfs-cli" "$P8/bin/gocryptfs-cli"
cp "$BIN" "$P8/bin/gocryptfs-tui"
out="$(sh "$INSTALL" --prefix "$P8" --no-build --no-deps-check 2>&1 || true)"
check "旧布局升级: 安装成功" "yes" \
    "$(printf '%s' "$out" | grep -q '\[OK\] installed' && echo yes || echo no)"
check "旧布局升级: CLI 变真实文件" "yes" \
    "$([ -f "$P8/bin/gocryptfs-cli" ] && [ ! -L "$P8/bin/gocryptfs-cli" ] && echo yes || echo no)"
check "旧布局升级: 旧 lib/ 已清理" "no" "$(exists "$P8/lib/gocryptfs-ui")"

# ---- 2. --system 语义（用 --prefix 覆盖落点以便在沙箱测试）----
P2="$TMP/system"
sh "$INSTALL" --system --prefix "$P2" --no-build --no-deps-check >/dev/null 2>&1
M2="$P2/share/gocryptfs-ui/install"
check "--system: CLI 为真实文件" "yes" \
    "$([ -f "$P2/bin/gocryptfs-cli" ] && [ ! -L "$P2/bin/gocryptfs-cli" ] && echo yes || echo no)"
check "--system: 清单收录 CLI" "yes" \
    "$(grep -qx "$P2/bin/gocryptfs-cli" "$M2/INSTALLED.files" && echo yes || echo no)"

# --no-link-cli / --link-cli 兼容旧参数（现在都是 no-op，CLI 始终安装）
P3="$TMP/nolink"
sh "$INSTALL" --system --prefix "$P3" --no-link-cli --no-build --no-deps-check >/dev/null 2>&1
check "--no-link-cli 兼容且 CLI 仍安装" "yes" "$(exists "$P3/bin/gocryptfs-cli")"

# --no-web：只装 TUI
P5="$TMP/noweb"
sh "$INSTALL" --prefix "$P5" --no-build --no-web --no-deps-check >/dev/null 2>&1
check "--no-web: TUI 已安装" "yes" "$(exists "$P5/bin/gocryptfs-tui")"
check "--no-web: 未安装 Web" "no" "$(exists "$P5/bin/gocryptfs-web")"

# ---- 3. 卸载：按清单删除，不动无关文件与运行期数据 ----
echo keep > "$P1/bin/unrelated-tool"
mkdir -p "$P1/share/gocryptfs-ui/backend"
echo keep > "$P1/share/gocryptfs-ui/backend/runtime-file"
echo keep > "$P1/share/gocryptfs-ui/state.json"
sh "$INSTALL" --uninstall --prefix "$P1" >/dev/null 2>&1
check "卸载: TUI 已删除" "no" "$(exists "$P1/bin/gocryptfs-tui")"
check "卸载: CLI 已删除" "no" "$(exists "$P1/bin/gocryptfs-cli")"
check "卸载: Web 已删除" "no" "$(exists "$P1/bin/gocryptfs-web")"
check "卸载: 安装元数据已删除" "no" "$(exists "$M1")"
check "卸载: 运行期 backend 保留" "yes" "$(exists "$P1/share/gocryptfs-ui/backend/runtime-file")"
check "卸载: 运行期 state 保留" "yes" "$(exists "$P1/share/gocryptfs-ui/state.json")"
check "卸载: 无关文件保留 (bin)" "yes" "$(exists "$P1/bin/unrelated-tool")"

# 有清单时也不应误删前缀之外的路径
OUTSIDE="$TMP/outside.txt"
echo keep > "$OUTSIDE"
printf '%s\n' "$OUTSIDE" >> "$M2/INSTALLED.files"
sh "$INSTALL" --uninstall --prefix "$P2" >/dev/null 2>&1
check "卸载: 拒绝删除前缀外路径" "yes" "$(exists "$OUTSIDE")"

# ---- 4. POSIX sh 兼容性（dash 是 Debian/Ubuntu 的 /bin/sh，用户习惯 curl | sh）----
if command -v dash >/dev/null 2>&1; then
    dash -n "$INSTALL" >/dev/null 2>&1 && v=0 || v=1
    check "install.sh 通过 dash 语法检查" "0" "$v"
fi
sh -n "$INSTALL" >/dev/null 2>&1 && v=0 || v=1
check "install.sh 通过 sh 语法检查" "0" "$v"

# 管道执行（模拟 curl ... | sh -s -- ...）
P4="$TMP/piped"
cat "$INSTALL" | sh -s -- --prefix "$P4" --no-build --no-deps-check >/dev/null 2>&1
check "管道执行: TUI 已安装" "yes" "$(exists "$P4/bin/gocryptfs-tui")"
check "管道执行: 清单已写" "yes" "$(exists "$P4/share/gocryptfs-ui/install/INSTALLED.json")"
# 管道执行时不应把 $0（=sh）当成脚本路径来提示
out="$(cat "$INSTALL" | sh -s -- --prefix "$P4" --no-build --no-deps-check 2>&1 | tail -3)"
case "$out" in *"gocryptfs-ui-install.sh"*) v=1 ;; *) v=0 ;; esac
check "管道执行: 卸载提示给出 URL 形式" "1" "$v"

# ---- 5. 默认落点与 --user（用假 HOME，避免动真实 ~/.local）----
FAKEHOME="$TMP/home1"
mkdir -p "$FAKEHOME"
env HOME="$FAKEHOME" sh "$INSTALL" --no-build --no-deps-check >/dev/null 2>&1
check "默认落点为用户级 ~/.local" "yes" "$(exists "$FAKEHOME/.local/bin/gocryptfs-tui")"
check "默认落点不含系统目录" "no" "$(exists "$FAKEHOME/usr/local/bin/gocryptfs-tui")"

FAKEHOME2="$TMP/home2"
mkdir -p "$FAKEHOME2"
env HOME="$FAKEHOME2" sh "$INSTALL" --user --no-build --no-deps-check >/dev/null 2>&1
check "--user 等价默认落点" "yes" "$(exists "$FAKEHOME2/.local/bin/gocryptfs-tui")"

# ---- 6. 模式自动判断 ----
# 5.1 管道执行（无源码树）→ 必须走 Release，绝不能尝试编译
out="$(GOCRYPTFS_TUI_REPO=nonexistent/none cat "$INSTALL" | sh -s -- --prefix "$TMP/mode-release" 2>&1 || true)"
case "$out" in *"source: Release"*) v=1 ;; *) v=0 ;; esac
check "管道执行默认走 Release" "1" "$v"
case "$out" in *"building gocryptfs-tui"*) v=0 ;; *) v=1 ;; esac
check "管道执行不会尝试编译" "1" "$v"

# 5.2 仓库内执行 → 本地模式；没有 cargo 时给出可操作提示
out="$(cd "$PROJECT_ROOT" && env PATH=/usr/bin:/bin sh "$INSTALL" --prefix "$TMP/mode-local" 2>&1 || true)"
case "$out" in *"cargo was not found"*) v=1 ;; *) v=0 ;; esac
check "本地模式缺 cargo 时给出提示" "1" "$v"
case "$out" in *"--from-release"*) v=1 ;; *) v=0 ;; esac
check "提示里给出 --from-release 用法" "1" "$v"

# 5.3 显式 --local 优先于自动判断（即使管道执行）
out="$(cat "$INSTALL" | sh -s -- --local --no-build --prefix "$TMP/mode-forced" --no-deps-check 2>&1 || true)"
case "$out" in *"source: local build"*) v=1 ;; *) v=0 ;; esac
check "--local 强制本地模式" "1" "$v"

# 6.3 源码树里没有产物也没有 cargo → 自动回退 Release（不再因缺 cargo 失败）
FAKEREPO="$TMP/fakerepo"
mkdir -p "$FAKEREPO/src" "$FAKEREPO/shell"
: > "$FAKEREPO/Cargo.toml"
: > "$FAKEREPO/src/main.rs"
: > "$FAKEREPO/shell/gocryptfs-cli"   # 源码树标记（install.sh 布局无关判定）
cp "$INSTALL" "$FAKEREPO/install.sh"
out="$(cd "$FAKEREPO" && env PATH=/usr/bin:/bin GOCRYPTFS_TUI_REPO=nonexistent/none sh ./install.sh --prefix "$TMP/fallback" 2>&1 || true)"
case "$out" in *"using the Release binary"*) v=1 ;; *) v=0 ;; esac
check "无 cargo 时自动回退 Release" "1" "$v"
case "$out" in *"local mode needs the Rust toolchain"*) v=0 ;; *) v=1 ;; esac
check "回退时不报致命 cargo 错误" "1" "$v"

# 6.4 clone 模式默认取当前 checkout 的 tag
tag="$(git -C "$PROJECT_ROOT" describe --tags --abbrev=0 2>/dev/null || true)"
if [ -n "$tag" ]; then
    out="$(cd "$PROJECT_ROOT" && GOCRYPTFS_TUI_REPO=nonexistent/none sh "$INSTALL" --from-release --prefix "$TMP/tagver" 2>&1 || true)"
    case "$out" in *"source: Release ($tag,"*) v=1 ;; *) v=0 ;; esac
    check "clone 模式默认版本为当前 tag ($tag)" "1" "$v"
fi

# ---- 7. 参数解析：--version 需要版本号；未知参数报错 ----
out="$(sh "$INSTALL" --version 2>&1 >/dev/null || true)"
case "$out" in *"needs a version"*) v=1 ;; *) v=0 ;; esac
check "--version 缺版本号报错" "1" "$v"
out="$(sh "$INSTALL" --bogus 2>&1 || true)"
case "$out" in *"unknown argument"*) v=1 ;; *) v=0 ;; esac
check "未知参数报错" "1" "$v"

# ---- 7b. Release 安装路径（本地目录镜像，离线可测）：新资产名 + 双二进制 + 后端 ----
DIST="$TMP/distrib"
mkdir -p "$DIST/stage/gocryptfs-ui-x86_64-unknown-linux-gnu"
cp "$BIN" "$DIST/stage/gocryptfs-ui-x86_64-unknown-linux-gnu/gocryptfs-tui"
cp "$PROJECT_ROOT/target/release/gocryptfs-web" "$DIST/stage/gocryptfs-ui-x86_64-unknown-linux-gnu/gocryptfs-web"
( cd "$DIST/stage" && tar -cJf "../gocryptfs-ui-x86_64-unknown-linux-gnu.tar.xz" gocryptfs-ui-x86_64-unknown-linux-gnu )
( cd "$DIST" && sha256sum gocryptfs-ui-x86_64-unknown-linux-gnu.tar.xz > gocryptfs-ui-x86_64-unknown-linux-gnu.tar.xz.sha256 )
( cd "$PROJECT_ROOT" && git archive --format=tar.gz HEAD > "$DIST/source.tar.gz" )
( cd "$DIST" && sha256sum source.tar.gz > source.tar.gz.sha256 )

P6="$TMP/release-mode"
out="$(sh "$INSTALL" --from-release --release-base "$DIST" --prefix "$P6" --no-deps-check 2>&1)"
check "Release 模式: sha256 校验通过" "yes" \
    "$(printf '%s' "$out" | grep -q 'sha256 verified' && echo yes || echo no)"
check "Release 模式: TUI 已安装" "yes" "$(exists "$P6/bin/gocryptfs-tui")"
check "Release 模式: Web 已安装" "yes" "$(exists "$P6/bin/gocryptfs-web")"
check "Release 模式: 独立 CLI 已安装 (真实文件)" "yes" \
    "$([ -f "$P6/bin/gocryptfs-cli" ] && [ ! -L "$P6/bin/gocryptfs-cli" ] && echo yes || echo no)"
check "Release 模式: CLI 版本已烘焙 (非 unknown)" "yes" \
    "$(env HOME="$TMP/home-rel" "$P6/bin/gocryptfs-cli" --version 2>/dev/null | grep -q '^gocryptfs-cli [^u]' && echo yes || echo no)"
check "Release 模式: 安装元数据在 share/install" "yes" "$(exists "$P6/share/gocryptfs-ui/install/INSTALLED.json")"

# 旧资产前缀回退：只有 gocryptfs-tui-*.tar.xz 时也能装
DIST_OLD="$TMP/distrib-old"
mkdir -p "$DIST_OLD/stage/gocryptfs-tui-x86_64-unknown-linux-gnu"
cp "$BIN" "$DIST_OLD/stage/gocryptfs-tui-x86_64-unknown-linux-gnu/gocryptfs-tui"
( cd "$DIST_OLD/stage" && tar -cJf "../gocryptfs-tui-x86_64-unknown-linux-gnu.tar.xz" gocryptfs-tui-x86_64-unknown-linux-gnu )
( cd "$DIST_OLD" && sha256sum gocryptfs-tui-x86_64-unknown-linux-gnu.tar.xz > gocryptfs-tui-x86_64-unknown-linux-gnu.tar.xz.sha256 )
cp "$DIST/source.tar.gz" "$DIST/source.tar.gz.sha256" "$DIST_OLD/"
P7="$TMP/release-old"
sh "$INSTALL" --from-release --release-base "$DIST_OLD" --prefix "$P7" --no-deps-check >/dev/null 2>&1
check "旧资产前缀回退可安装" "yes" "$(exists "$P7/bin/gocryptfs-tui")"

# ---- 8. 输出必须全英文（提示不随 locale 变化）----
out="$(sh "$INSTALL" --help 2>&1)"
if printf '%s' "$out" | LC_ALL=C grep -qP '\p{Han}'; then v=0; else v=1; fi
check "--help 输出无中文" "1" "$v"

rm -rf "$TMP/en"
out="$(sh "$INSTALL" --prefix "$TMP/en" --no-build --no-deps-check 2>&1; sh "$INSTALL" --uninstall --prefix "$TMP/en" 2>&1)"
if printf '%s' "$out" | LC_ALL=C grep -qP '\p{Han}'; then v=0; else v=1; fi
check "安装/卸载输出无中文" "1" "$v"

# ---- 9. systemd 常驻服务（默认启用；用 stub systemctl + 假 HOME 隔离）----
SVC="$TMP/svc"
mkdir -p "$SVC/home" "$SVC/home-noweb" "$SVC/home-noargs" "$SVC/run"
cat > "$SVC/systemctl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SVC_LOG"
exit 0
STUB
chmod +x "$SVC/systemctl"

PS="$TMP/svc-prefix"
: > "$SVC/calls.log"
env HOME="$SVC/home" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --prefix "$PS" --no-build --no-deps-check >/dev/null 2>&1
UNIT="$SVC/home/.config/systemd/user/gocryptfs-web.service"
check "服务: user unit 已写入" "yes" "$(exists "$UNIT")"
check "服务: ExecStart 指向安装前缀" "yes" \
    "$(grep -q "^ExecStart=$PS/bin/gocryptfs-web --listen 127.0.0.1:30032$" "$UNIT" && echo yes || echo no)"
check "服务: WantedBy=default.target" "yes" \
    "$(grep -qx 'WantedBy=default.target' "$UNIT" && echo yes || echo no)"
check "服务: 不含 User= (user scope)" "no" \
    "$(grep -q '^User=' "$UNIT" && echo yes || echo no)"
check "服务: 关闭 mount namespace 硬化" "yes" \
    "$(grep -qx 'NoNewPrivileges=no' "$UNIT" && grep -qx 'PrivateTmp=no' "$UNIT" \
       && grep -qx 'ProtectSystem=no' "$UNIT" && grep -qx 'ProtectHome=no' "$UNIT" && echo yes || echo no)"
check "服务: daemon-reload 已调用" "yes" \
    "$(grep -qx -- '--user daemon-reload' "$SVC/calls.log" && echo yes || echo no)"
check "服务: enable 已调用" "yes" \
    "$(grep -qx -- '--user enable gocryptfs-web' "$SVC/calls.log" && echo yes || echo no)"
check "服务: restart 已调用" "yes" \
    "$(grep -qx -- '--user restart gocryptfs-web' "$SVC/calls.log" && echo yes || echo no)"

# --service-no-start：写 unit + enable，但不 start
: > "$SVC/calls.log"
env HOME="$SVC/home-noargs" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --prefix "$TMP/svc-nostart" --no-build --no-deps-check \
    --service-no-start >/dev/null 2>&1
UNIT2="$SVC/home-noargs/.config/systemd/user/gocryptfs-web.service"
check "服务: --service-no-start 写了 unit" "yes" "$(exists "$UNIT2")"
check "服务: --service-no-start 不 restart" "no" \
    "$(grep -q -- 'restart gocryptfs-web' "$SVC/calls.log" && echo yes || echo no)"

# --no-service：完全不写 unit
env HOME="$SVC/home-noweb" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --prefix "$TMP/svc-nosvc" --no-build --no-deps-check \
    --no-service >/dev/null 2>&1
check "服务: --no-service 不写 unit" "no" \
    "$(exists "$SVC/home-noweb/.config/systemd/user/gocryptfs-web.service")"

# --no-web：没有 gocryptfs-web 时跳过服务配置
env HOME="$SVC/home-noweb2" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --prefix "$TMP/svc-noweb" --no-build --no-deps-check \
    --no-web >/dev/null 2>&1
check "服务: --no-web 不写 unit" "no" \
    "$(exists "$SVC/home-noweb2/.config/systemd/user/gocryptfs-web.service")"

# --service-extra-args：参数进入 ExecStart
env HOME="$SVC/home-extra" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --prefix "$TMP/svc-extra" --no-build --no-deps-check \
    --service-extra-args "--trust-proxy" >/dev/null 2>&1
check "服务: --service-extra-args 进入 ExecStart" "yes" \
    "$(grep -q -- '^ExecStart=.*--trust-proxy$' "$SVC/home-extra/.config/systemd/user/gocryptfs-web.service" && echo yes || echo no)"

# 卸载：停/禁用/删除 unit
: > "$SVC/calls.log"
env HOME="$SVC/home" XDG_RUNTIME_DIR="$SVC/run" SYSTEMCTL="$SVC/systemctl" SVC_LOG="$SVC/calls.log" \
    GOCRYPTFS_UI_SERVICE=1 sh "$INSTALL" --uninstall --prefix "$PS" >/dev/null 2>&1
check "服务: 卸载删除 user unit" "no" "$(exists "$UNIT")"
check "服务: 卸载调用 stop" "yes" \
    "$(grep -q -- 'stop gocryptfs-web' "$SVC/calls.log" && echo yes || echo no)"
check "服务: 卸载调用 disable" "yes" \
    "$(grep -q -- 'disable gocryptfs-web' "$SVC/calls.log" && echo yes || echo no)"

echo ""
echo "===== 结果 ====="
echo "PASS: $PASS"
echo "FAIL: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "🎉 全部通过"
