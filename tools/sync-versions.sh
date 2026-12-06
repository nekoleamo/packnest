#!/bin/sh
# 版本指针一致性门禁（`make sync`）：版本号散在 Makefile、两个 main.go 与 6 份文档里，
# 人工同步必然出错（0.14.0 与 0.15.0 混着出现过三次，文档里的下载 URL 就指到旧 tag）。
#
# 真源只有两个文件：scripts/latest（CLI 已发布版本）、scripts/latest-gui（GUI 已发布版本）。
# 开发版本号（Makefile 兜底 / main.go 的 var Version）只在发版时被 ldflags 覆盖，两处必须相同。
set -u
fail=0
die() { printf 'FAIL %s\n' "$*" >&2; fail=1; }
ok()  { printf '  ok   %s\n' "$*"; }

[ -f scripts/latest ] && [ -f scripts/latest-gui ] || {
	printf 'FAIL 找不到 scripts/latest 或 scripts/latest-gui（要在仓库根目录跑）\n' >&2
	exit 1
}
cli=$(tr -d ' \n' < scripts/latest)
gui=$(tr -d ' \n' < scripts/latest-gui)

# ① 开发版本号：Makefile 的兜底值（git 没有 tag 时用）必须等于 cmd/pk/main.go 的 var Version
mk_ver=$(sed -n 's/.*v:-\([0-9][0-9.]*\)}.*/\1/p' Makefile | head -1)
code_ver=$(sed -n 's/^var Version = "\([0-9][0-9.]*\)".*/\1/p' cmd/pk/main.go)
if [ -z "$mk_ver" ] || [ -z "$code_ver" ]; then
	die "取不到开发版本号（Makefile=${mk_ver} cmd/pk/main.go=${code_ver}）"
elif [ "$mk_ver" != "$code_ver" ]; then
	die "Makefile 兜底版本 ${mk_ver} ≠ cmd/pk/main.go $code_ver"
else
	ok "开发版本号 ${code_ver}（Makefile 与 cmd/pk/main.go 一致）"
fi

# ② GUI 版本：cmd/pk-desktop/main.go 的 guiVersion 就是 scripts/latest-gui
gv=$(sed -n 's/.*const guiVersion = "\([0-9][0-9.]*\)".*/\1/p' cmd/pk-desktop/main.go)
if [ -z "$gv" ]; then
	die "取不到 cmd/pk-desktop/main.go 的 guiVersion"
elif [ "$gv" != "$gui" ]; then
	die "guiVersion=${gv} ≠ scripts/latest-gui=${gui}"
else
	ok "guiVersion ${gv}（= scripts/latest-gui）"
fi

# ③ 文档里的 gui-v<实版本>：排除 gui-v<版本> / gui-v<version> 这类占位
for f in README.md README.en.md docs/gui.md docs/en/gui.md cmd/pk-desktop/README.md; do
	[ -f "$f" ] || continue
	for v in $(grep -o 'gui-v[0-9][0-9.]*' "$f" | sed 's/^gui-v//' | sort -u); do
		[ "$v" = "$gui" ] || die "$f 写着 gui-v${v}，当前 GUI 版本是 ${gui}"
	done
done

# ④ README 的「当前 GUI 版本」指针
for v in $(grep -o 'pk-desktop`，当前 \*\*[0-9][0-9.]*\*\*' README.md | sed 's/.*\*\*\([0-9.]*\)\*\*/\1/' | sort -u); do
	[ "$v" = "$gui" ] || die "README.md 的「当前 ${v}」与 GUI 版本 ${gui} 不符"
done

# ⑤ cmd/pk-desktop/README.md 标题里的版本
title_ver=$(sed -n '1s/.*（\([0-9][0-9.]*\)，.*/\1/p' cmd/pk-desktop/README.md)
if [ -n "$title_ver" ] && [ "$title_ver" != "$gui" ]; then
	die "cmd/pk-desktop/README.md 标题写着 ${title_ver}，当前 GUI 版本是 ${gui}"
fi

# ⑥ docs/gui.md 的「CLI 是 vX 时 GUI 是 Y」一句必须两处都对
pair=$(grep -o 'CLI 是 `v[0-9][0-9.]*` 时 GUI 是 `[0-9][0-9.]*`' docs/gui.md | head -1)
if [ -n "$pair" ]; then
	pcli=$(printf '%s' "$pair" | sed 's/.*CLI 是 `v\([0-9.]*\)`.*/\1/')
	pgui=$(printf '%s' "$pair" | sed 's/.*GUI 是 `\([0-9.]*\)`.*/\1/')
	[ "$pcli" = "$cli" ] || die "docs/gui.md 写 CLI 是 v${pcli}，scripts/latest 是 ${cli}"
	[ "$pgui" = "$gui" ] || die "docs/gui.md 写 GUI 是 ${pgui}，scripts/latest-gui 是 ${gui}"
fi

if [ "$fail" -ne 0 ]; then
	printf '\n✘ 版本指针不一致（改真源之后把这几处一起改；历史记录类文本不要硬改）\n' >&2
	exit 1
fi
printf '\n版本指针一致（CLI %s · GUI %s）\n' "$cli" "$gui"
