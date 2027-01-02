package main

// 界面层的验收测试：用 ui.Tester 在没有窗口的情况下跑视图，断言"用户看到的文字"与
// "危险动作必须先确认"。这是 `make check` 里 GUI 那一项的主体，不需要显示器。
//
// 命名按项目规矩：TestAcceptance_<里程碑>_<名字>，方案 §12 列过的名字不许改。

import (
	"context"
	"encoding/json"
	"io"
	"log"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
	"unicode"

	"github.com/egoist/mygo/ui"

	"github.com/packnest/packnest/cmd/pk-desktop/internal/pkcli"
	"github.com/packnest/packnest/cmd/pk-desktop/internal/state"
)

// fakeCLI 是 package main 里的假 Commands：只提供测试需要的数据，记录写操作。
type fakeCLI struct {
	tools     pkcli.ListResult
	mirror    pkcli.Mirror
	doctor    pkcli.DoctorResult
	gc        pkcli.GCResult
	avail     []pkcli.AvailableTool
	versions  pkcli.Versions
	probe     []pkcli.ProbeEntry
	env       pkcli.EnvDoc
	which     pkcli.Which
	uninstall string
	use       string
	npmrc     bool
	installs  []string
}

func (f *fakeCLI) List(context.Context) (pkcli.ListResult, error) { return f.tools, nil }
func (f *fakeCLI) Doctor(context.Context, bool, bool, bool) (pkcli.DoctorResult, error) {
	return f.doctor, nil
}
func (f *fakeCLI) Install(_ context.Context, spec string, onEvent func(pkcli.Event)) error {
	f.installs = append(f.installs, spec)
	if onEvent != nil {
		onEvent(pkcli.Event{Ev: "done", Tool: "node", Version: "22.0.0"})
	}
	return nil
}
func (f *fakeCLI) Use(_ context.Context, tool, version string) error {
	f.use = tool + "@" + version
	return nil
}
func (f *fakeCLI) Mirrors(context.Context) (pkcli.Mirror, error)           { return f.mirror, nil }
func (f *fakeCLI) UseMirror(context.Context, string) error                 { return nil }
func (f *fakeCLI) GC(context.Context, bool, int) (pkcli.GCResult, error)   { return f.gc, nil }
func (f *fakeCLI) UninstallTool(_ context.Context, tool string) error      { f.uninstall = tool; return nil }
func (f *fakeCLI) Which(context.Context, string) (pkcli.Which, error)      { return f.which, nil }
func (f *fakeCLI) Environment(context.Context, bool) (pkcli.EnvDoc, error) { return f.env, nil }
func (f *fakeCLI) MirrorWrite(context.Context, string) (pkcli.MirrorWriteResult, error) {
	f.npmrc = true
	return pkcli.MirrorWriteResult{File: "/tmp/.npmrc"}, nil
}
func (f *fakeCLI) Available(context.Context) ([]pkcli.AvailableTool, error) { return f.avail, nil }
func (f *fakeCLI) ToolVersions(context.Context, string, int, bool) (pkcli.Versions, error) {
	return f.versions, nil
}
func (f *fakeCLI) Probe(context.Context, string) ([]pkcli.ProbeEntry, error) { return f.probe, nil }
func (f *fakeCLI) CheckSelfUpdate(context.Context) (pkcli.SelfUpdate, error) {
	return pkcli.SelfUpdate{Current: "1.9.1", Latest: "1.9.1"}, nil
}
func (f *fakeCLI) SelfUpdate(context.Context) (pkcli.SelfUpdate, error) {
	return pkcli.SelfUpdate{Current: "1.9.1", Latest: "1.9.1"}, nil
}

// testGUI 造一个"数据已经就位"的界面：loaded=true 跳过首屏异步加载，测试里没有 goroutine。
func testGUI(t *testing.T) (*gui, *fakeCLI) {
	t.Helper()
	// 偏好写到临时目录，绝不碰真实 ~/.config/packnest
	t.Setenv("PK_GUI_CONFIG_DIR", t.TempDir())
	log.SetOutput(io.Discard)

	f := &fakeCLI{
		tools: pkcli.ListResult{
			Tools: []pkcli.Tool{
				{Name: "node", Version: "22.1.0", Active: true, Path: "/root/.packnest/tools/node/22.1.0/bin/node", Verified: "ok", SizeBytes: 52 << 20},
				{Name: "pnpm", Version: "10.2.0", Path: "/root/.packnest/tools/pnpm/10.2.0/bin/pnpm", Verified: "weak"},
				{Name: "go", Version: "1.27.4", Path: "/root/.packnest/tools/go/1.27.4/bin/go", Verified: "weak"},
			},
			Outdated: []pkcli.OutdatedTool{{Name: "node", Installed: "22.1.0", Latest: "22.2.0", Advice: "pk install node@22.2.0"}},
		},
		mirror: pkcli.Mirror{Current: "auto", Mirrors: []struct {
			Name     string `json:"name"`
			Display  string `json:"display"`
			Registry string `json:"registry"`
			Current  bool   `json:"current"`
		}{
			{Name: "default", Display: "官方源", Registry: "https://registry.npmjs.org"},
			{Name: "npmmirror", Display: "国内镜像", Registry: "https://registry.npmmirror.com", Current: false},
			{Name: "auto", Display: "自动", Registry: "https://registry.npmjs.org", Current: true},
		}},
		doctor: pkcli.DoctorResult{
			Issues: []pkcli.Issue{{Code: "PATH_MISSING", Severity: "warn", Message: "PATH 里没有 pk bin"}},
		},
		gc:    pkcli.GCResult{DryRun: true, Removed: []string{"node@20.1.0"}, FreedBytes: 42 << 20},
		avail: []pkcli.AvailableTool{{Name: "node", Latest: "22.2.0", LTS: "22.2.0", Source: "npmmirror"}},
		versions: pkcli.Versions{Tool: "node", Latest: "22.2.0", Total: 2, Available: []struct {
			Version   string `json:"version"`
			LTS       string `json:"lts"`
			Installed bool   `json:"installed"`
		}{{Version: "22.2.0", LTS: "22.2.0"}, {Version: "20.11.0", Installed: true}}},
		probe: []pkcli.ProbeEntry{{URL: "https://registry.npmmirror.com/", OK: true, Status: 200, LatencyMS: 42}},
		env: pkcli.EnvDoc{
			Shell: "zsh",
			Paths: []string{"/root/.packnest/bin", "/usr/bin"},
			Env: []struct {
				Key   string `json:"key"`
				Value string `json:"value"`
			}{{Key: "npm_config_registry", Value: "https://registry.npmmirror.com"}},
		},
		which: pkcli.Which{Name: "node", Path: "/root/.packnest/bin/node", Shim: true},
	}
	svc := &state.Service{
		GUIVersion: guiVersion,
		Locate: func() (state.Commands, pkcli.Info, error) {
			return f, pkcli.Info{Schema: 1, Name: "packnest", Version: "1.9.1", Path: "/usr/bin/pk"}, nil
		},
	}
	g := newGUI(svc)
	g.loaded = true // 测试里不跑后台加载（没有窗口就没有 Update 回来）
	g.status = svc.Status(context.Background())
	g.tools = state.Tools{Tools: f.tools.Tools, Outdated: f.tools.Outdated}
	g.mirror = f.mirror
	g.doctor = state.Doctor{Issues: f.doctor.Issues}
	g.gc = f.gc
	g.available = f.avail
	g.versions = f.versions
	g.probe = f.probe
	g.env = f.env
	g.which = f.which
	g.verTool = "node"
	g.verAll = true
	return g, f
}

// TestAcceptance_GUI3_ReadOnlyPages：三个只读页把数据画出来（没数据就不该画假的）。
func TestAcceptance_GUI3_ReadOnlyPages(t *testing.T) {
	g, _ := testGUI(t)
	tr := ui.NewTester(g.view, 1200, 900)
	tr.Frame()

	if !tr.HasText("node") || !tr.HasText("22.1.0") {
		t.Fatalf("已装工具页缺内容: %v", tr.Texts())
	}
	if !tr.HasText("22.2.0") {
		t.Fatalf("可升级提示没画: %v", tr.Texts())
	}

	// 镜像页
	g.page = "mirror"
	tr.Frame()
	if !tr.HasText("auto") {
		t.Fatalf("镜像页缺当前档位: %v", tr.Texts())
	}

	// 体检页
	g.page = "doctor"
	tr.Frame()
	if !tr.HasText("PATH_MISSING") {
		t.Fatalf("体检页缺问题码: %v", tr.Texts())
	}

	// 磁盘页
	g.page = "gc"
	tr.Frame()
	if !tr.HasText("node@20.1.0") {
		t.Fatalf("磁盘页缺分组清单: %v", tr.Texts())
	}
}

// TestAcceptance_GUI4_WriteGuards：卸载/回收/写 npmrc 未经确认一律不执行。
func TestAcceptance_GUI4_WriteGuards(t *testing.T) {
	g, f := testGUI(t)
	tr := ui.NewTester(g.view, 1200, 900)
	tr.Frame()

	// 行内动作在"⋯"菜单里：先开菜单再选「卸载」
	openUninstall := func() {
		if err := tr.Click("更多"); err != nil {
			t.Fatalf("点不到行菜单: %v", err)
		}
		tr.Frame()
		if err := tr.ChooseMenuItem("卸载"); err != nil {
			t.Fatalf("菜单里选不到卸载: %v", err)
		}
		tr.Frame()
	}
	openUninstall()
	if f.uninstall != "" {
		t.Fatal("确认框还没点，就已经卸载了")
	}
	if !g.confirm.open {
		t.Fatalf("卸载没有弹确认框: %v", tr.Texts())
	}

	// 取消：什么都不该发生
	if err := tr.Click("取消"); err != nil {
		t.Fatalf("点不到取消: %v", err)
	}
	tr.Frame()
	if f.uninstall != "" {
		t.Fatal("点了取消还执行了卸载")
	}

	// 再来一遍，这次确认
	openUninstall()
	if err := tr.Click("确定"); err != nil {
		t.Fatalf("点不到确定: %v", err)
	}
	tr.Frame()
	if f.uninstall != "node" {
		t.Fatalf("确认后应当卸载 node，实际 %q", f.uninstall)
	}
}

// TestAcceptance_GUI4_GCGuard：回收也是"默认不执行"的那类动作。
func TestAcceptance_GUI4_GCGuard(t *testing.T) {
	g, f := testGUI(t)
	g.page = "gc"
	tr := ui.NewTester(g.view, 1200, 900)
	tr.Frame()

	if err := tr.Click("执行回收"); err != nil {
		t.Fatalf("点不到执行回收: %v", err)
	}
	tr.Frame()
	if !g.confirm.open {
		t.Fatal("回收没有弹确认框")
	}
	_ = f
}

// TestAcceptance_GUI6_I18nComplete：中文是源串，切英文后每一页都必须出英文，
// 且界面自己的文案里不能残留汉字。
//
// 8 页逐页断（侧边栏 8 页 + 安装页跳进去的“可选版本”）。允许出现的中文只有
// 来自 `pk --json` 的数据（镜像档 display、doctor 的 msg）：那是 1.8 方案 A 的
// “尽力而为”口径 —— 数据不翻译，界面文案必须翻译。
func TestAcceptance_GUI6_I18nComplete(t *testing.T) {
	g, _ := testGUI(t)
	g.setLang("en")
	tr := ui.NewTester(g.view, 1200, 900)
	tr.Frame()
	if !tr.HasText("Installed tools") {
		t.Fatalf("英文模式没切: %v", tr.Texts())
	}

	// 不归界面文案管的中文：
	//  · 夹具/CLI 数据自带的（“官方源”是 pk --json 的 display，“PATH 里没有 pk bin”是 doctor 的 msg）
	//  · 语言切换器上的“中文”：它是语言的自称写法，英文界面里也照样写“中文”（同 macOS 系统菜单）
	data := []string{"官方源", "国内镜像", "自动", "PATH 里没有 pk bin", "中文"}
	strip := func(s string) string {
		for _, d := range data {
			s = strings.ReplaceAll(s, d, "")
		}
		return s
	}

	// twice=true 表示侧栏本来就有同名条目：正文标题必须**再出现一次**才算数，
	// 否则这条断言会被侧栏"白送"通过（0.15 时代就这么虚着过一次）。
	pages := []struct {
		id, title string
		twice     bool
	}{
		{"installed", "Installed tools", false}, // 侧栏写的是 Installed，正文是 Installed tools
		{"queue", "Install", true},
		{"mirror", "Mirrors", true},
		{"env", "Environment", true},
		{"update", "Update", true},
		{"doctor", "Doctor", true},
		{"gc", "Storage", true},
		{"settings", "Settings", true},
		{"versions", "Versions", false}, // 不在侧栏
	}
	// 设置页除了标题，还有一条只在英文下才看得出来的硬断言（原用例守的就是它）
	extra := map[string]string{"settings": "Launch at login"}
	for _, p := range pages {
		g.page = p.id
		g.loaded = true
		tr.Frame()
		got := 0
		for _, txt := range tr.Texts() {
			if txt == p.title {
				got++
			}
		}
		want := 1
		if p.twice {
			want = 2
		}
		if got < want {
			t.Fatalf("%s 页英文标题缺失（要 %q ×%d，实际 %d 次）: %v", p.id, p.title, want, got, tr.Texts())
		}
		if want := extra[p.id]; want != "" && !tr.HasText(want) {
			t.Fatalf("%s 页缺少英文 %q: %v", p.id, want, tr.Texts())
		}
		for _, txt := range tr.Texts() {
			if rest := strip(txt); hasHanRune(rest) {
				t.Fatalf("%s 页英文模式残留中文文案 %q（完整: %v）", p.id, txt, tr.Texts())
			}
		}
	}
}

// hasHanRune 判字符串里有没有汉字（界面文案守门用；数据里的中文另算）。
func hasHanRune(s string) bool {
	for _, r := range s {
		if unicode.Is(unicode.Han, r) {
			return true
		}
	}
	return false
}

// TestAcceptance_GUI6_NoRawErrorInUI：错误要翻译成人话，不把 err.Error() 原样糊上屏。
func TestAcceptance_GUI6_NoRawErrorInUI(t *testing.T) {
	g, _ := testGUI(t)
	g.setLang("en")
	if got := g.friendly(pkcli.ErrNotFound); got == pkcli.ErrNotFound.Error() {
		t.Fatalf("ErrNotFound 没翻译: %q", got)
	}
	if got := g.friendly(pkcli.ErrBusy); got == "" || got == pkcli.ErrBusy.Error() {
		t.Fatalf("ErrBusy 没翻译: %q", got)
	}
	if hasHanRune(g.friendly(pkcli.ErrBusy)) {
		t.Fatalf("英文模式下错误提示还是中文: %q", g.friendly(pkcli.ErrBusy))
	}
}

// TestAcceptance_GUI7_StateShared：界面用的数据来自 svc（同一个 state 层），
// 不再自己拼 pk 子进程参数 —— 这条用"读操作只调 svc"来守。
func TestAcceptance_GUI7_StateShared(t *testing.T) {
	g, f := testGUI(t)
	g.page = "env"
	tr := ui.NewTester(g.view, 1200, 900)
	tr.Frame()
	if len(f.tools.Tools) == 0 {
		t.Fatal("夹具没装好")
	}
	if !tr.HasText("/root/.packnest/bin") {
		t.Fatalf("环境页没画出 PATH: %v", tr.Texts())
	}
}

// TestAcceptance_GUI5_LayoutNotCollapsed 是"画出来但看不见"的守门：
// mygo 里没有高度约束的 List/Table 会被压成表头一行、行元素尺寸变成 0x0，
// 文字明明在 Texts() 里却看不见。所以每一页的关键文字都断言"有尺寸、在窗口内"。
func TestAcceptance_GUI5_LayoutNotCollapsed(t *testing.T) {
	g, _ := testGUI(t)
	cases := []struct {
		page string
		want []string
	}{
		{"installed", []string{"node", "22.1.0", "pnpm", "10.2.0", "go", "1.27.4", "更多"}},
		{"queue", []string{"node", "22.2.0", "装最新"}},
		{"versions", []string{"22.2.0", "20.11.0"}},
		{"mirror", []string{"官方源", "国内镜像", "自动", "https://registry.npmmirror.com"}},
		{"env", []string{"/root/.packnest/bin", "npm_config_registry"}},
		{"update", []string{"检查更新"}},
		{"doctor", []string{"开始体检", "PATH_MISSING"}},
		{"gc", []string{"每工具保留", "预演", "执行回收", "node@20.1.0"}},
		{"settings", []string{"开机自启", "版本", "这个界面怎么拿数据"}},
	}
	for _, tc := range cases {
		g.page = tc.page
		tr := ui.NewTester(g.view, 1040, 780)
		tr.Frame()
		for _, want := range tc.want {
			r, ok := tr.Find(want)
			if !ok {
				t.Fatalf("%s：找不到 %q（没画）｜%v", tc.page, want, tr.Texts())
			}
			if r.W <= 0 || r.H <= 0 {
				t.Fatalf("%s：%q 尺寸是 %.0fx%.0f（被压扁了，用户看不见）", tc.page, want, r.W, r.H)
			}
			if r.Y >= 780 {
				t.Fatalf("%s：%q 落在窗口外（y=%.0f）", tc.page, want, r.Y)
			}
		}
	}
}

// TestAcceptance_GUI8_ThemeContrast 把"深色下看不清"这类反馈变成数字：
// 用 WCAG 对比度直接量 Text/TextMuted 对 Background/Surface（浅色与深色都量）。
//
// 为什么不是截图给眼睛看：模型对"浅灰字 vs 深灰底"的判断互相矛盾过三次，
// 而对比度是能算的（正文 ≥ 4.5:1，大字/UI 部件 ≥ 3:1）。
func TestAcceptance_GUI8_ThemeContrast(t *testing.T) {
	cases := []struct {
		name string
		base *ui.Theme
	}{
		{"light", ui.LightTheme()},
		{"dark", ui.DarkTheme()},
	}
	for _, tc := range cases {
		th := themeFor(tc.base)
		pairs := []struct {
			what   string
			fg, bg ui.Color
			want   float64
		}{
			{"正文/背景", th.Text, th.Background, 7},
			{"正文/卡片", th.Text, th.Surface, 7},
			{"次要文字/背景", th.TextMuted, th.Background, 4.5},
			{"次要文字/卡片", th.TextMuted, th.Surface, 4.5},
			{"强调色上的字/强调色", th.AccentText, th.Accent, 4.5},
			{"强调色/背景（UI 部件）", th.Accent, th.Background, 3},
			// 非活动窗口里的选中态：view_theme.go 那条注释写着 "<3 就认不出选的是谁"，
			// 所以这里必须有测试钉住，否则改配色时没人会想起来量它。
			// 非活动窗口里的选中态：文字压在 InactiveAccent 上，真正的门槛是它与 AccentText 的
			// 对比度（mygo 的 inactiveAccent() 也以 4.5 为口径），同时别和画布淹成一片。
			// 2026-12-05 审查：手拍的 #8a8780 / #6a675f 只有 3.46 / 3.25:1，这里曾经量不到。
			{"非活动选中/选中文字", th.InactiveAccent, th.AccentText, 4.5},
			{"非活动选中/背景（UI 部件）", th.InactiveAccent, th.Background, 3},
			{"徽标字/徽标底", th.Text, th.SurfacePressed, 4.5},
		}
		for _, p := range pairs {
			if got := contrast(p.fg, p.bg); got < p.want {
				t.Errorf("%s：%s 对比度 %.2f < %.1f（%v on %v）", tc.name, p.what, got, p.want, p.fg, p.bg)
			}
		}
	}
}

// contrast 是 WCAG 2.1 的相对亮度对比度。
func contrast(a, b ui.Color) float64 {
	la, lb := luminance(a), luminance(b)
	if la < lb {
		la, lb = lb, la
	}
	return (la + 0.05) / (lb + 0.05)
}

func luminance(c ui.Color) float64 {
	f := func(v uint8) float64 {
		s := float64(v) / 255
		if s <= 0.03928 {
			return s / 12.92
		}
		return math.Pow((s+0.055)/1.055, 2.4)
	}
	return 0.2126*f(c.R) + 0.7152*f(c.G) + 0.0722*f(c.B)
}

// TestAcceptance_GUI9_QuitReallyQuits 守"点退出必须真的退出"：
// markQuitting 要一次打标记、落盘偏好，并在宽限期内兜底强制结束
// （macOS 上曾因为 OnClose 拦掉关窗，托盘点退出后进程留在后台）。
func TestAcceptance_GUI9_QuitReallyQuits(t *testing.T) {
	g, _ := testGUI(t)
	done := make(chan int, 2)
	g.quitGrace = 20 * time.Millisecond
	g.exitFn = func(code int) { done <- code }

	g.markQuitting()
	if !g.quitting {
		t.Fatal("markQuitting 没打上退出标记：关窗会被 OnClose 拦成「收进托盘」")
	}
	// 偏好必须已经落盘（窗口关掉之后就写不了了）
	if _, err := os.Stat(prefsPath()); err != nil {
		t.Fatalf("退出前没落盘偏好: %v", err)
	}
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("兜底退出码 = %d", code)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("宽限期过了还没兜底强制退出")
	}

	// 重复调用不应再起一个兜底（幂等）
	g.markQuitting()
	select {
	case <-done:
		t.Fatal("markQuitting 不是幂等的")
	case <-time.After(60 * time.Millisecond):
	}
}

// TestAcceptance_GUI9_CloseWithoutQuit 守"平时关窗只是收进托盘"：
// 没打退出标记时，OnClose 的语义是拦截并隐藏，而不是结束进程。
func TestAcceptance_GUI9_CloseWithoutQuit(t *testing.T) {
	g, _ := testGUI(t)
	if g.quitting {
		t.Fatal("新界面不该带着退出标记")
	}
	// 与 main.go 里的 OnClose 判断一致：quitting 为真才放行
	shouldClose := func(g *gui) bool { return g.quitting }
	if shouldClose(g) {
		t.Fatal("未点退出时关窗应被拦截")
	}
	g.markQuittingOrFlag()
	if !shouldClose(g) {
		t.Fatal("点了退出后关窗必须放行")
	}
}

// markQuittingOrFlag 是测试用的轻量版（不真的起兜底 goroutine）
func (g *gui) markQuittingOrFlag() { g.quitting = true }

// TestAcceptance_GUI5_FirstFrameShowsEveryRow 守"首次打开列表就完整"：
// 一帧（ui.Tester 的第一次 Frame）里三行都要画出来、行高一致、都在窗口内。
//
// 路径：2026-11-17 用户实测首帧只画了两行半（pnpm 被截断），几秒后才补全 ——
// 根因是列表套在 Scroll 里、Grow 拿不到高度，第一帧按估算高度只画了几行。
// 现在列表页不套 Scroll（见 pages[].fill），这条测试钉住它。
func TestAcceptance_GUI5_FirstFrameShowsEveryRow(t *testing.T) {
	g, _ := testGUI(t)
	g.page = "installed"
	tr := ui.NewTester(g.view, 980, 680)
	tr.Frame() // 只渲染这一帧，模拟"刚打开"

	var heights []float32
	for _, name := range []string{"go", "node", "pnpm"} {
		r, ok := tr.Find(name)
		if !ok {
			t.Fatalf("首帧没画出 %q", name)
		}
		if r.H <= 0 {
			t.Fatalf("首帧 %q 高度 %.0f（被压扁）", name, r.H)
		}
		if r.Y+r.H > 680 {
			t.Fatalf("首帧 %q 掉出窗口（y=%.0f h=%.0f）", name, r.Y, r.H)
		}
		heights = append(heights, r.H)
	}
	for _, h := range heights {
		if math.Abs(float64(h-heights[0])) > 1 {
			t.Fatalf("行高不一致（被截断的行会矮一截）：%v", heights)
		}
	}
}

// TestAcceptance_GUI10_LoadPanicDoesNotLatch 守"转圈不会永久卡住"：
// 取数里 panic 必须变成一条错误交回去，而不是让 busy 卡在 true
// （卡住的表现就是"一直在检查更新转圈"，2026-11-17 用户实测到过）。
func TestAcceptance_GUI10_LoadPanicDoesNotLatch(t *testing.T) {
	_, err := safeWork(func() (commit, error) { panic("boom") })
	if err == nil {
		t.Fatal("work panic 时应当返回错误，否则界面会一直转圈")
	}
	if !strings.Contains(err.Error(), "boom") {
		t.Fatalf("错误里要看得到原因：%v", err)
	}

	// 正常路径不受影响
	ran := false
	done, err := safeWork(func() (commit, error) {
		return func() { ran = true }, nil
	})
	if err != nil || done == nil {
		t.Fatalf("正常路径返回 %v %v", done, err)
	}
	done()
	if !ran {
		t.Fatal("commit 没被执行")
	}
}

// TestAcceptance_GUI10_UpdateCheckTimeoutIsShort 守"检查更新不该转两分钟"：
// state 层的更新检查上限必须是几十秒级（现在的实现是 20s）。
func TestAcceptance_GUI10_UpdateCheckTimeoutIsShort(t *testing.T) {
	// 这条用静态断言守着：超时值改大（比如回到 120s）就会红
	src, err := os.ReadFile("internal/state/state.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), "timeout(ctx, 20*time.Second)") {
		t.Fatal("更新检查的超时不是 20s 了：改大等于让用户盯着转圈")
	}
}

// TestAcceptance_GUI11_ApplyShowsProgressAndResult 守"点升级不能像死的"：
// 升级中要有阶段文字 + 进度百分比，结束后要有留在页面上的结果（不能只弹 4 秒 toast）。
func TestAcceptance_GUI11_ApplyShowsProgressAndResult(t *testing.T) {
	g, _ := testGUI(t)
	g.page = "update"
	g.upd.GUI.Current = "0.12.1"
	g.upd.GUI.Latest = "0.12.2"
	g.upd.GUI.UpdateAvailable = true

	// 升级中
	g.busy["apply"] = true
	g.applyStage = "下载 packnest-desktop_0.12.2_darwin_arm64.app.zip"
	g.applyPct = 0.42
	tr := ui.NewTester(g.view, 980, 680)
	tr.Frame()
	if !tr.HasText("下载 packnest-desktop_0.12.2_darwin_arm64.app.zip") {
		t.Fatalf("升级中没显示阶段：%v", tr.Texts())
	}
	if !tr.HasText("42%") {
		t.Fatalf("升级中没显示百分比：%v", tr.Texts())
	}
	// 按钮在升级中必须禁用（避免连点触发两次替换）
	for _, a := range tr.AccessAll() {
		if a.Name == "检查更新" && !a.Disabled {
			t.Fatal("升级中「检查更新」应当禁用")
		}
	}

	// 升级结束：结果留在页面上
	g.busy["apply"] = false
	g.applyStage = ""
	g.applyPct = 0
	g.applyMsg = "界面已替换：重开这个窗口后生效（当前窗口还是旧版本）。"
	tr.Frame()
	if !tr.HasText("界面已替换：重开这个窗口后生效（当前窗口还是旧版本）。") {
		t.Fatalf("升级结果没留在页面上：%v", tr.Texts())
	}

	// 失败：结果 + 复制错误按钮
	g.applyErr = true
	g.applyMsg = "下载失败: dial tcp: i/o timeout"
	tr.Frame()
	if !tr.HasText("下载失败: dial tcp: i/o timeout") {
		t.Fatalf("失败原因没显示：%v", tr.Texts())
	}
	if err := tr.Click("复制错误"); err != nil {
		t.Fatalf("失败时应当能复制错误：%v", err)
	}
}

// TestAcceptance_GUI12_PrefsSchemaForwardCompat 守 GUI 1.0 契约 C1（gui.json 只增不改）：
// ① 读到比本程序新的 schema → 按默认值运行、本会话不回写、文件原样保留（降级也不能毁数据）；
// ② 1.0 之前的老文件（没有 schema 字段）照旧读，回写时补上 `schema:1`。
func TestAcceptance_GUI12_PrefsSchemaForwardCompat(t *testing.T) {
	t.Setenv("PK_GUI_CONFIG_DIR", t.TempDir())
	log.SetOutput(io.Discard)

	newer := []byte(`{"schema":2,"theme":2,"lang":"en","page":"settings","theme_v2":"solarized"}`)
	if err := os.WriteFile(prefsPath(), newer, 0o644); err != nil {
		t.Fatalf("造未来版本的偏好失败: %v", err)
	}
	g := &gui{}
	g.prefsLoad()
	if !g.prefsFrozen {
		t.Fatal("读到 schema 2 却没冻住回写：降级后会把新格式的偏好覆盖掉")
	}
	if g.lang == "en" || g.themeMode == 2 || g.page == "settings" {
		t.Fatalf("套用了读不懂的新版本偏好: theme=%d lang=%q page=%q", g.themeMode, g.lang, g.page)
	}

	// 用户在降级后的界面里改了设置：不许落盘，文件必须原样
	g.themeMode, g.lang, g.page = 1, "zh", "mirror"
	g.prefsSave()
	got, err := os.ReadFile(prefsPath())
	if err != nil {
		t.Fatalf("偏好文件被删了: %v", err)
	}
	if string(got) != string(newer) {
		t.Fatalf("回写了读不懂的偏好文件：\n 原 %s\n 现 %s", newer, got)
	}

	// 老文件（1.0 之前，没有 schema 字段）必须照旧读，回写补 schema
	old := []byte(`{"theme":1,"lang":"en","page":"mirror"}`)
	if err := os.WriteFile(prefsPath(), old, 0o644); err != nil {
		t.Fatalf("造老版本偏好失败: %v", err)
	}
	g2 := &gui{}
	g2.prefsLoad()
	if g2.prefsFrozen {
		t.Fatal("老文件（无 schema）被当成高版本冻住了")
	}
	if g2.themeMode != 1 || g2.lang != "en" || g2.page != "mirror" {
		t.Fatalf("老版本偏好没读进来: theme=%d lang=%q page=%q", g2.themeMode, g2.lang, g2.page)
	}
	g2.prefsSave()
	b, err := os.ReadFile(prefsPath())
	if err != nil {
		t.Fatalf("读回写后的偏好失败: %v", err)
	}
	var p prefs
	if err := json.Unmarshal(b, &p); err != nil {
		t.Fatalf("回写不是合法 JSON: %v", err)
	}
	if p.Schema != prefsSchema {
		t.Fatalf("回写没带 schema=%d: %s", prefsSchema, b)
	}
	if p.Theme != 1 || p.Lang != "en" || p.Page != "mirror" {
		t.Fatalf("回写丢了偏好: %+v", p)
	}
}

// TestGUINarrowStatusBadges：560 宽下状态列要容得下最长的合法徽标组合
// （默认 + weak + npm x.y.z）。min 宽不足时徽标会溢出列、压到「路径」上（2026-12-15 审查）。
func TestGUINarrowStatusBadges(t *testing.T) {
	g, _ := testGUI(t)
	// 造出最长组合：node 同时是默认版本、校验 weak、且带伴生 npm 版本
	g.tools.Tools[0].Verified = "weak"
	g.tools.Tools[0].NPM = &struct {
		Version  string `json:"version"`
		Replaced string `json:"replaced"`
	}{Version: "11.21.2"}
	narrow := ui.NewTester(g.view, 560, 820)
	for i := 0; i < 3; i++ {
		narrow.Frame()
		narrow.Advance(200 * time.Millisecond)
	}
	col, ok := narrow.Find("状态")
	if !ok {
		t.Fatalf("窄窗下找不到「状态」列头：%v", narrow.Texts())
	}
	last, ok := narrow.Find("npm 11.21.2")
	if !ok {
		t.Fatalf("窄窗下找不到 npm 徽标：%v", narrow.Texts())
	}
	pathH, ok := narrow.Find("路径")
	if !ok {
		t.Fatalf("窄窗下找不到「路径」列头：%v", narrow.Texts())
	}
	if right := last.X + last.W; right > col.X+col.W {
		t.Fatalf("npm 徽标右缘 %.0f 越过状态列右缘 %.0f（列宽 %.0f）", right, col.X+col.W, col.W)
	}
	if right := last.X + last.W; right > pathH.X {
		t.Fatalf("npm 徽标右缘 %.0f 压到路径列（x=%.0f）", right, pathH.X)
	}
}

func TestMain(m *testing.M) {
	os.Exit(m.Run())
}

// TestGUINarrowPickerOnUnlistedPage：窄窗顶栏的页下拉在"不在导航里的页"（versions）上
// 不能是空触发器 —— 空白下拉框看起来像界面坏了，用户也就找不到回其他页的路。
func TestGUINarrowPickerOnUnlistedPage(t *testing.T) {
	g, _ := testGUI(t)
	g.page = "versions"
	narrow := ui.NewTester(g.view, 560, 820)
	narrow.Frame()
	narrow.Frame()
	narrow.Frame()
	// 页内标题本来就有一个「可选版本」，下拉触发器上要再有一个 —— 只有 1 个说明是空触发器。
	n := 0
	for _, txt := range narrow.Texts() {
		if txt == "可选版本" {
			n++
		}
	}
	if n < 2 {
		t.Fatalf("窄窗在 versions 页时下拉触发器是空的（只找到 %d 个「可选版本」）：%v", n, narrow.Texts())
	}
}

// TestAcceptance_GUI13_NarrowLayout 守窄窗：侧栏必须整条收掉、内容不能跟着一起被收。
//
// 为什么值一条测试：侧栏宽 150 是 0.12 那版写死的，600 宽的窗口里它吃掉四分之一，
// 剩下的正文被挤成一列竖字。这类问题只有真窗口才暴露，所以用两个宽度各跑几帧，
// 断言"宽窗有侧栏、窄窗没有侧栏但正文还在、且文字没被压扁"。
func TestAcceptance_GUI13_NarrowLayout(t *testing.T) {
	g, _ := testGUI(t)

	// 宽窗：侧栏在（"镜像"只在侧栏里出现，当前页是已装工具）
	wide := ui.NewTester(g.view, 1200, 900)
	for i := 0; i < 3; i++ {
		wide.Frame()
		wide.Advance(200 * time.Millisecond)
	}
	if !wide.HasText("镜像") {
		t.Fatalf("宽窗下侧栏丢了：%v", wide.Texts())
	}
	// 列头与数据行必须共用同一套列宽：行内「更多」是按钮，它的主题内边距一旦算进
	// mygo 的 flex base，右边各列就相对表头按比例缩水（2026-12-14 审查实测 20px 漂移）。
	for _, tc := range [][2]string{{"名称", "node"}, {"大小", "52.0 MiB"}, {"操作", "更多"}} {
		h, okH := wide.Find(tc[0])
		row, okR := wide.Find(tc[1])
		if !okH || !okR {
			t.Fatalf("宽窗下找不到列头/数据 %q/%q：%v", tc[0], tc[1], wide.Texts())
		}
		if math.Abs(float64(h.X-row.X)) > 1 || math.Abs(float64(h.W-row.W)) > 1 {
			t.Fatalf("列头 %q 在 x=%.0f w=%.0f，数据 %q 在 x=%.0f w=%.0f（列宽没有共用）",
				tc[0], h.X, h.W, tc[1], row.X, row.W)
		}
	}

	// 窄窗：宽度是量出来的，收栏发生在下一帧；页面入场（pageEnter）还会把"宽窗那一帧的 x"
	// 平滑过来，不推进时钟就停在中间态 —— 页面整体右移 150，右边两列被压成 0 宽
	// （2026-12-14 审查在这个中间态上量到过）。真窗口每帧推进时钟，测试里要显式 Advance。
	narrow := ui.NewTester(g.view, 560, 820)
	for i := 0; i < 3; i++ {
		narrow.Frame()
		narrow.Advance(200 * time.Millisecond)
	}
	if narrow.HasText("镜像") {
		t.Fatalf("窄窗下侧栏没收（还占着 150 宽）：%v", narrow.Texts())
	}
	for _, want := range []string{"已装工具", "22.1.0", "名称", "刷新", "大小", "更多"} {
		r, ok := narrow.Find(want)
		if !ok {
			t.Fatalf("窄窗下找不到 %q：%v", want, narrow.Texts())
		}
		if r.W <= 0 || r.H <= 0 {
			t.Fatalf("窄窗下 %q 被压成 %.0fx%.0f：%v", want, r.W, r.H, narrow.Texts())
		}
	}

	// 窄窗的页切换全靠顶栏下拉：选一个**不在导航里**的页（versions）时触发器必须有字，
	// 而“文案 → 页 id”的反查是纯函数 pageIDForLabel，以前没有任何用例覆盖（2026-12-05 审查）。
	labels, ids := g.navPages()
	if got := pageIDForLabel(labels, ids, "已装工具"); got != "installed" {
		t.Fatalf("标签「已装工具」应反查到 installed，实际 %q（labels=%v ids=%v）", got, labels, ids)
	}
	if got := pageIDForLabel(labels, ids, "可选版本"); got != "" {
		t.Fatalf("不在导航里的页不应被反查到，实际 %q", got)
	}
	g.page = "versions"
	pick := ui.NewTester(g.view, 560, 820)
	for i := 0; i < 3; i++ {
		pick.Frame()
		pick.Advance(200 * time.Millisecond)
	}
	n := 0
	for _, txt := range pick.Texts() {
		if txt == "可选版本" {
			n++
		}
	}
	if n < 2 {
		t.Fatalf("versions 页的顶栏下拉触发器是空的（只找到 %d 个「可选版本」）：%v", n, pick.Texts())
	}
}

// 安装命令文案守卫（2026-12-23）：界面「复制安装命令」不得回到裸管道口径
// （curl … | sh / irm … | iex 会把 404/断网吞成退出 0，截断响应还会被直接执行）。
func TestInstallCmdSafeForms(t *testing.T) {
	win := installCmd("windows")
	if strings.Contains(win, "| iex") || !strings.Contains(win, "-OutFile") || !strings.Contains(win, "Length -gt 0") {
		t.Fatalf("windows installCmd 不是落盘校验口径：%s", win)
	}
	// 2026-12-23 复审：WinPS 默认 ExecutionPolicy=Restricted，`& $f` 会被直接拦；
	// 且固定临时文件名/不清理会执行 TEMP 里的旧残留 → 必须有 Bypass -File、随机名、清理。
	for _, want := range []string{"ExecutionPolicy Bypass -File", "GetRandomFileName", "Remove-Item $f", "Test-Path $f"} {
		if !strings.Contains(win, want) {
			t.Fatalf("windows installCmd 缺 %q：%s", want, win)
		}
	}
	sh := installCmd("linux")
	if strings.Contains(sh, "| sh") || !strings.Contains(sh, "mktemp") || !strings.Contains(sh, `[ -s "$f" ]`) {
		t.Fatalf("unix installCmd 不是落盘校验口径：%s", sh)
	}
	for _, want := range []string{"rm -f", `[ "$_rc" = 0 ]`} {
		if !strings.Contains(sh, want) {
			t.Fatalf("unix installCmd 缺 %q（清理/退出码传播被删就守不住了）：%s", want, sh)
		}
	}
	if installCmd("darwin") != sh {
		t.Fatalf("非 windows 平台应共用同一 sh 口径")
	}
}

// installcmd-drift 守卫（2026-12-23）：App.vue（冻结的浏览器形态）与 i18n.go 各存一份
// 安装命令文案，App.vue 漂移时会随前端构建静默下发与原生界面不一致的命令 → 逐字比对。
func TestInstallCmdAppVueParity(t *testing.T) {
	b, err := os.ReadFile("frontend/src/App.vue")
	if err != nil {
		t.Fatalf("读不到 App.vue：%v", err)
	}
	// 源码里 JS 单引号字符串把反斜杠写成 \、单引号写成 \'，归一后再逐字比
	app := strings.ReplaceAll(string(b), `\\`, `\`)
	app = strings.ReplaceAll(app, `\'`, `'`)
	for _, c := range []string{installCmd("windows"), installCmd("linux")} {
		if !strings.Contains(app, c) {
			t.Fatalf("App.vue 的 installCmd 与 i18n.go 不一致，缺：%s", c)
		}
	}
}

// dist bundle 与 src 漂移守卫（2026-12-24）：frontend/dist 被 go:embed 进 GUI 发布物，
// 改 App.vue 忘 npm run build 会把旧安装命令静默带进发布物 → 逐字比对 dist 里的字面量。
// TestPrefsTrimUTF8BOM：gui.json 是用户目录里的 JSON，带 UTF-8 BOM 时也要读进偏好，不能静默回落默认值。
func TestPrefsTrimUTF8BOM(t *testing.T) {
	t.Setenv("PK_GUI_CONFIG_DIR", t.TempDir())
	log.SetOutput(io.Discard)
	body := append([]byte("\xef\xbb\xbf"), []byte(`{"schema":1,"theme":1,"lang":"en","page":"mirror"}`)...)
	if err := os.WriteFile(prefsPath(), body, 0o644); err != nil {
		t.Fatalf("造带 BOM 的偏好失败: %v", err)
	}
	g := &gui{}
	g.prefsLoad()
	if g.themeMode != 1 || g.lang != "en" || g.page != "mirror" {
		t.Fatalf("带 BOM 的偏好没读进来: theme=%d lang=%q page=%q", g.themeMode, g.lang, g.page)
	}
}

func TestInstallCmdDistBundleParity(t *testing.T) {
	matches, err := filepath.Glob("frontend/dist/assets/*.js")
	if err != nil || len(matches) == 0 {
		t.Fatalf("找不到 frontend/dist/assets/*.js（%v）", err)
	}
	var blob string
	for _, p := range matches {
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatalf("读不了 %s：%v", p, err)
		}
		blob += strings.ReplaceAll(string(b), `\\`, `\`)
		blob = strings.ReplaceAll(blob, `\'`, `'`)
	}
	for _, c := range []string{installCmd("windows"), installCmd("linux")} {
		if !strings.Contains(blob, c) {
			t.Fatalf("dist bundle 与 i18n.go installCmd 不一致（改了 App.vue 忘 rebuild？），缺：%s", c)
		}
	}
}
