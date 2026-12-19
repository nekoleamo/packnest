#!/bin/sh
# 把**已发布**的产物拉回来，和本地 checksums.txt 逐条对 sha256（并验发布签名）。
#
#   sh scripts/verify-release.sh                          # 默认对 CLI 的 gitee release
#   sh scripts/verify-release.sh --base https://your-host/packnest
#   PK_VERSION=0.7.0 sh scripts/verify-release.sh
#   sh scripts/verify-release.sh --gui                    # 核对 GUI 的 gui-v<版本> release
#   sh scripts/verify-release.sh --gui --base file://$PWD/dist/gui   # 离线核对本地产物
#
# 为什么要有这一步：0.7.0 发布时，Homebrew tap / Scoop bucket 里的 sha256 是**另一次构建**
# 的产物（tar/gzip 会写入 mtime，同一版本重建一次 sha256 就变），结果 brew install 报
# "reports different checksum"。发布后立刻对一遍，能在用户踩到之前发现。
set -eu
cd "$(dirname "$0")/.."

DIST="${DIST:-dist}"
# 系统工具只从固定目录取（不经 PATH 查，防同名命令劫持；白名单不含 /usr/local/bin、/opt/homebrew/bin 这类同用户可写前缀）；找不到返回 1。
sysbin() {
  for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do
    [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
  done
  return 1
}

# 文本工具也全部经固定系统目录解析（不经 PATH；缺任一按校验失败退出，防同名命令劫持改写校验结果）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少文本工具（/usr/bin：awk/sed/grep/sort/cut 等），拒绝继续" >&2; exit 1; }; done; }
AWKBIN=$(sysbin awk || true); SEDBIN=$(sysbin sed || true); GREPBIN=$(sysbin grep || true); SORTBIN=$(sysbin sort || true)
CUTBIN=$(sysbin cut || true); HEADBIN=$(sysbin head || true); TAILBIN=$(sysbin tail || true); TRBIN=$(sysbin tr || true)
COMMBIN=$(sysbin comm || true); WCBIN=$(sysbin wc || true); BASENAMEBIN=$(sysbin basename || true); DIRNAMEBIN=$(sysbin dirname || true)
__bins "$AWKBIN" "$SEDBIN" "$GREPBIN" "$SORTBIN" "$CUTBIN" "$HEADBIN" "$TAILBIN" "$TRBIN" "$COMMBIN" "$WCBIN" "$BASENAMEBIN" "$DIRNAMEBIN"
GITEE_REPO="${PK_GITEE_REPO:-null_593_5354/packnest}"
SIGNERS="${PK_SIGNERS_FILE:-internal/verify/keys/allowed_signers}"
GUI=0
VER=""
BASE=""
TAG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE="${2%/}"; shift 2 ;;
    --version) VER="${2#v}"; shift 2 ;;
    --tag) TAG="$2"; shift 2 ;;
    --gui) GUI=1; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

if [ "$GUI" = "1" ]; then
  # GUI 与 CLI 版本解耦（CLI 1.7.0 时 GUI 可能是 0.10.x），产物挂在独立的 gui-v<版本> tag
  [ -n "$VER" ] || VER=$(cat "$DIST/gui/latest" 2>/dev/null | "$TRBIN" -d ' \t\r\n' || true)
  VER=${VER#v}
  [ -n "$TAG" ] || TAG="gui-v$VER"
  SUMS="$DIST/gui/checksums.txt"
else
  VER="${VER:-$(cat "$DIST/latest" 2>/dev/null | "$TRBIN" -d ' \t\r\n' || true)}"
  [ -n "$TAG" ] || TAG="v$VER"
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
[ -n "$BASE" ] || BASE="https://gitee.com/${GITEE_REPO}/releases/download/${TAG}"

[ -f "$SUMS" ] || {
  if [ "$GUI" = "1" ]; then
    echo "找不到 ${SUMS}（先 sh scripts/release-gui.sh 生成并签名）" >&2
  else
    echo "找不到 ${SUMS}（先跑 make release，或用 --version 指定）" >&2
  fi
  exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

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

# check_members：清单里的发布归档必须核成员；改名/未知归档一律判不通过（不再静默跳过）；
# 只放行已知非归档条目（provenance.json / sbom.cdx.json / checksums.txt(.sig) / latest）。
# 返回 0=齐全/非归档放行，否则把原因打在 stdout 供调用方报错。
check_members() { # $1=文件名 $2=本地路径
  case "$1" in
    packnest_[0-9]*_*.tar.gz)
      b=$(sysbin tar) && list=$("$b" -tzf "$2" 2>/dev/null) || { echo "tar 不可用或读不了"; return 1; }
      want="packnest pk-mcp" ;;
    packnest_[0-9]*_*.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$2" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      want="packnest.exe pk-mcp.exe" ;;
    packnest-desktop_*.app.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$2" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      members_have "packnest.app/Contents/Info.plist" "$list" || { echo "缺成员 packnest.app/Contents/Info.plist"; return 1; }
      return 0 ;;
    packnest-desktop_*.tar.gz)
      b=$(sysbin tar) && list=$("$b" -tzf "$2" 2>/dev/null) || { echo "tar 不可用或读不了"; return 1; }
      want="pk-desktop" ;;
    packnest-desktop_*.zip)
      b=$(sysbin unzip) && list=$("$b" -Z1 "$2" 2>/dev/null) || { echo "unzip 不可用或读不了"; return 1; }
      want="pk-desktop.exe" ;;
    *.tar.gz|*.tgz|*.zip) echo "未知归档名，拒绝跳过成员核对"; return 1 ;;
    provenance.json|sbom.cdx.json|checksums.txt|checksums.txt.sig|latest) return 0 ;;
    *) echo "未知产物名，拒绝跳过成员核对"; return 1 ;;
  esac
  for f in $want; do
    members_have "$f" "$list" || { echo "缺成员 $f"; return 1; }
  done
}

fail=0
if [ "$GUI" = "1" ]; then
  printf '核对 GUI %s 的已发布产物：%s\n' "$TAG" "$BASE"
else
  printf '核对 v%s 的已发布产物：%s\n' "$VER" "$BASE"
fi

# 发布签名：fail-closed —— 缺 .sig、或前提（ssh-keygen / 内置公钥）不满足，一律算核对不通过。
# （旧版的“跳过 / 兼容期正常”已经删掉：发布核对的意义就是发现缺签与降级。）
if curl -fsSL --max-time 60 -o "$tmp/checksums.txt.sig" "$BASE/checksums.txt.sig" 2>/dev/null; then
  if ! SSHKEY=$(sysbin ssh-keygen); then
    echo "  签名：无法校验（固定系统位置找不到 ssh-keygen，装 OpenSSH 客户端后重跑）" >&2
    fail=1
  elif ! file_contains "$SIGNERS" ssh-ed25519; then
    echo "  签名：无法校验（${SIGNERS} 里没有内置公钥）" >&2
    fail=1
  elif "$SSHKEY" -Y verify -f "$SIGNERS" -I release@packnest.dev -n pk-release \
       -s "$tmp/checksums.txt.sig" < "$SUMS" >/dev/null 2>&1; then
    echo "  签名：OK（sshsig / pk-release）"
  else
    echo "  签名：不符（checksums.txt 与 .sig 对不上，或密钥已轮换未同步）" >&2
    fail=1
  fi
else
  echo "  签名：缺失（${BASE}/checksums.txt.sig 拉不到：每个 release 都必须带 .sig）" >&2
  fail=1
fi

while read -r want file; do
  [ -n "${file:-}" ] || continue
  printf '  %-46s ' "$file"
  if ! curl -fsSL --max-time 300 -o "$tmp/$file" "$BASE/$file"; then
    echo "下载失败"; fail=1; continue
  fi
  if c=$(sysbin shasum); then got=$("$c" -a 256 "$tmp/$file" 2>/dev/null) || got=""
  elif c=$(sysbin sha256sum); then got=$("$c" "$tmp/$file") || got=""
  else echo "找不到系统 sha256 工具（/usr/bin/shasum 或 /usr/bin/sha256sum）"; fail=1; continue; fi
  got=${got%% *}
  if [ "$got" = "$want" ]; then
    if miss=$(check_members "$file" "$tmp/$file"); then
      echo "OK"
    else
      echo "成员异常"
      printf '      %s\n' "$miss"
      fail=1
    fi
  else
    echo "不符"
    printf '      清单 %s\n      实际 %s\n' "$want" "$got"
    fail=1
  fi
done < "$SUMS"

# 版本指针必须与本次发布一致：scripts/latest 是安装脚本在 gitee API 不可用时的版本来源，
# scripts/latest-gui 是 GUI 自更新的唯一版本来源（`pk-desktop` 启动时读它算"已发布"）。
# 指针过期时用户会拿到"指向不存在的 tag"或旧版本 —— 0.14.0 的指针就这样在库里存了两周。
if [ "$GUI" = "0" ]; then
  if [ -f scripts/latest ]; then
    pinned=$("$TRBIN" -d ' \t\r\n' < scripts/latest)
    if [ "$pinned" != "$VER" ]; then
      echo "scripts/latest = ${pinned}，但发布版本是 ${VER}（安装脚本的兜底版本源过期）" >&2
      fail=1
    fi
  else
    echo "缺少 scripts/latest（安装脚本的兜底版本源）" >&2
    fail=1
  fi
else
  if [ -f scripts/latest-gui ]; then
    pinned=$("$TRBIN" -d ' \t\r\n' < scripts/latest-gui)
    if [ "$pinned" != "$VER" ]; then
      echo "scripts/latest-gui = ${pinned}，但核对的是 ${VER}（GUI 自更新只读它，指针过期等于装到旧版）" >&2
      fail=1
    fi
  else
    echo "缺少 scripts/latest-gui（GUI 自更新的版本源）" >&2
    fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  cat >&2 <<'EOS'

有产物与 checksums.txt 不一致。常见原因与处置：
  1) 发布后又重跑了一次 make release（同一版本被重新构建）→ 重新上传产物，或按当前
     checksums.txt 重新生成并推送渠道清单：sh scripts/gen-manifests.sh && sh scripts/release-taps.sh
  2) Homebrew/Scoop 的用户侧清单不是从这份 checksums.txt 生成的 → 同上，重推清单
  3) 上传过程中被截断 → 重新上传该文件
EOS
  exit 1
fi
echo "全部一致（$("$GREPBIN" -c . "$SUMS") 个产物）"
