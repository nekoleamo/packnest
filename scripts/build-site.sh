#!/bin/sh
# 把 site/ 渲染成 site/dist/：只做一件事 —— 注入版本号，不引任何前端工具链。
#
#   sh scripts/build-site.sh            # 版本号取自 git tag（回退 scripts/latest → dist/latest → dev）
#   PK_VERSION=0.7.0 sh scripts/build-site.sh
#
# 语言：site/index.html（中文，默认）+ site/en/index.html（英文），共用 site/css/ 四层样式
#      （tokens → tokens-pk 覆盖色 → base 通用组件 → pk 专属组件；顺序不能换）。
# 为什么版本号要注入而不是写死在 HTML 里：发版后忘了改站点，是最常见的静默腐化。
set -eu
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，不经 PATH，防同名命令劫持）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
. "$_sd/lib/sign.sh"
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：git/sed/grep/head/rm/mkdir/find/cp/sort/tr）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
GITBIN=$(sysbin git || true); SEDBIN=$(sysbin sed || true); GREPBIN=$(sysbin grep || true)
HEADBIN=$(sysbin head || true); RMBIN=$(sysbin rm || true); MKDIRBIN=$(sysbin mkdir || true)
FINDBIN=$(sysbin find || true); CPBIN=$(sysbin cp || true); SORTBIN=$(sysbin sort || true); TRBIN=$(sysbin tr || true)
__bins "$GITBIN" "$SEDBIN" "$GREPBIN" "$HEADBIN" "$RMBIN" "$MKDIRBIN" "$FINDBIN" "$CPBIN" "$SORTBIN" "$TRBIN"
cd "$_sd/.."

# 版本号优先级：显式 PK_VERSION → git tag → 仓库里的 scripts/latest → dist/latest → dev。
# scripts/latest 是发版时由 `make release` 写、并且随库提交的，**没有 tag 的 clone 也能拿到正确版本**
# （2026-11-12：CI 的 clone 没 tag，站点一度渲染成 vdev）。
valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
sed_esc() { printf '%s' "$1" | "$SEDBIN" 's/[\\/&]/\\&/g'; } # sed 替换串转义（防 & / \ 破坏模板）
VER="${PK_VERSION:-}"
if [ -n "$VER" ]; then
  VER=${VER#v}
  valid_ver "$VER" || { echo "PK_VERSION 必须是纯数字三段 X.Y.Z：${PK_VERSION}" >&2; exit 2; }
else
  # 只认 vX.Y.Z 形式的 tag：不用 --always（它会退化成短 SHA，`635c593` 这种还会被下面的数字匹配误当成版本号），
  # --match 同时把 gui-v* 这类别的 tag 排除在外。
  _raw=$("$GITBIN" describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)
  _tag=""; _tag_why=""
  if [ -n "$_raw" ]; then
    case "$_raw" in
      v*) _tag=${_raw#v} ;;
      *) _tag="" ;;
    esac
    if ! valid_ver "$_tag"; then
      _tag=""
      _tag_why="git tag ${_raw} 不是合法 vX.Y.Z"
    fi
  fi
  if [ -n "$_tag_why" ]; then
    echo "警告：${_tag_why}，回退 scripts/latest 取版本" >&2
  elif [ -z "$_tag" ]; then
    echo "提示：没有可用 git tag，回退 scripts/latest 取版本" >&2
  fi
  VER="$_tag"
fi
if [ -z "$VER" ]; then
  VER=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < scripts/latest 2>/dev/null || true)
  if [ -n "$VER" ] && ! valid_ver "$VER"; then
    echo "警告：scripts/latest 内容不是 X.Y.Z（${VER}），忽略" >&2
    VER=""
  fi
  # 两份版本指针（scripts/latest 与 dist/latest）由 make release 同一步写入；发现不一致时警告，不静默混用
  if [ -n "$VER" ] && [ -f dist/latest ]; then
    _dl=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < dist/latest 2>/dev/null || true)
    if [ -n "$_dl" ] && valid_ver "$_dl" && [ "$_dl" != "$VER" ]; then
      echo "警告：scripts/latest=${VER} 与 dist/latest=${_dl} 不一致；按 scripts/latest 取版本（make release 会同步两者）" >&2
    fi
  fi
fi
if [ -z "$VER" ]; then
  VER=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < dist/latest 2>/dev/null || true)
  if [ -n "$VER" ] && ! valid_ver "$VER"; then
    echo "警告：dist/latest 内容不是 X.Y.Z（${VER}），忽略" >&2
    VER=""
  fi
fi
if [ -z "$VER" ]; then
  VER=dev
  echo "警告：没有可用版本来源，站点版本落为 dev" >&2
fi

# GUI 版本号单独注入（取自 cmd/pk-desktop/main.go 的 guiVersion）：GUI 有独立版本、独立 tag。
GUI_VER=$("$GREPBIN" -oE 'guiVersion = "[0-9.]+"' cmd/pk-desktop/main.go 2>/dev/null | "$HEADBIN" -1 | "$GREPBIN" -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)
if [ -n "$GUI_VER" ] && ! valid_ver "$GUI_VER"; then GUI_VER=""; fi
if [ -z "$GUI_VER" ]; then
  echo "警告：guiVersion 解析失败/非法，GUI 版本落为 dev" >&2
  GUI_VER=dev
fi

OUT=site/dist
"$RMBIN" -rf "$OUT"
"$MKDIRBIN" -p "$OUT"

# 逐层复制（保留 en/ 子目录），文本文件统一做版本号替换。
"$FINDBIN" site -type f ! -path 'site/dist/*' | while read -r f; do
  rel=${f#site/}
  _d=${rel%/*}; [ "$_d" = "$rel" ] && _d=.
  "$MKDIRBIN" -p "$OUT/$_d"
  case "$rel" in
    *.html|*.css|*.svg)
      _ver_esc=$(sed_esc "$VER"); _gui_esc=$(sed_esc "$GUI_VER")
      "$SEDBIN" -e "s/__PK_VERSION__/${_ver_esc}/g" -e "s/__GUI_VERSION__/${_gui_esc}/g" "$f" > "$OUT/$rel" ;;
    *)
      "$CPBIN" "$f" "$OUT/$rel" ;;
  esac
done

echo "site/dist 已生成（CLI v${VER} · GUI ${GUI_VER}）：$(cd "$OUT" && "$FINDBIN" . -type f | "$SEDBIN" 's|^\./||' | "$SORTBIN" | "$TRBIN" '\n' ' ')"
