#!/bin/sh
# pk-mcp 协议冒烟（全程零人工、离线）：printf 管道喂 initialize → notifications/initialized →
# tools/list → tools/call(pk_list)，用 jq 断言响应 shape、serverInfo 版本、10 个 tool、结果结构。
# 用法：bash scripts/mcp-smoke.sh（或 make 里单独跑）
set -eu
cd "$(dirname "$0")/.."

if ! command -v jq >/dev/null 2>&1; then
	echo "mcp-smoke: 需要 jq（断言 JSON 响应）" >&2
	exit 1
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/pk-mcp-smoke.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

# 临时构建 pk-mcp 与 pk（用临时 PK_ROOT/PK_CACHE，绝不碰 ~/.packnest 或外网）
go build -o "$tmp/pk-mcp" ./cmd/pk-mcp
go build -o "$tmp/pk" ./cmd/pk
export PK_BIN="$tmp/pk" PK_ROOT="$tmp/root" PK_CACHE="$tmp/cache" PK_LANG=zh

out="$tmp/out.jsonl"
printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"pk-mcp-smoke","version":"1"}}}' \
	'{"jsonrpc":"2.0","method":"notifications/initialized"}' \
	'{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
	'{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"pk_list","arguments":{}}}' \
	| "$tmp/pk-mcp" > "$out"

# 1) initialize：协议版本回显 + serverInfo 名与语义化版本
jq -e 'select(.id==1)
	| .result.protocolVersion=="2025-06-18"
	and .result.serverInfo.name=="pk-mcp"
	and (.result.serverInfo.version | test("^[0-9]+\\.[0-9]+\\.[0-9]+"))' "$out" >/dev/null

# 2) tools/list：10 个 tool 且首尾齐全
jq -e 'select(.id==2)
	| (.result.tools | length) == 10
	and ([.result.tools[].name] | index("pk_install") != null)
	and ([.result.tools[].name] | index("pk_upgrade") != null)' "$out" >/dev/null

# 3) tools/call pk_list：非错误、退出码 0、data.schema==1、文本内容存在
jq -e 'select(.id==3)
	| .result.isError == false
	and .result.structuredContent.exit == 0
	and .result.structuredContent.data.schema == 1
	and (.result.content[0].type == "text")
	and ((.result.content[0].text | fromjson | .schema) == 1)' "$out" >/dev/null

echo "pk-mcp smoke OK（initialize / tools/list=10 / tools/call pk_list）"
