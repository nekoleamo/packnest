#!/bin/sh
# packnest 安装脚本（不访问 GitHub）
#
#   f=$(mktemp) && curl -fsSL https://gitee.com/${GITEE_REPO}/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
#
# 选项：
#   --base URL            任意静态源基地址（自己托管的 OSS/CDN/内网），优先级最高
#                         例：--base https://static.example.com/packnest
#   --from gitee|base     分发通道（默认：给了 --base 就 base，否则 gitee）
#   --mirror cn|default   保留兼容；两种取值现在都走 gitee（npm 渠道已于 2026-11-11 停用）
#   --repo owner/name     gitee 仓库（默认 null_593_5354/packnest）
#   --version vX.Y.Z      指定版本（默认最新）
#   --dir DIR             安装目录（默认 ~/.local/bin，无需 sudo）
#   --skip-verify         跳过签名与 sha256 校验（不推荐；缺 .sig/缺 ssh-keygen 默认拒绝，确认来源可信才用；也可设 PK_SKIP_VERIFY=1）
#   --dry-run             只打印将要做什么
#
# 只要能 GET 到 <base>/v<版本>/packnest_<版本>_<os>_<arch>.tar.gz + checksums.txt，就能装。
# npm 平台包这条通道已经停用（见 docs/publishing.md）：npm 的 stage/approve 要 2FA，
# 而且云端 CI 与本机构建出的归档字节不同，容易出现两套 sha256。
set -eu
# 脚本所在目录（兼容 `curl | sh`：$0 为 sh 时退化为当前目录）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.

MIRROR="default"
BASE="${PK_INSTALL_BASE:-}"
FROM=""
GITEE_REPO="${PK_GITEE_REPO:-null_593_5354/packnest}"
VERSION=""
DIR="${HOME:+$HOME/.local/bin}"
DRY_RUN=0
SKIP_VERIFY=0
SKIP_FROM_ENV=0

# 发布签名公钥（allowed_signers 格式，与 pk 二进制内置的那份同源）。
# 发版前由 scripts/sign-release.sh 派生的一行填在这里；为空则无法验签、默认拒绝安装（fail-closed）。
ALLOWED_SIGNERS="release@packnest.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJEVfrMrDRIA2v/PHcPC6gzhU4q0cc+ak8KRr5idL/Xm pk-release-2026 pk-release-2026"
SIGNER="release@packnest.dev"
SSHSIG_NAMESPACE="pk-release"

# 固定系统目录白名单（本脚本唯一口径：sysbin 扫描与缺工具文案的扫描范围展示都从这里派生；
# 仓库里 scripts/lib/sign.sh 与 scripts/lib/secrets.sh 的同口径副本由测试比对一致）
SYBIN_DIRS="/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"
# 系统工具只从固定目录取（不经 PATH 查，防同名命令劫持）：白名单是 5 个系统目录
# /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH（全部系统所有、普通用户写不了；
# /sbin 与 /usr/sbin 覆盖 Debian 合并 /usr 与旧布局的 root 工具；Git Bash 下 Windows 系统目录映射为
# /c/Windows/System32/OpenSSH，提供系统自带 ssh-keygen），明确不含 /usr/local/bin、/opt/homebrew/bin
# 这类同用户可写前缀；找不到返回 1。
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
# sysbin_scan_dirs：白名单的「a、b、c」展示形式（缺工具文案用）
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

# 只解析本脚本实际调用的文本工具（固定目录，不经 PATH）；缺任一按校验失败 exit 4（防同名命令劫持改写校验结果）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/head/tr/cat）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
AWKBIN=$(sysbin awk || true); SEDBIN=$(sysbin sed || true); CUTBIN=$(sysbin cut || true)
HEADBIN=$(sysbin head || true); TRBIN=$(sysbin tr || true); CATBIN=$(sysbin cat || true)
__bins "$AWKBIN" "$SEDBIN" "$CUTBIN" "$HEADBIN" "$TRBIN" "$CATBIN"
# 下载与平台探测也走固定目录（不经 PATH，防同名命令劫持）：curl/uname/mktemp 缺任一 exit 4。
# curl 与 release-* 脚本同口径；测试钩子 PK_CURL_BIN 需同时满足：PK_TEST=1、
# 以路径形式调用（curl|sh 时 $0 不含 / 直接禁用）、脚本同目录存在运行时测试哨兵
# .pk-test-curl-hook 且内容锚匹配且非陈旧（>24h 的 kill -9 残留视为不存在），正常仓库检出不存在。
CURLBIN=$(sysbin curl || true); FINDBIN=$(sysbin find || true)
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
UNAMBIN=$(sysbin uname || true); MKTEMPBIN=$(sysbin mktemp || true)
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
MIRROR_SEEN=0; BASE_SEEN=0; FROM_SEEN=0; REPO_SEEN=0; VERSION_SEEN=0; DIR_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的 seen 校验，以同一文案 exit 2
  case "$1" in
    --mirror|--base|--from|--repo|--version|--dir) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --mirror) MIRROR="${2:-}"; MIRROR_SEEN=1; shift 2 ;;
    --base) BASE="${2:-}"; BASE_SEEN=1; shift 2 ;;
    --from) FROM="${2:-}"; FROM_SEEN=1; shift 2 ;;
    --repo) GITEE_REPO="${2:-}"; REPO_SEEN=1; shift 2 ;;
    --version) VERSION="${2:-}"; VERSION_SEEN=1; shift 2 ;;
    --dir) DIR="${2:-}"; DIR_SEEN=1; shift 2 ;;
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
[ "$MIRROR_SEEN" = 0 ] || [ -n "$MIRROR" ] || { echo "--mirror 不能为空（cn|default）" >&2; exit 2; }
[ "$BASE_SEEN" = 0 ] || [ -n "$BASE" ] || { echo "--base 不能为空（任意静态源基地址）" >&2; exit 2; }
[ "$FROM_SEEN" = 0 ] || [ -n "$FROM" ] || { echo "--from 不能为空（gitee|base）" >&2; exit 2; }
[ "$REPO_SEEN" = 0 ] || [ -n "$GITEE_REPO" ] || { echo "--repo 不能为空（owner/name）" >&2; exit 2; }
[ "$VERSION_SEEN" = 0 ] || [ -n "$VERSION" ] || { echo "--version 不能为空（需 X.Y.Z）" >&2; exit 2; }
[ "$DIR_SEEN" = 0 ] || [ -n "$DIR" ] || { echo "--dir 不能为空（默认 ~/.local/bin）" >&2; exit 2; }
[ -n "$DIR" ] || { echo "HOME 未设置，无法推导默认安装目录（用 --dir 指定，或 export HOME）" >&2; exit 2; }

# --version / --dir 进 URL 与 install.json 之前先收紧：版本只允许 X.Y.Z；
# DIR 拒绝引号/反斜杠/反引号/$/换行（否则写出的 install.json 可被注入破坏）。
if [ -n "$VERSION" ]; then
  case "$VERSION" in v*) VERSION=${VERSION#v} ;; esac
  valid_ver "$VERSION" || { echo "--version 必须是纯数字三段 X.Y.Z：${VERSION}" >&2; exit 2; }
fi
case "$DIR" in
  *'"'*|*'\'*|*'`'*|*'$'*|*[[:cntrl:]]*) echo "--dir 不能含双引号/反斜杠/反引号/\$/换行等控制字符（会破坏 install.json）: ${DIR}" >&2; exit 2 ;;
esac

case "$MIRROR" in
  cn|default) ;;
  *) echo "未知 --mirror 值: ${MIRROR}（支持 cn|default）" >&2; exit 2 ;;
esac
case "$FROM" in
  ""|gitee|base) ;;
  npm)
    echo "npm 通道已于 2026-11-11 停用（npm 的 stage/approve 需要 2FA，且跨机器构建的归档字节不同）。" >&2
    echo "改用默认通道（gitee）或自托管：--base https://你的静态源/packnest" >&2
    exit 2 ;;
  *) echo "未知 --from 值: ${FROM}（支持 gitee|base）" >&2; exit 2 ;;
esac
[ "$MIRROR" = "cn" ] && echo "提示：--mirror cn 现在也走 gitee（npm 镜像通道已停用）" >&2

os=$("$UNAMBIN" -s | "$TRBIN" '[:upper:]' '[:lower:]')
case "$os" in
  darwin|linux) ;;
  *) echo "不支持的 OS: ${os}（Windows 请用 install.ps1）" >&2; exit 2 ;;
esac
arch=$("$UNAMBIN" -m)
case "$arch" in
  arm64|aarch64) arch=arm64 ;;
  x86_64|amd64) arch=amd64 ;;
  *) echo "不支持的架构: $arch" >&2; exit 2 ;;
esac

# 通道决定：显式 --from > 给了 --base 就 base > 默认 gitee
if [ -z "$FROM" ]; then
  if [ -n "$BASE" ]; then FROM=base; else FROM=gitee; fi
fi

if [ -z "$VERSION" ] && [ -n "$BASE" ]; then
  # 带 -w 拿状态码、另存 curl 退出码：区分「源上没有 latest（404/410）」「网络拉不到（000）」
  # 「响应截断（200 但 curl rc≠0）」与「内容不是 X.Y.Z」，不再把几种都说成「缺失或不是 X.Y.Z」。
  _lrc=0
  _lresp=$("$CURLBIN" -fsSL --max-time 15 -w '\n%{http_code}' "$BASE/latest" 2>/dev/null) || _lrc=$?
  _lcode=${_lresp##*'
'}
  _lraw=${_lresp%'
'*}
  case "$_lcode" in [0-9][0-9][0-9]) ;; *) _lcode=000; _lraw=$_lresp ;; esac
  if [ "$_lrc" != 0 ] && [ "$_lcode" = 200 ]; then
    VERSION="" # 传输被截断，半截正文即使恰似 X.Y.Z 也不可信任
  else
    VERSION=$(printf '%s\n' "$_lraw" | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)
    case "$VERSION" in v*) VERSION=${VERSION#v} ;; esac
  fi
  # --base 是权威源：查不到就当场失败，**绝不**回退到 gitee 的最新版本号
  # （那会拼出该源上不存在的目录 → 下载 404，极难看出原因）。
  if [ -n "$VERSION" ] && valid_ver "$VERSION"; then :
  else
    if [ "$_lrc" != 0 ] && [ "$_lcode" = 200 ]; then
      _lwhy="拉取失败（响应可能不完整，curl rc=${_lrc}）"
    elif [ -n "$VERSION" ]; then
      _lshow=$(printf '%s' "$VERSION" | "$TRBIN" -dc 'A-Za-z0-9._-' | "$HEADBIN" -c 40 || true)
      _lwhy="内容不是 X.Y.Z 纯数字三段（${_lshow}）"
    else
      case "$_lcode" in
        404|410) _lwhy="该源没有 latest（HTTP ${_lcode}）" ;;
        000) _lwhy="拉取失败（连接失败/无 HTTP 响应）"; [ "$_lrc" = 0 ] || _lwhy="${_lwhy}，curl rc=${_lrc}" ;;
        200) _lwhy="该源返回 HTTP 200 但内容为空" ;;
        *) _lwhy="拉取失败（HTTP ${_lcode}）" ;;
      esac
    fi
    echo "读不到 ${BASE}/latest（${_lwhy}，退出码 3）；请用 --version 指定版本（--base 是权威源，不会回退到 gitee）" >&2
    exit 3
  fi
fi

if [ -z "$VERSION" ]; then
  # 版本号跟着下载渠道走：gitee release API → 仓库里的单一真源 scripts/latest。
  # 带 -w 状态码与 curl rc：200 但 rc≠0 表示响应被截断，半截 tag 不可信，直接 exit 3。
  _rc=0
  _respf=$("$CURLBIN" -fsSL --max-time 15 -w '\n%{http_code}' "https://gitee.com/api/v5/repos/${GITEE_REPO}/releases/latest" 2>/dev/null) || _rc=$?
  _code=${_respf##*'
'}
  _resp=${_respf%'
'*}
  case "$_code" in [0-9][0-9][0-9]) ;; *) _code=000; _resp="" ;; esac
  if [ "$_rc" != 0 ] && [ "$_code" = 200 ]; then
    echo "gitee releases/latest 拉取失败（响应可能不完整，curl rc=${_rc}，退出码 3）；请用 --version 指定" >&2
    exit 3
  fi
  [ "$_code" = 200 ] || _resp=""
  _raw=""
  [ -z "$_resp" ] || _raw=$(printf '%s\n' "$_resp" | "$SEDBIN" -n 's/.*"tag_name":"\([^"]*\)".*/\1/p' | "$HEADBIN" -1 || true)
  # 远端 tag 参与版本判定：不再删改原值（内部空白/控制字符原样交给格式闸拒绝），
  # 另存 _raw_show 仅用于报错回显（只留 [A-Za-z0-9._-] 并截 40 字节，挡控制字符/换行）。
  _raw_show=""
  [ -z "$_raw" ] || _raw_show=$(printf '%s' "$_raw" | "$TRBIN" -dc 'A-Za-z0-9._-' | "$HEADBIN" -c 40 || true)
  _why=""
  VERSION=""
  if [ -z "$_resp" ]; then
    case "$_code" in
      200) _why="gitee releases/latest 返回 HTTP 200 但内容为空" ;;
      000) _why="gitee releases/latest 请求失败（网络/限流）" ;;
      *) _why="gitee releases/latest 请求失败（HTTP ${_code}）" ;;
    esac
  elif [ -z "$_raw" ]; then
    _why="gitee releases/latest 响应里没有 tag_name"
  else
    # releases/latest 会指到 GUI 的独立 tag（gui-vX.Y.Z）：那不是 CLI 的产物，直接不认
    # （2026-11-13 实测踩到：发完 gui-v0.10.4 后一行安装拼出了 vgui-v0.10.4 的 URL，404）。
    # tag 必须形如 vX.Y.Z，与下载 URL 的 v 前缀约定一致。
    case "$_raw" in
      v[0-9]*) VERSION=${_raw#v} ;;
      *) _why="gitee release tag 不是 vX.Y.Z（实得 ${_raw_show}）" ;;
    esac
    if [ -z "$_why" ] && ! valid_ver "$VERSION"; then
      VERSION=""
      _why="gitee release tag 不是合法 vX.Y.Z（实得 ${_raw_show}）"
    fi
  fi
  if [ -z "$VERSION" ]; then
    # gitee API 匿名偶发 401 / 限流：退回仓库里的单一真源文件（发布时由 make release 更新）
    # 同样读状态码与 curl rc：404/410/网络失败/200 截断/非 200 分开报，不把半截正文当版本。
    _ltrc=0
    _ltresp=$("$CURLBIN" -fsSL --max-time 15 -w '\n%{http_code}' "https://gitee.com/${GITEE_REPO}/raw/main/scripts/latest" 2>/dev/null) || _ltrc=$?
    _ltcode=${_ltresp##*'
'}
    _ltraw=${_ltresp%'
'*}
    case "$_ltcode" in [0-9][0-9][0-9]) ;; *) _ltcode=000; _ltraw=$_ltresp ;; esac
    VERSION=""
    _latest_err=""
    if [ "$_ltrc" != 0 ] && [ "$_ltcode" = 200 ]; then
      _latest_err="scripts/latest 拉取失败（响应可能不完整，curl rc=${_ltrc}）"
    elif [ "$_ltcode" = 404 ] || [ "$_ltcode" = 410 ]; then
      _latest_err="scripts/latest 不存在（HTTP ${_ltcode}）"
    elif [ "$_ltcode" = 000 ]; then
      _latest_err="scripts/latest 拉取失败（连接失败/无 HTTP 响应）"
      [ "$_ltrc" = 0 ] || _latest_err="${_latest_err}，curl rc=${_ltrc}"
    elif [ "$_ltcode" != 200 ]; then
      _latest_err="scripts/latest 拉取失败（HTTP ${_ltcode}）"
    else
      VERSION=$(printf '%s\n' "$_ltraw" | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)
      if [ -n "$VERSION" ]; then
        # 回退源同样是远端数据：报错要回显它，先过一遍字符白名单（合法 X.Y.Z 不变）
        _preview=$(printf '%s' "$VERSION" | "$TRBIN" -dc 'A-Za-z0-9._-' | "$HEADBIN" -c 40 || true)
        case "$VERSION" in v*) VERSION=${VERSION#v} ;; esac
        valid_ver "$VERSION" || { _latest_err="scripts/latest 内容不是 X.Y.Z（${_preview}）"; VERSION=""; }
      else
        _latest_err="scripts/latest 为空（HTTP ${_ltcode}）"
      fi
    fi
    [ -n "$VERSION" ] || { echo "拿不到最新版本（${_why}；${_latest_err}）；请用 --version 指定，或 --base 指向自托管源" >&2; exit 3; }
    echo "警告：${_why}，回退 scripts/latest=${VERSION}" >&2
  fi
fi

name="packnest_${VERSION}_${os}_${arch}"
if [ -n "$BASE" ]; then
  url="${BASE%/}/v${VERSION}/${name}.tar.gz"
  sums_url="${BASE%/}/v${VERSION}/checksums.txt"
else
  url="https://gitee.com/${GITEE_REPO}/releases/download/v${VERSION}/${name}.tar.gz"
  sums_url="https://gitee.com/${GITEE_REPO}/releases/download/v${VERSION}/checksums.txt"
fi

echo "将要安装 packnest ${VERSION}（${os}-${arch}）"
echo "  来源: $url"
echo "  目录: $DIR"
[ "$DRY_RUN" -eq 1 ] && exit 0

# 验签后的解包/落盘工具也走固定系统目录（不经 PATH，缺任一 exit 4）
TARBIN=$(sysbin tar || true); MKDIRBIN=$(sysbin mkdir || true)
INSTALLBIN=$(sysbin install || true); LNBIN=$(sysbin ln || true); RMBIN=$(sysbin rm || true)
for _p in "$TARBIN" "$MKDIRBIN" "$INSTALLBIN" "$LNBIN" "$RMBIN"; do
  [ -n "$_p" ] || { echo "固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）（扫描范围：$(sysbin_scan_dirs)，不查 PATH）" >&2; exit 4; }
done
tmp=$("$MKTEMPBIN" -d)
trap '"$RMBIN" -rf "$tmp"' EXIT
# 读取 HTTP 状态码：404/410 是该源没有这个版本/文件（确定性缺失，重试无用），
# 与网络抖动分开报，别让用户误以为是网络问题。
# 注意 curl 的行为坑：带 `--retry` 时 `-f` 对 404 **不再**非零退出（实测 curl 8.14：
# 带 --retry 时 404 返回 rc=0 且不写文件），所以不能只信退出码，必须自己判状态码。
_dl_ok=0; _dlrc=0
_dl_http=$("$CURLBIN" -fsSL --retry 3 --retry-delay 1 --retry-connrefused --max-time 300 \
  -o "$tmp/pk.tar.gz" -w '%{http_code}' "$url" 2>/dev/null) || _dlrc=$?
# 响应截断（HTTP 200 + curl rc≠0）即使已写入非空半截内容也不可信：先判截断，再判非空
if [ "$_dlrc" != 0 ] && [ "$_dl_http" = 200 ]; then
  echo "下载失败（响应可能不完整，curl rc=${_dlrc}）：${url}" >&2
  echo "  · 重试一次；或换网络 / 开代理后再试" >&2
  exit 3
fi
case "$_dl_http" in
  2*|3*) [ -s "$tmp/pk.tar.gz" ] && _dl_ok=1 ;;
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
  · 换网络 / 开代理后再试
  · 或改用自托管源：sh install.sh --base https://你的静态源/packnest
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
  if [ "$_src" != 0 ] && [ "$_scode" = 200 ]; then
    echo "拿不到校验清单 ${sums_url}（响应可能不完整，curl rc=${_src}）；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  if [ -z "$sums" ]; then
    # 清单都拉不到就别往下走：否则会被误报成"签名不匹配"
    case "$_scode" in
      404|410) _swhy="该源没有这个文件（HTTP ${_scode}）" ;;
      000) _swhy="网络不通/无 HTTP 响应"; [ "$_src" = 0 ] || _swhy="${_swhy}，curl rc=${_src}" ;;
      200) _swhy="该源返回 HTTP 200 但内容为空" ;;
      *) _swhy="HTTP ${_scode}"; [ "$_src" = 0 ] || _swhy="${_swhy}，curl rc=${_src}" ;;
    esac
    echo "拿不到校验清单 ${sums_url}（${_swhy}）；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  # ① 签名：先验 checksums.txt 的 sshsig，再比产物 sha256 —— 镜像站改不了这里。
  # 默认 fail-closed：缺 .sig 或前提（ssh-keygen / 内置公钥）不满足就拒绝安装，
  # 只有显式 --skip-verify 或 PK_SKIP_VERIFY=1 才跳过签名与 sha256 校验（不再校验任何完整性）。
  sig_url="${sums_url}.sig"
  _sigrc=0
  _sigresp=$("$CURLBIN" -fsSL --retry 2 --retry-connrefused --max-time 60 -w '\n%{http_code}' "$sig_url" 2>/dev/null) || _sigrc=$?
  _sigcode=${_sigresp##*'
'}
  sig=${_sigresp%'
'*}
  case "$_sigcode" in [0-9][0-9][0-9]) ;; *) _sigcode=000; sig=$_sigresp ;; esac
  if [ "$_sigrc" != 0 ] && [ "$_sigcode" = 200 ]; then
    echo "缺少发布签名 ${sig_url}：拉取失败（响应可能不完整，curl rc=${_sigrc}），默认 fail-closed 拒绝安装" >&2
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
    echo "缺少发布签名 ${sig_url}：默认 fail-closed 拒绝安装（${_sigwhy}；该版本未签名，或 .sig 下载失败）" >&2
    echo "  确认来源可信后可显式加 --skip-verify 或设 PK_SKIP_VERIFY=1（跳过签名与 sha256 校验，不再校验任何完整性）" >&2
    exit 4
  fi
  if [ -z "$ALLOWED_SIGNERS" ] || [ -z "$SSHBIN" ]; then
    [ -n "$ALLOWED_SIGNERS" ] || echo "  原因：脚本未内置发布公钥（ALLOWED_SIGNERS 为空）" >&2
    [ -n "$SSHBIN" ] || echo "  原因：固定系统位置找不到 ssh-keygen（/usr/bin/ssh-keygen 等；扫描范围：$(sysbin_scan_dirs)；装 OpenSSH 客户端）" >&2
    echo "有发布签名 ${sig_url} 但无法验签：默认 fail-closed 拒绝安装；确认来源可信后可显式加 --skip-verify" >&2
    exit 4
  fi
  printf '%s' "$sig" > "$tmp/checksums.txt.sig"
  printf '%s\n' "$ALLOWED_SIGNERS" > "$tmp/allowed_signers"
  printf '%s' "$sums" > "$tmp/checksums.txt"
  if ! "$SSHBIN" -Y verify -f "$tmp/allowed_signers" -I "$SIGNER" \
       -n "$SSHSIG_NAMESPACE" -s "$tmp/checksums.txt.sig" < "$tmp/checksums.txt" >/dev/null 2>&1; then
    echo "签名校验失败：$sig_url 与内置公钥不匹配（产物或清单可能被篡改）。" >&2
    echo "确认来源可信后可加 --skip-verify，但请先核对官方公布的密钥指纹。" >&2
    exit 4
  fi
  echo "  校验：sshsig OK（发布签名）"

  # sha256sum 的二进制模式会在文件名前加 `*`：两种都认（Git Bash / 某些镜像的命令输出）
  want=$(printf '%s\n' "$sums" | "$AWKBIN" -v f="${name}.tar.gz" '{ n=$2; sub(/^\*/, "", n); if (n==f) { print $1; exit } }')
  # sha256_of 缺工具时已向 stderr 说明原因：直接退出 4，不把「工具缺失」误报成「清单缺条目」
  got=$(sha256_of "$tmp/pk.tar.gz") || exit 4
  [ -n "$got" ] || { echo "拿不到 ${name}.tar.gz 的 sha256（哈希工具执行失败）" >&2; exit 4; }
  if [ -z "$want" ]; then
    echo "清单 ${sums_url} 里找不到 ${name}.tar.gz 的 sha256；确认来源可信后可加 --skip-verify" >&2
    exit 4
  fi
  [ "$want" = "$got" ] || {
    echo "sha256 校验失败：期望 ${want}，实际 ${got}（产物可能被篡改或损坏）" >&2; exit 4; }
  echo "  校验：sha256 OK（checksums.txt）"
else
  if [ "$SKIP_FROM_ENV" = 1 ]; then
    echo "警告：完整性校验已被环境变量 PK_SKIP_VERIFY 关闭（跳过签名与 sha256 校验，不再校验任何完整性）" >&2
  else
    echo "警告：已跳过签名与 sha256 校验（--skip-verify），不再校验任何完整性" >&2
  fi
fi
"$TARBIN" -xzf "$tmp/pk.tar.gz" -C "$tmp"
"$MKDIRBIN" -p "$DIR"
"$INSTALLBIN" -m 0755 "$tmp/packnest" "$DIR/packnest"
"$LNBIN" -sf "$DIR/packnest" "$DIR/pk"
# v1.10.0 起归档同时带 pk-mcp（MCP server）；老版本归档没有它，保持向后兼容
[ ! -f "$tmp/pk-mcp" ] || "$INSTALLBIN" -m 0755 "$tmp/pk-mcp" "$DIR/pk-mcp"

# 记一笔"自己是怎么装的"，`pk uninstall --all` 才能精确告诉你/替你删掉哪个文件
# HOME 未设置时（已通过 --dir 指定安装目录）数据根无默认值，跳过记账而不是拼出 "/.packnest"——
# 但必须显式告警：否则用户不知道 pk uninstall --all 查不到这笔安装
ROOT="${PK_ROOT:-${HOME:+$HOME/.packnest}}"
if [ -n "$ROOT" ]; then
  # 用 printf 拼装 JSON（不做 shell 展开，不再用无引号 heredoc）：DIR/版本里的反引号/$() 不会被求值
  _ij=$(printf '{"schema":1,"channel":"script","platform":"%s","version":"%s","dir":"%s"}' "$os" "$VERSION" "$DIR")
  if ! "$MKDIRBIN" -p "$ROOT/state" 2>/dev/null; then
    echo "警告：install.json 记账失败（建不了 $ROOT/state 目录），pk uninstall --all 查不到这次安装" >&2
  elif ! printf '%s\n' "$_ij" | "$CATBIN" > "$ROOT/state/install.json" 2>/dev/null; then
    echo "警告：install.json 记账失败（写不了 $ROOT/state/install.json），pk uninstall --all 查不到这次安装" >&2
  fi
else
  echo "警告：HOME 与 PK_ROOT 都未设置，跳过 install.json 记账（pk uninstall --all 查不到这次安装；要记账请设 PK_ROOT）" >&2
fi

echo "装好了：$DIR/pk（$("$DIR/pk" --version)）"
case ":$PATH:" in
  *":$DIR:"*) ;;
  *) echo "把 $DIR 加进 PATH：export PATH=\"$DIR:\$PATH\"" ;;
esac
echo "下一步：pk install node@22（或 eval \"\$(pk env --shell bash)\" 接入镜像档）"
