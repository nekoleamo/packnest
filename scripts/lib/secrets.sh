#!/bin/sh
# 凭据文件解析（被 release-gitee.sh / release-gui.sh 共用；test-installers.sh 加载做契约测试）。
#
# 容忍常见手写差异，避免"文件明明有却找不到"：
#   前导 export / 键与等号之间空格 / 值两侧引号 / Windows CRLF / 行首缩进。
# 只输出值；找不到输出空串。**从不把整文件内容带出去。**

# 固定系统目录白名单（sign.sh 已加载时其 sysbin/sysbin_scan_dirs 优先，独立加载时自带同口径副本）
SYBIN_DIRS="/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"
if ! command -v sysbin >/dev/null 2>&1; then
  sysbin() {
    _sb_rest="$SYBIN_DIRS"
    while [ -n "$_sb_rest" ]; do
      case "$_sb_rest" in
        *' '*) _sb_d="${_sb_rest%% *}"; _sb_rest="${_sb_rest#* }" ;;
        *) _sb_d="$_sb_rest"; _sb_rest="" ;;
      esac
      [ -x "$_sb_d/$1" ] && { printf '%s\n' "$_sb_d/$1"; return 0; }
    done
    return 1
  }
fi
if ! command -v sysbin_scan_dirs >/dev/null 2>&1; then
  sysbin_scan_dirs() {
    _ssd_out=""
    _ssd_rest="$SYBIN_DIRS"
    while [ -n "$_ssd_rest" ]; do
      case "$_ssd_rest" in
        *' '*) _ssd_d="${_ssd_rest%% *}"; _ssd_rest="${_ssd_rest#* }" ;;
        *) _ssd_d="$_ssd_rest"; _ssd_rest="" ;;
      esac
      if [ -n "$_ssd_out" ]; then _ssd_out="${_ssd_out}、${_ssd_d}"; else _ssd_out="$_ssd_d"; fi
    done
    printf '%s' "$_ssd_out"
  }
fi

# 固定系统目录解析工具；缺失时明确报错（不退化到 PATH）
_secrets_tool() { # $1=工具名
  _st=$(sysbin "$1" || true)
  [ -n "$_st" ] || {
    echo "固定系统位置缺少凭据解析需要的工具（/usr/bin：$1）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2
    return 1
  }
  printf '%s\n' "$_st"
}

# secret_from_file FILE KEY1 [KEY2 ...]
secret_from_file() {
  _file="$1"; shift
  if [ ! -e "$_file" ]; then
    echo "凭据文件不存在：$_file" >&2
    return 2
  elif [ ! -f "$_file" ]; then
    echo "凭据路径不是普通文件（给了目录？）：$_file" >&2
    return 2
  elif [ ! -r "$_file" ]; then
    echo "凭据文件存在但当前用户读不了（检查属主/权限）：$_file" >&2
    return 2
  fi
  _awk=$(_secrets_tool awk) || return 2
  for _key in "$@"; do
    _value=$("$_awk" -v k="$_key" ' 
      { line = $0
        sub(/\r$/, "", line)
        sub(/^[ \t]*export[ \t]+/, "", line)
        sub(/^[ \t]+/, "", line)
        if (line ~ "^" k "[ \t]*=") {
          sub("^" k "[ \t]*=[ \t]*", "", line)
          sub(/[ \t]+$/, "", line)
          if (line ~ /^".*"$/ || line ~ /^\x27.*\x27$/) { line = substr(line, 2, length(line) - 2) }
          print line
          exit
        } }' "$_file" 2>/dev/null)
    if [ -n "$_value" ]; then printf '%s' "$_value"; return 0; fi
  done
  return 0
}

# secret_keys FILE —— 只列键名（用于诊断，不泄露值）；文件类错误与 secret_from_file 同口径（报错 + return 2）
secret_keys() {
  if [ ! -e "$1" ]; then echo "凭据文件不存在：$1" >&2; return 2; fi
  if [ ! -f "$1" ]; then echo "凭据路径不是普通文件（给了目录？）：$1" >&2; return 2; fi
  if [ ! -r "$1" ]; then echo "凭据文件存在但当前用户读不了（检查属主/权限）：$1" >&2; return 2; fi
  _awk=$(_secrets_tool awk) || return 2
  _sort=$(_secrets_tool sort) || return 2
  "$_awk" '{ line = $0; sub(/\r$/, "", line); sub(/^[ \t]*export[ \t]+/, "", line)
         if (line ~ /^[ \t]*[A-Za-z_][A-Za-z0-9_]*[ \t]*=/) {
           sub(/[ \t]*=.*/, "", line); sub(/^[ \t]+/, "", line); print line } }' "$1" 2>/dev/null | "$_sort" -u
}

# secret_diagnose FILE —— 说明"为什么读不到"，不含任何值
secret_diagnose() {
  _f="$1"
  if [ ! -e "$_f" ]; then echo "文件不存在：$_f"; return 2; fi
  if [ ! -f "$_f" ]; then echo "不是普通文件（给了目录？）：$_f"; return 2; fi
  if [ ! -r "$_f" ]; then echo "文件存在但当前用户读不了（检查权限/属主）：$_f"; return 2; fi
  _wc=$(_secrets_tool wc) || return 2
  _tr=$(_secrets_tool tr) || return 2
  _grep=$(_secrets_tool grep) || return 2
  _n=$("$_wc" -l < "$_f" 2>/dev/null | "$_tr" -d ' ')
  _keys=$(secret_keys "$_f") || return 2
  _keys=$(printf '%s' "$_keys" | "$_tr" '\n' ' ')
  printf '文件存在且可读（%s 行）；里面的键名：%s\n' "${_n:-?}" "$_keys"
  if LC_ALL=C "$_grep" -q "$(printf '\r')" "$_f" 2>/dev/null; then
    echo "提示：文件含 CRLF 行尾（Windows 编辑器保存过），旧版解析会读不到 —— 当前版本已兼容"
  fi
}

# totp_code SECRET —— RFC 6238 TOTP（6 位/30s），用 python3 算，不引第三方工具。
# 用途：账号是 auth-and-writes 且 token 没勾 Bypass 2FA 时，发布仍可全自动。
totp_code() {
  [ -n "$1" ] || return 0
  _py=$(sysbin python3 || true)
  [ -n "$_py" ] || { echo "totp_code 需要固定系统目录里的 python3（/usr/bin/python3 等）" >&2; return 2; }
  # 密钥不走 argv（ps 可见）：经 stdin 管道传入；脚本本体走 -I -c（隔离 sys.path，防 cwd 模块劫持）
  printf '%s\n' "$1" | "$_py" -I -c '
import base64, hashlib, hmac, struct, sys, time
secret = sys.stdin.read().strip().replace(" ", "")
pad = "=" * (-len(secret) % 8)
key = base64.b32decode(secret.upper() + pad)
counter = int(time.time()) // 30
digest = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
offset = digest[-1] & 0x0F
code = struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF
print("%06d" % (code % 1000000))
'
}
