#!/bin/sh
# packnest **桌面端（GUI）** 安装脚本 —— 与 CLI 分开装，且**必须先装 CLI**。
#
#   f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
#
# 选项：
#   --base URL         任意静态源（指向一个 gui-v<版本> 的目录），优先级最高
#   --version vX.Y.Z   GUI 版本（默认取最新 gui-v* release）
#   --dir DIR          装到哪（默认 ~/Applications，**只写用户目录**，永不 sudo）
#   --repo owner/name  gitee 仓库（默认 null_593_5354/packnest）
#   --skip-verify      跳过签名与 sha256 校验（不推荐；也可设 PK_SKIP_VERIFY=1）
#   --dry-run          只打印将要做什么
#
# 校验强度与 CLI 一致：先验 checksums.txt 的 sshsig（发布密钥），再比 .app.zip 的 sha256。
# 产物是 **ad-hoc 签名**（未公证），首次打开要去「系统设置 → 隐私与安全性」点「仍要打开」——脚本会把这句话打出来。
set -eu
# 脚本所在目录（兼容 `curl | sh`：$0 为 sh 时退化为当前目录）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.

BASE="${PK_GUI_BASE:-}"
VERSION=""
DIR="${HOME:+$HOME/Applications}"
GITEE_REPO="${PK_GITEE_REPO:-null_593_5354/packnest}"
SKIP_VERIFY=0
SKIP_FROM_ENV=0
DRY_RUN=0

# 发布签名公钥（与 pk 内置、install.sh、install.ps1 同源；`make keys` 会核对这几处）
ALLOWED_SIGNERS="release@packnest.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJEVfrMrDRIA2v/PHcPC6gzhU4q0cc+ak8KRr5idL/Xm pk-release-2026 pk-release-2026"
SIGNER="release@packnest.dev"
SSHSIG_NAMESPACE="pk-release"

# 固定系统目录白名单（本脚本唯一口径：sysbin 扫描与缺工具文案展示都从这里派生；
# 仓库里 scripts/lib/sign.sh 的 SYBIN_DIRS 是同口径共享副本，测试会比对两边一致）
SYBIN_DIRS="/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"
# 系统工具只从固定目录取（不经 PATH 查，防同名命令劫持）：白名单是 5 个系统目录
# /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH（全部系统所有、普通用户写不了；
# /sbin 与 /usr/sbin 覆盖 Debian 合并 /usr 与旧布局的 root 工具；Git Bash 下 Windows 系统目录映射为
# /c/Windows/System32/OpenSSH，提供系统自带 ssh-keygen），明确不含 /usr/local/bin、/opt/homebrew/bin
# 这类同用户可写前缀；找不到返回 1。
sysbin() {
  for d in $SYBIN_DIRS; do
    [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
  done
  return 1
}
# sysbin_scan_dirs：白名单的「a、b、c」展示形式（缺 sha256 工具文案用）
sysbin_scan_dirs() {
  _ssd_out=""
  for _ssd_d in $SYBIN_DIRS; do
    if [ -n "$_ssd_out" ]; then _ssd_out="${_ssd_out}、${_ssd_d}"; else _ssd_out="$_ssd_d"; fi
  done
  printf '%s' "$_ssd_out"
}

# 只解析本脚本实际调用的文本工具（固定目录，不经 PATH）；缺任一按校验失败 exit 4（防同名命令劫持改写校验结果）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/sort/tail/tr/cat）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
AWKBIN=$(sysbin awk || true); SEDBIN=$(sysbin sed || true); CUTBIN=$(sysbin cut || true)
SORTBIN=$(sysbin sort || true); TAILBIN=$(sysbin tail || true); TRBIN=$(sysbin tr || true); CATBIN=$(sysbin cat || true)
__bins "$AWKBIN" "$SEDBIN" "$CUTBIN" "$SORTBIN" "$TAILBIN" "$TRBIN" "$CATBIN"
# 下载与平台探测也走固定目录（不经 PATH，防同名命令劫持）：curl/uname/mktemp 缺任一 exit 4。
# curl 与 install.sh / release-* 脚本同口径；测试钩子 PK_CURL_BIN 需同时满足：PK_TEST=1、
# 以路径形式调用（curl|sh 时 $0 不含 / 直接禁用）、脚本同目录存在运行时测试哨兵
# .pk-test-curl-hook 且内容锚匹配且非陈旧（>24h 的 kill -9 残留视为不存在），正常仓库检出不存在。
CURLBIN=$(sysbin curl || true); UNAMBIN=$(sysbin uname || true); MKTEMPBIN=$(sysbin mktemp || true)
FINDBIN=$(sysbin find || true)
_hook_ok=0
case "$0" in
  */*)
    if [ "${PK_TEST:-0}" = "1" ] && [ -n "${PK_CURL_BIN:-}" ] && [ -f "$_sd/.pk-test-curl-hook" ] \
       && [ -n "$FINDBIN" ] && [ -z "$("$FINDBIN" "$_sd/.pk-test-curl-hook" -mtime +0 2>/dev/null)" ]; then
      while IFS= read -r _hl || [ -n "$_hl" ]; do
        [ "$_hl" = "pk-test-curl-hook-v1" ] && { _hook_ok=1; break; }
      done < "$_sd/.pk-test-curl-hook"
    fi
    ;;
esac
if [ "$_hook_ok" = 1 ]; then
  CURLBIN="$PK_CURL_BIN"
  echo "提示：PK_TEST=1，使用测试指定的 curl：${CURLBIN}（仅测试钩子）" >&2
fi
for _p in "$CURLBIN" "$UNAMBIN" "$MKTEMPBIN"; do
  [ -n "$_p" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
done
# PK_SKIP_VERIFY 归一：1/true/yes 开，0/false/no/空 关，其它值 fail-closed（不落进数值比较）
case "$(printf '%s' "${PK_SKIP_VERIFY:-}" | "$TRBIN" '[:upper:]' '[:lower:]')" in
  ''|0|false|no) SKIP_VERIFY=0; SKIP_FROM_ENV=0 ;;
  1|true|yes) SKIP_VERIFY=1; SKIP_FROM_ENV=1 ;;
  *) echo "PK_SKIP_VERIFY 只接受 1/true/yes 或 0/false/no（实得 ${PK_SKIP_VERIFY}），拒绝继续" >&2; exit 2 ;;
esac

valid_ver() { # 与 ps1 / setup-pk 同口径：纯数字三段 X.Y.Z（逐段非空、只含 0-9），拒后缀/元字符
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}

sha256_of() { # 输出 64 位 sha256；工具缺失/执行失败/空输出都返回 1 并说明原因（不再被管道末端 cut 掩盖）
  _out=""
  if c=$(sysbin shasum); then
    _out=$("$c" -a 256 "$1") || { echo "系统 shasum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
  elif c=$(sysbin sha256sum); then
    _out=$("$c" "$1") || { echo "系统 sha256sum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
  else echo "找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）" >&2; return 1
  fi
  _h=$(printf '%s\n' "$_out" | "$CUTBIN" -d' ' -f1)
  [ -n "$_h" ] || { echo "系统 sha256 工具输出为空：$1" >&2; return 1; }
  printf '%s\n' "$_h"
}
SSHBIN=$(sysbin ssh-keygen || true)

# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认行为
BASE_SEEN=0; VERSION_SEEN=0; DIR_SEEN=0; REPO_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的 seen 校验，以同一文案 exit 2
  case "$1" in
    --base|--version|--dir|--repo) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --base) BASE="${2:-}"; BASE_SEEN=1; shift 2 ;;
    --version) VERSION="${2:-}"; VERSION_SEEN=1; shift 2 ;;
    --dir) DIR="${2:-}"; DIR_SEEN=1; shift 2 ;;
    --repo) GITEE_REPO="${2:-}"; REPO_SEEN=1; shift 2 ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      # 只打印文件头注释块（到第一行非 '#' 为止），不写死行号：注释增删不会夹带实现行
      _ln=0
      while IFS= read -r _line || [ -n "$_line" ]; do
        _ln=$((_ln + 1))
        [ "$_ln" -eq 1 ] && continue
        case "$_line" in
          '#'*) printf '%s\n' "$_line" ;;
          *) break ;;
        esac
      done < "$0"
      exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

# 显式空串是非法配置（exit 2），不能静默回落默认；HOME 未设置时 DIR 也无法推导（用 --dir 或 export HOME）
[ "$BASE_SEEN" = 0 ] || [ -n "$BASE" ] || { echo "--base 不能为空（任意静态源）" >&2; exit 2; }
[ "$VERSION_SEEN" = 0 ] || [ -n "$VERSION" ] || { echo "--version 不能为空（需 X.Y.Z）" >&2; exit 2; }
[ "$DIR_SEEN" = 0 ] || [ -n "$DIR" ] || { echo "--dir 不能为空（默认 ~/Applications）" >&2; exit 2; }
[ "$REPO_SEEN" = 0 ] || [ -n "$GITEE_REPO" ] || { echo "--repo 不能为空（owner/name）" >&2; exit 2; }
[ -n "$DIR" ] || { echo "HOME 未设置，无法推导默认安装目录（用 --dir 指定，或 export HOME）" >&2; exit 2; }

# --dir 守卫：后面会 rm -rf "$DIR/packnest.app" —— 空串/根（含相对写法）一律拒绝，
# 避免参数写错时把删除目标指到意外位置。
case "$DIR" in
  ""|"/"|"."|"./"|".."|"../")
    echo "--dir 不能为空/根/当前目录：'${DIR}'" >&2
    exit 2 ;;
esac
# 任何含 '..' 路径段的写法（a/..、/x/..、x/../y）解析后可能落到根或当前目录，一并拒
case "/$DIR/" in
  */../*) echo "--dir 不许含 '..' 路径段：'${DIR}'" >&2; exit 2 ;;
esac

os=$("$UNAMBIN" -s | "$TRBIN" '[:upper:]' '[:lower:]')
case "$os" in
  darwin) ;;
  *) echo "GUI 安装脚本只做 macOS；Windows 用 install-gui.ps1，Linux 用 make gui 或解压 tar.gz" >&2; exit 2 ;;
esac
arch=$("$UNAMBIN" -m)
case "$arch" in
  arm64) ;;
  x86_64) echo "只有 Apple Silicon（arm64）产物；Intel Mac 需自己 make gui-app" >&2; exit 2 ;;
  *) echo "不支持的架构: ${arch}" >&2; exit 2 ;;
esac

# CLI 必须先装：GUI 只是 pk 的可视化壳，没有 pk 它开起来也是空的。
# 先查固定候选目录（install.sh 默认装到 ~/.local/bin，pk 自己的 ~/.packnest/bin），
# 再退回 PATH：刚装完 CLI 还没重开 shell（PATH 未刷新）也能过，同时不把 PATH 劫持当唯一判据。
# 候选与 PATH 命中同一口径：绝对路径且为可执行的普通非空文件（目录/空文件/别名/函数都不算）。
_pk_usable() {
  case "$1" in /*) ;; *) return 1 ;; esac
  [ -f "$1" ] && [ -x "$1" ] && [ -s "$1" ]
}
# 目录是否已在当前 PATH 上：按 ':' 分段整段比较（去尾部 '/'，与 install-gui.ps1 的
# Test-DirOnAnyPath 同口径）。刚装完 CLI 未重开 shell 时候选目录命中但 PATH 尚未刷新，
# 仍需如实输出状态提示，不凭“候选/PATH 查找”分支猜。
_dir_on_path() {
  _dop_dir=${1%/}
  [ -n "$_dop_dir" ] || return 1
  # 关掉 glob 展开：PATH 段里的 `*`/`?`/`[` 若命中文件会被展开成别的路径，
  # 把「不在 PATH 上」误判成命中（set -f 后只按 IFS=: 分段，不做路径名展开）
  _dop_had_f=0
  case "$-" in *f*) _dop_had_f=1 ;; esac
  set -f
  _dop_oldifs=$IFS
  IFS=:
  _dop_ret=1
  for _dop_seg in ${PATH:-}; do
    _dop_seg=${_dop_seg%/}
    if [ -n "$_dop_seg" ] && [ "$_dop_seg" = "$_dop_dir" ]; then
      _dop_ret=0
      break
    fi
  done
  IFS=$_dop_oldifs
  [ "$_dop_had_f" = 1 ] || set +f
  return $_dop_ret
}
_pk_found=0
_pk_bin=""
for _c in "${HOME:-}/.local/bin/pk" "${HOME:-}/.packnest/bin/pk"; do
  [ -n "${HOME:-}" ] && _pk_usable "$_c" && { _pk_found=1; _pk_bin=$_c; break; }
done
if [ "$_pk_found" = 0 ]; then
  # command -v 对 shell 函数/别名会回裸名（无 '/'），对相对 PATH 项会给相对路径：
  # 都不是可执行的绝对路径，一律视为没装（与候选分支同口径）。
  _pk_cmd=$(command -v pk 2>/dev/null || true)
  _pk_usable "$_pk_cmd" && { _pk_found=1; _pk_bin=$_pk_cmd; }
fi
if [ "$_pk_found" = 0 ]; then
  "$CATBIN" >&2 <<'MSG'
先装 CLI，再装桌面端：
  f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
MSG
  exit 3
fi

VER="${VERSION#v}"
if [ -z "$VER" ]; then
  if [ -n "$BASE" ]; then
    # --base 是权威源（与 install.sh 同口径）：先问它要 latest；查不到当场 exit 3，**绝不**回退 gitee 的版本号
    #（否则拼出该源上不存在的目录 → 下载 404）。gitee 的 gui-v* 列表只在没给 --base 时才问。
    # 带 -w 拿状态码、另存 curl 退出码：区分「源上没有 latest（404/410）」「网络拉不到（000）」
    # 「响应截断（200 但 curl rc≠0）」与「内容不是 X.Y.Z」（与 install.sh 同口径）。
    _lrc=0
    _lresp=$("$CURLBIN" -fsSL --max-time 15 -w '\n%{http_code}' "${BASE%/}/latest" 2>/dev/null) || _lrc=$?
    _lcode=${_lresp##*'
'}
    _lraw=${_lresp%'
'*}
    case "$_lcode" in [0-9][0-9][0-9]) ;; *) _lcode=000; _lraw=$_lresp ;; esac
    if [ "$_lrc" != 0 ] && [ "$_lcode" = 200 ]; then
      VER="" # 传输被截断，半截正文即使恰似 X.Y.Z 也不可信任
    else
      VER=$(printf '%s\n' "$_lraw" | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)
      case "$VER" in v*) VER=${VER#v} ;; esac
    fi
    if [ -n "$VER" ] && valid_ver "$VER"; then :
    else
      if [ "$_lrc" != 0 ] && [ "$_lcode" = 200 ]; then
        _lwhy="拉取失败（响应可能不完整，curl rc=${_lrc}）"
      elif [ -n "$VER" ]; then
        _lshow=$(printf '%s' "$VER" | "$TRBIN" -dc 'A-Za-z0-9._-' | "$CUTBIN" -c 1-40 || true)
        _lwhy="内容不是 X.Y.Z 纯数字三段（${_lshow}）"
      else
        case "$_lcode" in
          404|410) _lwhy="该源没有 latest（HTTP ${_lcode}）" ;;
          000) _lwhy="拉取失败（连接失败/无 HTTP 响应）"; [ "$_lrc" = 0 ] || _lwhy="${_lwhy}，curl rc=${_lrc}" ;;
          200) _lwhy="该源返回 HTTP 200 但内容为空" ;;
          *) _lwhy="拉取失败（HTTP ${_lcode}）" ;;
        esac
      fi
      echo "读不到 ${BASE%/}/latest（${_lwhy}，退出码 3）；请用 --version 指定版本（--base 是权威源，不会回退到 gitee）" >&2
      exit 3
    fi
  else
    # 带 -w 拿状态码、另存 curl 退出码：区分「网络/限流拉不到（000）」「HTTP 非 200」「响应被截断」
    # 与「列表里没有 gui-vX.Y.Z」；大致同 install-gui.ps1 的「请求失败/无 tag/空列表」三分，sh 额外细分状态码与截断。
    _grc=0
    _gresp=$("$CURLBIN" -fsSL --max-time 20 -w '\n%{http_code}' "https://gitee.com/api/v5/repos/${GITEE_REPO}/releases?per_page=50&page=1" 2>/dev/null) || _grc=$?
    _gcode=${_gresp##*'
'}
    _graw=${_gresp%'
'*}
    case "$_gcode" in [0-9][0-9][0-9]) ;; *) _gcode=000; _graw=$_gresp ;; esac
    if [ "$_grc" != 0 ] && [ "$_gcode" = 200 ]; then
      # 响应被截断：半截正文里的 tag 不可信，直接按不完整报错（不能落入「列表里没有 gui-v」
      VER=""
    else
      VER=$(printf '%s\n' "$_graw" | "$TRBIN" ',' '\n' | "$SEDBIN" -n 's/.*"tag_name":"gui-v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' | "$SORTBIN" -t. -k1,1n -k2,2n -k3,3n | "$TAILBIN" -1 || true)
    fi
    if [ -z "$VER" ]; then
      _gtrim=$(printf '%s' "$_graw" | "$TRBIN" -d '[:space:]')
      if [ "$_grc" != 0 ] && [ "$_gcode" = 200 ]; then
        _gwhy="gitee API 拉取失败（响应可能不完整，curl rc=${_grc}）"
      elif [ "$_gcode" = 000 ]; then
        _gwhy="gitee API 拉取失败（连接失败/无 HTTP 响应"
        [ "$_grc" = 0 ] || _gwhy="${_gwhy}，curl rc=${_grc}"
        _gwhy="${_gwhy}）"
      elif [ "$_gcode" != 200 ]; then
        _gwhy="gitee API 请求失败（HTTP ${_gcode}）"
      elif [ -z "$_gtrim" ] || [ "$_gtrim" = '[]' ]; then
        _gwhy="gitee release 列表为空"
      elif [ "${_gtrim#\[}" = "$_gtrim" ]; then
        _gwhy="gitee release 接口返回的不是 JSON 数组（HTTP ${_gcode}）"
      else
        _gwhy="gitee release 列表里没有 gui-vX.Y.Z tag（HTTP ${_gcode}）"
      fi
      echo "拿不到 GUI 版本（${_gwhy}，退出码 3）；用 --version 指定，或 --base 指向一个含 latest 的目录" >&2
      exit 3
    fi
  fi
fi
valid_ver "$VER" || { echo "--version 必须是纯数字三段 X.Y.Z：${VER}" >&2; exit 2; }

name="packnest-desktop_${VER}_${os}_${arch}"
file="${name}.app.zip"
if [ -n "$BASE" ]; then
  base="${BASE%/}"
else
  base="https://gitee.com/${GITEE_REPO}/releases/download/gui-v${VER}"
fi
url="${base}/${file}"
sums_url="${base}/checksums.txt"

echo "将安装 packnest 桌面端 ${VER}（${os}-${arch}）"
echo "  来源: $url"
echo "  目录: $DIR"
[ "$DRY_RUN" -eq 1 ] && exit 0

# 验签后的解包/落盘工具也走固定系统目录（不经 PATH，缺任一 exit 4）
UNZIP=$(sysbin unzip || true); MKDIRBIN=$(sysbin mkdir || true)
RMBIN=$(sysbin rm || true); MVBIN=$(sysbin mv || true)
for _p in "$UNZIP" "$MKDIRBIN" "$RMBIN" "$MVBIN"; do
  [ -n "$_p" ] || { echo "固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）（扫描范围：$(sysbin_scan_dirs)，不查 PATH）" >&2; exit 4; }
done
tmp=$("$MKTEMPBIN" -d)
trap '"$RMBIN" -rf "$tmp"' EXIT
# 读取 HTTP 状态码：404/410 是该源没有这个版本/文件（确定性缺失，重试无用），
# 与网络抖动分开报；带 --retry 时 curl 对 404 返回 rc=0 且不写文件，不能只信退出码。
_dl_ok=0; _dlrc=0
_dl_http=$("$CURLBIN" -fsSL --retry 3 --retry-delay 1 --retry-connrefused --max-time 600 \
  -o "$tmp/gui.zip" -w '%{http_code}' "$url" 2>/dev/null) || _dlrc=$?
# 响应截断（HTTP 200 + curl rc≠0）即使已写入非空半截内容也不可信：先判截断，再判非空
if [ "$_dlrc" != 0 ] && [ "$_dl_http" = 200 ]; then
  echo "下载失败（响应可能不完整，curl rc=${_dlrc}）：${url}" >&2
  echo "  · 重试一次；或换网络 / 开代理后再试" >&2
  exit 3
fi
case "$_dl_http" in
  2*|3*) [ -s "$tmp/gui.zip" ] && _dl_ok=1 ;;
esac
if [ "$_dl_ok" = 0 ]; then
  case "$_dl_http" in
    404|410)
      "$CATBIN" >&2 <<MSG
下载失败（HTTP ${_dl_http}）：${url}
  · 该版本/该文件在此源不存在（版本号或平台名不对，重试无用）
  · 用 --version 指定该源上已有的版本，或换源（--base）
MSG
      exit 3 ;;
    ''|000)
      _dl_prefix="连接失败/无 HTTP 响应" ;;
    *)
      _dl_prefix="HTTP ${_dl_http}" ;;
  esac
  "$CATBIN" >&2 <<MSG
下载失败（${_dl_prefix}）：${url}
  · 重试一次（gitee 国内偶发连接重置）
  · 或换自托管源：sh install-gui.sh --base https://你的静态源/packnest/gui-v${VER}
MSG
  exit 3
fi

if [ "$SKIP_VERIFY" -eq 0 ]; then
  # 带 -w 状态码与 curl rc：404/410（该源没有清单）与网络失败、响应截断分开报，不吞 curl 错误。
  _src=0
  _sresp=$("$CURLBIN" -fsSL --retry 2 --retry-connrefused --max-time 60 -w '\n%{http_code}' "$sums_url" 2>/dev/null) || _src=$?
  _scode=${_sresp##*'
'}
  sums=${_sresp%'
'*}
  case "$_scode" in [0-9][0-9][0-9]) ;; *) _scode=000; sums=$_sresp ;; esac
  # 不能补换行：-w 追加的最后一行的换行已被参数展开剥掉，sums/sig 保留原始响应字节
  if [ "$_src" != 0 ] && [ "$_scode" = 200 ]; then
    echo "拿不到校验清单 ${sums_url}（响应可能不完整，curl rc=${_src}）；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  if [ -z "$sums" ]; then
    case "$_scode" in
      404|410) _swhy="该源没有这个文件（HTTP ${_scode}）" ;;
      000) _swhy="网络不通/无 HTTP 响应"; [ "$_src" = 0 ] || _swhy="${_swhy}，curl rc=${_src}" ;;
      200) _swhy="该源返回 HTTP 200 但内容为空" ;;
      *) _swhy="HTTP ${_scode}"; [ "$_src" = 0 ] || _swhy="${_swhy}，curl rc=${_src}" ;;
    esac
    echo "拿不到校验清单 ${sums_url}（${_swhy}）；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  # ① 先验清单的 sshsig：镜像站换不了清单，也就换不掉产物。
  # 默认 fail-closed：缺 .sig 或前提（ssh-keygen / 内置公钥）不满足就拒绝安装。
  _sigrc=0
  _sigresp=$("$CURLBIN" -fsSL --retry 2 --retry-connrefused --max-time 60 -w '\n%{http_code}' "${sums_url}.sig" 2>/dev/null) || _sigrc=$?
  _sigcode=${_sigresp##*'
'}
  sig=${_sigresp%'
'*}
  case "$_sigcode" in [0-9][0-9][0-9]) ;; *) _sigcode=000; sig=$_sigresp ;; esac
  if [ "$_sigrc" != 0 ] && [ "$_sigcode" = 200 ]; then
    echo "缺少发布签名 ${sums_url}.sig：拉取失败（响应可能不完整，curl rc=${_sigrc}），默认 fail-closed 拒绝安装" >&2
    echo "  确认来源可信后可显式加 --skip-verify 或设 PK_SKIP_VERIFY=1（跳过签名与 sha256 校验，不再校验任何完整性）" >&2
    exit 4
  fi
  if [ -z "$sig" ]; then
    case "$_sigcode" in
      404|410) _sigwhy="该源没有签名文件（HTTP ${_sigcode}）" ;;
      000) _sigwhy="拉取失败（连接失败/无 HTTP 响应）"; [ "$_sigrc" = 0 ] || _sigwhy="${_sigwhy}，curl rc=${_sigrc}" ;;
      200) _sigwhy="该源返回 HTTP 200 但内容为空" ;;
      *) _sigwhy="拉取失败（HTTP ${_sigcode}）"; [ "$_sigrc" = 0 ] || _sigwhy="${_sigwhy}，curl rc=${_sigrc}" ;;
    esac
    echo "缺少发布签名 ${sums_url}.sig：默认 fail-closed 拒绝安装（${_sigwhy}；该版本未签名，或 .sig 下载失败）" >&2
    echo "  确认来源可信后可显式加 --skip-verify 或设 PK_SKIP_VERIFY=1（跳过签名与 sha256 校验，不再校验任何完整性）" >&2
    exit 4
  fi
  if [ -z "$ALLOWED_SIGNERS" ] || [ -z "$SSHBIN" ]; then
    [ -n "$ALLOWED_SIGNERS" ] || echo "  原因：脚本未内置发布公钥（ALLOWED_SIGNERS 为空）" >&2
    [ -n "$SSHBIN" ] || echo "  原因：固定系统位置找不到 ssh-keygen（/usr/bin/ssh-keygen 等；扫描范围：$(sysbin_scan_dirs)；装 OpenSSH 客户端）" >&2
    echo "有发布签名 ${sums_url}.sig 但无法验签：默认 fail-closed 拒绝安装；确认来源可信后可显式加 --skip-verify" >&2
    exit 4
  fi
  printf '%s' "$sig" > "$tmp/checksums.txt.sig"
  printf '%s\n' "$ALLOWED_SIGNERS" > "$tmp/allowed_signers"
  printf '%s' "$sums" > "$tmp/checksums.txt"
  if ! "$SSHBIN" -Y verify -f "$tmp/allowed_signers" -I "$SIGNER" \
       -n "$SSHSIG_NAMESPACE" -s "$tmp/checksums.txt.sig" < "$tmp/checksums.txt" >/dev/null 2>&1; then
    echo "签名校验失败：${sums_url}.sig 与内置公钥不匹配（清单或产物可能被篡改）" >&2
    exit 4
  fi
  echo "  校验：sshsig OK（发布签名）"
  # ② 再比产物 sha256（sha256sum -b 的二进制模式会在文件名前加 `*`，剥掉再比）
  want=$(printf '%s\n' "$sums" | "$AWKBIN" -v f="$file" '{ n=$2; sub(/^\*/, "", n); if (n==f) { print $1; exit } }')
  # sha256_of 缺工具时已向 stderr 说明原因：直接退出 4，不把「工具缺失」误报成「清单缺条目」
  got=$(sha256_of "$tmp/gui.zip") || exit 4
  [ -n "$got" ] || { echo "拿不到 ${file} 的 sha256（哈希工具执行失败）" >&2; exit 4; }
  if [ -z "$want" ]; then
    echo "清单 ${sums_url} 里找不到 ${file} 的 sha256；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  [ "$want" = "$got" ] || {
    echo "sha256 校验失败：期望 ${want}，实际 ${got}（产物可能被篡改或损坏）" >&2
    exit 4
  }
  echo "  校验：sha256 OK（checksums.txt）"
else
  if [ "$SKIP_FROM_ENV" = 1 ]; then
    echo "警告：完整性校验已被环境变量 PK_SKIP_VERIFY 关闭（跳过签名与 sha256 校验，不再校验任何完整性）" >&2
  else
    echo "警告：已跳过签名与 sha256 校验（--skip-verify），不再校验任何完整性" >&2
  fi
fi

# 解压到临时目录再整体搬过去：避免覆盖到一半留下半个 .app
( cd "$tmp" && "$MKDIRBIN" -p unz && "$UNZIP" -q -o gui.zip -d unz )
app="$tmp/unz/packnest.app"
[ -d "$app" ] || { echo "压缩包里没有 packnest.app（产物格式不对？）" >&2; exit 4; }
"$MKDIRBIN" -p "$DIR"
"$RMBIN" -rf "$DIR/packnest.app"
"$MVBIN" "$app" "$DIR/packnest.app"

echo "装好了：$DIR/packnest.app"
echo "首次打开：系统设置 → 隐私与安全性 → 找到 packnest → 点「仍要打开」（ad-hoc 签名，未公证）"
echo "也可以：open \"$DIR/packnest.app\""
# PATH 状态提示（与 install-gui.ps1 的 \$pkHint 同口径）：候选目录命中但不在 PATH 时要明说，
# 否则用户重开终端仍敲不到 pk 却以为已就绪
_pkdir=${_pk_bin%/*}
if _dir_on_path "$_pkdir"; then
  _pkhint="已在 PATH 上"
else
  _pkhint="尚不在 PATH 上（要直接敲 pk，把 ${_pkdir} 加入 PATH 后新开终端）"
fi
echo "pk CLI：${_pk_bin}（${_pkhint}）"
