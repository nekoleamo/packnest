#!/bin/sh
# pk-mcp 协议冒烟（全自动、离线）：printf 管道喂 initialize → notifications/initialized →
# tools/list → tools/call(pk_list)，用固定目录的 python3 解析 JSON 断言：协议版本回显、
# serverInfo.version **精确等于**期望版本、10 个 tool 名称集合与 inputSchema、结果结构与 exit 0。
#
# 被测二进制优先级（先真产物，后开发现编）：
#   1. 显式 PK_MCP_BIN + PK_BIN（CI 解包发布产物后直接喂进来）
#   2. dist/v<ver>/packnest_<ver>_<os>_<arch>.{tar.gz,zip}（本机刚 make release 的官方归档）
#   3. 源码现编（带 -X main.Version 对齐期望版本；归档漏打/打坏只有 1、2 测得到）
# 期望版本：PK_VERSION > scripts/latest（发版真源）。
# 用法：sh scripts/mcp-smoke.sh（或 make 里单独跑）
set -eu
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
cd "$_sd/.."
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（白名单见该文件）
. scripts/lib/sign.sh

# 只解析本脚本实际调用的文本工具/python/落盘工具（共享 sysbin：固定 5 目录，不经 PATH）；缺任一按校验失败 exit 4。
# JSON 断言用固定目录 python3，不再依赖 PATH 上的 jq（被劫持的 jq 可让冒烟全绿）。
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：awk/sed/cut/head/tr/basename/python3/mkdir/rm/mktemp/uname）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
AWKBIN=$(sysbin awk || true); SEDBIN=$(sysbin sed || true); CUTBIN=$(sysbin cut || true)
HEADBIN=$(sysbin head || true); TRBIN=$(sysbin tr || true); BASENAMEBIN=$(sysbin basename || true)
PYBIN=$(sysbin python3 || true); MKDIRBIN=$(sysbin mkdir || true); RMBIN=$(sysbin rm || true)
MKTEMPBIN=$(sysbin mktemp || true); UNAMBIN=$(sysbin uname || true)
__bins "$AWKBIN" "$SEDBIN" "$CUTBIN" "$HEADBIN" "$TRBIN" "$BASENAMEBIN" "$PYBIN" "$MKDIRBIN" "$RMBIN" "$MKTEMPBIN" "$UNAMBIN"

tmp=$("$MKTEMPBIN" -d "${TMPDIR:-/tmp}/pk-mcp-smoke.XXXXXX")
trap '"$RMBIN" -rf "$tmp"' EXIT HUP INT TERM

valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z（拒后缀/元字符）
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
VER="${PK_VERSION:-}"
if [ -n "$VER" ]; then
  VER=${VER#v}
  valid_ver "$VER" || { echo "mcp-smoke: PK_VERSION 必须是纯数字三段 X.Y.Z：${PK_VERSION}" >&2; exit 2; }
else
  [ -f scripts/latest ] || { echo "mcp-smoke: 缺 scripts/latest" >&2; exit 2; }
  VER=$("$SEDBIN" 's/^[[:space:]]*//; s/[[:space:]]*$//' < scripts/latest)
  [ -n "$VER" ] || { echo "mcp-smoke: 拿不到期望版本（scripts/latest 为空）" >&2; exit 2; }
  valid_ver "$VER" || { echo "mcp-smoke: scripts/latest 不是纯数字三段 X.Y.Z（内部空白/非法字符直接拒）：${VER}" >&2; exit 2; }
fi

os=$("$UNAMBIN" -s | "$TRBIN" 'A-Z' 'a-z')
uname_m=$("$UNAMBIN" -m)
case "$uname_m" in
	x86_64|amd64) arch=amd64 ;;
	arm64|aarch64) arch=arm64 ;;
	*) echo "mcp-smoke: 不认识的架构 ${uname_m}" >&2; exit 2 ;;
esac

sha256_of() { # 输出 64 位 sha256；工具缺失/执行失败/空输出都返回 1 并说明原因（不把工具失败误报成哈希不符）
	_out=""
	if c=$(sysbin shasum); then
		_out=$("$c" -a 256 "$1") || { echo "mcp-smoke: 系统 shasum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
	elif c=$(sysbin sha256sum); then
		_out=$("$c" "$1") || { echo "mcp-smoke: 系统 sha256sum 执行失败：$1（哈希工具返回非 0）" >&2; return 1; }
	else echo "mcp-smoke: 找不到系统 sha256 工具（已在 /usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH 查找 shasum/sha256sum）" >&2; return 1; fi
	_h=$(printf '%s\n' "$_out" | "$CUTBIN" -d' ' -f1)
	[ -n "$_h" ] || { echo "mcp-smoke: 系统 sha256 工具输出为空：$1" >&2; return 1; }
	printf '%s\n' "$_h"
}
SSHBIN=$(sysbin ssh-keygen || true)
TARBIN=$(sysbin tar || true)
UNZIPBIN=$(sysbin unzip || true)

# 环境变量必须成对提供：输入校验不依赖归档是否存在，先判掉（否则归档在时半套 env 被静默忽略）。
if [ -n "${PK_MCP_BIN:-}" ] && [ -z "${PK_BIN:-}" ]; then
	echo "mcp-smoke: PK_MCP_BIN 与 PK_BIN 必须同时提供（当前只设了 PK_MCP_BIN）" >&2
	exit 2
fi
if [ -z "${PK_MCP_BIN:-}" ] && [ -n "${PK_BIN:-}" ]; then
	echo "mcp-smoke: PK_MCP_BIN 与 PK_BIN 必须同时提供（当前只设了 PK_BIN）" >&2
	exit 2
fi

src=source
if [ -n "${PK_MCP_BIN:-}" ] && [ -n "${PK_BIN:-}" ]; then
	mcp="$PK_MCP_BIN"; pk="$PK_BIN"; src=env
elif [ -f "dist/v${VER}/packnest_${VER}_${os}_${arch}.tar.gz" ] || [ -f "dist/v${VER}/packnest_${VER}_${os}_${arch}.zip" ]; then
	# 解包产物会被直接执行：先按 dist/v<ver>/checksums.txt 校 sha256，再强制验 sshsig（fail-closed，
	# 缺 .sig/ssh-keygen/公钥一律 exit 4；公钥/signer/namespace 从 scripts/install.sh 同一处取）。
	ext=tar.gz; [ -f "dist/v${VER}/packnest_${VER}_${os}_${arch}.tar.gz" ] || ext=zip
	arch="dist/v${VER}/packnest_${VER}_${os}_${arch}.${ext}"
	sums="dist/v${VER}/checksums.txt"
	[ -f "$sums" ] || { echo "mcp-smoke: 缺 ${sums}（拒绝解包未校验的归档）" >&2; exit 4; }
	want=$("$AWKBIN" -v f="$("$BASENAMEBIN" "$arch")" '{ n=$2; sub(/^\*/, "", n); if (n==f) { print $1; exit } }' "$sums")
	[ -n "$want" ] || { echo "mcp-smoke: ${sums} 里找不到 ${arch} 的 sha256" >&2; exit 4; }
	# sha256_of 缺工具时已向 stderr 说明原因：直接 exit 4，不误报成「哈希不符」
	got=$(sha256_of "$arch") || exit 4
	[ "$want" = "$got" ] || { echo "mcp-smoke: 归档 sha256 不符（want=${want} got=${got}）" >&2; exit 4; }
	# 签名 fail-closed：.sig 必须在、ssh-keygen 必须有、公钥/signer/命名空间必须能解析，
	# 任一不满足直接 exit 4（不再静默跳过验签）。
	[ -f "${sums}.sig" ] || { echo "mcp-smoke: 缺 ${sums}.sig（拒绝解包未签名清单对应的归档）" >&2; exit 4; }
	[ -n "$SSHBIN" ] || { echo "mcp-smoke: 有 ${sums}.sig 但固定系统位置找不到 ssh-keygen，无法验签" >&2; exit 4; }
	signers=$("$SEDBIN" -n 's/^ALLOWED_SIGNERS="\(.*\)"$/\1/p' scripts/install.sh | "$HEADBIN" -1)
	signer=$("$SEDBIN" -n 's/^SIGNER="\(.*\)"$/\1/p' scripts/install.sh | "$HEADBIN" -1)
	ns=$("$SEDBIN" -n 's/^SSHSIG_NAMESPACE="\(.*\)"$/\1/p' scripts/install.sh | "$HEADBIN" -1)
	[ -n "$signers" ] || { echo "mcp-smoke: 从 scripts/install.sh 解析不到 ALLOWED_SIGNERS" >&2; exit 4; }
	[ -n "$signer" ] || { echo "mcp-smoke: 从 scripts/install.sh 解析不到 SIGNER" >&2; exit 4; }
	[ -n "$ns" ] || { echo "mcp-smoke: 从 scripts/install.sh 解析不到 SSHSIG_NAMESPACE" >&2; exit 4; }
	printf '%s\n' "$signers" > "$tmp/allowed_signers"
	"$SSHBIN" -Y verify -f "$tmp/allowed_signers" -I "$signer" -n "$ns" -s "${sums}.sig" < "$sums" >/dev/null 2>&1 \
		|| { echo "mcp-smoke: ${sums} 发布签名不符" >&2; exit 4; }
	"$MKDIRBIN" -p "$tmp/bin"
	if [ "$ext" = tar.gz ]; then
		[ -n "$TARBIN" ] || { echo "mcp-smoke: 固定系统位置找不到 tar，无法解包" >&2; exit 4; }
		"$TARBIN" -xzf "$arch" -C "$tmp/bin"
	else
		[ -n "$UNZIPBIN" ] || { echo "mcp-smoke: 固定系统位置找不到 unzip，无法解包" >&2; exit 4; }
		"$UNZIPBIN" -q "$arch" -d "$tmp/bin"
	fi
	if [ "$ext" = zip ]; then _suf=.exe; else _suf=""; fi
	mcp="$tmp/bin/pk-mcp${_suf}"; pk="$tmp/bin/packnest${_suf}"
	[ -x "$mcp" ] || { echo "mcp-smoke: 发布归档里没有可执行的 pk-mcp（打包漏文件？）" >&2; exit 4; }
	[ -x "$pk" ] || { echo "mcp-smoke: 发布归档里没有可执行的 packnest（打包漏文件？）" >&2; exit 4; }
	src=archive
else
	# 严格模式：CI/发布核对要测真归档时可开 PK_MCP_REQUIRE_ARCHIVE=1 —— 缺归档直接失败，不静默退化。
	if [ "${PK_MCP_REQUIRE_ARCHIVE:-0}" = "1" ]; then
		echo "mcp-smoke: PK_MCP_REQUIRE_ARCHIVE=1 但缺 dist/v${VER}/packnest_${VER}_${os}_${arch}.{tar.gz,zip} 官方归档（拒绝退化到源码现编）" >&2
		exit 4
	fi
	echo "mcp-smoke: 未找到 dist/v${VER} 官方归档，退回源码现编（只测协议行为，不覆盖归档打包）" >&2
	go build -trimpath -buildvcs=false -ldflags "-s -w -X main.Version=$VER" -o "$tmp/pk-mcp" ./cmd/pk-mcp
	go build -trimpath -buildvcs=false -ldflags "-s -w -X main.Version=$VER" -o "$tmp/pk" ./cmd/pk
	mcp="$tmp/pk-mcp"; pk="$tmp/pk"
fi
export PK_BIN="$pk" PK_ROOT="$tmp/root" PK_CACHE="$tmp/cache" PK_LANG=zh

out="$tmp/out.jsonl"
printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"pk-mcp-smoke","version":"1"}}}' \
	'{"jsonrpc":"2.0","method":"notifications/initialized"}' \
	'{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
	'{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"pk_list","arguments":{}}}' \
	| "$mcp" > "$out"

# 1-3) 协议断言：initialize（版本精确）/ tools/list（10 个 tool 名称集合 + inputSchema）/
# tools/call pk_list（非错误、exit 0、schema 1、文本内容可解析）；exit 3 专指 initialize 失败。
check_out() {
	"$PYBIN" - "$out" "$VER" <<'PY'
import json, sys
outpath, want = sys.argv[1], sys.argv[2]
rows = {}
with open(outpath, encoding="utf-8") as fh:
    for line in fh:
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except Exception:
            continue
        if isinstance(obj, dict) and "id" in obj:
            rows[obj["id"]] = obj

def init_ok(obj):
    try:
        r = obj["result"]
        return (r["protocolVersion"] == "2025-06-18"
                and r["serverInfo"]["name"] == "pk-mcp"
                and r["serverInfo"]["version"] == want)
    except Exception:
        return False

if not init_ok(rows.get(1, {})):
    got = "无响应"
    try:
        si = rows[1]["result"]["serverInfo"]
        got = f'{si.get("name", "?")} {si.get("version", "?")}'
    except Exception:
        pass
    print(f"mcp-smoke: initialize 断言失败（期望版本 {want}，实际 {got}）", file=sys.stderr)
    raise SystemExit(3)

tools = rows.get(2, {}).get("result", {}).get("tools", [])
if not isinstance(tools, list):
    print("mcp-smoke: tools/list 断言失败（tools 不是数组）", file=sys.stderr)
    raise SystemExit(1)
names = sorted(t.get("name", "") for t in tools if isinstance(t, dict))
want_names = ["pk_doctor", "pk_env", "pk_gc", "pk_install", "pk_list", "pk_mirror", "pk_uninstall", "pk_upgrade", "pk_use", "pk_which"]
bad_schema = [t for t in tools if not isinstance(t, dict) or t.get("inputSchema", {}).get("type") != "object"]
if names != want_names or bad_schema:
    print(f"mcp-smoke: tools/list 断言失败（names={names} 非 object inputSchema={len(bad_schema)}）", file=sys.stderr)
    raise SystemExit(1)

try:
    r3 = rows[3]["result"]
    ok3 = (r3.get("isError") is False
           and r3.get("structuredContent", {}).get("exit") == 0
           and r3.get("structuredContent", {}).get("data", {}).get("schema") == 1
           and isinstance(r3.get("content"), list) and r3["content"]
           and r3["content"][0].get("type") == "text"
           and json.loads(r3["content"][0]["text"]).get("schema") == 1)
except Exception:
    ok3 = False
if not ok3:
    print("mcp-smoke: tools/call pk_list 断言失败（isError/exit/schema/content）", file=sys.stderr)
    raise SystemExit(1)
PY
}
rc=0
check_out || rc=$?
[ "$rc" = 0 ] || exit "$rc"

echo "pk-mcp smoke OK（initialize v${VER} / tools/list=10 名称集合 / tools/call pk_list；二进制来源：${src}）"
