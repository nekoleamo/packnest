#!/bin/sh
# 把 packaging/setup-pk 发布成一个独立仓库（幂等；重复跑只更新文件）。
#
#   sh packaging/setup-pk/publish.sh --dry-run          # 只打印要做什么
#   sh packaging/setup-pk/publish.sh                    # 默认取最近 vX.Y.Z tag + 该 tag 上 install.sh 的 sha256
#   sh packaging/setup-pk/publish.sh --version 1.10.0 --sha256 <值>
#
# 做四件事：
#   1. 取/建 public 仓库（默认 nekoleamo/setup-pk）
#   2. 只推四件：action.yml、README.md、.github/workflows/self-test.yml、examples/ci.yml
#   3. 设两个仓库变量（self-test 用）：PK_VERSION、PK_INSTALLER_SHA256
#   4. 打 `v1` 标签（外部仓库才能 `uses: owner/setup-pk@v1`）
#
# 前置：gh 已登录（`gh auth login`，需要 repo + workflow 权限）。
#       gh 必须能从固定口径解析（PK_GH_BIN 显式指定，或位于 /usr/local/bin、/opt/homebrew/bin、
#       scripts/lib/sign.sh 的 sysbin 五目录白名单；不查 PATH —— /usr/bin/gh 在 macOS 受 SIP 保护不存在，
#       brew 装在其它前缀时设 PK_GH_BIN 指过去或把 gh 链到 /usr/local/bin）。
set -eu
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
# 先存绝对路径再 cd：--help 读自身时 $0 是相对路径，cd 之后就打不开了
_self="$(cd "$_sd" && pwd)/${0##*/}"
cd "$_sd/../.."
SRC="packaging/setup-pk"

# 固定系统目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，不经 PATH，防同名命令劫持）
. scripts/lib/sign.sh
MKTEMPBIN=$(sysbin mktemp || true); RMBIN=$(sysbin rm || true)
TRBIN=$(sysbin tr || true); CUTBIN=$(sysbin cut || true); SEDBIN=$(sysbin sed || true)
GREPBIN=$(sysbin grep || true); SORTBIN=$(sysbin sort || true); TAILBIN=$(sysbin tail || true)
CPBIN=$(sysbin cp || true); MKDIRBIN=$(sysbin mkdir || true); CATBIN=$(sysbin cat || true)
for _p in "$MKTEMPBIN" "$RMBIN" "$TRBIN" "$CUTBIN" "$SEDBIN" "$GREPBIN" "$SORTBIN" "$TAILBIN" "$CPBIN" "$MKDIRBIN" "$CATBIN"; do
  [ -n "$_p" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/tr/cut/sed/grep/sort/tail/cp/mkdir/cat）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
done

OWNER="${PK_GH_OWNER-nekoleamo}"
REPO="${PK_SETUP_REPO-setup-pk}"
VERSION=""
SHA256=""
DRY=0
# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认/自动推导
VERSION_SEEN=0
SHA256_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的校验，以同一文案 exit 2
  case "$1" in
    --owner|--repo|--version|--sha256) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --owner) OWNER="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --version) VERSION="$2"; VERSION_SEEN=1; shift 2 ;;
    --sha256) SHA256="$2"; SHA256_SEEN=1; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help)
      # 只打印文件头注释块（到第一行非 '#' 为止），不写死行号：注释增删后不会漂移
      _ln=0
      while IFS= read -r _line || [ -n "$_line" ]; do
        _ln=$((_ln + 1))
        [ "$_ln" -eq 1 ] && continue
        case "$_line" in
          '#'*) printf '%s\n' "$_line" ;;
          *) break ;;
        esac
      done < "$_self"
      exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
valid_repo() { # owner/name：只允许字母数字与 _.-，拒路径分隔/查询串/空白与纯点段（"."/".." 会成 URL 路径遍历）
  case "$1" in */*) ;; *) return 1 ;; esac
  _o=${1%%/*}; _n=${1#*/}
  case "$_o" in ''|.|..|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  case "$_n" in ''|.|..|*/*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  return 0
}
valid_repo "${OWNER}/${REPO}" || { echo "--owner/--repo（或 PK_GH_OWNER/PK_SETUP_REPO）必须是合法 owner/name 段：${OWNER}/${REPO}" >&2; exit 2; }
[ "$VERSION_SEEN" = 0 ] || [ -n "$VERSION" ] || { echo "--version 不能为空（需 X.Y.Z）" >&2; exit 2; }
[ "$SHA256_SEEN" = 0 ] || [ -n "$SHA256" ] || { echo "--sha256 不能为空（需 64 位十六进制）" >&2; exit 2; }
valid_sha256() { [ ${#1} -eq 64 ] || return 1; case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
sha256_of() { # $1=文件：输出 64 位 sha256；工具缺失/执行失败/空输出都返回 1 并说明原因（不被管道末端 cut 掩盖）
  _out=""
  if _c=$(sysbin shasum); then
    _out=$("$_c" -a 256 "$1") || { echo "系统 shasum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
  elif _c=$(sysbin sha256sum); then
    _out=$("$_c" "$1") || { echo "系统 sha256sum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
  else
    echo "找不到系统 sha256 工具（已在 /usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH 查找 shasum/sha256sum）；请装 coreutils 或显式传 --sha256" >&2
    return 1
  fi
  _h=$(printf '%s\n' "$_out" | "$CUTBIN" -d' ' -f1) || { echo "解析 sha256 输出失败：$1" >&2; return 1; }
  [ -n "$_h" ] || { echo "系统 sha256 工具输出为空：$1" >&2; return 1; }
  printf '%s\n' "$_h"
}

if [ -n "$SHA256" ]; then
  SHA256=$(printf '%s' "$SHA256" | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' | "$TRBIN" 'A-F' 'a-f')
  valid_sha256 "$SHA256" || { echo "--sha256 必须是 64 位十六进制（内部空白/非法字符直接拒）：${SHA256}" >&2; exit 2; }
fi
if [ -n "$VERSION" ]; then
  # 与 install.sh / action.yml / build-site.sh 同口径：v 前缀先剥掉再校验
  case "$VERSION" in v*) VERSION=${VERSION#v} ;; esac
  valid_ver "$VERSION" || { echo "--version 必须是纯数字三段 X.Y.Z：${VERSION}" >&2; exit 2; }
fi

GITBIN=$(sysbin git || true)
_need_git() {
  [ -n "$GITBIN" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：git）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
}
# gh 解析口径：优先 PK_GH_BIN 显式指定（绝对路径可执行文件）；否则先查 sign.sh 共享固定白名单（sysbin gh），
# 再查两个标准固定目录 /usr/local/bin、/opt/homebrew/bin（macOS 上 brew/pkg 的默认 gh 落点；/usr/bin/gh
# 受 SIP 保护不存在，Linux 包管理器装的 gh 仍在 sysbin 五目录里命中）。不查任意 PATH（防同名命令劫持）。
_gh_bin() {
  if [ -n "${PK_GH_BIN:-}" ]; then
    # 显式覆盖也收一道：必须是绝对路径且文件名就是 gh（不指向任意其它程序）
    case "$PK_GH_BIN" in
      /*/gh|/gh) [ -f "$PK_GH_BIN" ] && [ -x "$PK_GH_BIN" ] && { printf '%s\n' "$PK_GH_BIN"; return 0; } ;;
    esac
    return 1
  fi
  _gb=$(sysbin gh || true)
  [ -n "$_gb" ] && { printf '%s\n' "$_gb"; return 0; }
  # 信任级别：这两个目录对普通用户可写（弱于 sysbin 五目录），是本机 brew/pkg 的默认落点；
  # 需要更严的部署用 PK_GH_BIN 显式指到受控路径。
  for _gd in /usr/local/bin /opt/homebrew/bin; do
    [ -f "$_gd/gh" ] && [ -x "$_gd/gh" ] && { printf '%s\n' "$_gd/gh"; return 0; }
  done
  return 1
}
GHBIN=$(_gh_bin || true)
_need_gh() {
  [ -n "$GHBIN" ] && return 0
  if [ -n "${PK_GH_BIN:-}" ]; then
    case "$PK_GH_BIN" in
      /*/gh|/gh)
        echo "PK_GH_BIN 指向的 gh 不存在/不可执行：${PK_GH_BIN}（须为以 gh 结尾的绝对路径可执行文件），拒绝继续" >&2 ;;
      *)
        echo "PK_GH_BIN 未通过校验（须为以 gh 结尾的绝对路径）：${PK_GH_BIN}，拒绝继续" >&2 ;;
    esac
  else
    echo "固定系统位置缺少本脚本需要的工具（/usr/bin：gh）（扫描范围：$(sysbin_scan_dirs)；gh 另查固定目录 /usr/local/bin、/opt/homebrew/bin，或设 PK_GH_BIN 显式指定），不查 PATH，拒绝继续" >&2
  fi
  exit 4
}
# _redact_url <URL>：回显前隐去内嵌凭据（scheme:// 到最后一个 @ 的 userinfo 段，及 scp 形 user:pass@host:path 的密码段），防泄入终端/CI 日志
_redact_url() {
  case "$1" in
    *://*) printf '%s' "$1" | "$SEDBIN" -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://).*@#\1***@#' ;;
    //*) printf '%s' "$1" | "$SEDBIN" -E 's#^(//).*@#\1***@#' ;;
    *) printf '%s' "$1" | "$SEDBIN" -E 's#^([^/@:]+):.*@#\1:***@#' ;;
  esac
}
# _official_origin <URL>：结构化校验 origin（剥 scheme/userinfo/端口/scp 前缀后锚定 host+path 全串精确匹配），
# 只认 github.com/nekoleamo/packnest 与 gitee.com/null_593_5354/packnest（可带 .git 后缀）；
# 不接受官方路径只出现在中段/子串里的 URL（https://evil.com/github.com/nekoleamo/packnest.git 等一律拒）。
_official_origin() {
  _ou=$1
  case "$_ou" in
    *://*)
      _orest=${_ou#*://}
      _ohostpart=${_orest%%/*}
      case "$_orest" in */*) _opath=${_orest#*/} ;; *) return 1 ;; esac
      _ohostpart=${_ohostpart##*@}           # 去 userinfo
      _ohostpart=${_ohostpart%%:*}           # 去端口
      ;;
    *:*)
      _ohostpart=${_ou%%:*}                  # scp 形式 [user@]host:path
      _ohostpart=${_ohostpart##*@}
      _opath=${_ou#*:}
      ;;
    *) return 1 ;;
  esac
  _ohost=$(printf '%s' "$_ohostpart" | "$TRBIN" 'A-Z' 'a-z')
  _opath=$(printf '%s' "$_opath" | "$TRBIN" 'A-Z' 'a-z')
  case "$_opath" in /*) _opath=${_opath#/} ;; esac
  case "$_opath" in */) _opath=${_opath%/} ;; esac
  _opath=${_opath%.git}
  case "$_ohost" in
    github.com) [ "$_opath" = "nekoleamo/packnest" ] ;;
    gitee.com) [ "$_opath" = "null_593_5354/packnest" ] ;;
    *) return 1 ;;
  esac
}
# 本机 git 仓库前提（默认版本/现算 sha256 两条路共用）：当前目录在 git 仓库内且 clone 指向官方 packnest 仓库；
# pin 的版本/sha256 只信官方 clone 的 tag（fork/别的仓库 clone 一律拒，可显式传 --version/--sha256 绕过）。
# 信任边界：origin 校验是对本机 git 配置给出的 URL 做锚定比对（防误用/防子串绕过），本机 .git/config 的
# url.<base>.insteadOf 等仍能改写 remote URL 与 tag 指向 —— 真正的信任根是本机用户与 tag 签名链，不是 origin 文案。
_need_git_repo() { # $1=该调用处的显式指定建议文案
  if [ "$("$GITBIN" rev-parse --is-inside-work-tree 2>/dev/null)" != "true" ]; then
    echo "当前目录不是 git 仓库：publish.sh 需在 packnest 仓库的 clone 内运行（$1）" >&2
    exit 3
  fi
  _url=$("$GITBIN" remote get-url origin 2>/dev/null || true)
  _official_origin "$_url" || {
      _url_disp=$(_redact_url "$_url"); [ -n "$_url" ] || _url_disp="<无>"
      echo "当前 clone 不是官方 packnest 仓库（origin=${_url_disp}；只认 github.com/nekoleamo/packnest 或 gitee.com/null_593_5354/packnest）：pin 的 sha256/版本只信官方 clone 的 tag，拒绝继续（$1）" >&2
      exit 3; }
}
# 默认版本：最近一个 v* tag（GUI 的 gui-v* 不算；仅此时需要 git）
if [ -z "$VERSION" ]; then
  _need_git
  _need_git_repo "或用 --version 与 --sha256 显式指定"
  VERSION=$("$GITBIN" tag --list 'v[0-9]*' | "$SEDBIN" 's/^v//' | "$GREPBIN" -E '^[0-9]+\.[0-9]+\.[0-9]+$' | "$SORTBIN" -t. -k1,1n -k2,2n -k3,3n | "$TAILBIN" -1)
  if [ -z "$VERSION" ]; then
    echo "本机仓库没有 vX.Y.Z tag（先 git fetch --tags，或用 --version 指定）" >&2
    exit 3
  fi
fi
case "$VERSION" in v*) VERSION=${VERSION#v} ;; esac
valid_ver "$VERSION" || { echo "版本必须是纯数字三段 X.Y.Z：${VERSION}" >&2; exit 2; }

# sha256 默认现算：pin 的是**那个 tag 上的** install.sh，从本机 git 仓库的 tag 取
# （不信任下载面现算：下载面被换就等于 TOFU 自证）
if [ -z "$SHA256" ]; then
  _need_git
  _need_git_repo "或用 --sha256 显式指定"
  if ! _commit=$("$GITBIN" rev-parse -q --verify "v${VERSION}^{commit}" 2>/dev/null); then
    echo "本机仓库没有 tag v${VERSION}（先 git fetch --tags，或用 --sha256 显式指定）" >&2
    exit 3
  fi
  tmp=$("$MKTEMPBIN")
  if ! "$GITBIN" show "${_commit}:scripts/install.sh" > "$tmp" 2>/dev/null || [ ! -s "$tmp" ]; then
    echo "tag v${VERSION} 上没有 scripts/install.sh，或该文件为空" >&2
    "$RMBIN" -f "$tmp"
    exit 3
  fi
  SHA256=$(sha256_of "$tmp") || { "$RMBIN" -f "$tmp"; exit 4; }
  "$RMBIN" -f "$tmp"
fi
SHA256=$(printf '%s' "$SHA256" | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' | "$TRBIN" 'A-F' 'a-f')
valid_sha256 "$SHA256" || { echo "install.sh sha256 不是 64 位十六进制（内部空白/非法字符直接拒）：${SHA256}" >&2; exit 4; }
echo "版本 v${VERSION} · install.sh sha256 ${SHA256}"

_need_file() {
  if [ -d "$1" ]; then echo "需要普通文件但给的是目录：$1" >&2; exit 1
  elif [ ! -e "$1" ]; then echo "找不到文件：$1" >&2; exit 1
  elif [ ! -r "$1" ]; then echo "文件不可读：$1" >&2; exit 1; fi
}
_need_file "$SRC/action.yml"
for f in README.md examples/ci.yml examples/self-test.yml; do _need_file "$SRC/$f"; done

if [ "$DRY" -eq 1 ]; then
  echo "dry-run：将要"
  echo "  1) 建/复用 ${OWNER}/${REPO}（public）"
  echo "  2) 推 action.yml · README.md · .github/workflows/self-test.yml · examples/ci.yml"
  echo "  3) 设变量 PK_VERSION=${VERSION} · PK_INSTALLER_SHA256=${SHA256}"
  echo "  4) 打 tag v1"
  exit 0
fi

# 真正执行远端发布前才需要 gh 与 git（gh 走固定解析口径，git 走 sysbin 固定目录，缺了按 exit 4 固定文案拒绝）
_need_gh
_need_git

# 1) 取/建仓库
_rv_err=$("$MKTEMPBIN")
if "$GHBIN" repo view "${OWNER}/${REPO}" >/dev/null 2>"$_rv_err"; then
  "$RMBIN" -f "$_rv_err"
  echo "仓库 ${OWNER}/${REPO} 已存在，复用"
elif "$GREPBIN" -qiE 'not found|HTTP 404|could not resolve to a repository' "$_rv_err"; then
  "$RMBIN" -f "$_rv_err"
  echo "创建 ${OWNER}/${REPO}（public）"
  "$GHBIN" repo create "${OWNER}/${REPO}" --public \
    --description "Install packnest (pk) and the toolchain declared in pk.toml" >/dev/null
else
  echo "查询仓库 ${OWNER}/${REPO} 失败（鉴权/网络）：$("$CATBIN" "$_rv_err" 2>/dev/null)" >&2
  "$RMBIN" -f "$_rv_err"
  exit 3
fi

# 2) 只推那四件（用临时工作树，避免把 packnest 整棵树带过去）
_need_git
work=$("$MKTEMPBIN" -d)
trap '"$RMBIN" -rf "$work"' EXIT
"$CPBIN" "$SRC/action.yml" "$work/action.yml"
"$CPBIN" "$SRC/README.md" "$work/README.md"
"$MKDIRBIN" -p "$work/.github/workflows" "$work/examples"
"$CPBIN" "$SRC/examples/self-test.yml" "$work/.github/workflows/self-test.yml"
# examples/ci.yml 是给人照抄的示例：把 version 与 installer-sha256 回填成本次发布 pin 的值
# （仓库副本里只存当前最新版的实算值，换版本发布时以这里为唯一出口，免得旧版本号/占位哈希漏出去）。
# 两个值都过了白名单（X.Y.Z / 64 位小写 hex），与 sed 替换串无特殊字符冲突。
# 回填前在本段再自证一次白名单：即使未来重排把前面的校验绕开，也不会把换行/元字符拼进 sed 替换串。
valid_ver "$VERSION" || { echo "examples/ci.yml 回填前 VERSION 非法：${VERSION}" >&2; exit 2; }
valid_sha256 "$SHA256" || { echo "examples/ci.yml 回填前 SHA256 非法：${SHA256}" >&2; exit 4; }
"$SEDBIN" \
  -e "s/^\([[:space:]]*version:\).*/\1 ${VERSION}/" \
  -e "s/^\([[:space:]]*installer-sha256:\).*/\1 ${SHA256}/" \
  "$SRC/examples/ci.yml" > "$work/examples/ci.yml"
# sed 后自检生成文件：两行确实各只有一条且值逐字符等于本次 pin（未来白名单回归时不会静默写坏示例）。
# 取值用字符串相等而非正则匹配：版本号里的 "." 在 -E 下是通配符，会把 1x2x3 认成 1.2.3。
_ci_ver_n=$("$GREPBIN" -cE '^[[:space:]]*version:' "$work/examples/ci.yml" || true)
_ci_sha_n=$("$GREPBIN" -cE '^[[:space:]]*installer-sha256:' "$work/examples/ci.yml" || true)
_ci_ver=""; _ci_sha=""
if [ "$_ci_ver_n" = 1 ] && [ "$_ci_sha_n" = 1 ]; then
  _ci_ver=$("$GREPBIN" -E '^[[:space:]]*version:' "$work/examples/ci.yml" \
    | "$SEDBIN" -e 's/^[[:space:]]*version:[[:space:]]*//' -e 's/[[:space:]]*$//' || true)
  _ci_sha=$("$GREPBIN" -E '^[[:space:]]*installer-sha256:' "$work/examples/ci.yml" \
    | "$SEDBIN" -e 's/^[[:space:]]*installer-sha256:[[:space:]]*//' -e 's/[[:space:]]*$//' || true)
fi
if [ "$_ci_ver_n" != 1 ] || [ "$_ci_sha_n" != 1 ] \
   || [ "$_ci_ver" != "$VERSION" ] || [ "$_ci_sha" != "$SHA256" ]; then
  echo "examples/ci.yml 回填校验失败：version/installer-sha256 行与本次 pin 值（${VERSION}/${SHA256}）不一致" >&2
  exit 1
fi
"$CATBIN" > "$work/.gitignore" <<'EOF'
# examples/ci.yml 是给人抄的示例；别让 Actions 把它当工作流跑
EOF

(
  cd "$work"
  "$GITBIN" init -q
  "$GITBIN" add -A
  "$GITBIN" -c user.name="packnest release" -c user.email="release@packnest.invalid" \
    commit -q -m "setup-packnest action v1（pin v${VERSION}）"
  "$GITBIN" branch -M main
  "$GITBIN" remote add origin "https://github.com/${OWNER}/${REPO}.git"
  "$GITBIN" push -q -u origin main --force
)
echo "已推送代码"

# 3) 仓库变量（self-test 用）
"$GHBIN" variable set PK_VERSION --repo "${OWNER}/${REPO}" --body "$VERSION"
"$GHBIN" variable set PK_INSTALLER_SHA256 --repo "${OWNER}/${REPO}" --body "$SHA256"
echo "已设置变量 PK_VERSION / PK_INSTALLER_SHA256"

# 4) 主版本标签（外部仓库按 @v1 引用，改 action 不用改所有调用方）
(
  cd "$work"
  "$GITBIN" tag -a v1 -m "setup-packnest v1" -f
  "$GITBIN" push -q -f origin v1
)
V1_COMMIT=$("$GITBIN" -C "$work" rev-parse 'v1^{commit}')
echo "已打标签 v1（指向 commit ${V1_COMMIT}）"

echo ""
# GitHub owner/repo 大小写不敏感：比较前用固定位置 tr 归一成小写，避免 --owner Nekoleamo/--repo Setup-PK 走错分支
OWNER_LC=$(printf '%s' "$OWNER" | "$TRBIN" 'A-Z' 'a-z')
REPO_LC=$(printf '%s' "$REPO" | "$TRBIN" 'A-Z' 'a-z')
if [ "$OWNER_LC" = "nekoleamo" ] && [ "$REPO_LC" = "setup-pk" ]; then
  echo "⚠ 必做：把 .github/workflows/ci.yml 里 setup-pk v1 白名单（want= 一行）更新为 ${V1_COMMIT}，"
  echo "   否则 main 的 check job 会因 v1 与白名单不符而判红（发版强制重打 v1，CI 每轮核验 tag 指向）。"
else
  echo "提示：.github/workflows/ci.yml 白名单只跟踪 nekoleamo/setup-pk 的 v1，本次发布 ${OWNER}/${REPO} 不涉及。"
fi
echo ""
echo "完成。用法："
echo "  - uses: ${OWNER}/${REPO}@v1"
echo "    with:"
echo "      version: ${VERSION}"
echo "      installer-sha256: ${SHA256}"
echo ""
echo "验收（DoD）：${OWNER}/${REPO} 的 self-test 工作流五个 job（version-gate-negative、cold、warm、sha256-gate-negative、install-dir-space）跑绿"
if _rl_out=$("$GHBIN" run list --repo "${OWNER}/${REPO}" --limit 3 2>&1); then
  printf '%s\n' "$_rl_out" | "$SEDBIN" -n '1,3p'
else
  _rl_err=$(printf '%s\n' "$_rl_out" | "$SEDBIN" -n '1,3p' | "$TRBIN" -d '\000-\010\013-\037\177')
  echo "⚠ 无法查询 ${OWNER}/${REPO} 的 self-test 工作流状态（gh 鉴权/网络失败）：${_rl_err}；可手动执行 ${GHBIN} run list --repo ${OWNER}/${REPO} --limit 3 查看" >&2
fi
