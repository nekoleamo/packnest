#!/bin/sh
# 构建并上传 **GUI（pk-desktop）** 的 mac 产物到已发布的 release（gitee + GitHub）。
#
#   sh scripts/release-gui.sh [--dry-run] [--version <guiVersion>]   # --version 必须**完全等于** main.go 的 guiVersion
#   sh scripts/release-gui.sh --prune-only --prune 3 [--dry-run]   # 只回收旧 gui-v*，不构建不上传
#
# 0.12 起界面是纯 Go 原生 UI（无 cgo、无 webview），**五份产物都在本机构建**：
# 4 份交叉编译（Windows/Linux 打裸二进制再 zip/tar.gz）+ 1 份 macOS 原生（.app.zip）。
# CI 的 gui-build 只是冗余校验，不再是非跑不可的一环（旧版要 Windows/Linux 各自的 WebView 工具链，才必须借 CI）。
#
# 产物：dist/gui/packnest-desktop_<ver>_<os>_<arch>.{app.zip,zip,tar.gz}
#
# 挂在**独立的 release tag**（默认 `gui-v<guiVer>`，guiVer 取 cmd/pk-desktop/main.go 的 guiVersion，与 CLI 版本解耦）而不是 CLI 的 `v<cliVer>`：
# release-gui.sh 不做附件级删除（只能整体 --republish；附件级删除接口见 release-gitee.sh 的 attach_files）；GUI 会频繁重发，
# 用一个可整体删除重建的 tag 才不会把旧产物留在同一个 release 里。
set -eu
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
DIST="${DIST-dist}"
# 产物可字节复现（与 CLI 侧 make release 同一口径）：归档内文件 mtime 全钉为 SOURCE_DATE，
# tar 走 `gzip -n`（不写名/时间戳）、zip 用 -X 且按排序后的成员清单打包。同版本重跑两次
# 必须得到同样的 5 份 sha256（只影响新生成产物；不重签也不改已发布的 gui-v1.0.1）。
SRC_DATE="${SOURCE_DATE:-202001010000}"
GITEE_REPO="${PK_GITEE_REPO-null_593_5354/packnest}"
GH_REPO="${PK_GH_REPO-nekoleamo/packnest}"
DRY=0
VER=""
FROM=""   # --from-dir：上传 CI 构建好的产物（不再本机重编）
TAG=""    # 默认 gui-v<ver>；GUI 单独一个 release，便于整体重建
PRUNE=""  # --prune [N]：只保留最近 N 个 gui-v* release（默认 3）。gitee 单仓库附件总量 1GB
PRUNE_ONLY=0 # --prune-only：只做回收（不需要产物、不构建、不上传）
REPUBLISH=0  # --republish：先删掉同名 release 再整套重传（产物重新构建后 hash 会变）
# 显式给出的参数单独记 seen：显式空串是非法配置（exit 2），不得静默回落默认行为
VER_SEEN=0
FROM_SEEN=0
TAG_SEEN=0
PRUNE_SEEN=0
while [ $# -gt 0 ]; do
  # 取参型 flag 为最后一个参数（缺值）时补空串占位：不让 shift 2 在 set -eu 下越界静默退出（rc=1），
  # 值按显式空串走循环后的 seen 校验，以同一文案 exit 2
  case "$1" in
    --version|--from-dir|--tag) [ $# -ge 2 ] || set -- "$1" "" ;;
  esac
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --version) VER="$2"; VER_SEEN=1; shift 2 ;;
    --from-dir) FROM="$2"; FROM_SEEN=1; shift 2 ;;
    --tag) TAG="$2"; TAG_SEEN=1; shift 2 ;;
    --prune) PRUNE="3"; PRUNE_SEEN=1; if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then PRUNE="$2"; shift 2; else shift; fi ;;
    --prune-only) PRUNE_ONLY=1; shift ;;
    --republish) REPUBLISH=1; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
[ "$VER_SEEN" = 0 ] || [ -n "$VER" ] || { echo "--version 不能为空（需 X.Y.Z）" >&2; exit 2; }
[ "$FROM_SEEN" = 0 ] || [ -n "$FROM" ] || { echo "--from-dir 不能为空（需目录路径）" >&2; exit 2; }
[ "$TAG_SEEN" = 0 ] || [ -n "$TAG" ] || { echo "--tag 不能为空（默认 gui-v<版本>）" >&2; exit 2; }
if [ "$PRUNE_SEEN" = 1 ]; then
  case "$PRUNE" in ''|*[!0-9]*) echo "--prune 需要非负整数：${PRUNE}" >&2; exit 2 ;; esac
  # 前导零（08/007）会被 $((...)) 当八进制解析（08 直接报 value too great for base），按校验拒绝
  case "$PRUNE" in 0 | 0*) [ "$PRUNE" = 0 ] || { echo "--prune 不接受前导零：${PRUNE}" >&2; exit 2; } ;; esac
fi
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，含 Git Bash 的 System32/OpenSSH）
. "$_sd/lib/sign.sh"
. "$_sd/lib/secrets.sh"

# load_gitee_token：凭据读入统一口径（与 release-gitee.sh 一致）：
# 文件缺失/不是普通文件/不可读 → exit 3；secret_from_file 返回非 0（缺固定目录工具或读取中途消失）
# 也按凭据类错误 exit 3（不让 set -e 落成与「用法错误」碰撞的 exit 2）。
load_gitee_token() {
  if [ -n "${GITEE_TOKEN:-}" ]; then TOKEN="$GITEE_TOKEN"; return 0; fi
  if [ -n "${PK_SECRETS_FILE+x}" ]; then
    _tf="$PK_SECRETS_FILE"
  elif [ -n "${HOME:-}" ]; then
    _tf="$HOME/.pi/agent/local/secrets.env"
  else
    echo "凭据文件路径未定：HOME 与 PK_SECRETS_FILE 都未设置（设 PK_SECRETS_FILE，或设 GITEE_TOKEN）" >&2
    exit 3
  fi
  [ -n "$_tf" ] || { echo "凭据文件路径未定：PK_SECRETS_FILE 显式为空（或设 GITEE_TOKEN）" >&2; exit 3; }
  [ -e "$_tf" ] || { echo "凭据文件不存在：${_tf}（或设 GITEE_TOKEN）" >&2; exit 3; }
  [ -f "$_tf" ] || { echo "凭据路径不是普通文件（给了目录？）：${_tf}" >&2; exit 3; }
  [ -r "$_tf" ] || { echo "凭据文件不可读（检查属主/权限）：${_tf}" >&2; exit 3; }
  TOKEN=$(secret_from_file "$_tf" GITEE_TOKEN GITEE_ACCESS_TOKEN) || exit 3
  [ -n "$TOKEN" ] || { echo "凭据文件 ${_tf} 里没有 GITEE_TOKEN" >&2; exit 3; }
}

# 只解析本脚本实际调用的文本工具/python（共享 sysbin：固定目录，不经 PATH）；缺任一按校验失败 exit 4。
# 放在 gui_version 首次调用之前（set -u 下未赋值即失败；曾导致默认发布路径/--prune-only 全挂）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：sed/grep/sort/cut/head/tail/tr/wc/basename/dirname/python3/mktemp/rm/mkdir/cp/find/touch/ls/du/xargs/zip/tar/gzip）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
SEDBIN=$(sysbin sed || true); GREPBIN=$(sysbin grep || true); SORTBIN=$(sysbin sort || true)
CUTBIN=$(sysbin cut || true); HEADBIN=$(sysbin head || true); TAILBIN=$(sysbin tail || true); TRBIN=$(sysbin tr || true)
WCBIN=$(sysbin wc || true); BASENAMEBIN=$(sysbin basename || true); DIRNAMEBIN=$(sysbin dirname || true)
PYBIN=$(sysbin python3 || true); MKTEMPBIN=$(sysbin mktemp || true); RMBIN=$(sysbin rm || true)
CPBIN=$(sysbin cp || true); MKDIRBIN=$(sysbin mkdir || true); FINDBIN=$(sysbin find || true); TOUCHBIN=$(sysbin touch || true)
LSBIN=$(sysbin ls || true); DUBIN=$(sysbin du || true); XARGSBIN=$(sysbin xargs || true)
ZIPBIN=$(sysbin zip || true); TARBIN=$(sysbin tar || true); GZIPBIN=$(sysbin gzip || true)
__bins "$SEDBIN" "$GREPBIN" "$SORTBIN" "$CUTBIN" "$HEADBIN" "$TAILBIN" "$TRBIN" "$WCBIN" "$BASENAMEBIN" "$DIRNAMEBIN" \
  "$PYBIN" "$MKTEMPBIN" "$RMBIN" "$CPBIN" "$MKDIRBIN" "$FINDBIN" "$TOUCHBIN" "$LSBIN" "$DUBIN" \
  "$XARGSBIN"
# 上传/查询都走固定目录 curl；测试钩子 PK_CURL_BIN 需同时满足：PK_TEST=1、以路径形式调用
# （非 stdin 管道，$0 不含 / 直接禁用）、PK_CURL_BIN 非空、脚本同目录存在运行时测试哨兵
# .pk-test-curl-hook 且内容为固定锚且非陈旧（>24h 的 kill -9 残留视为不存在，正常仓库检出不存在）。
# 多因子防止生产环境仅控制环境变量就替换固定目录 curl；缺工具 exit 4。
CURLBIN=$(sysbin curl || true)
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
[ -n "$CURLBIN" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }
# 带凭据的 curl：Authorization 头经 stdin 配置传入（不落 argv，ps 看不到 token）
gitee_curl() {
  "$CURLBIN" --config - "$@" <<EOF
header = "Authorization: token $TOKEN"
EOF
}
check_token() {
  case "$1" in
    *'"'*|*\\*|*'
'*) echo "GITEE_TOKEN 含非法字符（引号/反斜杠/换行），拒绝继续" >&2; exit 3 ;;
  esac
}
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
[ -n "$DIST" ] || { echo "DIST 不能为空（默认 dist）" >&2; exit 2; }
valid_repo "$GITEE_REPO" || { echo "PK_GITEE_REPO 必须形如 owner/name：${GITEE_REPO}" >&2; exit 2; }
valid_repo "$GH_REPO" || { echo "PK_GH_REPO 必须形如 owner/name：${GH_REPO}" >&2; exit 2; }
# GUI 自己的版本（与 CLI 解耦，见 cmd/pk-desktop/main.go:30-32：guiVersion 是编译期常量，
# 没有 ldflags 覆盖）。为什么不再回退到 $DIST/latest（2026-12-14 审查，high）：
# 那是 Makefile 写的 **CLI** 版本（当时 1.9.2），会被原样写进 scripts/latest-gui，
# 而已装 GUI 按 `gui-v$VER` 下载产物 → tag 根本不存在，直接 404。
gui_version() {
  "$SEDBIN" -n 's/^[[:space:]]*const[[:space:]]*guiVersion[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
    "$_sd/../cmd/pk-desktop/main.go" 2>/dev/null | "$HEADBIN" -1
}

if [ -z "$VER" ]; then
  VER=$(gui_version || true)
  [ -n "$VER" ] || {
    echo "拿不到 GUI 版本：给 --version <ver>，或在 cmd/pk-desktop/main.go 里找 guiVersion" >&2
    exit 2
  }
fi
valid_ver "$VER" || { echo "--version / guiVersion 必须是纯数字三段 X.Y.Z：${VER}" >&2; exit 2; }
[ -n "$TAG" ] || TAG="gui-v$VER"


# json_py <文件> <id|assets>：严格解析 gitee JSON（解析失败必须非 0 并说明原因，不压成空串）。
json_py() {
  "$PYBIN" -I -c '
import json, sys
path, mode = sys.argv[1], sys.argv[2]
try:
    d = json.load(open(path, encoding="utf-8"))
except Exception as e:
    print(f"JSON 解析失败：{e}", file=sys.stderr)
    raise SystemExit(1)
if not isinstance(d, dict):
    print("JSON 顶层不是对象", file=sys.stderr)
    raise SystemExit(1)
if mode == "id":
    print(d.get("id") or "")
else:
    print("\n".join(a.get("name", "") for a in d.get("assets", [])))
' "$1" "$2"
}

print_api_err() { # $1=前缀 $2=HTTP 码：只报状态码与固定文案，绝不回显远端响应体
  echo "  $1（HTTP $2），响应体已省略" >&2
}

# gui_release_list 读 stdin 的 gitee releases JSON，输出 `tag id`（按版本升序）。
# 抽成独立函数是为了能离线测：喂一段 fixture JSON 就能验证"删哪几个"。
gui_release_list() {
  "$PYBIN" -I -c '
import json, sys
try:
    data = json.load(sys.stdin)
    if not isinstance(data, list):
        raise ValueError("顶层不是数组")
except Exception as e:
    print(f"ERR 列 release 返回非 JSON 数组或解析失败：{e}", flush=True)
    raise SystemExit(1)
rows = [(r.get("tag_name", ""), r.get("id")) for r in data if (r.get("tag_name") or "").startswith("gui-v")]

def key(tag):
    try:
        return tuple(int(x) for x in tag[5:].split("."))
    except Exception:
        return (0,)

for tag, rid in sorted(rows, key=lambda r: key(r[0])):
    print(tag, rid)
'
}

# ── 回收旧 GUI release（配额）──────────────────────────────────────────
# gitee 单仓库附件总量 1GB；GUI 走「删整条 release」回收（`GET /releases/tags/{tag}` 的 assets 不返回附件 id；
# 附件级删除见 release-gitee.sh 的 attach_files 接口）。
# GUI 每版 25-40MB 且重发频繁 → 默认只保留最近 3 个 gui-v*（最新的那个永远保留）。
# 两个远端一起收：只删 gitee 会让"文档里说的 tag"在某些远端 404。
prune_gui() {
  keep="$1"
  case "$keep" in ''|*[!0-9]*) echo "  回收参数需要非负整数：${keep}" >&2; return 2 ;; esac
  case "$keep" in 0 | 0*) [ "$keep" = 0 ] || { echo "  回收参数不接受前导零：${keep}" >&2; return 2; } ;; esac
  echo "回收旧 GUI release（保留最近 ${keep} 个，最新那个永远保留）"
  # 凭据走 Authorization 头（不放 URL 查询串，避免进访问日志/错误输出）；HTTP 码必须 2xx
  _rf=$("$MKTEMPBIN")
  code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 30 "$api/releases?per_page=100&page=1") || code=000
  case "$code" in
    2[0-9][0-9]) ;;
    *) print_api_err "列 release 失败" "$code"; "$RMBIN" -f "$_rf"; return 3 ;;
  esac
  if ! list=$(gui_release_list < "$_rf"); then
    "$RMBIN" -f "$_rf"; echo "  列 release 失败（${list:-解析失败}）：无法回收旧 GUI 版本，按失败退出（不假装回收成功）" >&2; return 3
  fi
  "$RMBIN" -f "$_rf"
  case "$list" in
    ERR*|'') echo "  列 release 失败（${list:-空}）：无法回收旧 GUI 版本，按失败退出（不假装回收成功）" >&2; return 3 ;;
  esac
  total=$(printf '%s\n' "$list" | "$SEDBIN" '/^$/d' | "$WCBIN" -l | "$TRBIN" -d ' ')
  echo "  线上 gui-v* release：${total} 个"
  [ "$total" -gt "$keep" ] || { echo "  不需要回收"; return 0; }
  newest=$(printf '%s\n' "$list" | "$SEDBIN" '/^$/d' | "$TAILBIN" -1 | "$CUTBIN" -d' ' -f1)
  # 只删最旧的 (total-keep) 个；当前 TAG 与最新那个都不碰
  i=0
  printf '%s\n' "$list" | "$SEDBIN" '/^$/d' | while read -r tag rid; do
    i=$((i + 1))
    [ "$i" -le $((total - keep)) ] || break
    [ "$tag" = "$TAG" ] && continue
    [ "$tag" = "$newest" ] && continue
    if [ "$DRY" -eq 1 ]; then
      printf '  dry-run：会删 %s（gitee id=%s）\n' "$tag" "$rid"
      continue
    fi
    code=$(gitee_curl -sS -o /dev/null -w '%{http_code}' -X DELETE "$api/releases/$rid") || code=000
    case "$code" in
      2[0-9][0-9]) printf '  已删 %s（gitee id=%s）→ %s\n' "$tag" "$rid" "$code" ;;
      *) printf '  ⚠ 删除 %s 失败（gitee HTTP %s），拒绝假装成功\n' "$tag" "$code" >&2; return 3 ;;
    esac
    if command -v gh >/dev/null 2>&1; then
      _pgh_err=$("$MKTEMPBIN")
      if gh release view "$tag" --repo "$GH_REPO" >/dev/null 2>"$_pgh_err"; then
        if gh release delete "$tag" --repo "$GH_REPO" --yes >/dev/null 2>&1; then
          printf '  已删 %s（github）\n' "$tag"
        else
          printf '  ⚠ 删不掉 %s（github）\n' "$tag" >&2
        fi
      elif "$GREPBIN" -qiE 'not found|HTTP 404' "$_pgh_err"; then
        :  # 确认远端不存在
      else
        # view 查询失败（鉴权/网络）≠ release 不存在：尝试直接 delete；删成功即已清，报 404 则确实没有，
        # 其余失败明确告警（不静默当作不存在而漏删）
        if gh release delete "$tag" --repo "$GH_REPO" --yes >/dev/null 2>"$_pgh_err"; then
          printf '  已删 %s（github，view 未确认）\n' "$tag"
        elif "$GREPBIN" -qiE 'not found|HTTP 404' "$_pgh_err"; then
          :
        else
          printf '  ⚠ 删除 %s 失败（github 查询/删除均失败，鉴权/网络？）\n' "$tag" >&2
        fi
      fi
      "$RMBIN" -f "$_pgh_err"
    fi
  done
}

# --prune-only：只要回收旧 release（不构建、不上传、不要求产物存在）
if [ "$PRUNE_ONLY" = "1" ]; then
  [ -n "$PRUNE" ] || PRUNE=3
  load_gitee_token
  check_token "$TOKEN"
  api="https://gitee.com/api/v5/repos/$GITEE_REPO"
  prune_gui "$PRUNE"
  exit 0
fi

# ── 版本门禁：必须在任何副作用之前 ────────────────────────
# 写 scripts/latest-gui（受版本控制、也是 GUI 自更新的唯一真源）之后再报版本不一致，
# 就会留下「指针指向不存在的 release」的半更新状态；guiVersion 取不到时更不能静默跳过
# （2026-12-14 审查：fail-open + 校验点太靠后）。--prune-only 已在上面的分支退出，不受此门禁影响。
_gv=$(gui_version || true)
[ -n "$_gv" ] || {
  echo "取不到 cmd/pk-desktop/main.go 的 guiVersion：拒绝继续（写 scripts/latest-gui 会让已装 GUI 去下载不存在的产物）" >&2
  exit 2
}
[ "$_gv" = "$VER" ] || {
  echo "GUI 版本不一致：本次 ${VER}，cmd/pk-desktop/main.go 的 guiVersion=${_gv}" >&2
  echo "  （先改 main.go 的 guiVersion 再发，或 --version 跟着它走）" >&2
  exit 2
}
[ "$TAG" = "gui-v$VER" ] || {
  echo "--tag ${TAG} 与 gui-v${VER} 不一致：GUI 自更新按 gui-v<版本> 下载，会打到不存在的 release" >&2
  echo "  （去掉 --tag，用默认的 gui-v<版本>）" >&2
  exit 2
}

"$MKDIRBIN" -p "$DIST/gui"
build_gui=1
if [ -n "$FROM" ]; then
  [ -d "$FROM" ] || { echo "--from-dir 不是目录: $FROM" >&2; exit 2; }
  if [ "$(cd "$FROM" && pwd -P)" = "$(cd "$DIST/gui" && pwd -P)" ]; then
    # --from-dir 就是 $DIST/gui：产物已在位，直接用，既不拷贝也不许重建
    # （2026-12-15 干跑实锤：之前这里清空 FROM 后又落到下面的 else，
    # build_gui 被重置成 1，对着空目录重建还撞到 `zip error: Nothing to do`）
    echo "产物已在 $DIST/gui，跳过拷贝与构建"
    build_gui=0
  else
    # CI（gui-build.yml）已经构建好五份产物：拷进来直接上传，字节与 CI 一致
    echo "使用预构建产物：${FROM}"
    copied=0
    for f in "$FROM"/*; do
      case "$f" in
        # cp 失败必须立刻中止：`cp … && copied=…` 里的 cp 不是 AND-list 的最后一条，
        # set -e 对它无效（2026-12-15 实测：3 个源里 1 个不可读 → copied=2、脚本 rc=0，
        # 下面 copied>0 守卫照样放行，等于把**缺件的部分产物**当成 CI 全套上传）。
        *.zip|*.tar.gz|*.exe)
          "$CPBIN" "$f" "$DIST/gui"/ || { echo "拷贝失败：${f}（--from-dir 产物不完整，拒绝上传部分产物）" >&2; exit 2; }
          copied=$((copied + 1))
          ;;
      esac
    done
    # 0 个拷贝不能静默继续：会把 $DIST/gui 里的旧产物（或空目录）当成预构建产物上传
    [ "$copied" -gt 0 ] || { echo "--from-dir ${FROM} 里没有 zip/tar.gz/exe 产物：拒绝继续（检查 CI 产物路径）" >&2; exit 2; }
    "$LSBIN" "$DIST/gui" | "$SEDBIN" 's|^|  |'
    build_gui=0
  fi
else
  echo "构建 GUI（pk-desktop ${VER}）"
fi
if [ "${build_gui}" = "1" ]; then
  __bins "$ZIPBIN" "$TARBIN" "$GZIPBIN"
  # macOS：只发 Apple Silicon（2026-11-12 拍板：mac intel/amd64 放弃；Intel Mac 自己 make gui-app）
  app="$DIST/gui/packnest.app"
  "$RMBIN" -rf "$app"
  # 打包逻辑只有一处：cmd/pk-desktop/packaging/build-macos.sh（图标 / Info.plist / 签名都在里面）
  ( cd "$_sd/../cmd/pk-desktop" && sh packaging/build-macos.sh "$VER" arm64 >/dev/null )
  # build-macos.sh 固定把 .app 写到仓库根的 dist/gui；DIST 指到别处（临时输出目录复现验证）
  # 时把它搬过去，否则下面的 "$DIST/gui/packnest.app" 根本不存在。
  # 比较必须先规范化**物理**路径（pwd -P）：DIST=./dist / dist/ / 符号链接别名都归一到同一目录；
  # 用原始字符串比会把刚写出的 .app 当成“要去搬的” rm -rf 掉；cd 失败也不能当“不同目录”信号。
  [ -d "$DIST/gui" ] || { echo "${DIST}/gui 不存在（build-macos.sh 没写出产物？）" >&2; exit 2; }
  if [ -d dist/gui ] && [ "$(cd "$DIST/gui" && pwd -P)" != "$(cd dist/gui && pwd -P)" ]; then
    "$RMBIN" -rf "$app"
    "$CPBIN" -R dist/gui/packnest.app "$app" && "$RMBIN" -rf dist/gui/packnest.app
  fi
  out="$DIST/gui/packnest-desktop_${VER}_darwin_arm64.app.zip"
  "$RMBIN" -f "$out"
  # -depth：先 touch 文件再 touch 目录，否则改完子项又把父目录 mtime 刷回当前时间；
  # 按排序后的成员清单打包（zip -@），不依赖文件系统 readdir 顺序。
  ( cd "$DIST/gui" && "$FINDBIN" packnest.app -depth -exec "$TOUCHBIN" -t "$SRC_DATE" {} + \
      && "$FINDBIN" packnest.app | LC_ALL=C "$SORTBIN" | "$ZIPBIN" -q -X "$("$BASENAMEBIN" "$out")" -@ )
  printf '  %-52s %s\n' "$("$BASENAMEBIN" "$out")" "$("$DUBIN" -h "$out" | "$CUTBIN" -f1)"

  # Windows / Linux：纯 Go，任何一台机器都能交叉编（CGO_ENABLED=0 是项目硬约束）
  for t in windows/amd64 windows/arm64 linux/amd64 linux/arm64; do
    os=${t%/*}; arch=${t#*/}
    tmp="$DIST/gui/pk-desktop"
    ext=""; [ "$os" = windows ] && ext=".exe"
    # Windows 必须 -H windowsgui：否则 go build 默认是控制台子系统，
    # 双击 exe 会先弹一个黑色 cmd 窗口（而且退出后还留在任务栏）。
    ldf="-s -w"; [ "$os" = windows ] && ldf="-s -w -H windowsgui"
    # 按脚本目录锚定 cmd/pk-desktop 与绝对输出路径：非仓库根 cwd 调用也能构建，cd 失败不被说成「构建失败」
    tmp_abs="$(cd "$DIST/gui" && pwd)"
    ( cd "$_sd/../cmd/pk-desktop" || { echo "找不到 $_sd/../cmd/pk-desktop（请确认脚本位于仓库 scripts/ 目录）" >&2; exit 5; };       CGO_ENABLED=0 GOOS=$os GOARCH=$arch \
        go build -trimpath -buildvcs=false -ldflags "$ldf" -o "$tmp_abs/pk-desktop$ext" . ) || { echo "构建 $os/$arch 失败" >&2; exit 5; }
    "$TOUCHBIN" -t "$SRC_DATE" "$tmp$ext"
    if [ "$os" = windows ]; then
      out="$DIST/gui/packnest-desktop_${VER}_${os}_${arch}.zip"
      "$RMBIN" -f "$out"
      ( cd "$DIST/gui" && "$ZIPBIN" -q -X "$("$BASENAMEBIN" "$out")" "pk-desktop.exe" )
    else
      out="$DIST/gui/packnest-desktop_${VER}_${os}_${arch}.tar.gz"
      "$RMBIN" -f "$out"
      # gzip -n：不把名字与当前时间写进 gzip 头（tar -czf 会写，重跑一次 hash 就变）
      # 不用管道：tar 失败会被 gzip 的 0 掩盖；先落临时 tar 并检查退出码，再 gzip -n。
      _tgz_tmp="$DIST/gui/.pk-desktop.tar.tmp.$$"
      "$TARBIN" -cf "$_tgz_tmp" -C "$DIST/gui" pk-desktop || { "$RMBIN" -f "$_tgz_tmp"; echo "tar 打包失败：${out}" >&2; exit 5; }
      "$GZIPBIN" -n -c "$_tgz_tmp" > "$out" || { "$RMBIN" -f "$_tgz_tmp" "$out"; echo "gzip 打包失败：${out}" >&2; exit 5; }
      "$RMBIN" -f "$_tgz_tmp"
    fi
    "$RMBIN" -f "$tmp$ext"
    printf '  %-52s %s\n' "$("$BASENAMEBIN" "$out")" "$("$DUBIN" -h "$out" | "$CUTBIN" -f1)"
  done
fi

# ── 产物齐全门禁：五份必须都在 $DIST/gui、非空，且不许有同版多余残件（都拒绝上传）──
for f in \
  "packnest-desktop_${VER}_darwin_arm64.app.zip" \
  "packnest-desktop_${VER}_windows_amd64.zip" \
  "packnest-desktop_${VER}_windows_arm64.zip" \
  "packnest-desktop_${VER}_linux_amd64.tar.gz" \
  "packnest-desktop_${VER}_linux_arm64.tar.gz"; do
  [ -s "$DIST/gui/$f" ] || { echo "GUI 产物不完整或为空：缺少或 0 字节 $DIST/gui/${f}（五份必须齐全，拒绝上传部分产物）" >&2; exit 2; }
done
for f in "$DIST/gui/packnest-desktop_${VER}_"*; do
  [ -e "$f" ] || continue
  case "$("$BASENAMEBIN" "$f")" in
    packnest-desktop_"${VER}"_darwin_arm64.app.zip|packnest-desktop_"${VER}"_windows_amd64.zip|packnest-desktop_"${VER}"_windows_arm64.zip|packnest-desktop_"${VER}"_linux_amd64.tar.gz|packnest-desktop_"${VER}"_linux_arm64.tar.gz) ;;
    *) echo "GUI 产物目录有多余同版文件：${f}（只允许五份，拒绝上传残件）" >&2; exit 2 ;;
  esac
done

# ── 校验清单 + 发布签名 ────────────────────────────────────────────────
# GUI 产物也要能被独立核对：下载 .app.zip 的人拿 checksums.txt 对 sha256，
# 再拿 checksums.txt.sig 验"清单没被镜像站换过"。签名与 CLI 共用
# scripts/lib/sign.sh（一把密钥、一个发布者）。
gui_artifacts() {
  # 只算**这一版**的产物：dist/gui 里常留着上一版的 zip，混进 checksums.txt 会让
  # 用户拿清单核对当前产物时对不上（也把旧版本重新"发布"了一次）。
  # sort -u：mac 的 .app.zip 同时匹配 *.app.zip 与 *.zip，不去重会算两遍
  "$LSBIN" "$DIST/gui"/packnest-desktop_"${VER}"_*.app.zip "$DIST/gui"/packnest-desktop_"${VER}"_*.zip \
     "$DIST/gui"/packnest-desktop_"${VER}"_*.tar.gz 2>/dev/null | "$SORTBIN" -u || true
}
# 先列清单再算：--from-dir 进来的 CI 产物与本地构建的产物一视同仁
_gui_list=$(gui_artifacts)
[ -n "$_gui_list" ] || { echo "没有 GUI 产物可发布（先构建，或用 --from-dir）" >&2; exit 4; }
# 产物清单已经由上面的五份齐全门禁约束、且空清单在前一行 exit 4 拒绝；这里用 basename+sort -u
# 归一片名（去重，只保留纯文件名，不含路径/空白），随后 cd 进 $DIST/gui 把这份受门禁校验的
# 文件名列表经 xargs 喂给 shasum/sha256sum。
# 旧事故已不可能发生（空清单已提前拒绝，不会出现无参数 shasum 读 stdin 产出 e3b0c… -）。
_gui_names_raw=$(printf '%s\n' "$_gui_list" | "$XARGSBIN" -n1 "$BASENAMEBIN") \
  || { echo "计算 GUI 产物文件名失败：xargs/basename 执行失败" >&2; exit 4; }
_gui_names=$(printf '%s\n' "$_gui_names_raw" | "$SORTBIN" -u) \
  || { echo "排序 GUI 产物文件名失败：sort 执行失败" >&2; exit 4; }
[ -n "$_gui_names" ] || { echo "没有 GUI 产物可算校验和（glob 没匹配到）" >&2; exit 4; }
# shellcheck disable=SC2086
_csums=""
if c=$(sysbin shasum); then
  _csums=$( cd "$DIST/gui" && printf '%s\n' "$_gui_names" | "$XARGSBIN" "$c" -a 256 ) \
    || { echo "系统 shasum 执行失败：${DIST}/gui（哈希工具返回非 0）" >&2; exit 4; }
elif c=$(sysbin sha256sum); then
  _csums=$( cd "$DIST/gui" && printf '%s\n' "$_gui_names" | "$XARGSBIN" "$c" ) \
    || { echo "系统 sha256sum 执行失败：${DIST}/gui（哈希工具返回非 0）" >&2; exit 4; }
else echo "找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）" >&2; exit 4
fi
printf '%s\n' "$_csums" | "$SORTBIN" -k2 > "$DIST/gui/checksums.txt" \
  || { echo "写入 ${DIST}/gui/checksums.txt 失败（sort 返回非 0）" >&2; exit 4; }
# grep -c 退出码：0/1 是正常计数（1=无行）；2 是文件读/工具失败，不能当 0 行
_gc=0; _lines=$("$GREPBIN" -c . "$DIST/gui/checksums.txt") || _gc=$?
case "$_gc" in
  0) ;;
  1) _lines=0 ;;
  *) echo "统计 checksums.txt 行数失败：grep 退出码 ${_gc}" >&2; exit 4 ;;
esac
_gc=0; _expected=$(printf '%s\n' "$_gui_names" | "$GREPBIN" -c .) || _gc=$?
case "$_gc" in
  0) ;;
  1) _expected=0 ;;
  *) echo "统计产物名行数失败：grep 退出码 ${_gc}" >&2; exit 4 ;;
esac
[ "$_lines" = "$_expected" ] || {
  echo "校验和行数不对：应有 ${_expected} 行，实际 ${_lines} 行（先看 $DIST/gui/checksums.txt）" >&2
  exit 4
}
# 版本指针：dry-run 一律不写（这两个文件受版本控制，会让工作树变脏，也可能指向未发布的产物）
if [ "$DRY" -eq 1 ]; then
  echo "dry-run：不写 $DIST/gui/latest 与 scripts/latest-gui（版本指针只由真发版更新）"
else
  echo "版本指针留到全部上传成功后再写（失败不更新 scripts/latest-gui）"
fi
echo "已生成 $DIST/gui/checksums.txt（${_lines} 个产物）"

if [ -n "${PK_SIGNING_KEY:-}" ]; then
  _sign_rc=0
  sign_checksums "$DIST/gui" >/dev/null || _sign_rc=$?
  if [ "$_sign_rc" -ne 0 ]; then
    case "$_sign_rc" in
      2) echo "GUI 签名前置失败（缺固定目录工具或 PK_SIGNING_KEY 不可用；sign_checksums 返回 2）" >&2; exit 4 ;;
      1) echo "GUI 签名失败（ssh-keygen 签名或自验未通过；sign_checksums 返回 1）" >&2; exit 6 ;;
      *) echo "GUI 签名失败（sign_checksums 返回 ${_sign_rc}）" >&2; exit 6 ;;
    esac
  fi
  echo "已签名 $DIST/gui/checksums.txt"
elif [ "$DRY" -eq 1 ]; then
  echo "提示：没有 PK_SIGNING_KEY，dry-run 跳过签名（真发版必须有 .sig）" >&2
else
  echo "缺少 PK_SIGNING_KEY：GUI 产物必须带 checksums.txt.sig（唯一发布者的密钥）" >&2
  exit 6
fi

if [ "$DRY" -eq 1 ]; then echo "dry-run：没有上传"; exit 0; fi

# 上传还是走"本机唯一发布者"：gitee 用 token（凭据文件），GitHub 用 gh
load_gitee_token
check_token "$TOKEN"
api="https://gitee.com/api/v5/repos/$GITEE_REPO"
if [ "$REPUBLISH" = "1" ]; then
  # release-gui.sh 不做附件级删除（只能整体 --republish）：要"重新构建后整套重传"只能删整条 release 再建。
  # 不这么做就会出现"产物是上一批、checksums.txt 是新的"——校验必然对不上（0.12.2 实测踩到）。
  _rf=$("$MKTEMPBIN")
  code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 30 "$api/releases/tags/$TAG") || code=000
  old=""
  case "$code" in
    2[0-9][0-9])
      old=$(json_py "$_rf" id) || { print_api_err "解析旧 release JSON 失败" "$code"; "$RMBIN" -f "$_rf"; exit 3; }
      ;;
    404) ;;
    *) print_api_err "查询旧 release 失败" "$code"; "$RMBIN" -f "$_rf"; exit 3 ;;
  esac
  "$RMBIN" -f "$_rf"
  if [ -n "$old" ]; then
    echo "  --republish: delete gitee release ${TAG} (id=${old})"
    code=$(gitee_curl -sS -o /dev/null -w '%{http_code}' -X DELETE "$api/releases/$old") || code=000
    case "$code" in
      2[0-9][0-9]) echo "  已删旧 gitee release ${TAG}（id=${old}）→ ${code}" ;;
      *) echo "  删除旧 gitee release ${TAG} 失败（HTTP ${code}）：拒绝继续 --republish（否则会复用旧 release）" >&2; exit 3 ;;
    esac
  fi
  if command -v gh >/dev/null 2>&1; then
    _rgv_err=$("$MKTEMPBIN"); _rgd_err=$("$MKTEMPBIN")
    if gh release view "$TAG" --repo "$GH_REPO" >/dev/null 2>"$_rgv_err"; then
      gh release delete "$TAG" --repo "$GH_REPO" --yes --cleanup-tag >/dev/null 2>&1 \
        || { echo "删除旧 GitHub release ${TAG} 失败：拒绝继续 --republish（否则旧附件会残留）" >&2; "$RMBIN" -f "$_rgv_err" "$_rgd_err"; exit 3; }
    elif "$GREPBIN" -qiE 'not found|HTTP 404' "$_rgv_err"; then
      :  # 确认不存在
    else
      # view 查询失败（鉴权/网络）≠ release 不存在：直接尝试删除；删成功即已清理，报 404 则确实没有，
      # 其余失败必须拒绝继续（绝不能静默退化成 --clobber 留下旧平台残件）。
      if gh release delete "$TAG" --repo "$GH_REPO" --yes --cleanup-tag >/dev/null 2>"$_rgd_err"; then
        echo "  --republish: 已删旧 GitHub release ${TAG}（view 未确认，delete 成功）"
      elif "$GREPBIN" -qiE 'not found|HTTP 404' "$_rgd_err"; then
        :
      else
        echo "删除旧 GitHub release ${TAG} 失败（view/delete 均未确认，拒绝继续 --republish）：$("$SEDBIN" -n '1,3p' "$_rgd_err" 2>/dev/null || true)" >&2
        "$RMBIN" -f "$_rgv_err" "$_rgd_err"
        exit 3
      fi
    fi
    "$RMBIN" -f "$_rgv_err" "$_rgd_err"
  fi
fi
_rf=$("$MKTEMPBIN")
code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 30 "$api/releases/tags/$TAG") || code=000
rel_id=""
case "$code" in
  2[0-9][0-9])
    rel_id=$(json_py "$_rf" id) || { print_api_err "解析 gitee release JSON 失败" "$code"; "$RMBIN" -f "$_rf"; exit 3; }
    ;;
  404) ;;
  *) print_api_err "查询 gitee release $TAG 失败" "$code"; "$RMBIN" -f "$_rf"; exit 3 ;;
esac
"$RMBIN" -f "$_rf"
if [ -z "$rel_id" ]; then
  # 不存在就建：GUI 单独一个 release，之后要整体重发可以先删掉它（API 支持删 release）
  _rf=$("$MKTEMPBIN")
  code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 30 -X POST "$api/releases" \
    --data-urlencode "tag_name=$TAG" \
    --data-urlencode "name=$TAG" --data-urlencode "body=packnest GUI ${VER} (requires pk CLI)" \
    --data-urlencode "target_commitish=main") || code=000
  case "$code" in
    2[0-9][0-9]) ;;
    *) print_api_err "建 gitee release $TAG 失败" "$code"; "$RMBIN" -f "$_rf"; exit 3 ;;
  esac
  rel_id=$(json_py "$_rf" id) || { print_api_err "解析建 release 响应失败" "$code"; "$RMBIN" -f "$_rf"; exit 3; }
  "$RMBIN" -f "$_rf"
  echo "  建 GUI release $TAG → $code (id=$rel_id)"
fi
[ -n "$rel_id" ] || { echo "gitee 上建/找 release $TAG 失败（token 权限？）" >&2; exit 3; }
# release-gui.sh 不做附件级删除（只能整体 --republish；接口见 release-gitee.sh 的 attach_files）：
# 所以上传前先查一遍，同名直接跳过，避免同名重复累积。
_rf=$("$MKTEMPBIN")
code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 30 "$api/releases/tags/$TAG") || code=000
case "$code" in
  2[0-9][0-9]) ;;
  *) print_api_err "查询已上传附件失败" "$code"; "$RMBIN" -f "$_rf"; exit 3 ;;
esac
existing=$(json_py "$_rf" assets) || { print_api_err "解析附件列表失败" "$code"; "$RMBIN" -f "$_rf"; exit 3; }
"$RMBIN" -f "$_rf"
upload_fail=0
for f in "$DIST/gui/packnest-desktop_${VER}"_*.zip "$DIST/gui/packnest-desktop_${VER}"_*.tar.gz \
         "$DIST/gui/checksums.txt" "$DIST/gui/checksums.txt.sig"; do
  [ -f "$f" ] || continue
  if printf '%s\n' "$existing" | "$GREPBIN" -qx "$("$BASENAMEBIN" "$f")"; then
    printf '  gitee  %-46s 已存在，跳过\n' "$("$BASENAMEBIN" "$f")"
    continue
  fi
  _rf=$("$MKTEMPBIN")
  code=$(gitee_curl -sS -o "$_rf" -w '%{http_code}' --max-time 300 -X POST "$api/releases/$rel_id/attach_files" \
    -F "file=@$f") || code=000
  printf '  gitee  %-46s %s\n' "$("$BASENAMEBIN" "$f")" "$code"
  case "$code" in
    2[0-9][0-9]) ;;
    *) print_api_err "上传失败：$("$BASENAMEBIN" "$f")" "$code"; upload_fail=1 ;;
  esac
  "$RMBIN" -f "$_rf"
done
[ "$upload_fail" = 0 ] || { echo "有附件上传失败：发布未完成（拒绝打印完成）" >&2; exit 3; }
if command -v gh >/dev/null 2>&1; then
  # GitHub API 偶尔 EOF：建 release / 上传都重试几次
  n=0
  ok=0
  _gherr=$("$MKTEMPBIN")
  while [ "$n" -lt 5 ]; do
    if gh release view "$TAG" --repo "$GH_REPO" >/dev/null 2>&1; then ok=1; break; fi
    n=$((n + 1))
    if gh release create "$TAG" --repo "$GH_REPO" --title "$TAG" \
      --notes "packnest GUI ${VER} (requires pk CLI)" >/dev/null 2>"$_gherr"; then ok=1; break; fi
    sleep 8
  done
  if [ "$ok" != 1 ]; then
    echo "GitHub 建/查 release ${TAG} 失败（重试 ${n} 次，鉴权/网络？）：$("$SEDBIN" -n '1,5p' "$_gherr" 2>/dev/null || true)" >&2
    "$RMBIN" -f "$_gherr"
    exit 3
  fi
  "$RMBIN" -f "$_gherr"
  # 只传**真实存在**的产物：直接写通配符时，某个平台还没构建（例如只在本机打了 mac）
  # 会让整条 gh 命令每次都失败，最后却照样打印"已上传"（0.10.3 就这样丢过 GitHub 附件）。
  set --
  for f in "$DIST/gui/packnest-desktop_${VER}"_*.zip "$DIST/gui/packnest-desktop_${VER}"_*.tar.gz \
           "$DIST/gui/checksums.txt" "$DIST/gui/checksums.txt.sig"; do
    if [ -f "$f" ]; then set -- "$@" "$f"; fi
  done
  [ "$#" -gt 0 ] || { echo "没有可上传的 GUI 产物（先构建或 --from-dir）" >&2; exit 4; }
  n=0
  ok=0
  until [ "$ok" = 1 ]; do
    if gh release upload "$TAG" --repo "$GH_REPO" --clobber "$@"; then ok=1; break; fi
    n=$((n + 1)); [ "$n" -le 5 ] || break
    sleep 8
  done
  [ "$ok" = 1 ] || { echo "GitHub 上传失败（重试 $n 次）：$*" >&2; exit 5; }
  printf '%s\n' "$@" | "$SEDBIN" 's|^|  github  |'
  echo "已上传 GitHub Releases（${TAG}）"
fi

# 版本指针：只有本机构建/拷贝并全部上传成功后才写（上面任一失败已 exit 非 0）
printf '%s\n' "$VER" > "$DIST/gui/latest"   # verify-release --gui / gen-manifests 靠它取版本
printf '%s\n' "$VER" > "$_sd/../scripts/latest-gui"  # GUI 版本的单一真源（GUI 的"检查更新"读它；记得提交）

if [ -n "$PRUNE" ] && [ "$PRUNE_ONLY" != "1" ]; then
  prune_gui "$PRUNE"
fi

echo "完成。用户：下载 zip → 解压 → open packnest.app（首次启动 macOS 会问权限）"
