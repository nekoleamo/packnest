#!/bin/sh
# 把 dist/v<版本>/ 的产物传到 gitee release（国内二进制主源，免费）。
#
#   sh scripts/release-gitee.sh [--dry-run] [--tag v0.6.1] [--repo owner/name]
#
# 凭据：GITEE_TOKEN 从环境变量或 ~/.pi/agent/local/secrets.env 读（不打印不入库）。
# 需要 token 勾选 projects / releases 权限。
set -eu
. "$(dirname "$0")/lib/sign.sh"
. "$(dirname "$0")/lib/secrets.sh"

# 固定系统目录只认 python3（不回退 python2）；缺任一工具按校验失败 exit 4，不把解析错误压成空串。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：python3），拒绝继续" >&2; exit 4; }; done; }
PYBIN=$(sysbin python3 || true)
__bins "$PYBIN"

TOKEN_FILE="${PK_SECRETS_FILE:-$HOME/.pi/agent/local/secrets.env}"
DIST="${DIST:-dist}"
REPO="${PK_GITEE_REPO:-null_593_5354/packnest}"
TAG=""
DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --tag) TAG="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

[ -f "$DIST/latest" ] || { echo "先跑 make release" >&2; exit 1; }
VERSION=$(cat "$DIST/latest")
[ -n "$TAG" ] || TAG="v$VERSION"
VER_DIR="$DIST/v$VERSION"
[ -d "$VER_DIR" ] || { echo "找不到 $VER_DIR" >&2; exit 1; }

echo "将发布 ${REPO} ${TAG}（来自 ${VER_DIR}）"
for f in "$VER_DIR"/packnest_* "$VER_DIR"/provenance.json "$VER_DIR"/sbom.cdx.json \
         "$VER_DIR"/checksums.txt "$VER_DIR"/checksums.txt.sig; do
  [ -f "$f" ] || continue
  printf '  %s (%s)\n' "$(basename "$f")" "$(du -h "$f" | cut -f1)"
done
if [ "$DRY" -eq 1 ]; then echo "dry-run：没有上传"; exit 0; fi

TOKEN="${GITEE_TOKEN:-$(secret_from_file "$TOKEN_FILE" GITEE_TOKEN GITEE_ACCESS_TOKEN)}"
[ -n "$TOKEN" ] || { echo "没有 GITEE_TOKEN（${TOKEN_FILE}），或用 GITEE_TOKEN=xxx 临时给" >&2; exit 3; }

api="https://gitee.com/api/v5/repos/$REPO"
resp=$(mktemp)
trap 'rm -f "$resp"' EXIT

# 1) 建 release（已存在则复用）：捕获 HTTP 状态与响应体，解析失败不压成空串
code=$(curl -sS -o "$resp" -w '%{http_code}' --max-time 60 -X POST "$api/releases" \
  -d "access_token=$TOKEN" -d "tag_name=$TAG" -d "name=$TAG" \
  --data-urlencode "body=packnest ${VERSION}（6 平台产物 + provenance.json + sbom.cdx.json + checksums.txt）" -d "target_commitish=main") || code=000
rel_id=""
case "$code" in
  2[0-9][0-9])
    rel_id=$("$PYBIN" -c 'import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(f"JSON 解析失败：{e}", file=sys.stderr)
    raise SystemExit(1)
print((d or {}).get("id") or "")' "$resp") || { echo "建 release 响应解析失败（HTTP ${code}）：$(head -c 200 "$resp" 2>/dev/null)" >&2; exit 3; }
    ;;
  400|409|422)
    echo "建 release 返回 HTTP ${code}（可能已存在），改用按 tag 查询"
    ;;
  401|403)
    echo "建 release 鉴权失败（HTTP ${code}）：$(head -c 200 "$resp" 2>/dev/null)" >&2; exit 3 ;;
  *)
    echo "建 release 失败（HTTP ${code}）：$(head -c 300 "$resp" 2>/dev/null)" >&2; exit 3 ;;
esac
if [ -z "$rel_id" ]; then
  code=$(curl -sS -o "$resp" -w '%{http_code}' --max-time 60 "$api/releases/tags/$TAG") || code=000
  case "$code" in
    2[0-9][0-9])
      rel_id=$("$PYBIN" -c 'import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e:
    print(f"JSON 解析失败：{e}", file=sys.stderr)
    raise SystemExit(1)
print((d or {}).get("id") or "")' "$resp") || { echo "查询 release 响应解析失败（HTTP ${code}）：$(head -c 200 "$resp" 2>/dev/null)" >&2; exit 3; }
      ;;
    404) echo "release $TAG 不存在且创建未成功（HTTP 404）" ;;
    *) echo "查询 release $TAG 失败（HTTP ${code}）：$(head -c 300 "$resp" 2>/dev/null)" >&2; exit 3 ;;
  esac
fi
[ -n "$rel_id" ] || { echo "建 release 失败（token 权限？tag 是否已推送到 gitee？）" >&2; exit 3; }
echo "release id: $rel_id"

# 2) 逐个上传附件：非 2xx 记录失败并最终 exit 3，绝不打印完成
upload_fail=0
for f in "$VER_DIR"/packnest_* "$VER_DIR"/provenance.json "$VER_DIR"/sbom.cdx.json \
         "$VER_DIR"/checksums.txt "$VER_DIR"/checksums.txt.sig; do
  [ -f "$f" ] || continue
  code=$(curl -sS -o "$resp" -w '%{http_code}' --max-time 600 -X POST "$api/releases/$rel_id/attach_files" \
    -F "access_token=$TOKEN" -F "file=@$f") || code=000
  printf '  %-46s %s\n' "$(basename "$f")" "$code"
  case "$code" in
    2[0-9][0-9]) ;;
    *) echo "  上传失败：$(basename "$f")（HTTP ${code}）：$(head -c 300 "$resp" 2>/dev/null)" >&2; upload_fail=1 ;;
  esac
done
[ "$upload_fail" = 0 ] || { echo "有附件上传失败：发布未完成（拒绝打印完成）" >&2; exit 3; }
echo "完成：https://gitee.com/${REPO}/releases/tag/${TAG}"
