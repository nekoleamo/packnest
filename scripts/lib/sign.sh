#!/bin/sh
# 发布签名的唯一实现（sshsig，namespace pk-release）：给某个目录的 checksums.txt 打 .sig 并自验。
#
# 用法两种：
#   . scripts/lib/sign.sh                             # 当库用：调 sign_checksums <dir>
#   sh scripts/lib/sign.sh --dir dist/v1.7.0          # 当命令用
#
# 为什么签名要抽出来：CLI 与 GUI 是两组产物、两个 release tag，但**只能有一个发布者、
# 一把密钥**。签名逻辑写两遍就会漂（一边忘了自验，一边漏了 umask 077）。
#
# 私钥只放在离线目录（PK_SIGNING_KEY 指过去）；签名不在 `make release` 里自动做 ——
# 私钥一旦常驻发布机，"发布机被接管"就能签出恶意产物，签名等于零增益
# （见 ~/Documents/Plan/17-包管理器/pn-1.7-产物签名-方案.md §二）。
#
# 同时作为仓库脚本的固定目录工具解析库：提供 sysbin <名>、sysbin_scan_dirs（各 scripts/ 与
# packaging/ 下的发布/安装脚本共用，调用方清单见 grep -l 'lib/sign.sh'）。
set -eu

# 固定系统目录白名单：全仓唯一口径（顺序即扫描序）。sysbin 扫描与缺工具/sha256 文案都从这里派生，
# 测试（test-installers.sh）也从本行解析派生，别在调用方或测试里手抄第二份五目录。
SYBIN_DIRS="/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"

# sysbin <名>：系统工具只从固定目录取（不经 PATH 查，防同名命令劫持）。白名单即 SYBIN_DIRS
# 五个目录：/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH —— 全部为系统所有、
# 普通用户写不了的目录（明确不含 /usr/local/bin、/opt/homebrew/bin 这类同用户可写前缀；
# /sbin 与 /usr/sbin 覆盖 Debian 合并 /usr 与旧布局的 root 工具；Git Bash 下 Windows 系统目录
# 映射为 /c/Windows/System32/OpenSSH，提供系统自带的 ssh-keygen）；找不到返回 1。
sysbin() {
  for d in $SYBIN_DIRS; do
    [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
  done
  return 1
}

# sysbin_scan_dirs：白名单的「a、b、c」展示形式（缺工具/sha256 文案共用，别在调用方手抄五目录）
sysbin_scan_dirs() {
  _ssd_out=""
  for _ssd_d in $SYBIN_DIRS; do
    if [ -n "$_ssd_out" ]; then _ssd_out="${_ssd_out}、${_ssd_d}"; else _ssd_out="$_ssd_d"; fi
  done
  printf '%s' "$_ssd_out"
}

# sign_checksums <目录>：对该目录的 checksums.txt 生成 checksums.txt.sig（覆盖）。
# 成功时打印公钥（要同时写进六处，清单以 tools/keys-sync.sh 为准）。
sign_checksums() {
  _dir="$1"
  _sums="$_dir/checksums.txt"
  _key="${PK_SIGNING_KEY:-}"
  # 只从固定系统目录取 ssh-keygen（共享 sysbin，不经 PATH 查，防签名机被同名命令劫持）
  _kg="$(sysbin ssh-keygen || true)"
  [ -n "$_kg" ] || { echo "固定系统位置找不到 ssh-keygen（/usr/bin/ssh-keygen 等）" >&2; return 2; }
  # 落盘/清理工具同样只走固定系统目录（不经 PATH，防同名命令劫持）
  _mb=$(sysbin mktemp || true); _rb=$(sysbin rm || true); _cb=$(sysbin cat || true)
  [ -n "$_mb" ] && [ -n "$_rb" ] && [ -n "$_cb" ] || {
    echo "固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/cat）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; return 2; }

  [ -n "$_key" ] || {
    echo "需要 PK_SIGNING_KEY 指向离线私钥（如 /Volumes/usb/pk-release-2026）" >&2
    return 2
  }
  if [ ! -e "$_key" ]; then
    echo "私钥不存在: $_key" >&2
    return 2
  elif [ ! -f "$_key" ]; then
    echo "私钥路径不是普通文件（给了目录？）: $_key" >&2
    return 2
  elif [ ! -r "$_key" ]; then
    echo "私钥存在但当前用户读不了（检查属主/权限）: $_key" >&2
    return 2
  fi
  [ -f "$_sums" ] || {
    echo "找不到 ${_sums}（先构建产物并生成 checksums.txt）" >&2
    return 1
  }
  # 先确认私钥能读：保留 ssh-keygen 的真实 stderr（口令/权限/格式/版本），不把原因猜成固定一句。
  if ! _yerr=$("$_kg" -y -f "$_key" 2>&1 >/dev/null); then
    _yline=$(printf '%s\n' "$_yerr" | { IFS= read -r _l || [ -n "$_l" ]; printf '%s' "$_l"; })
    echo "读不出私钥 ${_key}：${_yline:-ssh-keygen 未给出原因}" >&2
    echo "常见原因：设了口令（非交互环境没法输入）、权限不足、密钥格式/OpenSSH 版本不兼容。" >&2
    echo "用无口令的离线密钥，或在交互终端里手动跑 ssh-keygen -Y sign。" >&2
    return 2
  fi

  umask 077
  "$_rb" -f "$_sums.sig"
  if ! _serr=$("$_kg" -Y sign -f "$_key" -n pk-release "$_sums" 2>&1 >/dev/null); then
    _sline=$(printf '%s\n' "$_serr" | { IFS= read -r _l || [ -n "$_l" ]; printf '%s' "$_l"; })
    echo "ssh-keygen 签名失败：${_sline:-未给出原因}" >&2
    return 1
  fi
  [ -f "$_sums.sig" ] || {
    _sline=$(printf '%s\n' "${_serr:-}" | { IFS= read -r _l || [ -n "$_l" ]; printf '%s' "$_l"; })
    echo "ssh-keygen 成功退出但没有生成 ${_sums}.sig${_sline:+（stderr：${_sline}）}" >&2
    return 1
  }

  # 自验：从私钥推导公钥，确认签名可验（防止用错密钥发出）
  _tmp=$("$_mb" -d)
  if ! _perr=$("$_kg" -y -f "$_key" 2>&1 > "$_tmp/pub"); then
    _p1=$(printf '%s\n' "$_perr" | { IFS= read -r _l || [ -n "$_l" ]; printf '%s' "$_l"; })
    echo "读不出公钥（${_p1:-私钥损坏或格式不兼容}）" >&2
    "$_rb" -rf "$_tmp"
    return 1
  fi
  printf 'release@packnest.dev %s\n' "$("$_cb" "$_tmp/pub")" > "$_tmp/allowed_signers"
  if ! "$_kg" -Y verify -f "$_tmp/allowed_signers" -I release@packnest.dev -n pk-release \
       -s "$_sums.sig" < "$_sums" >/dev/null; then
    "$_rb" -rf "$_tmp"
    echo "自验失败：签名与私钥不匹配" >&2
    return 1
  fi
  _pub=$("$_cb" "$_tmp/pub")
  "$_rb" -rf "$_tmp"

  echo "已签名：$_sums → $_sums.sig"
  echo "这把公钥要同时写进六处（否则用户侧认不出，清单见 tools/keys-sync.sh）："
  echo "  internal/verify/keys/allowed_signers"
  echo "  scripts/install.sh 的 ALLOWED_SIGNERS"
  echo "  scripts/install.ps1 的 \$AllowedSigners"
  echo "  scripts/install-gui.sh 的 ALLOWED_SIGNERS"
  echo "  scripts/install-gui.ps1 的 \$AllowedSigners"
  echo "  cmd/pk-desktop/internal/update/allowed_signers"
  echo "$_pub"
}

# 当命令用：sh scripts/lib/sign.sh --dir <目录>
if [ "${0##*/}" = "sign.sh" ]; then
  DIR=""
  while [ $# -gt 0 ]; do
    # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1）
    case "$1" in
      --dir) [ $# -ge 2 ] || set -- "$1" "" ;;
    esac
    case "$1" in
      --dir) DIR="${2%/}"; shift 2 ;;
      -h|--help)
        # 用 shell 内置 read（不经 PATH sed）：固定目录口径下不引入额外外部工具
        # 只打印文件头注释块（到第一行非 '#' 为止），不写死行号：注释增删后不会把 `set -eu` 当用法打印
        _ln=0
        while IFS= read -r _line || [ -n "$_line" ]; do
          _ln=$((_ln + 1))
          if [ "$_ln" -eq 1 ]; then continue; fi
          case "$_line" in
            '#'*) printf '%s\n' "$_line" ;;
            *) break ;;
          esac
        done < "$0"
        exit 0 ;;
      *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
  done
  [ -n "$DIR" ] || { echo "用法: sh scripts/lib/sign.sh --dir <目录>" >&2; exit 2; }
  sign_checksums "$DIR"
fi
