#!/bin/sh
# 给已构建好的 dist/v<版本>/checksums.txt 打 sshsig 发布签名（人工、离线私钥）。
#
#   PK_SIGNING_KEY=/Volumes/usb/pk-release-2026 sh scripts/sign-release.sh
#   PK_VERSION=0.7.0 PK_SIGNING_KEY=/Volumes/usb/pk-release-2026 sh scripts/sign-release.sh  # 指定版本（默认取 dist/latest）
#
# 签名实现只有一处：scripts/lib/sign.sh（GUI 产物用同一个函数，见 scripts/release-gui.sh）。
# 为什么不在 make release 里自动签：私钥一旦常驻发布机，"发布机被接管"就能签出恶意产物，
# 签名等于零增益（见 ~/Documents/Plan/17-包管理器/pn-1.7-产物签名-方案.md §二）。
set -eu
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
cd "$_sd/.."
. scripts/lib/sign.sh

DIST="${DIST:-dist}"
valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
CATBIN=$(sysbin cat || true); SEDBIN=$(sysbin sed || true)
[ -n "$CATBIN" ] && [ -n "$SEDBIN" ] || {
  echo "固定系统位置缺少本脚本需要的工具（/usr/bin：cat/sed）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
if [ -n "${PK_VERSION+x}" ]; then
  VER=${PK_VERSION#v}
  valid_ver "$VER" || { echo "版本号必须是纯数字三段 X.Y.Z（PK_VERSION）：${PK_VERSION}" >&2; exit 2; }
else
  VER=$("$CATBIN" "$DIST/latest" 2>/dev/null | "$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' || true)
  [ -n "$VER" ] || { echo "拿不到版本号（先 make release，或用 PK_VERSION=vX.Y.Z）" >&2; exit 1; }
  VER=${VER#v}
  valid_ver "$VER" || { echo "版本号必须是纯数字三段 X.Y.Z（$DIST/latest）：${VER}" >&2; exit 2; }
fi

_rc=0
sign_checksums "$DIST/v$VER" || _rc=$?
if [ "$_rc" -ne 0 ]; then
  case "$_rc" in
    2) echo "签名前置失败（缺固定目录工具或 PK_SIGNING_KEY 不可用；sign_checksums 返回 2）" >&2; exit 4 ;;
    1) echo "签名失败（ssh-keygen 签名或自验未通过；sign_checksums 返回 1）" >&2; exit 6 ;;
    *) echo "签名失败（sign_checksums 返回 ${_rc}）" >&2; exit 6 ;;
  esac
fi
