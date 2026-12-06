package present

import (
	"fmt"
	"io"
	"slices"
	"strings"
)

// ToolVersionsView 是 `pk list <工具>` 的渲染输入：文本出口用（--json 那份在 cmd/pk 里，
// 字段与这里一一对应；两边都以人读快照/契约 golden 为判据）。
type ToolVersionsView struct {
	Name      string
	Installed []string
	Active    string // 当前默认版本（空 = 没有）
	Versions  []string
	LTSOf     map[string]string
	Latest    string
	HasLatest bool
	LTSLatest string
	Limit     int
	Stale     bool
	Major     string // 只看某个大版本（空 = 全部）
}

// gridThreshold 是改用网格的行数阈值：少量版本一版一行更好读，多了就得压缩。
const gridThreshold = 25

// ToolVersions 是人读渲染 `pk list <工具>`：标题行 → 已装列表 → 可装网格（少量版本一版一行）。
//
// 从 cmd/pk 搬来（E6 第二片）：这里只做排版，取数与 --json 出口仍在 cmd/pk。
func ToolVersions(w io.Writer, v ToolVersionsView) {
	head := v.Name + T("：可装 ", ": installable ") + fmt.Sprint(len(v.Versions)) + T(" 个版本", " version(s)")
	if v.Major != "" {
		head = v.Name + " " + v.Major + ".x：" + fmt.Sprint(len(v.Versions)) + T(" 个版本", " version(s)")
	}
	if v.HasLatest {
		head += T("（索引最新 ", "(latest in index ") + v.Latest
		if v.LTSLatest != "" {
			head += " · lts " + v.LTSLatest
		}
		head += T("）", ")")
	}
	if v.Stale {
		head += T(" [索引来自过期缓存]", " [index from stale cache]")
	}
	fmt.Fprintln(w, head)
	if len(v.Installed) == 0 {
		fmt.Fprintln(w, T("  已装   （本机还没装）", "  installed   (not installed locally)"))
	} else {
		for i, ver := range v.Installed {
			label := "       "
			if i == 0 {
				label = T("  已装 ", "  installed ")
			}
			mark := " "
			if v.Active == ver {
				mark = "*"
			}
			fmt.Fprintf(w, "%s%s %s\n", label, mark, ver)
		}
	}
	if len(v.Versions) == 0 {
		fmt.Fprintln(w, T("  可装   （索引里没有稳定版本）", "  installable   (no stable version in the index)"))
		return
	}
	// versions 是降序；展示用升序（最新在最下面），窗口取升序序列的尾部 = 最近 N 个。
	asc := make([]string, 0, len(v.Versions))
	for i := len(v.Versions) - 1; i >= 0; i-- {
		asc = append(asc, v.Versions[i])
	}
	shown := asc
	truncated := 0
	if v.Limit > 0 && len(asc) > v.Limit {
		truncated = len(asc) - v.Limit
		shown = asc[truncated:]
	}
	if truncated > 0 {
		fmt.Fprintf(w, T("  可装   （显示最近 %d 个，旧 → 新，最新在最下面）\n", "  installable   (latest %d, oldest first, newest at the bottom)\n"), len(shown))
	} else {
		fmt.Fprintf(w, T("  可装   （全部 %d 个，旧 → 新，最新在最下面）\n", "  installable   (all %d, oldest first, newest at the bottom)\n"), len(shown))
	}

	// 行多的时候改成"按大版本分组 + 多列网格"：877 行逐行铺开没法看（参考 nvm/pyenv 用户
	// 都靠 grep 也是因为如此）。少量版本仍用一版一行 + 文字标签，读起来更清楚。
	mark := func(ver string) string {
		m := ""
		if v.HasLatest && ver == v.Latest {
			m = "*"
		}
		if lts := v.LTSOf[ver]; lts != "" && m == "" {
			m = "l"
		}
		if slices.Contains(v.Installed, ver) {
			if v.Active == ver {
				m = "@"
			} else if m == "" {
				m = "+"
			}
		}
		return m
	}
	if len(shown) > gridThreshold {
		versionGrid(w, shown, v.LTSOf, mark)
		fmt.Fprintln(w, T("         图例：* 最新 · l 长期支持(LTS) · + 已装 · @ 当前默认", "         legend: * latest · l LTS · + installed · @ current default"))
	} else {
		width := 0
		for _, ver := range shown {
			if len(ver) > width {
				width = len(ver)
			}
		}
		lastLTS := ""
		for _, ver := range shown {
			tags := make([]string, 0, 3)
			if v.HasLatest && ver == v.Latest {
				tags = append(tags, "latest")
			}
			if lts := v.LTSOf[ver]; lts != "" {
				// 同一个代号连续出现时只标一次，否则整列都是 "lts: Jod"，噪声太大
				if strings.EqualFold(lts, "lts") || strings.EqualFold(lts, lastLTS) {
					tags = append(tags, "lts")
				} else {
					tags = append(tags, "lts: "+lts)
					lastLTS = lts
				}
			}
			if slices.Contains(v.Installed, ver) {
				if v.Active == ver {
					tags = append(tags, T("已装 · 当前默认", "installed · current default"))
				} else {
					tags = append(tags, T("已装", "installed"))
				}
			}
			if len(tags) == 0 {
				fmt.Fprintf(w, "         %*s\n", width, ver)
				continue
			}
			fmt.Fprintf(w, "         %*s  %s\n", width, ver, strings.Join(tags, " · "))
		}
	}
	if truncated > 0 {
		fmt.Fprintf(w, T("         …还有前面 %d 个更旧的版本（pk list %s --all 看全部，或 --limit N）\n", "         ...%d older versions not shown (pk list %s --all, or --limit N)\n"), truncated, v.Name)
	}
	fmt.Fprintf(w, T("  想装某个版本：pk install %s@<版本>\n", "  to install one: pk install %s@<version>\n"), v.Name)
}

// MajorOf 取版本的"大版本"分组键：常规是 major，0.x 用 major.minor（node 的 0.10/0.12 区别很大）。
func MajorOf(v string) string {
	parts := strings.SplitN(strings.TrimPrefix(v, "v"), ".", 3)
	if len(parts) < 2 {
		return v
	}
	if parts[0] == "0" {
		return parts[0] + "." + parts[1]
	}
	return parts[0]
}

// versionGrid 按大版本分组、组内升序、多列铺开（列数按终端宽度算）。
//
// 参考 nvm ls-remote / pyenv install --list：这类列表动辄几百上千行，逐行铺开无法扫读。
func versionGrid(w io.Writer, shown []string, ltsOf map[string]string, mark func(string) string) {
	// 按 majorOf 分组，保持 shown 的顺序（升序），组也按首次出现顺序（旧 → 新）
	order := make([]string, 0, 8)
	groups := make(map[string][]string, 8)
	for _, v := range shown {
		k := MajorOf(v)
		if _, ok := groups[k]; !ok {
			order = append(order, k)
		}
		groups[k] = append(groups[k], v)
	}
	// 单元格：版本号左对齐占 verWidth，标记前留一个空格，再留两格间隙
	verWidth := 0
	for _, v := range shown {
		if len(v) > verWidth {
			verWidth = len(v)
		}
	}
	cell := verWidth + 4
	labelWidth := 0
	for _, k := range order {
		if len(k)+2 > labelWidth { // "26.x"
			labelWidth = len(k) + 2
		}
	}
	const indent = 2
	width := termWidth()
	if width <= 0 {
		width = 100
	}
	cols := (width - indent - labelWidth - 2) / cell
	if cols < 1 {
		cols = 1
	}

	for _, k := range order {
		label := k + ".x"
		vs := groups[k]
		for row := 0; row*cols < len(vs); row++ {
			head := strings.Repeat(" ", indent+labelWidth+2)
			if row == 0 {
				head = fmt.Sprintf("%*s  ", indent+labelWidth, label)
			}
			var b strings.Builder
			b.WriteString(head)
			for col := 0; col < cols; col++ {
				idx := row*cols + col
				if idx >= len(vs) {
					break
				}
				v := vs[idx]
				cellText := v + " "
				if m := mark(v); m != "" {
					cellText = v + " " + m
				}
				b.WriteString(fmt.Sprintf("%-*s", cell, cellText))
			}
			fmt.Fprintln(w, strings.TrimRight(b.String(), " "))
		}
	}
}
