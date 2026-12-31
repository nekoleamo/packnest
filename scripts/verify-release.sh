#!/bin/sh
# 把**已发布**的产物拉回来，和本地 checksums.txt 逐条对 sha256（并验发布签名）。
#
#   sh scripts/verify-release.sh                          # 默认对 CLI 的 gitee release
#   sh scripts/verify-release.sh --base https://your-host/packnest
#   sh scripts/verify-release.sh --version 0.7.0
#   PK_VERSION=0.7.0 sh scripts/verify-release.sh         # 等价于 --version（--version 优先）
#   sh scripts/verify-release.sh --gui                    # 核对 GUI 的 gui-v<版本> release
#   sh scripts/verify-release.sh --gui --base file://$PWD/dist/gui   # 离线核对本地产物
#
# 为什么要有这一步：0.7.0 发布时，Homebrew tap / Scoop bucket 里的 sha256 是**另一次构建**
# 的产物（tar/gzip 会写入 mtime，同一版本重建一次 sha256 就变），结果 brew install 报
# "reports different checksum"。发布后立刻对一遍，能在用户踩到之前发现。
set -eu
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
_hook=""
case "$0" in */*) _sd_abs=$(cd "$_sd" 2>/dev/null && pwd); [ -f "$_sd_abs/.pk-test-curl-hook" ] && _hook="$_sd_abs/.pk-test-curl-hook" ;; esac
cd "$_sd/.."
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，白名单见该文件）
. scripts/lib/sign.sh

DIST="${DIST-dist}"
# 只解析本脚本实际调用的文本工具（共享 sysbin：固定目录，不经 PATH）；缺任一按校验失败 exit 4（防同名命令劫持改写校验结果）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的文本工具（/usr/bin：grep/tr/cat/sed）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
GREPBIN=$(sysbin grep || true); TRBIN=$(sysbin tr || true); CATBIN=$(sysbin cat || true); SEDBIN=$(sysbin sed || true)
__bins "$GREPBIN" "$TRBIN" "$CATBIN" "$SEDBIN"
# 拉取 .sig / 产物也走固定目录 curl；测试钩子 PK_CURL_BIN 需同时满足：PK_TEST=1、
# 以路径形式调用（非 stdin 管道）、脚本目录存在运行时测试哨兵 .pk-test-curl-hook
# 且内容锚匹配且非陈旧（>24h 的 kill -9 残留视为不存在，正常仓库检出不存在）；PATH 劫持不影响核对输入
CURLBIN=$(sysbin curl || true); FINDBIN=$(sysbin find || true)
_hook_ok=0
if [ "${PK_TEST:-0}" = "1" ] && [ -n "${PK_CURL_BIN:-}" ] && [ -n "$_hook" ] \
   && [ -n "$FINDBIN" ] && [ -z "$("$FINDBIN" "$_hook" -mtime +0 2>/dev/null)" ]; then
  while IFS= read -r _hl || [ -n "$_hl" ]; do
    [ "$_hl" = "pk-test-curl-hook-v1" ] && { _hook_ok=1; break; }
  done < "$_hook"
fi
if [ "$_hook_ok" = 1 ]; then
  CURLBIN="$PK_CURL_BIN"
  echo "提示：PK_TEST=1，使用测试指定的 curl：${CURLBIN}（仅测试钩子）" >&2
fi
[ -n "$CURLBIN" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
MKTEMPBIN=$(sysbin mktemp || true); RMBIN=$(sysbin rm || true)
[ -n "$MKTEMPBIN" ] && [ -n "$RMBIN" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
GITEE_REPO="${PK_GITEE_REPO-null_593_5354/packnest}"
# 验签信任根默认内置；生产核对禁止环境变量替换信任根（测试可用显式 --signers 参数）
SIGNERS="internal/verify/keys/allowed_signers"
GUI=0
VER=""
BASE=""
TAG=""
valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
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
# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认值
BASE_SEEN=0
VER_SEEN=0
TAG_SEEN=0
SIGNERS_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的 seen 校验，以同一文案 exit 2
  case "$1" in
    --base|--version|--tag|--signers) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --base) BASE="${2%/}"; BASE_SEEN=1; shift 2 ;;
    --version) VER="${2#v}"; VER_SEEN=1; shift 2 ;;
    --tag) TAG="$2"; TAG_SEEN=1; shift 2 ;;
    --signers) SIGNERS="$2"; SIGNERS_SEEN=1; shift 2 ;;
    --gui) GUI=1; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
[ "$BASE_SEEN" = 0 ] || [ -n "$BASE" ] || { echo "--base 不能为空（如 https://your-host/packnest 或 file://<目录>）" >&2; exit 2; }
[ "$VER_SEEN" = 0 ] || [ -n "$VER" ] || { echo "--version 不能为空（需 X.Y.Z）" >&2; exit 2; }
[ "$TAG_SEEN" = 0 ] || [ -n "$TAG" ] || { echo "--tag 不能为空" >&2; exit 2; }
[ "$SIGNERS_SEEN" = 0 ] || [ -n "$SIGNERS" ] || { echo "--signers 不能为空（需公钥文件路径）" >&2; exit 2; }
[ -n "$DIST" ] || { echo "DIST 不能为空（默认 dist）" >&2; exit 2; }
valid_repo "$GITEE_REPO" || { echo "PK_GITEE_REPO 必须形如 owner/name：${GITEE_REPO}" >&2; exit 2; }
# --tag 先过格式白名单（随后还会与版本严格比对）；非法值 exit 2，不被后续文件检查掩盖
if [ -n "$TAG" ]; then
  if [ "$GUI" = "1" ]; then
    case "$TAG" in gui-v[0-9]*) ;; *) echo "--tag 必须是 gui-vX.Y.Z：${TAG}" >&2; exit 2 ;; esac
    valid_ver "${TAG#gui-v}" || { echo "--tag 必须是 gui-vX.Y.Z：${TAG}" >&2; exit 2; }
  else
    case "$TAG" in v[0-9]*) ;; *) echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2 ;; esac
    valid_ver "${TAG#v}" || { echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2; }
  fi
fi
# 版本来源优先级：--version > PK_VERSION（可带 v 前缀）> 下方按 CLI/GUI 回落 latest 文件。
# 非法 PK_VERSION（含剥 v 后为空）同样 exit 2（不静默回落 dist/latest）；与 build-site/sign-release/mcp-smoke 同口径。
if [ -z "$VER" ] && [ -n "${PK_VERSION+x}" ]; then
  VER="${PK_VERSION#v}"
  valid_ver "$VER" || { echo "PK_VERSION 必须是纯数字三段 X.Y.Z：${PK_VERSION}" >&2; exit 2; }
fi
if [ -n "$VER" ] && ! valid_ver "$VER"; then
  echo "--version 必须是纯数字三段 X.Y.Z：${VER}" >&2
  exit 2
fi
if [ -n "$BASE" ]; then
  _bad=$(printf '%s' "$BASE" | LC_ALL=C "$TRBIN" -d '\041-\176')
  [ -z "$_bad" ] || { echo "--base 不能含空白、控制字符或非 ASCII 字符：${BASE}" >&2; exit 2; }
fi

if [ "$GUI" = "1" ]; then
  # GUI 与 CLI 版本解耦（CLI 1.7.0 时 GUI 可能是 0.10.x），产物挂在独立的 gui-v<版本> tag
  [ -n "$VER" ] || VER=$("$CATBIN" "$DIST/gui/latest" 2>/dev/null | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)
  case "$VER" in v*) VER=${VER#v} ;; esac
  SUMS="$DIST/gui/checksums.txt"
else
  VER="${VER:-$("$CATBIN" "$DIST/latest" 2>/dev/null | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)}"
  SUMS="$DIST/v$VER/checksums.txt"
fi
# 拿不到版本就停：GUI 路径**不要**回退到 CLI 的 dist/latest（那是 CLI 版本，会去核对一个不存在的 gui-v<CLI版本>）
if [ -z "$VER" ]; then
  if [ "$GUI" = "1" ]; then
    echo "拿不到 GUI 版本号（先跑 sh scripts/release-gui.sh，或用 --version 指定）" >&2
  else
    echo "拿不到版本号（先构建产物，或用 --version 指定）" >&2
  fi
  exit 1
fi
valid_ver "$VER" || { echo "版本号必须是纯数字三段 X.Y.Z：${VER}" >&2; exit 2; }
if [ "$GUI" = "1" ]; then
  _want_tag="gui-v$VER"
else
  _want_tag="v$VER"
fi
if [ -n "$TAG" ]; then
  [ "$TAG" = "$_want_tag" ] || { echo "--tag ${TAG} 与版本不一致（应为 ${_want_tag}）" >&2; exit 2; }
else
  TAG="$_want_tag"
fi
[ -n "$BASE" ] || BASE="https://gitee.com/${GITEE_REPO}/releases/download/${TAG}"

[ -f "$SUMS" ] || {
  if [ "$GUI" = "1" ]; then
    echo "找不到 ${SUMS}（先 sh scripts/release-gui.sh 生成并签名）" >&2
  else
    echo "找不到 ${SUMS}（先跑 make release，或用 --version 指定）" >&2
  fi
  exit 1
}

tmp=$("$MKTEMPBIN" -d)
trap '"$RMBIN" -rf "$tmp"' EXIT

# 纯 shell 逐行精确匹配/包含（不经 PATH grep，防同名命令劫持改写门禁判定）。
members_have() { # $1=期望成员 $2=成员清单
  printf '%s\n' "$2" | {
    while IFS= read -r _m; do
      [ "$_m" = "$1" ] && exit 0
    done
    exit 1
  }
}
file_contains() { # $1=文件 $2=子串
  [ -f "$1" ] || return 1
  while IFS= read -r _l || [ -n "$_l" ]; do
    case "$_l" in *"$2"*) return 0 ;; esac
  done < "$1"
  return 1
}

sha256_of() { # 输出 64 位 sha256；工具缺失/执行失败/空输出都返回 1 并说明原因（可单测）
  _out=""
  if c=$(sysbin shasum); then
    _out=$("$c" -a 256 "$1") || { echo "sha256 工具执行失败：$1（shasum 返回非 0）" >&2; return 1; }
  elif c=$(sysbin sha256sum); then
    _out=$("$c" "$1") || { echo "sha256 工具执行失败：$1（sha256sum 返回非 0）" >&2; return 1; }
  else echo "找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）" >&2; return 1
  fi
  _h=${_out%% *}
  _h=${_h#\\}
  [ -n "$_h" ] || { echo "sha256 工具输出为空：$1" >&2; return 1; }
  printf '%s\n' "$_h"
}

# check_members：清单里的发布归档必须核成员；改名/未知归档一律判不通过（不再静默跳过）；
# 只放行已知非归档条目（provenance.json / sbom.cdx.json / checksums.txt(.sig) / latest）。
# 返回 0=齐全/非归档放行，否则把原因打在 stdout 供调用方报错。
check_members() { # $1=文件名 $2=本地路径
  _cm_name=$1; _cm_path=$2
  case "$_cm_name" in
    packnest_[0-9]*_*.tar.gz)
      b=$(sysbin tar) && list=$("$b" -tzf "$_cm_path" 2>/dev/null) || { echo "tar 不可用或读不了"; return 1; }
      set -- packnest pk-mcp ;;
    packnest_[0-9]*_*.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$_cm_path" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      set -- packnest.exe pk-mcp.exe ;;
    packnest-desktop_*.app.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$_cm_path" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      for f in packnest.app/Contents/Info.plist packnest.app/Contents/MacOS/pk-desktop; do
        members_have "$f" "$list" || { echo "缺成员 $f"; return 1; }
      done
      return 0 ;;
    packnest-desktop_*.tar.gz)
      b=$(sysbin tar) && list=$("$b" -tzf "$_cm_path" 2>/dev/null) || { echo "tar 不可用或读不了"; return 1; }
      set -- pk-desktop ;;
    packnest-desktop_*.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$_cm_path" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      set -- pk-desktop.exe ;;
    *.tar.gz|*.tgz|*.zip) echo "未知归档名，拒绝跳过成员核对"; return 1 ;;
    provenance.json|sbom.cdx.json|checksums.txt|checksums.txt.sig|latest) return 0 ;;
    *) echo "未知产物名，拒绝跳过成员核对"; return 1 ;;
  esac
  for f in "$@"; do
    members_have "$f" "$list" || { echo "缺成员 $f"; return 1; }
  done
}

fail=0
# 失败按类别记账：最终摘要块只输出真正命中的类别，不能把「指针过期/成员异常/下载失败」
# 说成「产物与 checksums.txt 不一致」，也不能把工具类失败说成产物问题。
tool_fail=0; mismatch_fail=0; member_fail=0; dl_fail=0; badname_fail=0; pointer_fail=0
echo "核对签名信任根：${SIGNERS}"
if [ "$GUI" = "1" ]; then
  printf '核对 GUI %s 的已发布产物：%s\n' "$TAG" "$BASE"
else
  printf '核对 v%s 的已发布产物：%s\n' "$VER" "$BASE"
fi

# 发布签名：fail-closed —— 缺 .sig、或前提（ssh-keygen / 内置公钥）不满足，一律算核对不通过。
# （旧版的“跳过 / 兼容期正常”已经删掉：发布核对的意义就是发现缺签与降级。）
_sig_code=0; _sig_rc=0
_sig_code=$("$CURLBIN" -fsSL --max-time 60 -o "$tmp/checksums.txt.sig" -w '%{http_code}' "$BASE/checksums.txt.sig" 2>/dev/null) || _sig_rc=$?
if [ "$_sig_rc" = 0 ]; then
  if ! SSHKEY=$(sysbin ssh-keygen); then
    echo "  签名：无法校验（固定系统位置找不到 ssh-keygen，装 OpenSSH 客户端后重跑）" >&2
    fail=1
  elif [ ! -e "$SIGNERS" ]; then
    echo "  签名：无法校验（签名信任根文件不存在：${SIGNERS}）" >&2
    fail=1
  elif [ ! -f "$SIGNERS" ]; then
    echo "  签名：无法校验（签名信任根路径不是普通文件：${SIGNERS}）" >&2
    fail=1
  elif [ ! -r "$SIGNERS" ]; then
    echo "  签名：无法校验（签名信任根文件不可读：${SIGNERS}）" >&2
    fail=1
  elif ! file_contains "$SIGNERS" ssh-ed25519; then
    echo "  签名：无法校验（${SIGNERS} 里没有 ssh-ed25519 公钥）" >&2
    fail=1
  elif "$SSHKEY" -Y verify -f "$SIGNERS" -I release@packnest.dev -n pk-release \
       -s "$tmp/checksums.txt.sig" < "$SUMS" >/dev/null 2>&1; then
    echo "  签名：OK（sshsig / pk-release）"
  else
    echo "  签名：不符（checksums.txt 与 .sig 对不上，或密钥已轮换未同步）" >&2
    fail=1
  fi
else
  case "$_sig_code" in
    404|410) echo "  签名：缺失（${BASE}/checksums.txt.sig 拉不到：HTTP ${_sig_code}，每个 release 都必须带 .sig）" >&2 ;;
    *) echo "  签名：拉取失败（${BASE}/checksums.txt.sig 网络/HTTP 错误：curl rc=${_sig_rc}，HTTP ${_sig_code:-000}）" >&2 ;;
  esac
  fail=1
fi
# 验签失败/缺 .sig 直接失败退出：不再继续下载产物（fail-closed，别拿「已下载但没验签」的现场误导人）
if [ "$fail" -ne 0 ]; then
  echo "  签名核对未通过：拒绝继续下载产物" >&2
  exit 1
fi

while read -r want file; do
  [ -n "${file:-}" ] || continue
  file=${file#\*}   # sha256sum -b 二进制模式的 `*文件名` 前缀
  # 文件名锚定白名单：拒绝路径穿越（斜杠/..）、隐藏文件与非 [A-Za-z0-9._-] 字符，再拼进 $tmp 落盘
  case "$file" in
    */*|.*|*[!A-Za-z0-9._-]*) echo "  非法产物名（拒绝拼路径）：${file}" >&2; fail=1; badname_fail=1; continue ;;
  esac
  printf '  %-46s ' "$file"
  if ! "$CURLBIN" -fsSL --max-time 300 -o "$tmp/$file" "$BASE/$file"; then
    echo "下载失败"; fail=1; dl_fail=1; continue
  fi
  if ! got=$(sha256_of "$tmp/$file"); then
    echo "sha256 工具执行失败/输出为空（不是哈希不符）"
    fail=1; tool_fail=1; continue
  fi
  if [ "$got" = "$want" ]; then
    if miss=$(check_members "$file" "$tmp/$file"); then
      echo "OK"
    else
      echo "成员异常"
      printf '      %s\n' "$miss"
      fail=1; member_fail=1
    fi
  else
    echo "不符"
    printf '      清单 %s\n      实际 %s\n' "$want" "$got"
    fail=1; mismatch_fail=1
  fi
done < "$SUMS"

# 版本指针必须与本次核对版本一致：scripts/latest 是安装脚本在 gitee API 不可用时的版本来源，
# dist/latest 是构建侧发布的版本指针（release-gitee/github/gen-manifests/release-taps 都读它），
# 两者由 make release 同一步写入；这里各自与 $VER 比对（dist/latest 分支不与 scripts/latest 互比）。
# scripts/latest-gui 是 GUI 自更新的唯一版本来源（`pk-desktop` 启动时读它算"已发布"）。
# 指针过期时用户会拿到"指向不存在的 tag"或旧版本 —— 0.14.0 的指针就这样在库里存了两周。
if [ "$GUI" = "0" ]; then
  if [ -f scripts/latest ]; then
    pinned=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < scripts/latest)
    if [ "$pinned" != "$VER" ]; then
      echo "scripts/latest = ${pinned}，但发布版本是 ${VER}（安装脚本的兜底版本源过期）" >&2
      fail=1; pointer_fail=1
    fi
  else
    echo "缺少 scripts/latest（安装脚本的兜底版本源）" >&2
    fail=1; pointer_fail=1
  fi
  if [ -f "$DIST/latest" ]; then
    pinned=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < "$DIST/latest")
    if [ "$pinned" != "$VER" ]; then
      echo "${DIST}/latest = ${pinned}，但本次核对版本是 ${VER}（构建侧版本指针与本次核对版本不一致）" >&2
      fail=1; pointer_fail=1
    fi
  else
    echo "缺少 ${DIST}/latest（构建侧版本指针）" >&2
    fail=1; pointer_fail=1
  fi
else
  if [ -f scripts/latest-gui ]; then
    pinned=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < scripts/latest-gui)
    if [ "$pinned" != "$VER" ]; then
      echo "scripts/latest-gui = ${pinned}，但核对的是 ${VER}（GUI 自更新只读它，指针过期等于装到旧版）" >&2
      fail=1; pointer_fail=1
    fi
  else
    echo "缺少 scripts/latest-gui（GUI 自更新的版本源）" >&2
    fail=1; pointer_fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  # 按实际命中的失败类别汇总（不命中就不提，避免指错排查方向）
  _cats=""
  _add_cat() { _cats="${_cats}${_cats:+、}$1"; }
  if [ "$tool_fail" = 1 ]; then _add_cat "sha256 工具不可用"; fi
  if [ "$badname_fail" = 1 ]; then _add_cat "清单里有非法产物名"; fi
  if [ "$dl_fail" = 1 ]; then _add_cat "产物下载失败"; fi
  if [ "$mismatch_fail" = 1 ]; then _add_cat "产物与 checksums.txt 不一致"; fi
  if [ "$member_fail" = 1 ]; then _add_cat "归档成员异常"; fi
  if [ "$pointer_fail" = 1 ]; then _add_cat "版本指针过期/缺失"; fi
  printf '\n核对未通过（%s）。\n' "$_cats" >&2
  if [ "$tool_fail" = 1 ]; then
    "$CATBIN" >&2 <<EOS
  · sha256 工具：固定系统目录（$(sysbin_scan_dirs)）里的 shasum/sha256sum 执行失败/输出为空。
    这属于工具缺失，不是产物与清单不一致——别急着重传产物：先确认装了 coreutils/OpenSSH 自带的哈希工具，
    且在固定系统目录里可执行，然后重跑本脚本。
EOS
  fi
  if [ "$mismatch_fail" = 1 ]; then
    "$CATBIN" >&2 <<'EOS'
  · 产物与 checksums.txt 不一致：常见原因与处置：
      1) 发布后又重跑了一次 make release（同一版本被重新构建）→ 重新上传产物，或按当前
         checksums.txt 重新生成并推送渠道清单：sh scripts/gen-manifests.sh && sh scripts/release-taps.sh
      2) Homebrew/Scoop 的用户侧清单不是从这份 checksums.txt 生成的 → 同上，重推清单
      3) 上传过程中被截断 → 重新上传该文件
EOS
  fi
  if [ "$member_fail" = 1 ]; then
    "$CATBIN" >&2 <<EOS
  · 归档成员异常：固定系统目录（$(sysbin_scan_dirs)）缺 tar/unzip、归档读不了、归档里缺预期成员，或清单含未知归档/产物名。
    检查上述固定系统目录的 tar/unzip 是否可用、归档是否完整；若是「未知归档名/未知产物名」，改归档命名或清单条目（不重传产物）。
EOS
  fi
  if [ "$dl_fail" = 1 ]; then
    "$CATBIN" >&2 <<'EOS'
  · 产物下载失败：清单里有该条目但产物拉不到。重试一次；仍失败就检查网络/该 release 是否漏传该文件。
EOS
  fi
  if [ "$badname_fail" = 1 ]; then
    "$CATBIN" >&2 <<'EOS'
  · 清单里有非法产物名：checksums.txt 的文件名只允许 [A-Za-z0-9._-]，不得含 '/'、'..' 或隐藏文件前缀。
EOS
  fi
  if [ "$pointer_fail" = 1 ]; then
    "$CATBIN" >&2 <<'EOS'
  · 版本指针过期/缺失：把 scripts/latest（CLI）与 dist/latest 同步，或 scripts/latest-gui（GUI）更新到本次发布版本并推送到主分支。
EOS
  fi
  exit 1
fi
echo "全部一致（$("$GREPBIN" -c . "$SUMS") 个产物）"
