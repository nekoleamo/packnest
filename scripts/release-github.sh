#!/bin/sh
# 把 dist/v<版本>/ 的产物同步到 GitHub Releases（海外主源 / CI 可验证的来源）。
#
#   sh scripts/release-github.sh [--dry-run] [--repo owner/name]
#   （--tag 默认 v<dist/latest>，只允许与 dist/latest 一致，不等/非法一律 exit 2）
#
# 为什么要有它：
#   - gitee 是国内主源，但**对海外数据中心 IP 常返回 404**（GitHub Actions runner 实测），
#     所以 smoke CI 没法从 gitee 取产物；
#   - 海外用户直连 gitee 也慢。
#   产物仍是本机构建的同一批文件（唯一发布者不变），只是多传一份到 GitHub，两个源的 sha256 必然一致。
#
# 凭据：`gh` 自己的 keyring（不需要往凭据文件里放 token）。
set -eu
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，不经 PATH，防同名命令劫持）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
. "$_sd/lib/sign.sh"
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：cat/ls/sed）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
CATBIN=$(sysbin cat || true); LSBIN=$(sysbin ls || true); SEDBIN=$(sysbin sed || true)
__bins "$CATBIN" "$LSBIN" "$SEDBIN"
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
DIST="${DIST-dist}"
REPO="${PK_GH_REPO-nekoleamo/packnest}"
DRY=0
TAG=""
# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认行为
TAG_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的校验，以同一文案 exit 2
  case "$1" in
    --tag|--repo) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --tag) TAG="$2"; TAG_SEEN=1; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

valid_repo "$REPO" || { echo "--repo / PK_GH_REPO 必须形如 owner/name：${REPO}" >&2; exit 2; }
[ "$TAG_SEEN" = 0 ] || [ -n "$TAG" ] || { echo "--tag 不能为空（默认 v<版本>）" >&2; exit 2; }
[ -n "$DIST" ] || { echo "DIST 不能为空（默认 dist）" >&2; exit 2; }
# 显式非法参数先报 exit 2：不能因 dist 缺失（exit 1）掩盖参数校验（与 release-gitee.sh 同口径）
if [ -n "$TAG" ]; then
  case "$TAG" in v[0-9]*) ;; *) echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2 ;; esac
  valid_ver "${TAG#v}" || { echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2; }
fi
[ -f "$DIST/latest" ] || { echo "先跑 make release" >&2; exit 1; }
VER=$("$CATBIN" "$DIST/latest")
valid_ver "$VER" || { echo "$DIST/latest 不是合法版本号（需 X.Y.Z 纯数字三段）：${VER}" >&2; exit 1; }
[ -n "$TAG" ] || TAG="v$VER"
[ "$TAG" = "v$VER" ] || { echo "--tag ${TAG} 与 dist/latest 版本 v${VER} 不一致" >&2; exit 2; }
DIR="$DIST/v$VER"
[ -d "$DIR" ] || { echo "找不到 $DIR" >&2; exit 1; }
command -v gh >/dev/null 2>&1 || { echo "需要 gh（brew install gh）" >&2; exit 1; }

echo "将发布 ${REPO} ${TAG}（来自 ${DIR}）"
set -- "$DIR"/packnest_* "$DIR/provenance.json" "$DIR/sbom.cdx.json" "$DIR/checksums.txt"
if [ -f "$DIR/checksums.txt.sig" ]; then set -- "$@" "$DIR/checksums.txt.sig"; fi
"$LSBIN" "$@" 2>/dev/null | "$SEDBIN" 's|^|  |'
[ "$DRY" -eq 1 ] && { echo "dry-run：没有上传"; exit 0; }

# release 不存在就建（存在则复用，重复上传用 --clobber 覆盖同名文件）
# gh release view 非 0 不只代表不存在（可能鉴权/网络失败）：只有明确 404/not found 才建，其余报错退出
if ! _gh_err=$(gh release view "$TAG" --repo "$REPO" 2>&1); then
  # 只认明确的 release 不存在文案；不得加裸 *"not found"*（会把 command not found / 代理 404 页吞进 create）
  case "$_gh_err" in
    *"release not found"*|*"Release not found"*|*"Not Found"*|*"HTTP 404"*)
      gh release create "$TAG" --repo "$REPO" --title "$TAG" \
        --notes "packnest ${VER}（6 平台产物 + provenance.json + sbom.cdx.json + checksums.txt；海外主源，国内请用 gitee）" >/dev/null
      ;;
    *)
      echo "查询 GitHub release ${TAG} 失败（可能鉴权/网络错误，不是 release 不存在）：${_gh_err}" >&2
      exit 3
      ;;
  esac
fi
# 兜底：release 是 draft 时 /releases/latest 看不到它，smoke 会退而装上一个版本（1.3.1 踩过）
gh release edit "$TAG" --repo "$REPO" --draft=false >/dev/null
# provenance.json / sbom.cdx.json 与归档同批上传：checksums.txt 里已经算进它们的 sha256
set -- "$DIR"/packnest_* "$DIR/provenance.json" "$DIR/sbom.cdx.json" "$DIR/checksums.txt"
if [ -f "$DIR/checksums.txt.sig" ]; then set -- "$@" "$DIR/checksums.txt.sig"; fi
gh release upload "$TAG" --repo "$REPO" --clobber "$@"
echo "完成：https://github.com/${REPO}/releases/tag/${TAG}"
