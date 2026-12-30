#!/bin/bash
#
# Install Clipora.command — 双击把 Clipora 安装到「应用程序」文件夹。
#
# 用法（一般无需输入参数，在访达里双击即可）：
#   ./"Install Clipora.command"            校验 dist/Clipora.app 后安装到
#                                               /Applications/Clipora.app
#   ./"Install Clipora.command" --replace  目标已存在时直接替换，不询问
#   ./"Install Clipora.command" --help     查看帮助
#
# 行为边界：
#   - 只操作 <目标目录>/Clipora.app（默认 /Applications/Clipora.app）；
#     绝不读写、修改或删除 /Applications/Paste.app 及旧 Paste 的任何设置和数据。
#   - 不自动使用 sudo；权限不足时给出中文指引并以非 0 退出。
#   - 不启动应用、不开启登录项（SMAppService）、不申请或改动任何系统权限。
#   - 目标已存在时不静默覆盖：交互询问 [y/N]，默认 N；仅输入 y/yes 或传入 --replace 才替换。
#   - 复制前校验源应用，复制到同目录临时副本（ditto）后再校验，再原子移动到目标；
#     替换时旧应用先改名为同目录备份，新应用就位并复核通过后才删除备份，失败自动回滚。
#
# 环境变量（供测试或自定义位置使用，普通用户无需设置）：
#   CLIPORA_SOURCE_APP            源应用路径，默认 <项目根>/dist/Clipora.app
#   CLIPORA_INSTALL_TARGET_DIR    目标文件夹，默认 /Applications
#   CLIPORA_NO_PAUSE=1            结束时不等回车（非交互运行用）
#   CLIPORA_TEST_FAIL_AFTER_BACKUP=1
#                                      仅 scripts/test-install.sh 使用：在替换流程中模拟
#                                      「新应用移动失败」，用来验证备份回滚分支。
#
set -uo pipefail

APP_DISPLAY_NAME="Clipora"
APP_FILENAME="Clipora.app"
EXPECTED_BUNDLE_ID="io.github.duoyuli.clipora"
DEFAULT_TARGET_DIR="/Applications"

# --- 脚本自身路径与项目根（支持任意 cwd、路径含空格、符号链接） -------------------------
SCRIPT_PATH="${BASH_SOURCE[0]:-$0}"
while [ -L "$SCRIPT_PATH" ]; do
    LINK_TARGET="$(readlink "$SCRIPT_PATH")"
    case "$LINK_TARGET" in
        /*) SCRIPT_PATH="$LINK_TARGET" ;;
        *) SCRIPT_PATH="$(dirname "$SCRIPT_PATH")/$LINK_TARGET" ;;
    esac
done
SCRIPT_DIR="$(cd -P "$(dirname "$SCRIPT_PATH")" >/dev/null 2>&1 && pwd -P)" || {
    printf '错误：无法定位脚本所在目录：%s\n' "$SCRIPT_PATH" >&2
    exit 1
}
PROJECT_ROOT="$SCRIPT_DIR"
SCRIPT_ABS="$SCRIPT_DIR/$(basename "$SCRIPT_PATH")"

# --- 运行时状态 -------------------------------------------------------------------------
REPLACE=0
SOURCE_APP=""
SOURCE_IS_DEFAULT=0
TARGET_DIR=""
TARGET_DIR_SHOWN=""
TARGET_APP=""
STAGING_APP=""
BACKUP_APP=""
ROLLBACK_OK=0

PAUSE_ENABLED=0
if [ -t 0 ] && [ -t 1 ] && [ -z "${CLIPORA_NO_PAUSE:-}" ]; then
    PAUSE_ENABLED=1
fi

cleanup() {
    if [ -n "$STAGING_APP" ] && { [ -e "$STAGING_APP" ] || [ -L "$STAGING_APP" ]; }; then
        rm -rf "$STAGING_APP" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

pause_exit() {
    local code="$1"
    if [ "$PAUSE_ENABLED" = 1 ]; then
        printf '\n按回车键关闭此窗口…'
        IFS= read -r _pause_line || true
    fi
    exit "$code"
}

show_help() {
    cat <<EOF
用法：./"Install Clipora.command" [--replace] [--help]

把已校验的 Clipora.app 安装到「应用程序」文件夹（默认 /Applications/Clipora.app）。
在访达里双击本脚本也会执行同样的安装（不需要参数）。

选项：
  --replace    目标位置已有 Clipora.app 时直接替换，不再询问（脚本化用）
  --help, -h   显示本帮助

环境变量（一般无需设置）：
  CLIPORA_SOURCE_APP            源应用路径，默认 <项目根>/dist/Clipora.app
  CLIPORA_INSTALL_TARGET_DIR    目标文件夹，默认 /Applications
  CLIPORA_NO_PAUSE=1            结束时不等回车（非交互运行用）

安装前校验源应用：是 .app 文件夹、有可执行文件、只含 arm64（薄 Mach-O 可执行文件）、bundle id 为
${EXPECTED_BUNDLE_ID}、codesign --verify --deep --strict 通过且为 ad-hoc 签名。任何一项不通过都会中止，不复制。
架构检测直接读取 Mach-O 文件头，只用 macOS 自带的 od/plutil/codesign/ditto，不需要 Xcode 或
Command Line Tools（不调用 lipo、otool、xcrun、xcode-select 等开发者工具）。

目标已存在时不会静默覆盖：会询问「已存在 Clipora.app。是否替换？[y/N]」，默认保留原应用；
只有输入 y 或 yes，或使用 --replace，才会替换。替换时旧版本先备份，新版本就位并复核通过后才删除
备份，失败自动回滚。

权限不足时不会自动使用 sudo，会给出中文指引（改用访达拖移，或在终端用 sudo 重新运行本脚本），
并以非 0 退出。

安装完成后不会自动启动应用、不会开启登录项、不会申请系统权限；也不会读写或修改旧 Paste
（/Applications/Paste.app）及其设置和数据。
EOF
}

trim() {
    printf '%s' "$1" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

first_line() {
    printf '%s\n' "$1" | head -n 1
}

# --- 校验一个 .app ----------------------------------------------------------------------
VALIDATION_ERRORS=0
check_fail() {
    VALIDATION_ERRORS=1
    printf '  ✗ %s\n' "$*" >&2
}

# --- Mach-O 架构检测（不依赖开发者工具） ------------------------------------------------
# 安装一个已构建好的 .app 不应依赖 Xcode Command Line Tools：干净 macOS 上的 /usr/bin/lipo
# 是 xcode-select 桩，没有 CLT 时会报错并试图拉起「安装命令行开发者工具」。
# 这里只用系统自带的 od 读取文件头：Mach-O 头里的 magic 和 cputype/cpusubtype 足以判断架构，
# 通用二进制（fat/universal）则只看 fat 头里的架构列表。全程不调用 lipo/otool/xcrun/xcode-select。

# detect_macho_arch <executable_path>
# 只接受「仅含 arm64 的薄（thin）Mach-O 可执行文件」（MH_MAGIC_64 + CPU_TYPE_ARM64，
# cpusubtype 为 ARM64_ALL/ARM64_V8，且 filetype 为 MH_EXECUTE）：
#   返回 0，MACHO_ARCH="arm64"；
#   返回 1，MACHO_PROBLEM 给出中文说明：实际检测到的格式/架构与原因。
MACHO_ARCH=""
MACHO_PROBLEM=""

# macho_reverse4 <8 位十六进制>：把文件里的 4 字节按小端序换成数值字符串（大端写法）。
macho_reverse4() {
    local h="$1"
    printf '%s%s%s%s' "${h:6:2}" "${h:4:2}" "${h:2:2}" "${h:0:2}"
}

# macho_arch_name <cputype 8 位十六进制> <cpusubtype 8 位十六进制>：把数值映射成架构名。
# 两个参数都是「数值」的大端十六进制写法（不是文件里的字节顺序）。
macho_arch_name() {
    local ct="$1"
    local st="${2:2:6}"   # cpusubtype 低 24 位才是子类型，去掉最高字节（可能有 LIB64 标记位）
    case "$ct" in
        0100000c)   # CPU_TYPE_ARM64
            case "$st" in
                000000|000001) printf 'arm64' ;;
                000002) printf 'arm64e' ;;
                *) printf 'arm64e 变体（子类型 0x%s）' "$st" ;;
            esac
            ;;
        01000007)   # CPU_TYPE_X86_64
            case "$st" in
                000008) printf 'x86_64h' ;;
                *) printf 'x86_64' ;;
            esac
            ;;
        00000007) printf 'i386' ;;
        0000000c) printf 'arm' ;;
        0200000c) printf 'arm64_32' ;;
        01000012) printf 'ppc64' ;;
        00000012) printf 'ppc' ;;
        *) printf '未知架构（cputype 0x%s）' "$ct" ;;
    esac
}

macho_hex_bytes() {
    local h="$1"
    local out="" i=0 n="${#1}"
    while [ "$i" -lt "$n" ]; do
        if [ -n "$out" ]; then out="$out "; fi
        out="$out${h:$i:2}"
        i=$((i + 2))
    done
    printf '%s' "$out"
}

detect_macho_arch() {
    local exec_path="$1"
    MACHO_ARCH=""
    MACHO_PROBLEM=""

    if [ ! -f "$exec_path" ]; then
        MACHO_PROBLEM="找不到可执行文件，无法读取 Mach-O 文件头"
        return 1
    fi
    if [ ! -s "$exec_path" ]; then
        MACHO_PROBLEM="空文件（0 字节），不是 Mach-O 可执行文件"
        return 1
    fi
    if ! command -v od >/dev/null 2>&1; then
        MACHO_PROBLEM="系统缺少 od 命令，无法读取 Mach-O 文件头"
        return 1
    fi

    # 读文件头最多 2048 字节（足够容纳 32 个架构的 fat 头），-v 防止重复字节被折叠成 '*'。
    local hex=""
    if ! hex="$(od -An -v -tx1 -N 2048 "$exec_path" 2>/dev/null | tr -d ' \t\r\n')"; then
        MACHO_PROBLEM="无法读取文件头（od 读取失败）"
        return 1
    fi
    local total_bytes=$(( ${#hex} / 2 ))
    if [ "$total_bytes" -lt 8 ]; then
        MACHO_PROBLEM="文件只有 ${total_bytes} 字节，太短，不是 Mach-O 可执行文件"
        return 1
    fi

    local magic="${hex:0:8}"
    case "$magic" in
        cffaedfe)   # MH_MAGIC_64：小端 64 位 Mach-O（arm64 / x86_64）
            local ct st ft name
            ct="$(macho_reverse4 "${hex:8:8}")"
            st="$(macho_reverse4 "${hex:16:8}")"
            ft="$(macho_reverse4 "${hex:24:8}")"
            name="$(macho_arch_name "$ct" "$st")"
            if [ "$ft" != "00000002" ]; then   # MH_EXECUTE = 2
                MACHO_PROBLEM="Mach-O 文件（架构 ${name}）不是可执行文件（filetype 0x${ft}），只接受 arm64 可执行文件"
                return 1
            fi
            if [ "$name" = "arm64" ]; then
                MACHO_ARCH="arm64"
                return 0
            fi
            MACHO_PROBLEM="Mach-O 64 位可执行文件，架构为 ${name}（不是 arm64）"
            return 1
            ;;
        cefaedfe)   # MH_MAGIC：小端 32 位 Mach-O（arm / i386）
            local ct32 st32
            ct32="$(macho_reverse4 "${hex:8:8}")"
            st32="$(macho_reverse4 "${hex:16:8}")"
            MACHO_PROBLEM="32 位 Mach-O 文件（架构 $(macho_arch_name "$ct32" "$st32")），不是 arm64 的 64 位可执行文件"
            return 1
            ;;
        feedface|feedfacf)   # MH_CIGAM / MH_CIGAM_64：大端 Mach-O（旧式大端架构）
            local ctbe stbe
            ctbe="${hex:8:8}"
            stbe="${hex:16:8}"
            MACHO_PROBLEM="大端 Mach-O 文件（架构 $(macho_arch_name "$ctbe" "$stbe")），不是 Apple Silicon（arm64）可执行文件"
            return 1
            ;;
        cafebabe|bebafeca|cafebabf|bfbafeca)   # FAT_MAGIC / FAT_CIGAM / FAT_MAGIC_64 / FAT_CIGAM_64
            local field_be=1 entry_bytes=20
            case "$magic" in
                cafebabe) field_be=1; entry_bytes=20 ;;
                cafebabf) field_be=1; entry_bytes=32 ;;
                bebafeca) field_be=0; entry_bytes=20 ;;
                bfbafeca) field_be=0; entry_bytes=32 ;;
            esac
            local nfat=0 nfat_hex="${hex:8:8}"
            if [ "$field_be" = 1 ]; then
                nfat=$((16#$nfat_hex))
            else
                nfat=$((16#$(macho_reverse4 "$nfat_hex")))
            fi
            if [ "$nfat" -lt 1 ] || [ "$nfat" -gt 32 ]; then
                MACHO_PROBLEM="文件以通用二进制（fat）魔数开头，但架构数量异常（nfat_arch=${nfat}），不是有效的 Mach-O"
                return 1
            fi
            local names="" i=0 off ct_raw st_raw ct st name
            while [ "$i" -lt "$nfat" ]; do
                off=$(( (8 + i * entry_bytes) * 2 ))
                if [ "$((off + 16))" -gt "${#hex}" ]; then
                    name="（架构表被截断，只读到 $i 项）"
                    if [ -n "$names" ]; then names="${names}、$name"; else names="$name"; fi
                    break
                fi
                ct_raw="${hex:$off:8}"
                st_raw="${hex:$((off + 8)):8}"
                if [ "$field_be" = 1 ]; then
                    ct="$ct_raw"; st="$st_raw"
                else
                    ct="$(macho_reverse4 "$ct_raw")"; st="$(macho_reverse4 "$st_raw")"
                fi
                name="$(macho_arch_name "$ct" "$st")"
                if [ -n "$names" ]; then names="${names}、$name"; else names="$name"; fi
                i=$((i + 1))
            done
            MACHO_PROBLEM="通用二进制（fat/universal），包含架构：${names}；只接受仅含 arm64 的薄（thin）可执行文件"
            return 1
            ;;
        *)
            MACHO_PROBLEM="不是 Mach-O 文件（文件开头字节：$(macho_hex_bytes "${hex:0:16}")），只接受仅含 arm64 的薄（thin）Mach-O 可执行文件"
            return 1
            ;;
    esac
}

# validate_bundle <app_path> <中文标签>：逐项检查并打印全部问题，返回 0/1。
# 不检查路径的 .app 后缀，因此也用于校验内部临时副本（名字不以 .app 结尾）。
validate_bundle() {
    local app="$1"
    local label="$2"
    VALIDATION_ERRORS=0

    if [ ! -d "$app" ]; then
        check_fail "$label 不存在或不是文件夹：$app"
        return 1
    fi

    local plist="$app/Contents/Info.plist"
    if [ ! -f "$plist" ]; then
        check_fail "$label 缺少 Contents/Info.plist：$app"
        return 1
    fi

    local bid=""
    bid="$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)"
    if [ "$bid" != "$EXPECTED_BUNDLE_ID" ]; then
        check_fail "$label 的 bundle id（CFBundleIdentifier）必须是 ${EXPECTED_BUNDLE_ID}，实际为：${bid:-空或无法读取}"
    fi

    local exec_name=""
    local exec_path=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null || true)"
    if [ -z "$exec_name" ]; then
        check_fail "$label 的 Info.plist 没有写明 CFBundleExecutable，找不到可执行文件"
    else
        exec_path="$app/Contents/MacOS/$exec_name"
        if [ ! -f "$exec_path" ]; then
            check_fail "$label 缺少可执行文件：Contents/MacOS/$exec_name"
        elif [ ! -x "$exec_path" ]; then
            check_fail "$label 的可执行文件没有执行权限：Contents/MacOS/$exec_name"
        else
            if ! detect_macho_arch "$exec_path"; then
                check_fail "$label 必须只含 arm64 架构，实际检测到：${MACHO_PROBLEM}。请改用仅含 arm64 的薄（thin）可执行文件（在 Apple Silicon 上可运行 scripts/build.sh 重新构建）。"
            fi
        fi
    fi

    local verify_out=""
    if ! verify_out="$(codesign --verify --deep --strict "$app" 2>&1)"; then
        check_fail "$label 的代码签名校验未通过（codesign --verify --deep --strict）：$(first_line "$verify_out")"
    else
        local dv=""
        dv="$(codesign -dv "$app" 2>&1 || true)"
        case "$dv" in
            *Signature=adhoc*) ;;
            *) check_fail "$label 不是 ad-hoc 签名（codesign -dv 未显示 Signature=adhoc）" ;;
        esac
    fi

    [ "$VALIDATION_ERRORS" -eq 0 ]
}

# 安装后/移动后的静默复核：结构、arm64、bundle id、签名全部通过才返回 0。
verify_bundle_quick() {
    local app="$1"
    [ -d "$app" ] || return 1
    local plist="$app/Contents/Info.plist"
    [ -f "$plist" ] || return 1
    [ "$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)" = "$EXPECTED_BUNDLE_ID" ] || return 1
    local exec_name=""
    exec_name="$(plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null || true)"
    [ -n "$exec_name" ] || return 1
    local exec_path="$app/Contents/MacOS/$exec_name"
    [ -f "$exec_path" ] && [ -x "$exec_path" ] || return 1
    detect_macho_arch "$exec_path" || return 1
    [ "$MACHO_ARCH" = "arm64" ] || return 1
    codesign --verify --deep --strict "$app" >/dev/null 2>&1 || return 1
    return 0
}

print_permission_guidance() {
    printf '\n' >&2
    printf '✗ 权限不足：当前用户不能写入目标文件夹\n' >&2
    printf '    %s\n' "$TARGET_DIR" >&2
    printf '\n' >&2
    printf '安装到「%s」需要管理员权限。本脚本不会自动调用 sudo，也不会替您输入密码。\n' "$TARGET_DIR_SHOWN" >&2
    printf '可以任选下面一种方式重试：\n' >&2
    printf '  方式一（访达）：在访达中把下面的应用拖到「%s」文件夹，系统会提示输入管理员密码：\n' "$TARGET_DIR_SHOWN" >&2
    printf '      %s\n' "$SOURCE_APP" >&2
    printf '  方式二（终端）：在终端运行下面这条命令，按提示输入管理员密码后重试：\n' >&2
    if [ "$REPLACE" = 1 ]; then
        printf '      sudo "%s" --replace\n' "$SCRIPT_ABS" >&2
    else
        printf '      sudo "%s"\n' "$SCRIPT_ABS" >&2
        printf '    （如果目标位置已有 Clipora.app，会再询问一次是否替换；也可以在命令末尾加 --replace 直接替换。）\n' >&2
    fi
    printf '\n' >&2
    printf '安全说明：脚本只操作「%s」，不会修改或删除旧 Paste（/Applications/Paste.app）及其数据。\n' "$APP_FILENAME" >&2
}

# 替换失败时把备份移回目标位置。
rollback_after_backup() {
    ROLLBACK_OK=0
    if [ -e "$TARGET_APP" ] || [ -L "$TARGET_APP" ]; then
        rm -rf "$TARGET_APP" 2>/dev/null || true
    fi
    if mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null; then
        ROLLBACK_OK=1
        printf '  已回滚：原有应用已恢复到 %s，内容保持不变。\n' "$TARGET_APP" >&2
    else
        printf '  ✗ 回滚失败：原有应用的备份仍保留在：%s\n' "$BACKUP_APP" >&2
        printf '    请手动把它移回：%s\n' "$TARGET_APP" >&2
    fi
}

main() {
    local arg=""
    local replace=0
    if [ $# -gt 0 ]; then
        for arg in "$@"; do
            case "$arg" in
                --help|-h)
                    show_help
                    return 0
                    ;;
                --replace)
                    replace=1
                    ;;
                *)
                    printf '错误：不认识的参数：%s\n\n' "$arg" >&2
                    show_help >&2
                    return 2
                    ;;
            esac
        done
    fi
    REPLACE="$replace"

    # --- 源与目标路径 -------------------------------------------------------------------
    if [ -n "${CLIPORA_SOURCE_APP:-}" ]; then
        SOURCE_APP="$CLIPORA_SOURCE_APP"
        SOURCE_IS_DEFAULT=0
    else
        SOURCE_APP="$PROJECT_ROOT/dist/$APP_FILENAME"
        SOURCE_IS_DEFAULT=1
    fi

    if [ -n "${CLIPORA_INSTALL_TARGET_DIR:-}" ]; then
        TARGET_DIR="$CLIPORA_INSTALL_TARGET_DIR"
    else
        TARGET_DIR="$DEFAULT_TARGET_DIR"
    fi
    while [ "$TARGET_DIR" != "/" ] && [ "${TARGET_DIR%/}" != "$TARGET_DIR" ]; do
        TARGET_DIR="${TARGET_DIR%/}"
    done
    if [ -z "$TARGET_DIR" ]; then
        TARGET_DIR="/"
    fi
    case "$TARGET_DIR" in
        /) TARGET_APP="/$APP_FILENAME" ;;
        *) TARGET_APP="$TARGET_DIR/$APP_FILENAME" ;;
    esac
    TARGET_DIR_SHOWN="$TARGET_DIR"
    case "$TARGET_DIR" in
        /Applications) TARGET_DIR_SHOWN="应用程序（/Applications）" ;;
    esac

    printf '============================================================\n'
    printf '  %s 安装脚本\n' "$APP_DISPLAY_NAME"
    printf '============================================================\n'
    printf '项目目录：%s\n' "$PROJECT_ROOT"
    printf '源应用：  %s\n' "$SOURCE_APP"
    printf '目标位置：%s\n' "$TARGET_APP"
    printf '\n'

    # 安全护栏：目标目录绝不能指进旧 Paste 的包内。
    case "$TARGET_DIR" in
        /Applications/Paste.app|/Applications/Paste.app/*)
            printf '✗ 拒绝安装：目标文件夹位于旧 Paste（/Applications/Paste.app）内。\n' >&2
            printf '  本脚本绝不会触碰旧 Paste，本次未做任何改动。\n' >&2
            pause_exit 1
            ;;
    esac

    # --- 1. 校验源应用 ------------------------------------------------------------------
    printf '[1/4] 校验源应用…\n'
    if [ "$SOURCE_IS_DEFAULT" = 1 ] && [ ! -d "$SOURCE_APP" ]; then
        printf '  ✗ 未找到已构建的应用：%s\n' "$SOURCE_APP" >&2
        printf '\n请先在项目目录运行构建脚本，再重新运行本安装脚本：\n' >&2
        printf '      cd "%s" && scripts/build.sh\n' "$PROJECT_ROOT" >&2
        printf '本次未做任何改动。\n' >&2
        pause_exit 1
    fi
    case "$SOURCE_APP" in
        *.app|*.app/) ;;
        *)
            printf '  ✗ 源路径不是 .app 应用包（路径需以 .app 结尾）：%s\n' "$SOURCE_APP" >&2
            printf '本次未做任何改动。\n' >&2
            pause_exit 1
            ;;
    esac
    if ! validate_bundle "$SOURCE_APP" "源应用"; then
        printf '\n✗ 源应用校验失败，已中止安装。目标位置未做任何改动，也没有复制任何文件。\n' >&2
        if [ "$SOURCE_IS_DEFAULT" = 1 ]; then
            printf '  如果构建产物不完整，请重新构建后再试：\n' >&2
            printf '      cd "%s" && scripts/build.sh\n' "$PROJECT_ROOT" >&2
        fi
        pause_exit 1
    fi
    printf '  ✓ 源应用校验通过（.app 结构、可执行文件、仅 arm64 薄 Mach-O、bundle id %s、codesign 校验通过且为 ad-hoc 签名）\n' "$EXPECTED_BUNDLE_ID"

    if [ -e "$TARGET_APP" ] || [ -L "$TARGET_APP" ]; then
        if [ "$SOURCE_APP" -ef "$TARGET_APP" ]; then
            printf '\n源应用与目标位置是同一个应用（%s），无需重复安装，未做任何改动。\n' "$TARGET_APP"
            pause_exit 0
        fi
    fi

    # --- 2. 目标目录、权限与覆盖确认 -----------------------------------------------------
    printf '\n[2/4] 检查目标位置…\n'
    if [ ! -d "$TARGET_DIR" ]; then
        printf '  ✗ 目标文件夹不存在或不是文件夹：%s\n' "$TARGET_DIR" >&2
        printf '    本次未做任何改动。请确认目标位置后重试。\n' >&2
        pause_exit 1
    fi
    if [ ! -w "$TARGET_DIR" ]; then
        print_permission_guidance
        pause_exit 1
    fi

    local target_exists=0
    if [ -e "$TARGET_APP" ] || [ -L "$TARGET_APP" ]; then
        target_exists=1
    fi

    if [ "$target_exists" = 1 ]; then
        if [ "$REPLACE" = 1 ]; then
            printf '  目标位置已存在 %s。\n' "$APP_FILENAME"
            printf '  已指定 --replace：将替换现有应用（旧版本先暂存，新版本成功就位并复核后再清理）。\n'
        else
            printf '已存在 Clipora.app。是否替换？[y/N] '
            local answer=""
            IFS= read -r answer || answer=""
            if [ ! -t 0 ]; then
                printf '\n'
            fi
            answer="$(trim "$answer" | tr '[:upper:]' '[:lower:]')"
            case "$answer" in
                y|yes)
                    printf '  将替换现有应用（旧版本先暂存，新版本成功就位并复核后再清理）。\n'
                    ;;
                *)
                    printf '已保留原有应用「%s」，未做任何修改。\n' "$TARGET_APP"
                    printf '提示：如需替换，请重新运行并明确输入 y 或 yes，或使用 --replace 参数。\n'
                    pause_exit 0
                    ;;
            esac
        fi
    else
        printf '  目标位置尚未安装 %s，将全新安装（不会询问覆盖）。\n' "$APP_FILENAME"
    fi

    # --- 3. 复制到同目录临时副本并再次校验 -----------------------------------------------
    printf '\n[3/4] 复制并校验临时副本…\n'
    STAGING_APP="$TARGET_DIR/.$APP_FILENAME.installing.$$"
    BACKUP_APP="$TARGET_DIR/.$APP_FILENAME.backup.$$"

    if [ -e "$STAGING_APP" ] || [ -L "$STAGING_APP" ]; then
        rm -rf "$STAGING_APP" 2>/dev/null || true
    fi

    local mkdir_err=""
    if ! mkdir_err="$(mkdir "$STAGING_APP" 2>&1)"; then
        printf '  ✗ 无法在目标文件夹创建临时安装目录：%s\n' "$TARGET_DIR" >&2
        if [ -n "$mkdir_err" ]; then
            printf '    系统信息：%s\n' "$mkdir_err" >&2
        fi
        if [ ! -w "$TARGET_DIR" ]; then
            print_permission_guidance
        else
            printf '    本次未做任何改动，目标位置保持原样。\n' >&2
        fi
        pause_exit 1
    fi

    local ditto_err=""
    if ! ditto_err="$(ditto "$SOURCE_APP" "$STAGING_APP" 2>&1)"; then
        printf '  ✗ 复制到临时目录失败：%s\n' "$STAGING_APP" >&2
        if [ -n "$ditto_err" ]; then
            printf '    系统信息：%s\n' "$ditto_err" >&2
        fi
        printf '    临时副本会随退出清理，目标位置未做任何改动。\n' >&2
        pause_exit 1
    fi

    printf '  复制完成，校验临时副本…\n'
    if ! validate_bundle "$STAGING_APP" "临时安装副本"; then
        printf '\n✗ 临时副本校验失败，已中止安装，目标位置未做任何改动。\n' >&2
        pause_exit 1
    fi
    printf '  ✓ 临时副本校验通过\n'

    # --- 4. 安装（带备份与回滚） ---------------------------------------------------------
    printf '\n[4/4] 安装到目标位置…\n'

    if [ "$target_exists" = 1 ]; then
        if ! mv "$TARGET_APP" "$BACKUP_APP" 2>/dev/null; then
            printf '  ✗ 无法暂存原有应用以便替换：%s\n' "$TARGET_APP" >&2
            printf '    目标位置保持原样，本次未做任何改动。\n' >&2
            pause_exit 1
        fi

        local move_ok=0
        local move_err=""
        if [ "${CLIPORA_TEST_FAIL_AFTER_BACKUP:-}" = "1" ]; then
            # 仅测试注入：模拟新应用移动失败，用来覆盖回滚分支。
            move_err="（测试注入：模拟移动失败）"
        else
            if move_err="$(mv "$STAGING_APP" "$TARGET_APP" 2>&1)"; then
                move_ok=1
            fi
        fi
        if [ "$move_ok" != 1 ]; then
            printf '  ✗ 将新应用移动到目标位置失败：%s\n' "$TARGET_APP" >&2
            if [ -n "$move_err" ]; then
                printf '    系统信息：%s\n' "$move_err" >&2
            fi
            rollback_after_backup
            pause_exit 1
        fi

        if ! verify_bundle_quick "$TARGET_APP"; then
            printf '  ✗ 安装后复核失败：%s\n' "$TARGET_APP" >&2
            rollback_after_backup
            pause_exit 1
        fi

        if ! rm -rf "$BACKUP_APP" 2>/dev/null; then
            printf '  ⚠ 新版本已安装并复核通过，但旧备份未能自动删除：%s\n' "$BACKUP_APP" >&2
            printf '    可以稍后手动删除该备份。\n' >&2
        fi
    else
        local move_ok=0
        local move_err=""
        if move_err="$(mv "$STAGING_APP" "$TARGET_APP" 2>&1)"; then
            move_ok=1
        fi
        if [ "$move_ok" != 1 ]; then
            printf '  ✗ 无法把新应用移动到目标位置：%s\n' "$TARGET_APP" >&2
            if [ -n "$move_err" ]; then
                printf '    系统信息：%s\n' "$move_err" >&2
            fi
            printf '    目标位置未做任何改动，临时副本会随退出清理。\n' >&2
            pause_exit 1
        fi

        if ! verify_bundle_quick "$TARGET_APP"; then
            printf '  ✗ 安装后复核失败：%s\n' "$TARGET_APP" >&2
            rm -rf "$TARGET_APP" 2>/dev/null || true
            printf '    已移除未通过复核的副本，目标位置保持未安装状态。\n' >&2
            pause_exit 1
        fi
    fi

    # --- 成功提示 -----------------------------------------------------------------------
    printf '\n============================================================\n'
    printf '  ✓ 安装完成\n'
    printf '============================================================\n'
    printf 'Clipora 已安装到：%s\n' "$TARGET_APP"
    printf '\n接下来：\n'
    printf '  • 在访达的「%s」里双击 Clipora 即可打开；本脚本不会自动启动它。\n' "$TARGET_DIR_SHOWN"
    printf '  • Direct Paste（按回车直接粘贴到原应用）需要辅助功能权限：\n'
    printf "    点货架底部橙色提示，进入「系统设置 › 隐私与安全性 › 辅助功能」（macOS 27 上为「系统与App保护覆盖」）。\n"
    printf "    升级后若仍无法发送按键，请退出应用，在系统设置中移除旧授权，添加当前安装的版本，再打开应用。\n"
    printf "    若列表为空，点「+」添加应用程序中的 Clipora.app。未授权时仍可复制并手动按 ⌘V 粘贴。\n"
    printf '  • 旧 Paste（/Applications/Paste.app）正在运行时仍占用 ⇧⌘V，Clipora 不会抢占：\n'
    printf '    可呼出货架后在「偏好 › 键盘快捷键」里一键改用备选快捷键（首备 ⌥⇧P），旧 Paste 无需退出。\n'
    printf '  • 开机自动启动默认关闭：需要时自己在「偏好 › 通用」勾选「开机后启动 Clipora」，\n'
    printf '    再到「系统设置 › 通用 › 登录项与扩展」允许。本脚本不会替你勾选登录项、不会申请权限，也不会启动应用。\n'
    printf '  • 本脚本只安装 Clipora.app，没有读写或修改旧 Paste 的设置、数据与进程。\n'
    printf '\n'
    pause_exit 0
}

if [ $# -gt 0 ]; then
    main "$@"
else
    main
fi
exit $?
