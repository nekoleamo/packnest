#!/bin/sh
# 建 Homebrew tap 与 Scoop bucket 仓库，并把渠道清单推上去（用 gh，免费）。
#
#   gh auth login          # 一次
#   sh scripts/release-taps.sh [--dry-run] [--owner nekoleamo]
#
# 依赖：gh、git；清单由 scripts/gen-manifests.sh 生成（make release 后跑）。
set -eu
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，白名单见该文件）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
. "$_sd/lib/sign.sh"

# 只解析本脚本实际调用的文本工具（共享 sysbin：固定目录，不经 PATH）；缺任一按校验失败 exit 4（防同名命令劫持改写校验结果）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/grep/sort 等）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
AWKBIN=$(sysbin awk || true); SEDBIN=$(sysbin sed || true); GREPBIN=$(sysbin grep || true); SORTBIN=$(sysbin sort || true)
TRBIN=$(sysbin tr || true); COMMBIN=$(sysbin comm || true); WCBIN=$(sysbin wc || true); DIRNAMEBIN=$(sysbin dirname || true)
MKTEMPBIN=$(sysbin mktemp || true); RMBIN=$(sysbin rm || true); MKDIRBIN=$(sysbin mkdir || true); CATBIN=$(sysbin cat || true)
CPBIN=$(sysbin cp || true); FINDBIN=$(sysbin find || true)
__bins "$AWKBIN" "$SEDBIN" "$GREPBIN" "$SORTBIN" "$TRBIN" "$COMMBIN" "$WCBIN" "$DIRNAMEBIN" "$CATBIN" "$MKTEMPBIN" "$RMBIN" "$MKDIRBIN" "$CPBIN" "$FINDBIN"

OWNER="${PK_GH_OWNER:-}"
DRY=0
valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认行为
OWNER_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的 seen 校验，以同一文案 exit 2
  case "$1" in
    --owner) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --owner) OWNER="${2:-}"; OWNER_SEEN=1; shift 2 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

[ "$OWNER_SEEN" = 0 ] || [ -n "$OWNER" ] || { echo "--owner 不能为空（默认用 gh api user 解析）" >&2; exit 2; }
if [ -n "$OWNER" ]; then
  case "$OWNER" in
    *[!A-Za-z0-9_-]*|[!A-Za-z0-9]*)
      echo "--owner 不合法（GitHub 用户名只允许字母数字与 -_，且以字母数字开头）：${OWNER}" >&2
      exit 2 ;;
  esac
fi
command -v gh >/dev/null 2>&1 || { echo "需要 gh（brew install gh / scoop install gh）" >&2; exit 1; }
if [ -z "$OWNER" ]; then
  _gh_user_err=$("$MKTEMPBIN")
  if ! OWNER=$(gh api user -q .login 2>"$_gh_user_err"); then
    echo "解析 gh 登录用户名失败（鉴权/网络）：$("$CATBIN" "$_gh_user_err" 2>/dev/null)" >&2
    "$RMBIN" -f "$_gh_user_err"
    exit 3
  fi
  "$RMBIN" -f "$_gh_user_err"
fi
case "$OWNER" in
  ''|*[!A-Za-z0-9_-]*|[!A-Za-z0-9]*)
    echo "--owner / gh api user 解析不合法：${OWNER}" >&2; exit 2 ;;
esac
VER=$("$CATBIN" dist/latest 2>/dev/null || echo "")
[ -n "$VER" ] || { echo "先跑 make release && sh scripts/gen-manifests.sh" >&2; exit 1; }
valid_ver "$VER" || { echo "dist/latest 不是合法版本号（需 X.Y.Z 纯数字三段）：${VER}" >&2; exit 1; }
[ -f packaging/brew/packnest.rb ] && [ -f packaging/scoop/packnest.json ] || {
  echo "缺清单：先跑 sh scripts/gen-manifests.sh" >&2; exit 1; }

echo "owner=${OWNER} version=${VER}"

# 预检（不联网）：**清单里的每个 hash 都必须在 checksums.txt 里**，且 checksums.txt 里的
# 每个归档都必须在清单里。
#
# 为什么是"子集 + 覆盖归档"而不是"完全相等"：1.7 起 checksums.txt 里还有 provenance.json /
# sbom.cdx.json（它们不进 brew/scoop 清单），1.8 发版时就因为这条判据写成了相等而卡住发布。
# 为什么要双向：只查"清单 ⊆ checksums"会放过"某个平台产品忘了进清单"；只查"归档 ⊆ 清单"
# 会放过"清单里混进上一次构建的 hash"（0.8.0 就这么把 tap 覆盖成了旧 hash）。
SUMS="dist/v${VER}/checksums.txt"
[ -f "$SUMS" ] || { echo "缺 ${SUMS}：先跑 make release && sh scripts/gen-manifests.sh" >&2; exit 1; }
# awk/sort 失败不得被管道末端掩盖成「清单不一致」：先取输出并检查工具退出码。
awk_sorted() { # $1=awk 程序 $2=文件
  _as_out=$("$AWKBIN" "$1" "$2") || { echo "awk 读取 ${2} 失败（工具执行错误，不是清单内容不符）" >&2; return 4; }
  printf '%s\n' "$_as_out" | "$SORTBIN" || { echo "sort 失败（awk_sorted）" >&2; return 4; }
}
# grep 取 hash 并排序：仅退出码 1（无匹配）当空集合；退出码 2（读/执行失败）显式报错
# （不得把工具失败误报成「清单里没有 hash / 推送没生效」）。
grep_hashes_sorted() { # $1=描述 [$2...=文件]
  _gh_desc=$1; shift
  _gh_rc=0
  _gh_out=$("$GREPBIN" -hoE '[0-9a-f]{64}' "$@") || _gh_rc=$?
  case "$_gh_rc" in
    0) ;;
    1) _gh_out="" ;;
    *) echo "${_gh_desc}：grep 执行失败（退出码 ${_gh_rc}）" >&2; return 4 ;;
  esac
  printf '%s\n' "$_gh_out" | "$SORTBIN" || { echo "${_gh_desc}：sort 失败" >&2; return 4; }
}
WANT=$(awk_sorted '{print tolower($1)}' "$SUMS") || exit 4
# ARCHIVE_FILES 是 checksums.txt 里列出的归档文件名：成员预检按这份清单逐个核对，缺失/改名直接红。
ARCHIVE_FILES=$(awk_sorted '/packnest_[0-9]/ { n=$2; sub(/^\*/, "", n); print n }' "$SUMS") || exit 4
ARCHIVES=$(awk_sorted '/packnest_[0-9]/ {print tolower($1)}' "$SUMS") || exit 4
GOT=$(grep_hashes_sorted "读取渠清单 hash 失败" packaging/brew/packnest.rb packaging/scoop/packnest.json) || exit 4
if [ "$GOT" != "$ARCHIVES" ]; then
  echo "清单与 ${SUMS} 不一致（推上去用户必踩校验失败）：" >&2
  w=$("$MKTEMPBIN"); g=$("$MKTEMPBIN"); a=$("$MKTEMPBIN"); b=$("$MKTEMPBIN")
  printf '%s\n' "$ARCHIVES" > "$a"; printf '%s\n' "$GOT" > "$b"
  printf '%s\n' "$WANT" > "$w"; printf '%s\n' "$GOT" > "$g"
  "$COMMBIN" -13 "$w" "$g" | "$SEDBIN" 's/^/  只在清单里（checksums 里没有这个 hash）: /' >&2
  "$COMMBIN" -23 "$a" "$b" | "$SEDBIN" 's/^/  归档没进清单: /' >&2
  "$COMMBIN" -13 "$a" "$b" | "$SEDBIN" 's/^/  清单里有 checksums 不认识的 hash: /' >&2
  "$RMBIN" -f "$w" "$g" "$a" "$b"
  echo "先跑 sh scripts/gen-manifests.sh 重新生成" >&2
  exit 1
fi
echo "预检 OK：清单覆盖 checksums.txt 里的全部归档（$(printf '%s\n' "$ARCHIVES" | "$WCBIN" -l | "$TRBIN" -d ' ') 个），且没有多余 hash"

# 纯 shell 逐行精确匹配（不经 PATH grep，防同名命令劫持伪造成员检查结果）。
require_members() { # $1=归档文件 $2=成员清单 $3...=必需成员
  _rm_a=$1; _rm_list=$2; shift 2
  for _rm_f in "$@"; do
    members_have "$_rm_f" "$_rm_list" || { echo "归档 ${_rm_a} 缺成员 ${_rm_f}（打包漏件，拒绝推清单）" >&2; return 1; }
  done
}
members_have() { # $1=期望成员 $2=成员清单
  printf '%s\n' "$2" | {
    while IFS= read -r _m; do
      [ "$_m" = "$1" ] && exit 0
    done
    exit 1
  }
}

# 归档成员预检：按 checksums.txt 列出的 ARCHIVE_FILES 逐个要求本地文件存在并核成员
# （缺 packnest/pk-mcp 或文件缺失/改名都直接红；不再用本地 glob + continue 静默跳过）。
n_arch=0
[ -n "$ARCHIVE_FILES" ] || { echo "${SUMS} 里没有 packnest_* 归档行（清单坏了）" >&2; exit 1; }
# 逐行读（不靠未引号分词），并先锚定白名单：拒绝路径分隔符、隐藏文件、非 [A-Za-z0-9._-] 与未知归档名。
while IFS= read -r af; do
  [ -n "$af" ] || continue
  case "$af" in
    */*|.*|*[!A-Za-z0-9._-]*) echo "checksums.txt 里有非法归档名：${af}（拒绝拼路径）" >&2; exit 1 ;;
  esac
  case "$af" in
    packnest_[0-9]*_*.tar.gz|packnest_[0-9]*_*.zip) ;;
    *) echo "checksums.txt 里有未知归档名：${af}（不跳过成员核对）" >&2; exit 1 ;;
  esac
  a="$("$DIRNAMEBIN" "$SUMS")/$af"
  [ -f "$a" ] || { echo "checksums.txt 列出的归档缺失：${a}（改名或漏构建，拒绝推清单）" >&2; exit 1; }
  n_arch=$((n_arch + 1))
  case "$af" in
    *.zip)
      b=$(sysbin unzip) || { echo "固定系统位置找不到 unzip（/usr/bin/unzip 等），无法核归档成员" >&2; exit 1; }
      members=$("$b" -Z1 "$a") || { echo "读不了归档成员：$a" >&2; exit 1; }
      require_members "$a" "$members" "packnest.exe" "pk-mcp.exe" || exit 1 ;;
    *.tar.gz)
      b=$(sysbin tar) || { echo "固定系统位置找不到 tar（/usr/bin/tar 等），无法核归档成员" >&2; exit 1; }
      members=$("$b" -tzf "$a") || { echo "读不了归档成员：$a" >&2; exit 1; }
      require_members "$a" "$members" "packnest" "pk-mcp" || exit 1 ;;
    *) echo "checksums.txt 里有未知归档名：${af}（不跳过成员核对）" >&2; exit 1 ;;
  esac
done <<AF_EOF
$ARCHIVE_FILES
AF_EOF
echo "预检 OK：${n_arch} 个归档（按 checksums.txt 清单）成员都含 packnest + pk-mcp"

# GUI 清单（如果这次也发了桌面端）：单独对自己的 checksums.txt 核对
GUI_JSON="packaging/scoop/packnest-desktop.json"
GUI_SUMS="dist/gui/checksums.txt"
if [ -f "$GUI_JSON" ]; then
  [ -f "$GUI_SUMS" ] || { echo "有 GUI 清单但缺 ${GUI_SUMS}（先跑 release-gui.sh）" >&2; exit 1; }
  # scoop 清单只覆盖 windows 产物 → 判据是"子集"：清单里的每个 hash 都必须出现在 checksums.txt 里
  want_gui=$(awk_sorted '{print tolower($1)}' "$GUI_SUMS") || exit 4
  got_gui=$(grep_hashes_sorted "读取 GUI 清单 hash 失败" "$GUI_JSON") || exit 4
  _w=$("$MKTEMPBIN"); _g=$("$MKTEMPBIN")
  printf '%s\n' "$want_gui" > "$_w"
  printf '%s\n' "$got_gui" > "$_g"
  bogus=$("$COMMBIN" -13 "$_w" "$_g" || true)
  "$RMBIN" -f "$_w" "$_g"
  if [ -n "$bogus" ]; then
    echo "GUI 清单里有 ${GUI_SUMS} 不认识的 hash（用户 scoop install packnest-desktop 会校验失败）：" >&2
    printf '%s\n' "$bogus" | "$SEDBIN" 's/^/  /' >&2
    exit 1
  fi
  if [ -z "$got_gui" ]; then
    echo "GUI 清单里没有 hash（生成脚本坏了？）" >&2
    exit 1
  fi
  echo "预检 OK：GUI 清单的 hash 都能在 ${GUI_SUMS} 里找到"
fi

# 线上核对：清单必须和"用户真正下载到的文件"一致。本地 dist 自洽不够 ——
# 曾经因为 mac 与 ubuntu 各发一次而出现两套 sha256（见 docs/publishing.md「唯一发布者」）。
# 经 make publish-manifests 调用时 verify-release 已经跑过，用 PK_SKIP_LIVE_CHECK=1 跳过重复下载。
if [ "${PK_SKIP_LIVE_CHECK:-}" != "1" ] && [ "$DRY" -eq 0 ]; then
  sh scripts/verify-release.sh || {
    echo "线上核对 verify-release 失败（详见上方输出：可能是签名/网络/版本指针/哈希不一致）；拒绝推清单" >&2
    exit 1
  }
  echo "线上核对 OK：已发布产物的 sha256 与本地清单一致"
elif [ "${PK_SKIP_LIVE_CHECK:-}" = "1" ] && [ "$DRY" -eq 0 ]; then
  echo "提示：PK_SKIP_LIVE_CHECK=1 → 已跳过线上核对（仅用于 make publish-manifests 在 verify-release 已校验后的重复下载场景）"
fi

# 读远端清单用 git 而不是 raw.githubusercontent：raw 有几十秒到几分钟的 CDN 缓存，
# 会把刚推上去的正确清单误报成"旧"（首发时就这样被坑过）。
remote_hashes() ( # 读远端两处清单里的 sha256（tap 的 .rb + bucket 的 .json），排序输出
  # 必须用子 shell 形式定义：函数内的 trap ... EXIT 只作用于本子 shell，
  # 不会覆盖脚本顶层（line ~335）注册的 "$tap_dir" "$bucket_dir" 清理 trap
  tmp=$("$MKTEMPBIN" -d)
  trap '"$RMBIN" -rf "$tmp"' EXIT HUP INT TERM
  for r in homebrew-packnest scoop-bucket; do
    git clone -q --depth 1 "https://github.com/${OWNER}/$r.git" "$tmp/$r" 2>/dev/null \
      || { "$RMBIN" -rf "$tmp"; return 2; }
  done
  _rh_rc=0
  _rh=$(grep_hashes_sorted "回读远端清单 hash 失败" "$tmp/homebrew-packnest/Formula/packnest.rb" "$tmp/scoop-bucket/bucket/packnest.json") || _rh_rc=$?
  "$RMBIN" -rf "$tmp"
  [ "$_rh_rc" = 0 ] || return "$_rh_rc"
  printf '%s\n' "$_rh"
)

verify_pushed_gui() ( # GUI 清单单独回读（不与 CLI 的 hash 集合混在一起比较）
  [ -f "$GUI_JSON" ] || exit 0
  want=$(grep_hashes_sorted "读取本地 GUI 清单 hash 失败" "$GUI_JSON") || exit 4
  work=$("$MKTEMPBIN" -d)
  trap '"$RMBIN" -rf "$work"' EXIT HUP INT TERM
  i=0; cloned=0
  while [ "$i" -lt 4 ]; do
    "$RMBIN" -rf "$work/b"
    got=""
    _vg_clone=0
    git clone -q --depth 1 "https://github.com/${OWNER}/scoop-bucket.git" "$work/b" 2>/dev/null || _vg_clone=2
    if [ "$_vg_clone" = 0 ]; then
      cloned=1
      if [ -f "$work/b/bucket/packnest-desktop.json" ]; then
        _vg_rc=0
        got=$(grep_hashes_sorted "回读远端 GUI 清单 hash 失败" "$work/b/bucket/packnest-desktop.json") || _vg_rc=$?
        if [ "$_vg_rc" = 4 ]; then "$RMBIN" -rf "$work"; return 4; fi
      fi
      if [ "$got" = "$want" ]; then
        "$RMBIN" -rf "$work"
        echo "远端核对 OK：bucket 里的 packnest-desktop.json 与本地一致"
        return 0
      fi
    fi
    i=$((i + 1))
    sleep 5
  done
  "$RMBIN" -rf "$work"
  if [ "$cloned" = 0 ]; then
    echo "⚠ 无法 clone 远端仓库 scoop-bucket（网络/权限），未能核对 GUI 清单" >&2
    return 2
  fi
  echo "⚠ 远端 GUI 清单与本地不一致（推送没生效，或推的是旧清单）" >&2
  exit 1
)

verify_pushed() { # 推完回读：远端 hash 必须与本地**归档**清单逐条一致（防"推了旧文件"）
  # 注意比的是 $ARCHIVES 而不是 ${WANT}：checksums.txt 里还有 provenance/sbom，它们不进渠道清单。
  i=0; cloned=0
  while [ "$i" -lt 4 ]; do
    _vp_rc=0
    _vp=$(remote_hashes) || _vp_rc=$?
    if [ "$_vp_rc" = 4 ]; then echo "回读远端清单工具执行失败（grep/sort）" >&2; return 4; fi
    if [ "$_vp_rc" = 2 ]; then
      i=$((i + 1)); sleep 5; continue
    fi
    cloned=1
    if [ "$_vp_rc" = 0 ] && [ "$_vp" = "$ARCHIVES" ]; then
      echo "远端核对 OK：tap + bucket 的 hash 与本地清单一致"
      return 0
    fi
    i=$((i + 1)); sleep 5
  done
  if [ "$cloned" = 0 ]; then
    echo "⚠ 无法 clone 远端仓库（网络/权限），未能核对清单" >&2
    return 2
  fi
  echo "⚠ 远端清单与本地不一致（推送没生效，或推的是旧清单）" >&2
  printf '%s\n' "$ARCHIVES" | "$SEDBIN" 's|^|  本地 |' >&2
  return 1
}

repo_view_state() { # $1=repo名：0=存在 1=404 3=查询失败（鉴权/网络）
  _rv_err=$("$MKTEMPBIN")
  if gh repo view "${OWNER}/$1" >/dev/null 2>"$_rv_err"; then
    "$RMBIN" -f "$_rv_err"; return 0
  # 404 桶只认明确的仓库不存在文案（含 gh 的 GraphQL "Could not resolve to a Repository"）；
  # 不能把裸的 "could not resolve" 当 404：DNS 解析失败（could not resolve host）会被误判成仓库不存在。
  elif "$GREPBIN" -qiE 'not found|HTTP 404|could not resolve to a repository' "$_rv_err"; then
    "$RMBIN" -f "$_rv_err"; return 1
  else
    echo "查询仓库 ${OWNER}/$1 失败（鉴权/网络）：$("$CATBIN" "$_rv_err" 2>/dev/null)" >&2
    "$RMBIN" -f "$_rv_err"; return 3
  fi
}

ensure_repo() { # $1=repo名
  _er_rc=0
  repo_view_state "$1" || _er_rc=$?
  case "$_er_rc" in
    0) echo "仓库 ${OWNER}/$1 已存在" ;;
    3) exit 3 ;;
    1)
      echo "创建 ${OWNER}/$1"
      [ "$DRY" -eq 1 ] || gh repo create "${OWNER}/$1" --public \
        --description "packnest 的 $2" >/dev/null ;;
  esac
}

push_dir() ( # $1=repo名 $2=本地待推目录
  work=$("$MKTEMPBIN" -d)
  trap '"$RMBIN" -rf "$work"' EXIT HUP INT TERM
  _pd_rc=0
  repo_view_state "$1" || _pd_rc=$?
  if [ "$_pd_rc" = 3 ]; then exit 3; fi
  if [ "$_pd_rc" = 0 ]; then
    git clone -q "https://github.com/${OWNER}/$1.git" "$work/repo" \
      || { echo "无法 clone 远端仓库 ${OWNER}/$1（网络/权限）" >&2; exit 1; }
  else
    "$MKDIRBIN" -p "$work/repo" && ( cd "$work/repo" && git init -q )
  fi
  "$CPBIN" -R "$2"/. "$work/repo"/
  ( cd "$work/repo"
    git add -A
    git -c user.name="packnest release" -c user.email="release@packnest.invalid" \
      commit -q -m "packnest ${VER}" || echo "无改动，跳过提交"
    git branch -M main
    if [ -n "${GH_TOKEN:-}" ]; then
      git remote set-url origin "https://x-access-token:${GH_TOKEN}@github.com/${OWNER}/$1.git"
    else
      git remote get-url origin >/dev/null 2>&1 || \
        git remote add origin "https://github.com/${OWNER}/$1.git"
    fi
    git push -q -u origin main )
  echo "已推送 ${OWNER}/$1"
)

# 1) Homebrew tap：仓库名必须是 homebrew-<tap>，formula 放 Formula/
tap_dir=$("$MKTEMPBIN" -d); bucket_dir=$("$MKTEMPBIN" -d)
trap '"$RMBIN" -rf "$tap_dir" "$bucket_dir"' EXIT HUP INT TERM
"$MKDIRBIN" -p "$tap_dir/Formula"
"$CPBIN" packaging/brew/packnest.rb "$tap_dir/Formula/packnest.rb"
"$CATBIN" > "$tap_dir/README.md" <<MD
# homebrew-packnest

\`\`\`sh
brew install ${OWNER}/packnest/packnest   # 命令名是 pk
\`\`\`
MD

# 2) Scoop bucket：仓库名任意（这里 scoop-bucket），manifest 放 bucket/
"$MKDIRBIN" -p "$bucket_dir/bucket"
"$CPBIN" packaging/scoop/packnest.json "$bucket_dir/bucket/packnest.json"
if [ -f packaging/scoop/packnest-desktop.json ]; then
  "$CPBIN" packaging/scoop/packnest-desktop.json "$bucket_dir/bucket/packnest-desktop.json"
fi
"$CATBIN" > "$bucket_dir/README.md" <<MD
# scoop-bucket

\`\`\`powershell
scoop bucket add ${OWNER} https://github.com/${OWNER}/scoop-bucket
scoop install packnest   # 命令名 pk / packnest
\`\`\`
MD

ensure_repo homebrew-packnest "Homebrew tap"
ensure_repo scoop-bucket "Scoop bucket"
if [ "$DRY" -eq 1 ]; then
  echo "dry-run：将要推送的文件"
  "$FINDBIN" "$tap_dir" "$bucket_dir" -type f | "$SEDBIN" 's|^|  |'
else
  push_dir homebrew-packnest "$tap_dir"
  push_dir scoop-bucket "$bucket_dir"
  verify_pushed
  verify_pushed_gui
  echo ""
  echo "完成。用户可以："
  echo "  brew install ${OWNER}/packnest/packnest"
  echo "  scoop bucket add ${OWNER} https://github.com/${OWNER}/scoop-bucket && scoop install packnest"
fi
"$RMBIN" -rf "$tap_dir" "$bucket_dir"
