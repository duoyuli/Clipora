#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/vm/require-guest.sh" || exit 78
#
# scripts/test-install.sh — “Install Clipora.command” 的隔离测试（T14）。
#
# 隔离约定：
#   - 所有安装调用都带 CLIPORA_INSTALL_TARGET_DIR=<mktemp 目录>/... 与
#     CLIPORA_NO_PAUSE=1，绝不写真实 /Applications；也不会调用 open 启动应用。
#   - PATH 最前面放 sudo / open / osascript / launchctl / tccutil / pkill / killall / sfltool
#     以及 lipo / otool / xcrun / xcode-select 的桩程序：一旦安装脚本调用任一命令就记录到文件，
#     测试判 FAIL；而 lipo 等开发者工具桩始终返回失败（模拟干净 macOS 没有 Command Line Tools），
#     所有用例在这个环境下都必须通过。测试自身也不调用 lipo，只用系统自带的 od/plutil 等命令。
#   - 只读真实系统状态（/Applications/Paste.app 与 /Applications/Clipora.app 的 stat、
#     旧 Paste 的 PID、launchctl 列表、~/Library/LaunchAgents 列表、真实数据目录、偏好与 TCC
#     存储的元数据），测试前后逐字比较，不改动它们。
#   - 临时目录由 trap 在退出时删除；完整输出 tee 到 .build/evidence/install/test-install.log。
#
# 用法：scripts/test-install.sh（可反复执行；需先有 dist/Clipora.app）。
#
set -uo pipefail

ROOT="$(cd -P "$(dirname "$0")/.." && pwd -P)"
INSTALL_SCRIPT="$ROOT/Install Clipora.command"
SOURCE_APP_DEFAULT="$ROOT/dist/Clipora.app"
EVIDENCE_DIR="$ROOT/.build/evidence/install"
LOG_FILE="$EVIDENCE_DIR/test-install.log"
USER_HOME="/Users/$(id -un)"
PYTHON3="$(command -v python3 2>/dev/null || true)"

PASS_COUNT=0
FAIL_COUNT=0

# Resolve the temp dir to its physical path: on macOS /var is a symlink to /private/var, and
# the installer resolves its own root with `pwd -P`; comparing logical vs physical paths would
# fail the fake-project-root check on a clean guest (TMPDIR=/var/folders/...).
TMP="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/clipora-install-tests.XXXXXX")" && pwd -P)"
TMP_TARGET_DIR="$TMP/Applications"
SHIM_DIR="$TMP/shim-bin"
SHIM_CALL_LOG="$TMP/shim-called.log"
export SHIM_CALL_LOG

# 运行 install_run 的可选覆盖（每个用例设置后要复位）
T_TARGET_DIR=""
T_SOURCE_APP=""
T_RUN_CWD=""
T_EXTRA_ENV=""
RUN_OUT="$TMP/last-install-output.txt"
RUN_RC=0

cleanup() {
    if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
        chmod -R u+rwX "$TMP" 2>/dev/null || true
        rm -rf "$TMP" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# --- 断言与输出 -------------------------------------------------------------------------
section() {
    printf '\n========================================================================\n'
    printf '%s\n' "$*"
    printf '========================================================================\n'
}

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  PASS: %s\n' "$*"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '  FAIL: %s\n' "$*"
}

assert_rc_zero() {
    local desc="$1"
    if [ "$RUN_RC" -eq 0 ]; then pass "$desc"; else fail "${desc}（退出码 ${RUN_RC}，期望 0）"; fi
}

assert_rc_nonzero() {
    local desc="$1"
    if [ "$RUN_RC" -ne 0 ]; then pass "${desc}（退出码 ${RUN_RC}）"; else fail "${desc}（退出码为 0，期望非 0）"; fi
}

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        pass "$desc"
    else
        fail "${desc}（期望：${expected}；实际：${actual}）"
    fi
}

assert_ne() {
    local desc="$1" unexpected="$2" actual="$3"
    if [ "$unexpected" != "$actual" ]; then
        pass "$desc"
    else
        fail "${desc}（不应等于：${unexpected}）"
    fi
}

assert_dir() {
    local desc="$1" path="$2"
    if [ -d "$path" ]; then pass "$desc"; else fail "${desc}（不存在：${path}）"; fi
}

assert_not_exists() {
    local desc="$1" path="$2"
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then pass "$desc"; else fail "${desc}（不应存在：${path}）"; fi
}

assert_output_has() {
    local desc="$1" literal="$2"
    if grep -qF -- "$literal" "$RUN_OUT" 2>/dev/null; then
        pass "$desc"
    else
        fail "${desc}（脚本输出缺少「${literal}」）"
    fi
}

assert_output_lacks() {
    local desc="$1" literal="$2"
    if grep -qF -- "$literal" "$RUN_OUT" 2>/dev/null; then
        fail "${desc}（脚本输出不应出现「${literal}」）"
    else
        pass "$desc"
    fi
}

# 目标目录里应当只有 Clipora.app（无 .installing / .backup 等残留）
assert_only_target() {
    local desc="$1" dir="$2"
    local entries=""
    entries="$(ls -A "$dir" 2>/dev/null | LC_ALL=C sort | tr '\n' ',')"
    if [ "$entries" = "Clipora.app," ]; then
        pass "$desc"
    else
        fail "${desc}（目录内容：${entries:-空}，期望只有 Clipora.app）"
    fi
}

assert_dir_empty() {
    local desc="$1" dir="$2"
    local entries=""
    entries="$(ls -A "$dir" 2>/dev/null | LC_ALL=C sort | tr '\n' ',')"
    if [ -z "$entries" ]; then
        pass "$desc"
    else
        fail "${desc}（目录内容：${entries}，期望为空）"
    fi
}

show_run_output() {
    printf '  ── 安装脚本输出（退出码 %s；cwd=%s；target=%s；source=%s）──\n' \
        "$RUN_RC" "${T_RUN_CWD:-$TMP}" "${T_TARGET_DIR:-$TMP_TARGET_DIR}" "${T_SOURCE_APP:-<默认 dist>}"
    LC_ALL=C tr -d '\r' < "$RUN_OUT" | sed 's/^/    | /'
    printf '  ────────────────────────────────────────────────────────────\n'
}

# --- 工具函数 ---------------------------------------------------------------------------
stat_line() {
    local p="$1"
    if [ -e "$p" ] || [ -L "$p" ]; then
        stat -f '%N|dev=%d|ino=%i|mtime=%m|ctime=%c|size=%z|mode=%Sp|owner=%Su|group=%Sg' "$p" 2>&1 || true
    else
        echo "ABSENT:$p"
    fi
}

snapshot_real_applications() {
    local p
    for p in "/Applications/Clipora.app" \
             "/Applications/Paste.app" \
             "/Applications/Paste.app/Contents/Info.plist" \
             "/Applications/Paste.app/Contents/MacOS/Paste"; do
        stat_line "$p"
    done
}

snapshot_old_paste_pids() {
    pgrep -f '/Applications/Paste[.]app/Contents/MacOS/Paste' 2>/dev/null | LC_ALL=C sort -n | tr '\n' ',' || true
}

snapshot_old_paste_detail() {
    local pid
    for pid in $(pgrep -f '/Applications/Paste[.]app/Contents/MacOS/Paste' 2>/dev/null); do
        ps -p "$pid" -o 'pid=,lstart=,comm=' 2>/dev/null || echo "PID_GONE:$pid"
    done
}

snapshot_one_dir() {
    local dir="$1"
    if [ -d "$dir" ]; then
        find "$dir" -maxdepth 4 -print 2>/dev/null | while IFS= read -r p; do
            stat_line "$p"
        done | LC_ALL=C sort
    else
        echo "ABSENT:$dir"
    fi
}

# 只统计「可能由安装脚本或其目标启动」的 Clipora 进程：可执行路径在真实
# /Applications/Clipora.app 或本次临时目录下。其他子任务并行跑 e2e 时可能从
# 项目 dist/ 启动本应用（带 --test-pasteboard），不属于本测试的残留，用 NOTE 单独列出。
snapshot_clipora_pids() {
    pgrep -fl 'Clipora[.]app/Contents/MacOS/Clipora' 2>/dev/null \
        | grep -F -e "$TMP" -e "/Applications/Clipora.app" | LC_ALL=C sort || true
}

snapshot_other_clipora_pids() {
    pgrep -fl 'Clipora[.]app/Contents/MacOS/Clipora' 2>/dev/null \
        | grep -F -v -e "$TMP" -e "/Applications/Clipora.app" | LC_ALL=C sort || true
}

snapshot_system_state() {
    local h="$USER_HOME"
    echo "== launchctl list (wiheads | clipora) =="
    launchctl list 2>/dev/null | grep -iE 'wiheads|clipora' | LC_ALL=C sort || true
    echo "== user LaunchAgents (wiheads | clipora) =="
    ls -la "$h/Library/LaunchAgents" 2>/dev/null | grep -iE 'wiheads|clipora' | LC_ALL=C sort || true
    echo "== /Library/LaunchAgents (wiheads | clipora) =="
    ls -la /Library/LaunchAgents 2>/dev/null | grep -iE 'wiheads|clipora' | LC_ALL=C sort || true
    echo "== /Library/LaunchDaemons (wiheads | clipora) =="
    ls -la /Library/LaunchDaemons 2>/dev/null | grep -iE 'wiheads|clipora' | LC_ALL=C sort || true
    echo "== Clipora preferences plist =="
    stat_line "$h/Library/Preferences/io.github.duoyuli.clipora.plist"
    echo "== Clipora data dir (real) =="
    snapshot_one_dir "$h/Library/Application Support/Clipora"
    if [ "$HOME/Library/Application Support/Clipora" != "$h/Library/Application Support/Clipora" ]; then
        snapshot_one_dir "$HOME/Library/Application Support/Clipora"
    fi
    echo "== TCC authorization db metadata =="
    stat_line "$h/Library/Application Support/com.apple.TCC/TCC.db"
    stat_line "/Library/Application Support/com.apple.TCC/TCC.db"
    echo "== Clipora processes =="
    snapshot_clipora_pids
}

# 生成一个内容不同但同样合法的源：改 CFBundleVersion 后 ad-hoc 重签。
make_resigned_variant() {
    local dest="$1" version="$2"
    mkdir -p "$(dirname "$dest")" || return 1
    ditto "$SOURCE_APP_DEFAULT" "$dest" || return 1
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$dest/Contents/Info.plist" >/dev/null 2>&1 || return 1
    codesign --force --sign - --timestamp=none "$dest" >/dev/null 2>&1 || return 1
    codesign --verify --deep --strict "$dest" >/dev/null 2>&1 || return 1
    [ "$(plutil -extract CFBundleVersion raw -o - "$dest/Contents/Info.plist" 2>/dev/null || true)" = "$version" ] || return 1
    return 0
}

# 应用指纹：全部文件的相对路径/权限/md5 + 可执行文件 md5 + 签名信息（含 CDHash）。
app_fingerprint() {
    local app="$1"
    if [ ! -d "$app" ]; then
        echo "ABSENT"
        return 0
    fi
    local manifest=""
    manifest="$(cd "$app" && find . -print 2>/dev/null | LC_ALL=C sort | while IFS= read -r rel; do
        if [ -f "$rel" ] && [ ! -L "$rel" ]; then
            printf '%s|%s|%s\n' "$rel" "$(stat -f '%Sp' "$rel" 2>/dev/null || echo '?')" "$(md5 -q "$rel" 2>/dev/null || echo NA)"
        else
            printf '%s|%s\n' "$rel" "$(stat -f '%Sp' "$rel" 2>/dev/null || echo '?')"
        fi
    done)"
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist" 2>/dev/null || true)"
    local cdinfo=""
    cdinfo="$(codesign -dvv "$app" 2>&1 | grep -E '^(Identifier|Format|Signature|CDHash|TeamIdentifier)=' | LC_ALL=C sort | tr '\n' ';' || true)"
    printf 'CDSIGN:%s\nEXECMD5:%s\nFILES:\n%s\n' \
        "$cdinfo" \
        "$(md5 -q "$app/Contents/MacOS/$exec_name" 2>/dev/null || echo NA)" \
        "$manifest"
}

bundle_version_of() {
    plutil -extract CFBundleVersion raw -o - "$1/Contents/Info.plist" 2>/dev/null || echo "?"
}

bundle_id_of() {
    plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null || echo "?"
}

# 读取 .app 可执行文件的薄 Mach-O 架构名（只用系统自带 od 读文件头，不调用 lipo，
# 不依赖 Command Line Tools；与安装脚本的检测实现相互独立）。
archs_of() {
    local app="$1"
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist" 2>/dev/null || true)"
    local bin="$app/Contents/MacOS/$exec_name"
    [ -f "$bin" ] || return 0
    local hex=""
    hex="$(od -An -v -tx1 -N 32 "$bin" 2>/dev/null | tr -d ' \t\r\n')" || hex=""
    local magic="${hex:0:8}"
    case "$magic" in
        cffaedfe)   # 小端 64 位 Mach-O：cputype 在字节 4..7，cpusubtype 在 8..11
            local ct="${hex:14:2}${hex:12:2}${hex:10:2}${hex:8:2}"
            local st="${hex:22:2}${hex:20:2}${hex:18:2}${hex:16:2}"
            case "$ct" in
                0100000c)
                    case "${st:2:6}" in
                        000000|000001) printf 'arm64' ;;
                        000002) printf 'arm64e' ;;
                        *) printf 'arm64e-variant-0x%s' "$st" ;;
                    esac
                    ;;
                01000007) printf 'x86_64' ;;
                00000007) printf 'i386' ;;
                0000000c) printf 'arm' ;;
                0200000c) printf 'arm64_32' ;;
                *) printf 'unknown-0x%s' "$ct" ;;
            esac
            ;;
        cefaedfe) printf 'mach-o-32' ;;
        feedface|feedfacf) printf 'mach-o-big-endian' ;;
        cafebabe|bebabeca|cafebabf|bfbafeca) printf 'fat-universal' ;;
        *) printf 'not-mach-o' ;;
    esac
}

app_stat_id() {
    stat -f '%d|%i|%m|%z' "$1" 2>/dev/null || echo "ABSENT"
}

verify_signature() {
    codesign --verify --deep --strict "$1" >/dev/null 2>&1
}

# 把十六进制字符串（按文件字节顺序书写）转成 printf %b 的 \xNN 转义。
hex_to_escapes() {
    printf '%s' "$1" | sed 's/../\\x&/g'
}

be32_escapes() {
    printf '%08x' "$1" | sed 's/../\\x&/g'
}

# copy_dist_exec_with_patched_bytes <dest> <offset> <按文件字节顺序的十六进制>
# 复制 dist 的可执行文件并改写 Mach-O 头里的若干字节，用来构造非 arm64 样本（不依赖 lipo）。
copy_dist_exec_with_patched_bytes() {
    local dest="$1" offset="$2" bytes_hex="$3"
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$SOURCE_APP_DEFAULT/Contents/Info.plist" 2>/dev/null || true)"
    [ -n "$exec_name" ] || return 1
    mkdir -p "$(dirname "$dest")" || return 1
    cp "$SOURCE_APP_DEFAULT/Contents/MacOS/$exec_name" "$dest" || return 1
    ( printf '%b' "$(hex_to_escapes "$bytes_hex")" | dd of="$dest" bs=1 seek="$offset" conv=notrunc >/dev/null 2>&1 ) || return 1
    return 0
}

# 用给定可执行文件替换 .app 内的可执行文件并 ad-hoc 重签，生成用于触发单项校验失败的夹具。
make_app_with_executable() {
    local dest="$1" src_bin="$2"
    mkdir -p "$(dirname "$dest")" || return 1
    ditto "$SOURCE_APP_DEFAULT" "$dest" || return 1
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$dest/Contents/Info.plist" 2>/dev/null || true)"
    [ -n "$exec_name" ] || return 1
    cp "$src_bin" "$dest/Contents/MacOS/$exec_name" || return 1
    chmod +x "$dest/Contents/MacOS/$exec_name" || return 1
    codesign --force --sign - --timestamp=none "$dest" >/dev/null 2>&1 || return 1
    codesign --verify --deep --strict "$dest" >/dev/null 2>&1 || return 1
    return 0
}

# make_synthetic_fat <out> <slice1> <cputype1_be_hex> <cpusubtype1_be_hex> <slice2> <cputype2_be_hex> <cpusubtype2_be_hex>
# 用大端 fat 头 + 两份 16KB 对齐的切片拼出真实的 fat/universal 容器（不调用 lipo）。
make_synthetic_fat() {
    local out="$1" s1="$2" ct1="$3" st1="$4" s2="$5" ct2="$6" st2="$7"
    local size1="" size2="" off1=16384 off2=0 hlen=0 pad1=0 pad2=0
    size1="$(stat -f %z "$s1" 2>/dev/null || true)"
    size2="$(stat -f %z "$s2" 2>/dev/null || true)"
    case "$size1$size2" in ''|*[!0-9]*) return 1 ;; esac
    off2=$(( off1 + ((size1 + 16383) / 16384) * 16384 ))
    local hdr=""
    hdr="\\xca\\xfe\\xba\\xbe\\x00\\x00\\x00\\x02"
    hdr="$hdr$(hex_to_escapes "$ct1")$(hex_to_escapes "$st1")$(be32_escapes "$off1")$(be32_escapes "$size1")\\x00\\x00\\x00\\x0e"
    hdr="$hdr$(hex_to_escapes "$ct2")$(hex_to_escapes "$st2")$(be32_escapes "$off2")$(be32_escapes "$size2")\\x00\\x00\\x00\\x0e"
    printf '%b' "$hdr" > "$out" || return 1
    hlen="$(stat -f %z "$out" 2>/dev/null || echo 0)"
    pad1=$(( off1 - hlen ))
    pad2=$(( off2 - off1 - size1 ))
    [ "$pad1" -ge 0 ] && [ "$pad2" -ge 0 ] || return 1
    head -c "$pad1" /dev/zero >> "$out" || return 1
    cat "$s1" >> "$out" || return 1
    head -c "$pad2" /dev/zero >> "$out" || return 1
    cat "$s2" >> "$out" || return 1
    return 0
}

dist_executable_path() {
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$SOURCE_APP_DEFAULT/Contents/Info.plist" 2>/dev/null || true)"
    printf '%s' "$SOURCE_APP_DEFAULT/Contents/MacOS/$exec_name"
}

# 执行根目录安装脚本（stdin_mode: "__EOF__" 表示 /dev/null，其余按 %b 解释后作为 stdin）。
# 总是带目标目录覆盖、CLIPORA_NO_PAUSE=1、PATH 桩；可在 T_RUN_CWD 指定的目录运行。
install_run() {
    local stdin_mode="$1"
    shift
    RUN_OUT="$TMP/last-install-output.txt"
    local cwd="${T_RUN_CWD:-$TMP}"
    local target="${T_TARGET_DIR:-$TMP_TARGET_DIR}"
    if [ "$stdin_mode" = "__EOF__" ]; then
        (
            cd "$cwd" || exit 99
            export PATH="$SHIM_DIR:$PATH"
            export CLIPORA_NO_PAUSE=1
            export CLIPORA_INSTALL_TARGET_DIR="$target"
            if [ -n "${T_SOURCE_APP:-}" ]; then
                export CLIPORA_SOURCE_APP="$T_SOURCE_APP"
            else
                unset CLIPORA_SOURCE_APP
            fi
            if [ -n "${T_EXTRA_ENV:-}" ]; then
                export CLIPORA_TEST_FAIL_AFTER_BACKUP="$T_EXTRA_ENV"
            else
                unset CLIPORA_TEST_FAIL_AFTER_BACKUP
            fi
            exec "$INSTALL_SCRIPT" "$@" </dev/null >"$RUN_OUT" 2>&1
        )
        RUN_RC=$?
    else
        (
            cd "$cwd" || exit 99
            export PATH="$SHIM_DIR:$PATH"
            export CLIPORA_NO_PAUSE=1
            export CLIPORA_INSTALL_TARGET_DIR="$target"
            if [ -n "${T_SOURCE_APP:-}" ]; then
                export CLIPORA_SOURCE_APP="$T_SOURCE_APP"
            else
                unset CLIPORA_SOURCE_APP
            fi
            if [ -n "${T_EXTRA_ENV:-}" ]; then
                export CLIPORA_TEST_FAIL_AFTER_BACKUP="$T_EXTRA_ENV"
            else
                unset CLIPORA_TEST_FAIL_AFTER_BACKUP
            fi
            printf '%b' "$stdin_mode" | "$INSTALL_SCRIPT" "$@" >"$RUN_OUT" 2>&1
        )
        RUN_RC=$?
    fi
}

# 在伪终端里运行安装脚本（模拟访达双击：stdin/stdout 都是 tty）。
# rules 以「期望看到的文本」「回复内容」成对传入；驱动脚本见 main 中生成的 $TMP/pty_drive.py。
run_pty_install() {
    local out_file="$1"
    shift
    local target="${T_TARGET_DIR:-$TMP_TARGET_DIR}"
    (
        cd "$TMP" || exit 99
        export PATH="$SHIM_DIR:$PATH"
        unset CLIPORA_NO_PAUSE
        export CLIPORA_INSTALL_TARGET_DIR="$target"
        if [ -n "${T_SOURCE_APP:-}" ]; then
            export CLIPORA_SOURCE_APP="$T_SOURCE_APP"
        else
            unset CLIPORA_SOURCE_APP
        fi
        unset CLIPORA_TEST_FAIL_AFTER_BACKUP
        "$PYTHON3" "$TMP/pty_drive.py" "$out_file" 30 "$INSTALL_SCRIPT" "$@"
    )
    RUN_RC=$?
    RUN_OUT="$out_file"
}

check_no_shim_called() {
    local desc="$1"
    if [ -e "$SHIM_CALL_LOG" ]; then
        fail "${desc}（被调用的禁止命令：$(tr '\n' ';' < "$SHIM_CALL_LOG")）"
    else
        pass "$desc"
    fi
}

# --- 主测试流程 -------------------------------------------------------------------------
main() {
    printf 'Clipora 安装脚本隔离测试（scripts/test-install.sh）\n'
    printf '时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf '项目根：%s\n' "$ROOT"
    printf '安装脚本：%s\n' "$INSTALL_SCRIPT"
    printf '临时根目录：%s\n' "$TMP"
    printf '真实 /Applications 与旧 Paste 只读快照，全部写入临时目标目录\n'

    # ---------- 前置检查与环境快照 ------------------------------------------------------
    section '0) 前置条件与只读环境快照'

    if [ -d "$SOURCE_APP_DEFAULT" ]; then
        pass "源产物存在：$SOURCE_APP_DEFAULT"
    else
        fail "缺少 ${SOURCE_APP_DEFAULT}；请先运行 scripts/build.sh 再执行本测试"
        return 1
    fi

    mkdir -p "$TMP_TARGET_DIR" "$SHIM_DIR"
    local tool
    for tool in sudo open osascript launchctl tccutil pkill killall sfltool lipo otool xcrun xcode-select; do
        cat > "$SHIM_DIR/$tool" <<EOF
#!/bin/bash
printf '%s %s\n' "$tool" "\$*" >> "\$SHIM_CALL_LOG"
exit 125
EOF
        chmod +x "$SHIM_DIR/$tool"
    done

    if [ -n "$PYTHON3" ]; then
        cat > "$TMP/pty_drive.py" <<'PYEOF'
#!/usr/bin/env python3
"""在伪终端中运行安装脚本并按提示规则回复，用于验证交互 tty 行为。"""
import os, pty, select, sys, time, signal

out_path, timeout_s, script = sys.argv[1], float(sys.argv[2]), sys.argv[3]
args = sys.argv[4:]
rules = []
for i in range(0, len(args), 2):
    rules.append((args[i].encode(), args[i + 1].encode()))

pid, fd = pty.fork()
if pid == 0:
    try:
        os.execv(script, [script])
    except OSError:
        os._exit(127)

out = b""
used = [False] * len(rules)
deadline = time.time() + timeout_s
status = None
while True:
    if time.time() > deadline:
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        try:
            os.waitpid(pid, 0)
        except OSError:
            pass
        status = 124
        break
    r, _, _ = select.select([fd], [], [], 0.1)
    if r:
        try:
            data = os.read(fd, 65536)
        except OSError:
            data = b""
        if data:
            out += data
    for i, (expect, reply) in enumerate(rules):
        if not used[i] and expect in out:
            time.sleep(0.15)
            try:
                os.write(fd, reply)
            except OSError:
                pass
            used[i] = True
    wpid, st = os.waitpid(pid, os.WNOHANG)
    if wpid == pid:
        for _ in range(20):
            r, _, _ = select.select([fd], [], [], 0.05)
            if not r:
                break
            try:
                data = os.read(fd, 65536)
            except OSError:
                break
            if not data:
                break
            out += data
        status = os.waitstatus_to_exitcode(st)
        break

try:
    with open(out_path, "wb") as fh:
        fh.write(out)
except OSError:
    pass
sys.exit(status if status is not None else 1)
PYEOF
    fi

    REAL_APPS_BEFORE="$(snapshot_real_applications)"
    OLD_PIDS_BEFORE="$(snapshot_old_paste_pids)"
    OLD_DETAIL_BEFORE="$(snapshot_old_paste_detail)"
    SYS_BEFORE="$(snapshot_system_state)"

    printf '\n── 开始前：真实 /Applications 与旧 Paste 快照 ──\n'
    printf '%s\n' "$REAL_APPS_BEFORE"
    printf '旧 Paste PID：%s\n' "${OLD_PIDS_BEFORE:-<无>}"
    printf '%s\n' "$OLD_DETAIL_BEFORE"
    printf '\n── 开始前：系统状态快照（登录项 / 偏好 / 数据目录 / TCC 元数据 / 进程）──\n'
    printf '%s\n' "$SYS_BEFORE"

    if [ -z "$OLD_PIDS_BEFORE" ]; then
        printf '  NOTE: 当前未检测到旧 Paste 在运行（PID 为空）。测试不会启动或退出它。\n'
    else
        pass "开始前记录到旧 Paste 进程 PID：$OLD_PIDS_BEFORE"
    fi

    if [ -e "/Applications/Clipora.app" ]; then
        printf '  NOTE: 真实 /Applications/Clipora.app 在测试开始前已存在；测试不会改动它，只核对前后快照一致。\n'
    else
        printf '  说明：真实 /Applications/Clipora.app 不存在（预期状态）。\n'
    fi

    # ---------- 0b) 脚本静态与 --help ---------------------------------------------------
    section '0b) 安装脚本静态检查、--help 与参数校验'

    if [ -f "$INSTALL_SCRIPT" ]; then pass "根目录存在 Install Clipora.command"; else fail "根目录缺少 Install Clipora.command"; fi
    if [ -x "$INSTALL_SCRIPT" ]; then pass "Install Clipora.command 有可执行权限（.command 可由访达双击）"; else fail "Install Clipora.command 缺少可执行权限"; fi
    local shebang=""
    shebang="$(head -n 1 "$INSTALL_SCRIPT" 2>/dev/null || true)"
    case "$shebang" in
        '#!'*bash*|'#!/bin/zsh'*|'#!'*zsh*) pass "首行为 shell shebang（${shebang}）" ;;
        *) fail "首行不是 bash/zsh shebang（实际：${shebang}）" ;;
    esac
    if bash -n "$INSTALL_SCRIPT" >/dev/null 2>&1; then pass "bash -n 语法检查通过"; else fail "bash -n 语法检查失败"; fi

    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP=""
    T_RUN_CWD="/"
    install_run "__EOF__" --help
    show_run_output
    assert_rc_zero "--help 退出码为 0"
    assert_output_has "--help 输出中文用法说明" "用法："
    assert_output_has "--help 说明默认目标" "/Applications/Clipora.app"
    assert_output_has "--help 说明 --replace" "--replace"
    assert_output_has "--help 说明源覆盖环境变量" "CLIPORA_SOURCE_APP"
    assert_output_has "--help 说明目标覆盖环境变量" "CLIPORA_INSTALL_TARGET_DIR"
    assert_output_has "--help 说明不静默覆盖" "不会静默覆盖"
    assert_output_has "--help 说明不碰旧 Paste" "/Applications/Paste.app"

    install_run "__EOF__" --bogus
    show_run_output
    assert_rc_nonzero "未知参数返回非 0"
    assert_output_has "未知参数给出中文错误" "不认识的参数"

    # ---------- a) 正常安装 -------------------------------------------------------------
    section 'a) 正常安装到临时目标（默认源 dist/Clipora.app）'

    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP=""
    T_RUN_CWD=""
    install_run "__EOF__"
    show_run_output
    assert_rc_zero "全新安装退出码为 0"

    local installed="$TMP_TARGET_DIR/Clipora.app"
    assert_dir "临时目标出现 Clipora.app" "$installed"
    if verify_signature "$installed"; then pass "目标 codesign --verify --deep --strict 通过"; else fail "目标 codesign 校验失败"; fi
    assert_eq "目标薄 Mach-O 架构（od 检测，不依赖 lipo）为 arm64" "arm64" "$(archs_of "$installed")"
    assert_eq "目标 bundle id 为 io.github.duoyuli.clipora" "io.github.duoyuli.clipora" "$(bundle_id_of "$installed")"
    assert_eq "目标保留源应用的签名身份" "$(codesign -d -r- "$SOURCE_APP_DEFAULT" 2>/dev/null)" "$(codesign -d -r- "$installed" 2>/dev/null)"

    FP_SRC_A="$(app_fingerprint "$SOURCE_APP_DEFAULT")"
    FP_TGT_A="$(app_fingerprint "$installed")"
    if [ "$FP_SRC_A" = "$FP_TGT_A" ] && [ -n "$FP_SRC_A" ]; then
        pass "目标与源逐文件 md5、权限、可执行文件 md5、签名（含 CDHash）完全一致"
    else
        fail "目标与源指纹不一致"
    fi
    assert_only_target "临时目标目录无 staging / 备份残留（只有 Clipora.app）" "$TMP_TARGET_DIR"

    assert_output_has "成功提示包含安装路径" "已安装到：$installed"
    assert_output_has "成功提示说明不自动启动" "本脚本不会自动启动它"
    assert_output_has "成功提示说明辅助功能权限" "辅助功能"
    assert_output_has "成功提示说明旧 Paste 占用 ⇧⌘V" "⇧⌘V"
    assert_output_has "成功提示给出备选快捷键" "⌥⇧P"
    assert_output_has "成功提示说明登录项默认关闭需自己勾选" "开机后启动 Clipora"
    assert_output_has "成功提示说明登录项需系统设置允许" "登录项与扩展"
    assert_output_has "成功提示说明不碰旧 Paste" "没有读写或修改旧 Paste"
    check_no_shim_called "安装过程未调用 sudo / open / launchctl / tccutil / osascript / pkill 等"
    assert_not_exists "安装没有写真实 /Applications/Clipora.app" "/Applications/Clipora.app"
    assert_eq "临时目录外无 .Clipora.app.* 残留（阶段检查）" "" \
        "$(find "$TMP" -maxdepth 6 -name '.Clipora.app.*' -print 2>/dev/null | tr '\n' ';')"

    # ---------- b) 目标已存在：默认不覆盖 ------------------------------------------------
    section 'b) 目标已存在时的冲突保护（默认 N / 空 / EOF，绝不静默覆盖）'

    local SID_A=""
    SID_A="$(app_stat_id "$installed")"

    local case_label="" payload=""
    for case_label in "n:普通拒绝 n\\n" "eof:EOF（无输入）" "empty:直接回车（空行）" "no:no\\n" "unknown:yeah\\n"; do
        case "$case_label" in
            n:*) payload="n\n" ;;
            eof:*) payload="__EOF__" ;;
            empty:*) payload="\n" ;;
            no:*) payload="no\n" ;;
            unknown:*) payload="yeah\n" ;;
        esac
        T_TARGET_DIR="$TMP_TARGET_DIR"
        T_SOURCE_APP=""
        T_RUN_CWD=""
        install_run "$payload"
        show_run_output
        assert_rc_zero "冲突保护（${case_label}）退出码为 0，未改动"
        assert_output_has "冲突保护（${case_label}）提示已存在并询问 [y/N]" "已存在 Clipora.app。是否替换？[y/N]"
        assert_output_has "冲突保护（${case_label}）提示已保留原应用" "已保留原有应用"
        assert_eq "冲突保护（${case_label}）目标指纹不变（未覆盖）" "$FP_TGT_A" "$(app_fingerprint "$installed")"
        assert_eq "冲突保护（${case_label}）目标目录 inode/mtime 不变（未被移动替换）" "$SID_A" "$(app_stat_id "$installed")"
        assert_only_target "冲突保护（${case_label}）无 staging / 备份残留" "$TMP_TARGET_DIR"
    done
    if verify_signature "$installed"; then pass "冲突保护后原有目标签名仍有效"; else fail "冲突保护后目标签名异常"; fi
    check_no_shim_called "冲突保护过程未调用禁止命令"

    # ---------- c) 明确替换（y / yes / --replace）与回滚 --------------------------------
    section 'c) 明确输入 y / yes 或 --replace 才替换；替换后旧备份清理'

    local SRC_B_DIR="$TMP/source B variant"
    local SRC_B_APP="$SRC_B_DIR/Clipora.app"
    if make_resigned_variant "$SRC_B_APP" 99; then
        pass "测试夹具 B：复制 dist 并改 CFBundleVersion=99 后 ad-hoc 重签，校验通过"
    else
        fail "测试夹具 B 生成失败"
    fi
    local FP_B=""
    FP_B="$(app_fingerprint "$SRC_B_APP")"
    assert_ne "夹具 B 与源 A 指纹不同" "$FP_TGT_A" "$FP_B"

    # c1: 输入 y → 替换为 B
    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP="$SRC_B_APP"
    T_RUN_CWD=""
    install_run "y\n"
    show_run_output
    assert_rc_zero "输入 y 替换退出码为 0"
    assert_output_has "输入 y 提示将替换" "将替换现有应用"
    assert_output_has "输入 y 后提示安装完成" "安装完成"
    assert_eq "输入 y 后目标指纹变为夹具 B（旧应用被替换）" "$FP_B" "$(app_fingerprint "$installed")"
    assert_eq "输入 y 后目标 CFBundleVersion=99" "99" "$(bundle_version_of "$installed")"
    if verify_signature "$installed"; then pass "输入 y 后目标签名有效"; else fail "输入 y 后目标签名无效"; fi
    assert_only_target "输入 y 替换后旧备份已删除、无 staging 残留" "$TMP_TARGET_DIR"
    assert_output_lacks "输入 y 替换后无备份清理警告" "未能自动删除"
    check_no_shim_called "输入 y 替换过程未调用禁止命令"

    # c2: 输入 yes → 替换回默认源 A
    T_SOURCE_APP=""
    install_run "yes\n"
    show_run_output
    assert_rc_zero "输入 yes 替换退出码为 0"
    assert_eq "输入 yes 后目标指纹变为源 A" "$FP_TGT_A" "$(app_fingerprint "$installed")"
    assert_eq "输入 yes 后目标版本与源包一致" "$(bundle_version_of "$SOURCE_APP_DEFAULT")" "$(bundle_version_of "$installed")"
    assert_only_target "输入 yes 替换后无残留" "$TMP_TARGET_DIR"

    # c3: 非交互 --replace → 替换为 B（不询问）
    T_SOURCE_APP="$SRC_B_APP"
    install_run "__EOF__" --replace
    show_run_output
    assert_rc_zero "--replace 替换退出码为 0"
    assert_output_has "--replace 提示已指定替换" "已指定 --replace"
    assert_output_lacks "--replace 不再出现询问提示" "是否替换？"
    assert_eq "--replace 后目标指纹变为夹具 B" "$FP_B" "$(app_fingerprint "$installed")"
    assert_only_target "--replace 替换后旧备份已删除、无残留" "$TMP_TARGET_DIR"

    # c4: --replace 换回默认源 A
    T_SOURCE_APP=""
    install_run "__EOF__" --replace
    show_run_output
    assert_rc_zero "--replace 换回默认源退出码为 0"
    assert_eq "--replace 换回后目标指纹为源 A" "$FP_TGT_A" "$(app_fingerprint "$installed")"
    assert_only_target "--replace 换回后无残留" "$TMP_TARGET_DIR"
    FP_TGT_A="$(app_fingerprint "$installed")"

    # c5: --replace 在目标不存在时等同全新安装
    local FRESH_DIR="$TMP/Applications fresh with replace"
    mkdir -p "$FRESH_DIR"
    T_TARGET_DIR="$FRESH_DIR"
    T_SOURCE_APP="$SRC_B_APP"
    install_run "__EOF__" --replace
    show_run_output
    assert_rc_zero "--replace 用于未安装的目标时退出码为 0"
    assert_eq "--replace 用于未安装目标时直接安装夹具 B" "$FP_B" "$(app_fingerprint "$FRESH_DIR/Clipora.app")"
    assert_only_target "--replace 全新安装后无残留" "$FRESH_DIR"

    # c6: 替换过程中移动失败 → 自动回滚，原应用不变、无残留（测试注入点）
    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP="$SRC_B_APP"
    T_EXTRA_ENV="1"
    install_run "__EOF__" --replace
    T_EXTRA_ENV=""
    show_run_output
    assert_rc_nonzero "替换移动失败时返回非 0（回滚分支）"
    assert_output_has "回滚输出说明原有应用已恢复" "原有应用已恢复到"
    assert_output_has "回滚输出标明是测试注入的模拟失败" "模拟移动失败"
    assert_eq "回滚后目标指纹仍为源 A（原有应用未丢、未被改动）" "$FP_TGT_A" "$(app_fingerprint "$installed")"
    if verify_signature "$installed"; then pass "回滚后原有应用签名仍有效"; else fail "回滚后原有应用签名异常"; fi
    assert_only_target "回滚后无 staging / 备份残留" "$TMP_TARGET_DIR"
    check_no_shim_called "回滚过程未调用禁止命令"

    # ---------- d) 无效源 -----------------------------------------------------------------
    section 'd) 无效源一律拒绝（中文错误、非 0、目标不变、无残留）'

    local FP_BASE=""
    local SID_BASE=""
    FP_BASE="$(app_fingerprint "$installed")"
    SID_BASE="$(app_stat_id "$installed")"
    local BAD_ROOT="$TMP/invalid sources"
    mkdir -p "$BAD_ROOT"

    # d1 不存在的路径
    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP="$BAD_ROOT/no such app/Clipora.app"
    T_RUN_CWD=""
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（不存在）返回非 0"
    assert_output_has "无效源（不存在）中文错误" "不存在"
    assert_output_has "无效源（不存在）提示未做改动" "未做任何改动"
    assert_eq "无效源（不存在）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_eq "无效源（不存在）目标未移动" "$SID_BASE" "$(app_stat_id "$installed")"
    assert_only_target "无效源（不存在）无残留" "$TMP_TARGET_DIR"

    # d2 缺可执行文件
    local BAD_NOEXEC="$BAD_ROOT/missing executable/Clipora.app"
    mkdir -p "$(dirname "$BAD_NOEXEC")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_NOEXEC"
    rm -f "$BAD_NOEXEC/Contents/MacOS/Clipora"
    T_SOURCE_APP="$BAD_NOEXEC"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（缺可执行文件）返回非 0"
    assert_output_has "无效源（缺可执行文件）指出缺少可执行文件" "缺少可执行文件"
    assert_eq "无效源（缺可执行文件）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（缺可执行文件）无残留" "$TMP_TARGET_DIR"

    # d3 签名被破坏（改了 Info.plist 未重签）
    local BAD_SIG="$BAD_ROOT/broken signature/Clipora.app"
    mkdir -p "$(dirname "$BAD_SIG")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_SIG"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 7" "$BAD_SIG/Contents/Info.plist" >/dev/null 2>&1
    T_SOURCE_APP="$BAD_SIG"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（签名损坏）返回非 0"
    assert_output_has "无效源（签名损坏）指出代码签名校验未通过" "代码签名校验未通过"
    assert_eq "无效源（签名损坏）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（签名损坏）无残留" "$TMP_TARGET_DIR"

    # d4 错误 bundle id（重签后签名有效，仅 bundle id 不对）
    local BAD_BID="$BAD_ROOT/wrong bundle id/Clipora.app"
    mkdir -p "$(dirname "$BAD_BID")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_BID"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.example.notpaste" "$BAD_BID/Contents/Info.plist" >/dev/null 2>&1
    codesign --force --sign - --timestamp=none "$BAD_BID" >/dev/null 2>&1
    T_SOURCE_APP="$BAD_BID"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（bundle id 不符）返回非 0"
    assert_output_has "无效源（bundle id 不符）指出 CFBundleIdentifier" "CFBundleIdentifier"
    assert_output_has "无效源（bundle id 不符）给出期望的 bundle id" "io.github.duoyuli.clipora"
    assert_eq "无效源（bundle id 不符）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（bundle id 不符）无残留" "$TMP_TARGET_DIR"

    # d5 非仅 arm64 的样本：全部用 dist 可执行文件改 Mach-O 头/拼 fat 容器构造，不依赖 lipo，
    # 也不依赖宿主 /usr/bin/true 是什么架构；样本重签后签名有效，确保是架构检查在拒绝。
    local FIX_DIR="$TMP/fixtures"
    mkdir -p "$FIX_DIR"
    local DIST_EXEC=""
    DIST_EXEC="$(dist_executable_path)"

    # d5a 薄 x86_64：cputype（字节 4..7）改为 CPU_TYPE_X86_64 0x01000007（小端 07 00 00 01）
    local X86_EXEC="$FIX_DIR/x86_64-exec"
    if copy_dist_exec_with_patched_bytes "$X86_EXEC" 4 07000001; then
        pass "夹具 d5a：dist 可执行文件改写 cputype 为 x86_64（不依赖 lipo）"
    else
        fail "夹具 d5a 生成失败"
    fi
    local BAD_X86="$BAD_ROOT/x86_64 only/Clipora.app"
    if make_app_with_executable "$BAD_X86" "$X86_EXEC"; then
        pass "夹具 d5a 应用：替换为薄 x86_64 可执行文件并 ad-hoc 重签、校验通过"
    else
        fail "夹具 d5a 应用生成/重签失败"
    fi
    T_SOURCE_APP="$BAD_X86"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（薄 x86_64）返回非 0"
    assert_output_has "无效源（薄 x86_64）给出中文架构错误" "必须只含 arm64 架构"
    assert_output_has "无效源（薄 x86_64）报告实际检测到的架构" "架构为 x86_64"
    assert_output_has "无效源（薄 x86_64）提示可执行动作" "scripts/build.sh"
    assert_output_lacks "无效源（薄 x86_64）不再出现旧的 lipo 文案" "lipo -archs"
    assert_eq "无效源（薄 x86_64）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（薄 x86_64）无残留" "$TMP_TARGET_DIR"

    # d5b 其他架构 arm64e：cpusubtype（字节 8..11）改为 02 00 00 00，cputype 仍是 arm64
    local ARM64E_EXEC="$FIX_DIR/arm64e-exec"
    if copy_dist_exec_with_patched_bytes "$ARM64E_EXEC" 8 02000000; then
        pass "夹具 d5b：dist 可执行文件改写 cpusubtype 为 arm64e（不依赖 lipo）"
    else
        fail "夹具 d5b 生成失败"
    fi
    local BAD_ARM64E="$BAD_ROOT/arm64e only/Clipora.app"
    if make_app_with_executable "$BAD_ARM64E" "$ARM64E_EXEC"; then
        pass "夹具 d5b 应用：替换为薄 arm64e 可执行文件并 ad-hoc 重签、校验通过"
    else
        fail "夹具 d5b 应用生成/重签失败"
    fi
    T_SOURCE_APP="$BAD_ARM64E"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（薄 arm64e）返回非 0"
    assert_output_has "无效源（薄 arm64e）报告实际检测到的架构" "架构为 arm64e"
    assert_output_has "无效源（薄 arm64e）说明不是 arm64" "不是 arm64"
    assert_eq "无效源（薄 arm64e）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（薄 arm64e）无残留" "$TMP_TARGET_DIR"

    # d5c 通用二进制（x86_64 + arm64 fat/universal）：自拼 fat 容器，不调用 lipo
    local FAT_EXEC="$FIX_DIR/fat-x86_64-arm64-exec"
    if make_synthetic_fat "$FAT_EXEC" "$X86_EXEC" 01000007 00000003 "$DIST_EXEC" 0100000c 00000000; then
        pass "夹具 d5c：拼出 x86_64 + arm64 通用二进制（不依赖 lipo）"
    else
        fail "夹具 d5c 生成失败"
    fi
    local BAD_FAT="$BAD_ROOT/universal x86_64 arm64/Clipora.app"
    if make_app_with_executable "$BAD_FAT" "$FAT_EXEC"; then
        pass "夹具 d5c 应用：替换为通用二进制并 ad-hoc 重签、校验通过"
    else
        fail "夹具 d5c 应用生成/重签失败"
    fi
    T_SOURCE_APP="$BAD_FAT"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（通用二进制 x86_64+arm64）返回非 0"
    assert_output_has "无效源（通用二进制）指出是 fat/universal" "通用二进制（fat/universal）"
    assert_output_has "无效源（通用二进制）列出检测到的 x86_64" "x86_64"
    assert_output_has "无效源（通用二进制）列出检测到的 arm64" "arm64"
    assert_output_has "无效源（通用二进制）指出只接受薄 arm64" "薄（thin）可执行文件"
    assert_eq "无效源（通用二进制）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（通用二进制）无残留" "$TMP_TARGET_DIR"

    # d5d 非 Mach-O（文本脚本）与空文件：都给出清晰中文错误
    local BAD_TEXT="$BAD_ROOT/non macho text/Clipora.app"
    mkdir -p "$(dirname "$BAD_TEXT")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_TEXT"
    printf '#!/bin/sh\necho not a mach-o binary\n' > "$BAD_TEXT/Contents/MacOS/Clipora"
    chmod +x "$BAD_TEXT/Contents/MacOS/Clipora"
    T_SOURCE_APP="$BAD_TEXT"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（非 Mach-O 文本文件）返回非 0"
    assert_output_has "无效源（非 Mach-O）说明不是 Mach-O 文件" "不是 Mach-O 文件"
    assert_output_has "无效源（非 Mach-O）给出开头字节" "文件开头字节"
    assert_eq "无效源（非 Mach-O）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（非 Mach-O）无残留" "$TMP_TARGET_DIR"

    local BAD_EMPTY="$BAD_ROOT/empty executable/Clipora.app"
    mkdir -p "$(dirname "$BAD_EMPTY")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_EMPTY"
    : > "$BAD_EMPTY/Contents/MacOS/Clipora"
    chmod +x "$BAD_EMPTY/Contents/MacOS/Clipora"
    T_SOURCE_APP="$BAD_EMPTY"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（空可执行文件）返回非 0"
    assert_output_has "无效源（空文件）说明是空文件" "空文件（0 字节）"
    assert_eq "无效源（空文件）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（空文件）无残留" "$TMP_TARGET_DIR"

    # d5e 32 位 i386 Mach-O 头：属于其他架构
    local BAD_32="$BAD_ROOT/32-bit i386/Clipora.app"
    mkdir -p "$(dirname "$BAD_32")"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_32"
    printf '\xce\xfa\xed\xfe\x07\x00\x00\x00\x03\x00\x00\x00\x01\x00\x00\x00' > "$BAD_32/Contents/MacOS/Clipora"
    chmod +x "$BAD_32/Contents/MacOS/Clipora"
    T_SOURCE_APP="$BAD_32"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（32 位 i386）返回非 0"
    assert_output_has "无效源（32 位 i386）说明是 32 位 Mach-O" "32 位 Mach-O 文件（架构 i386）"
    assert_eq "无效源（32 位 i386）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（32 位 i386）无残留" "$TMP_TARGET_DIR"

    # d6 路径不是 .app
    local BAD_NOTAPP="$BAD_ROOT/not an app bundle"
    mkdir -p "$BAD_NOTAPP"
    ditto "$SOURCE_APP_DEFAULT" "$BAD_NOTAPP/Whatever"
    T_SOURCE_APP="$BAD_NOTAPP/Whatever"
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "无效源（路径不以 .app 结尾）返回非 0"
    assert_output_has "无效源（路径不以 .app 结尾）指出需 .app" "需以 .app 结尾"
    assert_eq "无效源（路径不以 .app 结尾）目标指纹不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "无效源（路径不以 .app 结尾）无残留" "$TMP_TARGET_DIR"

    # d7 默认源缺失：把脚本复制到没有 dist 的假项目（路径含空格），应从脚本自身位置定位项目根并提示 scripts/build.sh
    local FAKE_ROOT="$TMP/fake project with spaces/Clipora"
    mkdir -p "$FAKE_ROOT"
    cp "$INSTALL_SCRIPT" "$FAKE_ROOT/Install Clipora.command"
    chmod +x "$FAKE_ROOT/Install Clipora.command"
    RUN_OUT="$TMP/fake-project-output.txt"
    (
        cd / && env -u CLIPORA_SOURCE_APP PATH="$SHIM_DIR:$PATH" \
            CLIPORA_NO_PAUSE=1 \
            CLIPORA_INSTALL_TARGET_DIR="$TMP_TARGET_DIR" \
            "$FAKE_ROOT/Install Clipora.command" </dev/null >"$RUN_OUT" 2>&1
    )
    RUN_RC=$?
    printf '  ── 安装脚本输出（假项目默认源缺失）──\n'
    sed 's/^/    | /' "$RUN_OUT"
    assert_rc_nonzero "默认源缺失（假项目）返回非 0"
    assert_output_has "默认源缺失提示先运行 scripts/build.sh" "scripts/build.sh"
    assert_output_has "默认源缺失提示未找到已构建应用" "未找到已构建的应用"
    assert_output_has "从脚本自身位置定位假项目根（路径含空格）" "项目目录：$FAKE_ROOT"
    assert_eq "默认源缺失时真实临时目标不变" "$FP_BASE" "$(app_fingerprint "$installed")"
    assert_only_target "默认源缺失时无残留" "$TMP_TARGET_DIR"

    check_no_shim_called "所有无效源分支均未调用禁止命令"

    # ---------- e) 权限不足与回滚 --------------------------------------------------------
    section 'e) 目标目录不可写（权限不足）：中文指引、非 0、不调用 sudo、无残留'

    local RO_DIR="$TMP/read only Applications"
    mkdir -p "$RO_DIR"
    chmod 555 "$RO_DIR"
    T_TARGET_DIR="$RO_DIR"
    T_SOURCE_APP=""
    T_RUN_CWD=""
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "只读目标目录（全新安装）返回非 0"
    assert_output_has "权限不足提示中文「权限不足」" "权限不足"
    assert_output_has "权限不足说明需要管理员权限" "需要管理员权限"
    assert_output_has "权限不足给出访达拖移方式" "方式一（访达）"
    assert_output_has "权限不足提示管理员密码" "管理员密码"
    assert_output_has "权限不足给出终端 sudo 方式" "方式二（终端）"
    assert_output_has "权限不足给出带引号的 sudo 命令（脚本绝对路径）" "sudo \"$INSTALL_SCRIPT\""
    assert_output_has "权限不足指引提到可用 --replace" "--replace"
    assert_output_has "权限不足说明不碰旧 Paste" "/Applications/Paste.app"
    assert_output_lacks "权限不足没有进入安装流程" "安装完成"
    assert_dir_empty "权限不足时只读目标目录无任何残留文件" "$RO_DIR"
    check_no_shim_called "权限不足时未尝试调用 sudo / open 等命令"

    # e2 只读目标目录里已有应用，即使输入 y 也应先报权限不足、不改动
    local RO_EXIST_DIR="$TMP/read only Applications with existing"
    mkdir -p "$RO_EXIST_DIR"
    ditto "$SOURCE_APP_DEFAULT" "$RO_EXIST_DIR/Clipora.app"
    local RO_FP_BEFORE=""
    RO_FP_BEFORE="$(app_fingerprint "$RO_EXIST_DIR/Clipora.app")"
    chmod 555 "$RO_EXIST_DIR"
    T_TARGET_DIR="$RO_EXIST_DIR"
    T_SOURCE_APP="$SRC_B_APP"
    install_run "y\n"
    show_run_output
    assert_rc_nonzero "只读目标目录（已存在 + 输入 y）返回非 0"
    assert_output_has "只读目标目录（已存在）仍给出权限不足指引" "权限不足"
    assert_output_lacks "只读目标目录（已存在）不进入替换" "将替换现有应用"
    assert_eq "只读目标目录（已存在）应用指纹不变" "$RO_FP_BEFORE" "$(app_fingerprint "$RO_EXIST_DIR/Clipora.app")"
    assert_only_target "只读目标目录（已存在）无残留" "$RO_EXIST_DIR"
    chmod 755 "$RO_EXIST_DIR"
    chmod 755 "$RO_DIR"

    # e3 目标文件夹不存在
    T_TARGET_DIR="$TMP/no such parent/Applications"
    T_SOURCE_APP=""
    install_run "__EOF__"
    show_run_output
    assert_rc_nonzero "目标文件夹不存在时返回非 0"
    assert_output_has "目标文件夹不存在时给出中文错误" "目标文件夹不存在"
    assert_not_exists "目标文件夹不存在时不会自动创建" "$TMP/no such parent"
    T_TARGET_DIR="$TMP_TARGET_DIR"

    # ---------- f) 含空格路径、任意 cwd、相对路径、符号链接 ------------------------------
    section 'f) 路径含空格与任意 cwd / 相对路径 / 符号链接调用的健壮性'

    local SPACE_SRC_ROOT="$TMP/dir with spaces/src bundle"
    local SRC_SPACE="$SPACE_SRC_ROOT/Clipora.app"
    if make_resigned_variant "$SRC_SPACE" 77; then
        pass "测试夹具（含空格路径）：CFBundleVersion=77 的 ad-hoc 重签源"
    else
        fail "测试夹具（含空格路径）生成失败"
    fi
    local FP_SPACE=""
    FP_SPACE="$(app_fingerprint "$SRC_SPACE")"

    local SPACE_TARGET_DIR="$TMP/target dir with spaces/Applications"
    mkdir -p "$SPACE_TARGET_DIR"
    T_TARGET_DIR="$SPACE_TARGET_DIR"
    T_SOURCE_APP="$SRC_SPACE"
    T_RUN_CWD="/"
    install_run "__EOF__"
    show_run_output
    assert_rc_zero "源/目标/文件名都含空格 + cwd=/ 安装成功"
    assert_eq "含空格路径安装后目标指纹与源一致" "$FP_SPACE" "$(app_fingerprint "$SPACE_TARGET_DIR/Clipora.app")"
    assert_only_target "含空格目标目录无残留" "$SPACE_TARGET_DIR"
    assert_output_has "含空格目标路径在输出中完整保留" "已安装到：$SPACE_TARGET_DIR/Clipora.app"

    # f2 cwd 就是目标目录本身，用 --replace 换回默认源
    T_TARGET_DIR="$SPACE_TARGET_DIR"
    T_SOURCE_APP=""
    T_RUN_CWD="$SPACE_TARGET_DIR"
    install_run "__EOF__" --replace
    show_run_output
    assert_rc_zero "cwd 位于目标目录内时 --replace 仍成功"
    assert_eq "cwd 位于目标目录内替换后为目标 A" "$FP_BASE" "$(app_fingerprint "$SPACE_TARGET_DIR/Clipora.app")"
    assert_only_target "cwd 位于目标目录内替换后无残留" "$SPACE_TARGET_DIR"

    # f3 从项目根用相对路径调用（文件名含空格）
    local REL_DIR="$TMP/relative invoke/Applications"
    mkdir -p "$REL_DIR"
    RUN_OUT="$TMP/last-install-output.txt"
    (
        cd "$ROOT" && env PATH="$SHIM_DIR:$PATH" CLIPORA_NO_PAUSE=1 \
            CLIPORA_INSTALL_TARGET_DIR="$REL_DIR" \
            ./"Install Clipora.command" </dev/null >"$RUN_OUT" 2>&1
    )
    RUN_RC=$?
    show_run_output
    assert_rc_zero "从项目根用相对路径 ./Install Clipora.command 安装成功"
    assert_eq "相对路径调用后目标指纹为源 A" "$FP_BASE" "$(app_fingerprint "$REL_DIR/Clipora.app")"
    assert_only_target "相对路径调用目标目录无残留" "$REL_DIR"

    # f4 通过符号链接调用（从 / 运行）
    local LINK_PATH="$TMP/link dir/install link.command"
    mkdir -p "$(dirname "$LINK_PATH")"
    ln -s "$INSTALL_SCRIPT" "$LINK_PATH"
    local LINK_TARGET_DIR="$TMP/symlink target dir/Applications"
    mkdir -p "$LINK_TARGET_DIR"
    RUN_OUT="$TMP/last-install-output.txt"
    (
        cd / && env PATH="$SHIM_DIR:$PATH" CLIPORA_NO_PAUSE=1 \
            CLIPORA_INSTALL_TARGET_DIR="$LINK_TARGET_DIR" \
            "$LINK_PATH" </dev/null >"$RUN_OUT" 2>&1
    )
    RUN_RC=$?
    show_run_output
    assert_rc_zero "经符号链接（路径含空格）+ cwd=/ 安装成功"
    assert_output_has "符号链接调用仍定位到真实项目根" "项目目录：$ROOT"
    assert_eq "符号链接调用后目标指纹为源 A" "$FP_BASE" "$(app_fingerprint "$LINK_TARGET_DIR/Clipora.app")"
    assert_only_target "符号链接调用目标目录无残留" "$LINK_TARGET_DIR"

    # f5 伪终端（模拟访达双击：stdin/stdout 都是 tty）下的交互确认与结束暂停
    if [ -n "$PYTHON3" ]; then
        local PTY_TARGET_DIR="$TMP/pty interactive Applications"
        mkdir -p "$PTY_TARGET_DIR"
        local PTY_OUT1="$TMP/pty-fresh.log"
        T_TARGET_DIR="$PTY_TARGET_DIR"
        T_SOURCE_APP=""
        T_RUN_CWD=""
        run_pty_install "$PTY_OUT1" "按回车键关闭此窗口" $'\n'
        show_run_output
        assert_rc_zero "伪终端（交互 tty）全新安装后等待回车关闭并退出 0"
        assert_output_has "伪终端安装成功提示" "安装完成"
        assert_output_has "伪终端结束时出现「按回车键关闭此窗口」" "按回车键关闭此窗口"
        assert_eq "伪终端安装后目标指纹为源 A" "$FP_BASE" "$(app_fingerprint "$PTY_TARGET_DIR/Clipora.app")"
        assert_only_target "伪终端安装后无残留" "$PTY_TARGET_DIR"

        local PTY_OUT2="$TMP/pty-keep.log"
        run_pty_install "$PTY_OUT2" "是否替换？[y/N]" $'n\n' "按回车键关闭此窗口" $'\n'
        show_run_output
        assert_rc_zero "伪终端交互输入 n 后保留原应用并等回车退出 0"
        assert_output_has "伪终端交互提示 [y/N]" "是否替换？[y/N]"
        assert_output_has "伪终端输入 n 后提示已保留" "已保留原有应用"
        assert_output_has "伪终端输入 n 后仍等回车关闭" "按回车键关闭此窗口"
        assert_eq "伪终端输入 n 后目标指纹不变" "$FP_BASE" "$(app_fingerprint "$PTY_TARGET_DIR/Clipora.app")"
        assert_only_target "伪终端输入 n 后无残留" "$PTY_TARGET_DIR"

        local PTY_OUT3="$TMP/pty-replace.log"
        T_SOURCE_APP="$SRC_B_APP"
        run_pty_install "$PTY_OUT3" "是否替换？[y/N]" $'y\n' "按回车键关闭此窗口" $'\n'
        show_run_output
        assert_rc_zero "伪终端交互输入 y 后替换为夹具 B 并等回车退出 0"
        assert_output_has "伪终端输入 y 后提示将替换" "将替换现有应用"
        assert_output_has "伪终端输入 y 后安装完成" "安装完成"
        assert_output_has "伪终端替换后仍等回车关闭" "按回车键关闭此窗口"
        assert_eq "伪终端输入 y 后目标指纹为夹具 B" "$FP_B" "$(app_fingerprint "$PTY_TARGET_DIR/Clipora.app")"
        assert_only_target "伪终端输入 y 替换后无残留" "$PTY_TARGET_DIR"
    else
        printf '  NOTE: 未找到 python3，跳过伪终端交互测试（交互提示与暂停仍由代码和非 tty 用例覆盖）。\n'
    fi

    # ---------- h) 模拟干净 macOS（无 Command Line Tools）：失效开发者工具桩下仍成功 ----------
    section 'h) 模拟无 Command Line Tools：失效 lipo / otool / xcrun / xcode-select 桩与精简 PATH 下校验并安装成功'

    local BROKEN_DIR="$TMP/broken-clt-bin"
    local BROKEN_LOG="$TMP/broken-clt-called.log"
    local CLEAN_PATH="$BROKEN_DIR:/usr/bin:/bin:/usr/sbin:/sbin"
    mkdir -p "$BROKEN_DIR"
    for tool in lipo otool xcrun xcode-select; do
        cat > "$BROKEN_DIR/$tool" <<EOF
#!/bin/bash
printf '%s %s\\n' "$tool" "\$*" >> "$BROKEN_LOG"
printf '%s: error: unable to locate a suitable SDK for the system %s: error: SDK "macosx" cannot be located\\n' "$tool" "$tool" >&2
printf "xcode-select: Failed to locate '%s', requesting installation of command line developer tools.\\n" "$tool" >&2
exit 72
EOF
        chmod +x "$BROKEN_DIR/$tool"
    done
    rm -f "$BROKEN_LOG"

    local broken_rc=0 broken_out=""
    broken_out="$(PATH="$CLEAN_PATH" lipo -archs "$DIST_EXEC" 2>&1)"
    broken_rc=$?
    if [ "$broken_rc" -ne 0 ] && printf '%s' "$broken_out" | grep -qF 'unable to locate a suitable SDK'; then
        pass "环境模拟生效：PATH 前置的失效 lipo 桩输出 SDK 错误并退出非 0（屏蔽了宿主真正的 lipo）"
    else
        fail "失效 lipo 桩未生效（rc=${broken_rc}，输出：${broken_out}）"
    fi
    broken_out="$(PATH="$CLEAN_PATH" xcrun --find lipo 2>&1)"
    broken_rc=$?
    if [ "$broken_rc" -ne 0 ] && printf '%s' "$broken_out" | grep -qF 'Failed to locate'; then
        pass "环境模拟生效：PATH 前置的失效 xcrun 桩输出 CLT 提示并退出非 0"
    else
        fail "失效 xcrun 桩未生效（rc=${broken_rc}，输出：${broken_out}）"
    fi
    if [ -e "$BROKEN_LOG" ] && grep -qF 'lipo ' "$BROKEN_LOG"; then
        pass "失效桩调用有记录（确认桩确实被调用，而不是悄悄走到宿主工具）"
    else
        fail "失效桩未记录到调用"
    fi
    rm -f "$BROKEN_LOG"

    # h1 全新安装：精简 PATH（只有系统目录 + 失效开发者工具桩）-> 必须成功
    local NOLIPO_TARGET="$TMP/no-clt Applications"
    mkdir -p "$NOLIPO_TARGET"
    RUN_OUT="$TMP/last-install-output.txt"
    (
        cd / && env PATH="$CLEAN_PATH" \
            CLIPORA_NO_PAUSE=1 \
            CLIPORA_INSTALL_TARGET_DIR="$NOLIPO_TARGET" \
            "$INSTALL_SCRIPT" </dev/null >"$RUN_OUT" 2>&1
    )
    RUN_RC=$?
    T_RUN_CWD="/"
    T_TARGET_DIR="$NOLIPO_TARGET"
    T_SOURCE_APP=""
    show_run_output
    assert_rc_zero "无 CLT 环境（失效 lipo/otool/xcrun/xcode-select 桩 + 精简 PATH）全新安装退出码为 0"
    local nolipo_installed="$NOLIPO_TARGET/Clipora.app"
    assert_dir "无 CLT 环境安装后临时目标出现 Clipora.app" "$nolipo_installed"
    assert_output_has "无 CLT 环境安装成功提示" "安装完成"
    assert_output_has "无 CLT 环境源校验通过（仅 arm64 薄 Mach-O）" "仅 arm64 薄 Mach-O"
    if verify_signature "$nolipo_installed"; then pass "无 CLT 环境安装后 codesign 校验通过"; else fail "无 CLT 环境安装后 codesign 校验失败"; fi
    assert_eq "无 CLT 环境安装后 od 检测架构为 arm64" "arm64" "$(archs_of "$nolipo_installed")"
    assert_eq "无 CLT 环境安装后指纹与源一致" "$FP_SRC_A" "$(app_fingerprint "$nolipo_installed")"
    assert_only_target "无 CLT 环境安装后无 staging / 备份残留" "$NOLIPO_TARGET"
    if [ ! -e "$BROKEN_LOG" ]; then
        pass "无 CLT 环境安装全程未调用 lipo / otool / xcrun / xcode-select"
    else
        fail "无 CLT 环境安装调用了开发者工具：$(tr '\n' ';' < "$BROKEN_LOG")"
    fi

    # h2 同一无 CLT 环境下，薄 x86_64 源仍要被架构校验拒绝且目标不变
    local NOLIPO_BAD_TARGET="$TMP/no-clt bad target Applications"
    mkdir -p "$NOLIPO_BAD_TARGET"
    RUN_OUT="$TMP/last-install-output.txt"
    (
        cd / && env PATH="$CLEAN_PATH" \
            CLIPORA_NO_PAUSE=1 \
            CLIPORA_SOURCE_APP="$BAD_X86" \
            CLIPORA_INSTALL_TARGET_DIR="$NOLIPO_BAD_TARGET" \
            "$INSTALL_SCRIPT" </dev/null >"$RUN_OUT" 2>&1
    )
    RUN_RC=$?
    T_RUN_CWD="/"
    T_TARGET_DIR="$NOLIPO_BAD_TARGET"
    T_SOURCE_APP="$BAD_X86"
    show_run_output
    assert_rc_nonzero "无 CLT 环境下薄 x86_64 源仍被拒绝（非 0）"
    assert_output_has "无 CLT 环境拒绝 x86_64 时给出架构错误" "架构为 x86_64"
    assert_output_has "无 CLT 环境拒绝时说明未做改动" "目标位置未做任何改动"
    assert_dir_empty "无 CLT 环境拒绝后目标目录为空" "$NOLIPO_BAD_TARGET"
    if [ ! -e "$BROKEN_LOG" ]; then
        pass "无 CLT 环境拒绝无效源时也未调用 lipo / otool / xcrun / xcode-select"
    else
        fail "无 CLT 环境拒绝无效源时调用了开发者工具：$(tr '\n' ';' < "$BROKEN_LOG")"
    fi

    T_RUN_CWD=""
    T_TARGET_DIR="$TMP_TARGET_DIR"
    T_SOURCE_APP=""
    T_EXTRA_ENV=""
    check_no_shim_called "全部用例均未调用 sudo / open / osascript / launchctl / tccutil / pkill / killall / sfltool 与 lipo / otool / xcrun / xcode-select"

    # ---------- g) 真实环境隔离核对 ------------------------------------------------------
    section 'g) 真实 /Applications、旧 Paste、登录项、授权与真实数据目录未受影响'

    printf '\n── 结束后：真实 /Applications 与旧 Paste 快照 ──\n'
    REAL_APPS_AFTER="$(snapshot_real_applications)"
    OLD_PIDS_AFTER="$(snapshot_old_paste_pids)"
    OLD_DETAIL_AFTER="$(snapshot_old_paste_detail)"
    SYS_AFTER="$(snapshot_system_state)"
    printf '%s\n' "$REAL_APPS_AFTER"
    printf '旧 Paste PID：%s\n' "${OLD_PIDS_AFTER:-<无>}"
    printf '%s\n' "$OLD_DETAIL_AFTER"
    printf '\n── 结束后：系统状态快照（登录项 / 偏好 / 数据目录 / TCC 元数据 / 进程）──\n'
    printf '%s\n' "$SYS_AFTER"

    if [ "$REAL_APPS_BEFORE" = "$REAL_APPS_AFTER" ]; then
        pass "真实 /Applications/Clipora.app 与 /Applications/Paste.app 的 stat 前后完全一致"
    else
        fail "真实 /Applications 的 stat 发生变化（前/后快照不一致）"
        printf '  --- 前 ---\n%s\n  --- 后 ---\n%s\n' "$REAL_APPS_BEFORE" "$REAL_APPS_AFTER"
    fi

    if [ ! -e "/Applications/Clipora.app" ] && [ ! -L "/Applications/Clipora.app" ]; then
        pass "真实 /Applications 未出现 Clipora.app（测试只写临时目标）"
    else
        printf '  NOTE: 真实 /Applications/Clipora.app 测试前已存在；前后快照一致，测试未动它。\n'
    fi

    if [ -n "$OLD_PIDS_BEFORE" ] && [ "$OLD_PIDS_BEFORE" = "$OLD_PIDS_AFTER" ]; then
        pass "旧 Paste PID 前后一致（${OLD_PIDS_BEFORE}），进程未被退出或重启"
    elif [ -z "$OLD_PIDS_BEFORE" ] && [ "$OLD_PIDS_BEFORE" = "$OLD_PIDS_AFTER" ]; then
        printf '  NOTE: 旧 Paste 在测试前后都未运行（PID 均为空），测试未启动或退出它。\n'
    else
        fail "旧 Paste PID 发生变化：前 [$OLD_PIDS_BEFORE] 后 [$OLD_PIDS_AFTER]"
    fi
    if [ "$OLD_DETAIL_BEFORE" = "$OLD_DETAIL_AFTER" ]; then
        pass "旧 Paste 进程启动时间与可执行路径前后一致"
    else
        fail "旧 Paste 进程详情变化（前/后不一致）"
    fi

    if [ "$SYS_BEFORE" = "$SYS_AFTER" ]; then
        pass "登录项可见状态（launchctl list / LaunchAgents）、io.github.duoyuli.clipora 偏好、真实数据目录、TCC 元数据、进程前后一致"
    else
        fail "系统状态前后快照不一致"
        printf '  --- 前 ---\n%s\n  --- 后 ---\n%s\n' "$SYS_BEFORE" "$SYS_AFTER"
    fi

    if [ -z "$(snapshot_clipora_pids)" ]; then
        pass "无安装脚本启动/残留的 Clipora 进程（临时目标与真实 /Applications 下均无进程）"
    else
        fail "发现安装脚本相关的 Clipora 进程：$(snapshot_clipora_pids)"
    fi
    if [ -n "$(snapshot_other_clipora_pids)" ]; then
        printf '  NOTE: 检测到其他并行的 Clipora 进程（来自项目 dist/，非本安装测试启动，已排除出隔离判定）：\n'
        snapshot_other_clipora_pids | sed 's/^/    /'
    fi

    local leftover_stage=""
    leftover_stage="$(find "$TMP" -maxdepth 6 -name '.Clipora.app.*' -print 2>/dev/null)"
    if [ -z "$leftover_stage" ]; then
        pass "所有临时目标目录均无 .Clipora.app.installing / .backup 残留"
    else
        fail "发现残留临时文件：$leftover_stage"
    fi

    if [ -d "$TMP" ]; then
        pass "临时目录存在，将在退出时由 trap 删除：$TMP"
    else
        fail "临时目录提前消失：$TMP"
    fi

    # ---------- 统计 ---------------------------------------------------------------------
    printf '\n========================================================================\n'
    printf '测试统计\n'
    printf '========================================================================\n'
    printf 'PASS: %d\n' "$PASS_COUNT"
    printf 'FAIL: %d\n' "$FAIL_COUNT"
    if [ "$FAIL_COUNT" -eq 0 ]; then
        printf 'RESULT: ALL TESTS PASSED (exit 0)\n'
        return 0
    else
        printf 'RESULT: FAILED (exit 1)\n'
        return 1
    fi
}

mkdir -p "$EVIDENCE_DIR"
main "$@" 2>&1 | tee "$LOG_FILE"
STATUS=${PIPESTATUS[0]}
exit "$STATUS"
