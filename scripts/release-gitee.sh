#!/bin/sh
# 把 dist/v<版本>/ 的产物传到 gitee release（国内二进制主源，免费）。
#
#   sh scripts/release-gitee.sh [--dry-run] [--repo owner/name]
#   （--tag 默认 v<dist/latest>，只允许与 dist/latest 一致，不等/非法一律 exit 2）
#
# 凭据：GITEE_TOKEN 从环境变量或 ~/.pi/agent/local/secrets.env 读（不打印不入库）。
# 需要 token 勾选 projects / releases 权限。
set -eu
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，白名单见该文件）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
_sd_abs=$(cd "$_sd" 2>/dev/null && pwd) || _sd_abs=$_sd
. "$_sd/lib/sign.sh"
. "$_sd/lib/secrets.sh"

# 固定系统目录只认 python3（不回退 python2）；缺任一工具按校验失败 exit 4，不把解析错误压成空串。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：python3/mktemp/rm/cat/basename/du/cut）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
PYBIN=$(sysbin python3 || true)
MKTEMPBIN=$(sysbin mktemp || true); RMBIN=$(sysbin rm || true); CATBIN=$(sysbin cat || true)
BASENAMEBIN=$(sysbin basename || true); DUBIN=$(sysbin du || true); CUTBIN=$(sysbin cut || true)
__bins "$PYBIN" "$MKTEMPBIN" "$RMBIN" "$CATBIN" "$BASENAMEBIN" "$DUBIN" "$CUTBIN"
# 上传/查询都走固定目录 curl；测试钩子 PK_CURL_BIN 需同时满足：PK_TEST=1、
# 以路径形式调用（非 stdin 管道）、脚本同目录存在运行时测试哨兵 .pk-test-curl-hook
# 且内容锚匹配且非陈旧（>24h 的 kill -9 残留视为不存在），防仅控环境变量替换 curl（否则被替换二进制能经 stdin 拿到 GITEE_TOKEN），缺工具 exit 4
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
[ -n "$CURLBIN" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }

valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
shq() { # POSIX 单引号 shell 引用（内部 ' → '\''），把可粘贴命令里的路径包成字面量
  _q_in=$1; _q_out=
  while :; do
    case "$_q_in" in
      *"'"*)
        _q_head=${_q_in%%\'*}
        _q_out="${_q_out}${_q_head}'\\''"
        _q_in=${_q_in#*"'"} ;;
      *) printf "'%s'" "${_q_out}${_q_in}"; return 0 ;;
    esac
  done
}
valid_repo() { # owner/name：只允许字母数字与 _.-，拒路径分隔/查询串/空白与纯点段（"."/".." 会成 URL 路径遍历）
  case "$1" in */*) ;; *) return 1 ;; esac
  _o=${1%%/*}; _n=${1#*/}
  case "$_o" in ''|.|..|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  case "$_n" in ''|.|..|*/*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  return 0
}
print_api_err() { # $1=前缀 $2=HTTP 码：只报状态码与固定文案，绝不回显远端响应体
  echo "$1（HTTP $2），响应体已省略" >&2
}

if [ -n "${PK_SECRETS_FILE+x}" ]; then
  TOKEN_FILE="$PK_SECRETS_FILE"
elif [ -n "${HOME:-}" ]; then
  TOKEN_FILE="$HOME/.pi/agent/local/secrets.env"
else
  TOKEN_FILE=""
  TOKEN_FILE_NO_HOME=1   # HOME 也未设：凭据加载时报明成因（exit 3，不在 set -eu 下崩在 shell 层）
fi
DIST="${DIST-dist}"
REPO="${PK_GITEE_REPO-null_593_5354/packnest}"
TAG=""
DRY=0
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

[ -n "$DIST" ] || { echo "DIST 不能为空（默认 dist）" >&2; exit 2; }
# 显式非法参数先报 exit 2：不能因 dist 缺失（exit 1）掩盖参数校验
valid_repo "$REPO" || { echo "--repo / PK_GITEE_REPO 必须形如 owner/name：${REPO}" >&2; exit 2; }
[ "$TAG_SEEN" = 0 ] || [ -n "$TAG" ] || { echo "--tag 不能为空（默认 v<版本>）" >&2; exit 2; }
if [ -n "$TAG" ]; then
  case "$TAG" in v[0-9]*) ;; *) echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2 ;; esac
  valid_ver "${TAG#v}" || { echo "--tag 必须是 vX.Y.Z：${TAG}" >&2; exit 2; }
fi
# 只认非负整数（允许 0 = 不清理）：非法值不能静默回落默认 2 去删旧版本附件；
# 校验必须在 dist 缺失检查、--dry-run 早退与任何网络请求之前（否则 exit 1 会掩盖参数错误），
# 非法配置不留下远端副作用。
# 用 ${VAR-2}（不是 :-）：只在未设置时取默认，显式设空串算非法值 → exit 2
KEEP="${PK_GITEE_KEEP_RELEASES-2}"
case "$KEEP" in ''|*[!0-9]*) echo "PK_GITEE_KEEP_RELEASES 必须是非负整数（0 = 不清理）：${KEEP}" >&2; exit 2 ;; esac
[ -f "$DIST/latest" ] || { echo "先跑 make release" >&2; exit 1; }
VERSION=$("$CATBIN" "$DIST/latest")
valid_ver "$VERSION" || { echo "$DIST/latest 不是合法版本号（需 X.Y.Z 纯数字三段）：${VERSION}" >&2; exit 1; }
VER_DIR="$DIST/v$VERSION"
if [ ! -d "$VER_DIR" ]; then
  if [ -e "$VER_DIR" ]; then echo "$VER_DIR 不是目录（dist/v<版本> 应是产物目录）" >&2; else echo "找不到 $VER_DIR" >&2; fi
  exit 1
fi
[ -n "$TAG" ] || TAG="v$VERSION"
[ "$TAG" = "v$VERSION" ] || { echo "--tag ${TAG} 与 dist/latest 版本 v${VERSION} 不一致" >&2; exit 2; }

echo "将发布 ${REPO} ${TAG}（来自 ${VER_DIR}）"
for f in "$VER_DIR"/packnest_* "$VER_DIR"/provenance.json "$VER_DIR"/sbom.cdx.json \
         "$VER_DIR"/checksums.txt "$VER_DIR"/checksums.txt.sig; do
  [ -f "$f" ] || continue
  printf '  %s (%s)\n' "$("$BASENAMEBIN" "$f")" "$("$DUBIN" -h "$f" | "$CUTBIN" -f1)"
done
if [ "$DRY" -eq 1 ]; then echo "dry-run：没有上传"; exit 0; fi

if [ -z "${GITEE_TOKEN:-}" ]; then
  if [ -z "$TOKEN_FILE" ]; then
    if [ "${TOKEN_FILE_NO_HOME:-0}" = 1 ]; then
      echo "凭据文件路径未定：HOME 与 PK_SECRETS_FILE 都未设置（设 PK_SECRETS_FILE，或设 GITEE_TOKEN 临时给）" >&2
    else
      echo "凭据文件不存在：（PK_SECRETS_FILE 不能为空，或设 GITEE_TOKEN 临时给）" >&2
    fi
    exit 3
  fi
  [ -e "$TOKEN_FILE" ] || { echo "凭据文件不存在：${TOKEN_FILE}（或设 GITEE_TOKEN 临时给）" >&2; exit 3; }
  [ -f "$TOKEN_FILE" ] || { echo "凭据路径不是普通文件（给了目录？）：${TOKEN_FILE}" >&2; exit 3; }
  [ -r "$TOKEN_FILE" ] || { echo "凭据文件不可读（检查属主/权限）：${TOKEN_FILE}" >&2; exit 3; }
  # T1 可选加固：凭据路径被指到符号链接/权限过宽时提示（不阻断，保持现有凭据布局可用）
  _tf_warn=$("$PYBIN" -I -c 'import os, stat, sys
p = sys.argv[1]
st = os.lstat(p)
if stat.S_ISLNK(st.st_mode):
    print("凭据路径是符号链接（确认指向可信文件且权限 0600）")
elif stat.S_IMODE(st.st_mode) & 0o077:
    print("凭据文件权限过宽（%03o，建议 chmod 600）" % stat.S_IMODE(st.st_mode))' "$TOKEN_FILE" 2>/dev/null || true)
  [ -z "$_tf_warn" ] || echo "警告：${_tf_warn}：${TOKEN_FILE}" >&2
  # 捕住 secret_from_file 的返回（缺固定目录工具/文件中途消失 → 2），按凭据类错误 exit 3，
  # 不让 set -e 把它变成与「用法错误」碰撞的 exit 2
  TOKEN=$(secret_from_file "$TOKEN_FILE" GITEE_TOKEN GITEE_ACCESS_TOKEN) || exit 3
else
  TOKEN="$GITEE_TOKEN"
fi
[ -n "$TOKEN" ] || { _diag="sh -c $(shq '. "$1/lib/secrets.sh"; secret_diagnose "$2"') _ $(shq "$_sd_abs") $(shq "$TOKEN_FILE")"; echo "凭据文件 ${TOKEN_FILE} 里没有 GITEE_TOKEN（或设 GITEE_TOKEN=xxx）；查看键名：${_diag}" >&2; exit 3; }
# 凭据不落 argv：经 curl --config stdin / 内嵌 python 从 stdin 管道读 token
# （令牌不得含破坏配置行或 heredoc 展开的引号/反斜杠/换行/美元符/反引号）
case "$TOKEN" in
  *'"'*|*\\*|*'
'*|*'$'*|*'`'*) echo "GITEE_TOKEN 含非法字符（引号/反斜杠/换行/美元符/反引号），拒绝继续" >&2; exit 3 ;;
esac
gitee_curl() {
  "$CURLBIN" --config - "$@" <<EOF
header = "Authorization: token $TOKEN"
EOF
}

api="https://gitee.com/api/v5/repos/$REPO"
resp=$("$MKTEMPBIN")
_scriptf=$("$MKTEMPBIN")
trap '"$RMBIN" -f "$resp" "$_scriptf"' EXIT

# 1) 建 release（已存在则复用）：捕获 HTTP 状态与响应体，解析失败不压成空串
code=$(gitee_curl -sS -o "$resp" -w '%{http_code}' --max-time 60 -X POST "$api/releases" \
  -d "tag_name=$TAG" -d "name=$TAG" \
  --data-urlencode "body=packnest ${VERSION}（6 平台产物 + provenance.json + sbom.cdx.json + checksums.txt）" -d "target_commitish=main") || code=000
rel_id=""
case "$code" in
  2[0-9][0-9])
    rel_id=$("$PYBIN" -I -c 'import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(f"JSON 解析失败：{e}", file=sys.stderr)
    raise SystemExit(1)
print((d or {}).get("id") or "")' "$resp") || { print_api_err "建 release 响应解析失败" "$code"; exit 3; }
    ;;
  400|409|422)
    echo "建 release 返回 HTTP ${code}（可能已存在），改用按 tag 查询"
    ;;
  401|403)
    print_api_err "建 release 鉴权失败" "$code"; exit 3 ;;
  *)
    print_api_err "建 release 失败" "$code"; exit 3 ;;
esac
if [ -z "$rel_id" ]; then
  code=$("$CURLBIN" -sS -o "$resp" -w '%{http_code}' --max-time 60 "$api/releases/tags/$TAG") || code=000
  case "$code" in
    2[0-9][0-9])
      rel_id=$("$PYBIN" -I -c 'import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(f"JSON 解析失败：{e}", file=sys.stderr)
    raise SystemExit(1)
print((d or {}).get("id") or "")' "$resp") || { print_api_err "查询 release 响应解析失败" "$code"; exit 3; }
      ;;
    404) echo "release $TAG 不存在且创建未成功（HTTP 404）" ;;
    *) print_api_err "查询 release $TAG 失败" "$code"; exit 3 ;;
  esac
fi
[ -n "$rel_id" ] || { echo "建 release 失败（token 权限？tag 是否已推送到 gitee？）" >&2; exit 3; }
# API 返回的 id 必须是纯数字，否则拒绝拼进后续 URL（防路径/查询串注入）
case "$rel_id" in *[!0-9]*) echo "建/查 release 返回的 id 非法（应为数字），拒绝继续" >&2; exit 3 ;; esac
echo "release id: $rel_id"

# 2) 上传前自愈 + 清配额（Gitee 免费仓附件总配额 1 GB，一次发布 ~100 MiB ⇒ 十几个版本就满）：
#    - 本 Release 上已有同名附件（Gitee attach_files 同名不替换，重跑会叠重复件）先删再传
#    - 跨 Release 只留最近 PK_GITEE_KEEP_RELEASES 个版本的附件（默认 2；0 = 不清理）；
#      只删附件不删 Release 页（旧版本说明页还在，附件去 GitHub 下）
#    必须在上传之前：配额满了当前版本直接 HTTP 400 传不上去。
NAMES=""
for f in "$VER_DIR"/packnest_* "$VER_DIR"/provenance.json "$VER_DIR"/sbom.cdx.json \
         "$VER_DIR"/checksums.txt "$VER_DIR"/checksums.txt.sig; do
  [ -f "$f" ] || continue
  NAMES="${NAMES}$("$BASENAMEBIN" "$f")
"
done
# token 不经环境变量/argv/磁盘：内嵌 Python 脚本落 0600 临时文件，token 走 stdin 管道传入
"$CATBIN" > "$_scriptf" <<'PY'
import json, os, subprocess, sys, time

curl = os.environ["PK_GC_CURL"]
api = os.environ["PK_GC_API"]
rel = os.environ["PK_GC_REL"]
tag = os.environ["PK_GC_TAG"]
raw_keep = os.environ.get("PK_GC_KEEP", "")
names = {n for n in os.environ.get("PK_GC_NAMES", "").split("\n") if n}


def die(msg):
    print(msg, file=sys.stderr)
    sys.exit(3)


# token 从 stdin 管道读入（shell 侧已拒引号/反斜杠/换行/美元符/反引号；不落盘不进 argv）
try:
    token = sys.stdin.read().strip()
except OSError:
    token = ""
if not token:
    die("未从 stdin 读到 GITEE_TOKEN，拒绝继续")


def safe(v, n=80):
    # 远端可控字段（附件名 / tag_name）回显前白名单化：只留 [A-Za-z0-9._-]，
    # 其余换 '?' 并截断（防终端转义序列注入）
    s = v if isinstance(v, str) else ("" if v is None else str(v))
    out = "".join(c if (c.isascii() and (c.isalnum() or c in "._-")) else "?" for c in s)
    return out[:n]


def ascii_digits(s):
    # 只认 ASCII 0-9：str.isdigit() 会放行全角/其它 Unicode 数字（int() 也可能接受），
    # 拼进 URL 或被当版本号解析都会出偏差；与 shell 侧 case [0-9] 口径对齐
    return s.isascii() and s.isdigit()


def as_id(v):
    # API 返回的 id 必须是纯数字，否则拒绝拼进 URL（防路径/查询串注入）
    if isinstance(v, bool):
        return None
    s = str(v) if isinstance(v, int) else (v if isinstance(v, str) else None)
    if not s or not ascii_digits(s):
        return None
    return s


# 配置不合法不回落默认值（回落会直接删旧版本附件）；shell 侧已校验，这里兜底
if not ascii_digits(raw_keep):
    die("PK_GITEE_KEEP_RELEASES 非法：%r（需非负整数，0 = 不清理）" % raw_keep)
keep = int(raw_keep)
rel = as_id(rel)
if rel is None:
    die("release id 非法（拒绝拼入 URL）")


def call(url, method="GET"):
    # 同时取 HTTP 状态码与响应体：-w 在输出末尾追加 3 位状态码，最后 3 位即码；
    # 429/5xx/curl 失败最多 3 次尝试（退避 1s、2s），正常路径不 sleep；
    # 全败时返回 code=-1（网络失败）或末次非 2xx 码，由调用方 die
    code, body, delay = -1, "", 1
    for attempt in range(3):
        p = subprocess.run([curl, "--config", "-", "-sS", "--max-time", "60",
                            "-w", "%{http_code}", "-X", method, url],
                           input='header = "Authorization: token %s"\n' % token,
                           capture_output=True, encoding="utf-8", errors="replace")
        out = p.stdout or ""
        raw_code, body = out[-3:], out[:-3]
        code = int(raw_code) if p.returncode == 0 and ascii_digits(raw_code) else -1
        if code >= 0 and code != 429 and not 500 <= code < 600:
            return code, body
        if attempt < 2:
            time.sleep(delay)
            delay *= 2
    return code, body


def call_json(url, what):
    code, body = call(url)
    if code < 0:
        die("%s：网络失败（curl 未能取到状态码）" % what)
    if not 200 <= code < 300:
        die("%s（HTTP %s），响应体已省略" % (what, code))
    try:
        d = json.loads(body)
    except Exception:
        die("%s，响应解析失败（HTTP %s）" % (what, code))
    return d, code


def attachments(rid):
    a, code = call_json("%s/releases/%s/attach_files" % (api, rid), "列附件失败")
    if not isinstance(a, list):
        die("列附件响应格式异常（HTTP %s）" % code)
    return a


def delete_attach(rid, aid):
    code, _ = call("%s/releases/%s/attach_files/%s" % (api, rid, aid), "DELETE")
    if code == 404:
        return  # 幂等：附件已被删（并发/手工删过）视为成功
    if code < 0:
        die("删除附件失败：网络失败（curl 未能取到状态码）")
    if not 200 <= code < 300:
        die("删除附件失败（HTTP %s），响应体已省略" % code)


def vkey(t):
    if not t or not t.startswith("v"):
        return None
    parts = t[1:].split(".")
    if len(parts) != 3 or not all(ascii_digits(p) for p in parts):
        return None
    return tuple(int(p) for p in parts)


def list_releases():
    # per_page 上限 100：逐页取到某页不足 100 条为止（上限 50 页，防 API 忽略 page 参数死循环）
    out = []
    for page in range(1, 51):
        d, code = call_json("%s/releases?per_page=100&page=%d" % (api, page), "列 release 失败")
        if not isinstance(d, list):
            die("列 release 响应格式异常（HTTP %s）" % code)
        out.extend(d)
        if len(d) < 100:
            return out
    die("列 release 分页超过 50 页（每页 100 条），拒绝继续")


# a) 本 Release 同名附件先删（保证重跑不叠重复件）
for a in attachments(rel):
    if not isinstance(a, dict) or a.get("name") not in names:
        continue
    aid = as_id(a.get("id"))
    if aid is None:
        die("附件 id 非法（拒绝拼入 URL）")
    delete_attach(rel, aid)
    print("  清理本 Release 同名旧附件：%s" % safe(a.get("name")))

# b) 跨 Release 清理旧版本附件（只保留最近 keep 个版本 + 当前 tag）
if keep > 0:
    rels = list_releases()
    valid = []
    for r in rels:
        if not isinstance(r, dict) or not vkey(r.get("tag_name")):
            continue
        rid = as_id(r.get("id"))
        if rid is None:
            die("release id 非法（拒绝拼入 URL）")
        valid.append((rid, r["tag_name"]))
    valid.sort(key=lambda x: vkey(x[1]), reverse=True)
    keep_tags = {t for _, t in valid[:keep]} | {tag}
    for rid, t in valid:
        if t in keep_tags:
            continue
        atts = attachments(rid)
        aids = []
        for a in atts:
            if not isinstance(a, dict):
                die("附件响应格式异常")
            aid = as_id(a.get("id"))
            if aid is None:
                die("附件 id 非法（拒绝拼入 URL）")
            aids.append(aid)
        if aids:
            print("  将清理旧版本附件：%s（%d 件，Release 页保留）" % (safe(t), len(aids)))
        for aid in aids:
            delete_attach(rid, aid)
PY
_gc_rc=0
printf '%s\n' "$TOKEN" | PK_GC_API="$api" PK_GC_REL="$rel_id" PK_GC_TAG="$TAG" PK_GC_KEEP="$KEEP" \
  PK_GC_NAMES="$NAMES" PK_GC_CURL="$CURLBIN" "$PYBIN" -I "$_scriptf" || _gc_rc=$?
"$RMBIN" -f "$_scriptf"
if [ "$_gc_rc" != 0 ]; then
  if [ "$_gc_rc" = 3 ]; then exit 3; fi
  echo "清理阶段异常中止（退出码 ${_gc_rc}）" >&2
  exit 1
fi

# 3) 逐个上传附件：非 2xx 记录失败并最终 exit 3，绝不打印完成
upload_fail=0
for f in "$VER_DIR"/packnest_* "$VER_DIR"/provenance.json "$VER_DIR"/sbom.cdx.json \
         "$VER_DIR"/checksums.txt "$VER_DIR"/checksums.txt.sig; do
  [ -f "$f" ] || continue
  code=$(gitee_curl -sS -o "$resp" -w '%{http_code}' --max-time 600 -X POST "$api/releases/$rel_id/attach_files" \
    -F "file=@$f") || code=000
  printf '  %-46s %s\n' "$("$BASENAMEBIN" "$f")" "$code"
  case "$code" in
    2[0-9][0-9]) ;;
    *)
      # 响应体不打印（防泄漏），但本地读一眼判断是不是配额满（Gitee 回 400 + {"message":"…超出仓库附件配额：1 GB"}）
      if "$PYBIN" -I -c 'import sys;d=open(sys.argv[1],"rb").read();sys.exit(0 if "配额" in d.decode("utf-8","ignore") else 1)' "$resp" 2>/dev/null; then
        echo "  上传失败：$("$BASENAMEBIN" "$f")（HTTP ${code}）—— Gitee 仓库附件配额已满（清理旧版本附件后重跑；PK_GITEE_KEEP_RELEASES 控制保留版本数）" >&2
      else
        print_api_err "  上传失败：$("$BASENAMEBIN" "$f")" "$code"
      fi
      upload_fail=1 ;;
  esac
done
[ "$upload_fail" = 0 ] || { echo "有附件上传失败：发布未完成（拒绝打印完成）" >&2; exit 3; }
echo "完成：https://gitee.com/${REPO}/releases/tag/${TAG}"
