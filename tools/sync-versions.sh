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
	# 这几份是版本门禁的对象：文件没了就是门禁失效，不许静默跳过
	[ -f "$f" ] || die "版本门禁的对象文件不存在：$f"
	for v in $(grep -o 'gui-v[0-9][0-9.]*' "$f" | sed 's/^gui-v//' | sort -u); do
		[ "$v" = "$gui" ] || die "$f 写着 gui-v${v}，当前 GUI 版本是 ${gui}"
	done
done

# ④ README（中/英）的「当前 GUI 版本」指针：中文是 `pk-desktop`，当前 **X**，英文是 current **X**
for v in $(grep -o 'pk-desktop`，当前 \*\*[0-9][0-9.]*\*\*' README.md | sed 's/.*\*\*\([0-9.]*\)\*\*/\1/' | sort -u); do
	[ "$v" = "$gui" ] || die "README.md 的「当前 ${v}」与 GUI 版本 ${gui} 不符"
done
for v in $(grep -o 'current \*\*[0-9][0-9.]*\*\*' README.en.md | sed 's/.*\*\*\([0-9.]*\)\*\*/\1/' | sort -u); do
	[ "$v" = "$gui" ] || die "README.en.md 的「current ${v}」与 GUI 版本 ${gui} 不符"
done

# ⑤ cmd/pk-desktop/README.md 标题里的版本
title_ver=$(sed -n '1s/.*（\([0-9][0-9.]*\)，.*/\1/p' cmd/pk-desktop/README.md)
[ -n "$title_ver" ] || die "cmd/pk-desktop/README.md 第一行没有「（<版本>，」式的标题，门禁拿不到版本"
if [ "$title_ver" != "$gui" ]; then
	die "cmd/pk-desktop/README.md 标题写着 ${title_ver}，当前 GUI 版本是 ${gui}"
fi

# ⑥ docs/gui.md 的「CLI 是 vX 时 GUI 是 Y」一句必须两处都对
pair=$(grep -o 'CLI 是 `v[0-9][0-9.]*` 时 GUI 是 `[0-9][0-9.]*`' docs/gui.md | head -1)
[ -n "$pair" ] || die "docs/gui.md 里找不到「CLI 是 \`vX\` 时 GUI 是 \`Y\`」这句，门禁拿不到值"
pcli=$(printf '%s' "$pair" | sed 's/.*CLI 是 `v\([0-9.]*\)`.*/\1/')
pgui=$(printf '%s' "$pair" | sed 's/.*GUI 是 `\([0-9.]*\)`.*/\1/')
[ "$pcli" = "$cli" ] || die "docs/gui.md 写 CLI 是 v${pcli}，scripts/latest 是 ${cli}"
[ "$pgui" = "$gui" ] || die "docs/gui.md 写 GUI 是 ${pgui}，scripts/latest-gui 是 ${gui}"

# ⑦ docs/en/gui.md 的同一句（英文版）：`be \`vX\` while the GUI is \`Y\``
epair=$(grep -o 'be `v[0-9][0-9.]*` while the GUI is `[0-9][0-9.]*`' docs/en/gui.md | head -1)
[ -n "$epair" ] || die "docs/en/gui.md 里找不到「be \`vX\` while the GUI is \`Y\`」这句，门禁拿不到值"
ecli=$(printf '%s' "$epair" | sed 's/.*be `v\([0-9.]*\)`.*/\1/')
egui=$(printf '%s' "$epair" | sed 's/.*while the GUI is `\([0-9.]*\)`.*/\1/')
[ "$ecli" = "$cli" ] || die "docs/en/gui.md 写 CLI 是 v${ecli}，scripts/latest 是 ${cli}"
[ "$egui" = "$gui" ] || die "docs/en/gui.md 写 GUI 是 ${egui}，scripts/latest-gui 是 ${gui}"

# ⑧ README（中/英）GitHub Actions 示例：钉的 setup-pk ref 必须真含 action.yml，
#    with.version 示例必须等于当前 CLI 版本 scripts/latest（发版后示例跟着更新）。
for f in README.md README.en.md; do
	[ -f "$f" ] || { die "setup-pk 示例门禁的对象文件不存在：$f"; continue; }
	ref=$(sed -n 's/.*nekoleamo\/packnest\/\.github\/actions\/setup-pk@\([^ 	#]*\).*/\1/p' "$f" | head -1)
	exver=$(awk '/setup-pk@/{f=1} f && /^[[:space:]]+version:[[:space:]]*/{sub(/^[[:space:]]+version:[[:space:]]*/,""); sub(/[[:space:]]*#.*/,""); gsub(/[[:space:]]/,""); print; exit}' "$f")
	if [ -z "$ref" ]; then
		die "$f 里找不到 setup-pk@<ref> 示例（门禁拿不到值）"
	elif ! git cat-file -e "$ref:.github/actions/setup-pk/action.yml" 2>/dev/null; then
		die "$f 钉的 setup-pk ref ${ref} 下不存在 .github/actions/setup-pk/action.yml"
	else
		ok "$f setup-pk ref ${ref} 含 action.yml"
	fi
	if [ -z "$exver" ]; then
		die "$f 的 setup-pk 示例缺 with.version"
	elif [ "$exver" != "$cli" ]; then
		die "$f 的 setup-pk 示例 version=${exver} ≠ scripts/latest=${cli}"
	else
		ok "$f setup-pk 示例 version=${exver}"
	fi
done

if [ "$fail" -ne 0 ]; then
	printf '\n✘ 版本指针不一致（改真源之后把这几处一起改；历史记录类文本不要硬改）\n' >&2
	exit 1
fi
printf '\n版本指针一致（CLI %s · GUI %s）\n' "$cli" "$gui"
