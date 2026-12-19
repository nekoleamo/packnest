package main

// 根视图：顶部状态条 + 左侧导航 + 右侧页面 + 全局提示。
//
// 视图是"状态的函数"：每帧从 gui 的字段重新画一遍，所以状态只放在 gui 里，
// 不放任何 ui 元素（元素只能活在当前帧）。

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sync/atomic"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"

	"github.com/packnest/packnest/cmd/pk-desktop/internal/autostart"
	"github.com/packnest/packnest/cmd/pk-desktop/internal/pkcli"
	"github.com/packnest/packnest/cmd/pk-desktop/internal/state"
	"github.com/packnest/packnest/cmd/pk-desktop/internal/update"
)

// page 是一页的登记项：id 同时是侧边栏的选项 ID 与偏好里记的值。
type page struct {
	id    string
	zh    string
	en    string
	build func(g *gui, c *ui.Context)
	// fill=true：整页就是一张列表（List 自己滚动），不要套外层 Scroll。
	// 套了会出"首帧只画两三行、过几秒才对"的毛病：Scroll 里没有高度约束，
	// 列表先用估算高度画了一帧，等下一次 Update 才收敛（用户实测到的那个截图）。
	fill bool
}

var pages = []page{
	{"installed", "已装工具", "Installed", (*gui).pageInstalled, true},
	{"queue", "安装", "Install", (*gui).pageQueue, true},
	{"mirror", "镜像", "Mirrors", (*gui).pageMirror, false},
	{"env", "环境", "Environment", (*gui).pageEnv, false},
	{"update", "更新", "Update", (*gui).pageUpdate, false},
	{"doctor", "体检", "Doctor", (*gui).pageDoctor, false},
	{"gc", "磁盘", "Storage", (*gui).pageGC, false},
	{"settings", "设置", "Settings", (*gui).pageSettings, false},
	// 只在安装页里跳转进来，不画在侧边栏
	{"versions", "可选版本", "Versions", (*gui).pageVersions, true},
}

// queueItem 是安装队列的一行：一个 spec 一条，状态机 wait → run → done/fail。
type queueItem struct {
	Spec    string
	State   string // wait / run / done / fail
	Msg     string
	Percent float64
	Tool    string
	Version string
}

// gui 是界面的全部状态。
type gui struct {
	svc *state.Service
	win *mygo.Window

	// 首屏
	loaded bool
	status state.Status
	tools  state.Tools

	// 当前页
	page string

	// quitting 是"正在退出"：关窗口时要放行（有托盘时平时是收进托盘）
	quitting bool
	// appCtx/appCancel 是后台任务（安装队列/load）的根 context：退出时取消，pk 子进程跟着退。
	appCtx    context.Context
	appCancel context.CancelFunc
	// prefsFrozen 是"gui.json 是更新版本写的"：本会话不回写，避免降级后覆盖新格式的偏好
	prefsFrozen bool
	// relayout 记"首屏数据已经到了、还要再要一帧"（首帧视口没生效时会少画几行）
	relayout bool
	// quitGrace / exitFn 是退出兜底的注入点（测试用；生产是 3s + os.Exit）
	quitGrace time.Duration
	exitFn    func(int)
	// addr 是本进程实际监听的回环地址（设置页“在浏览器里打开”要拼对端口）
	addr string
	// winWidth 是上一帧量到的窗口宽度：响应式分支（窄窗收侧栏）读它。
	// 布局完了才量得到，所以收放有一帧滞后，肉眼无感。
	winWidth float32

	// 各页数据（每页自己刷，互不阻塞）
	available []pkcli.AvailableTool
	versions  pkcli.Versions
	verTool   string
	verAll    bool
	verFilter string
	mirror    pkcli.Mirror
	probe     []pkcli.ProbeEntry
	probeTool string
	env       pkcli.EnvDoc
	envProj   bool
	whichCmd  string
	which     pkcli.Which
	doctor    state.Doctor
	doctorRan bool
	dGlobals  bool
	dProbe    bool
	gc        pkcli.GCResult
	gcKeep    int
	upd       update.Result
	auto      autostart.Status

	// 安装队列
	queue      []*queueItem
	queueInput string

	// clipboard 是测试用：没有窗口时 copyText 记在这里（不碰真实剪贴板）
	clipboard string

	// 托盘菜单项：切语言时改标签（原生菜单不会随视图重画，见 relabelTray）
	trayOpen *mygo.MenuItem
	trayQuit *mygo.MenuItem

	// 自升级的进度与结果（点「升级界面」之后页面上要有东西可看）
	applyStage string
	applyPct   float64
	applyMsg   string
	applyErr   bool
	// applying 为真表示“正在替换当前程序”：退出兑底要等它收尾，
	// 否则 os.Exit 会把应用停在“旧的已挪走、新的没拷完”的半残状态
	applying atomic.Bool

	// 界面偏好与临时状态
	themeMode int    // 0 跟随系统 / 1 浅色 / 2 深色
	lang      string // zh / en
	langIdx   int    // Segmented 绑定的下标（0 中文 / 1 EN）
	busy      map[string]bool
	flash     string
	flashErr  bool
	confirm   confirmBox

	// 列表状态必须跨帧存活（滚动位置、选择、列宽）
	tables map[string]*ui.ListState
	// open 是折叠组的开关（gc 的分组清单）
	open map[string]*bool
	// visited 记"这一页已经拉过一次数"（进页懒加载）
	visited map[string]bool
}

// confirmBox 是"这一步会改你机器"的统一确认框：open=true 才画，yes 由各页消费。
type confirmBox struct {
	open    bool
	title   string
	message string
	action  func()
}

func newGUI(svc *state.Service) *gui {
	g := &gui{
		svc:    svc,
		page:   "installed",
		busy:   map[string]bool{},
		tables: map[string]*ui.ListState{},
		lang:   "zh",
		gcKeep: 0,
	}
	g.appCtx, g.appCancel = context.WithCancel(context.Background())
	g.prefsLoad()
	return g
}

// appContext 是后台任务的根 context：退出时由 view() 在主线程取消（pk 子进程跟着退）。
func (g *gui) appContext() context.Context {
	if g.appCtx != nil {
		return g.appCtx
	}
	return context.Background()
}

// table 返回某个列表的持久状态（每页/每个表一个 key）。
func (g *gui) table(key string) *ui.ListState {
	if g.tables[key] == nil {
		g.tables[key] = &ui.ListState{}
	}
	return g.tables[key]
}

// view 是窗口的内容函数，每帧被调用一次。
func (g *gui) view(c *ui.Context) {
	if g.quitting && g.appCancel != nil {
		g.appCancel() // 退出：取消后台安装/取数（pk 子进程随 ctx 退出）
	}
	g.applyTheme(c)
	if !g.loaded {
		g.loaded = true
		g.refreshAll()
	}
	if g.flash != "" {
		msg := g.flash
		g.flash = ""
		c.Toast(msg)
	}
	if g.page != pageSeen {
		pageSeen = g.page
		g.prefsSave()
	}
	// 首屏数据到位的这一帧之后再要一帧：第一帧是按"视口还没生效"的高度算的，
	// 只画得出两三行，看起来像列表少了一半（2026-11-17 用户实测）。
	if g.relayout {
		g.relayout = false
		c.Invalidate()
	}

	root := ui.Column(c).Fill().Children(func() {
		g.header(c)
		ui.Divider(c)
		// Stretch：侧边栏要整列铺满（默认 AlignItems 是 Center，会把它挤到竖直中间）
		ui.Row(c).Fill().Grow(1).AlignItems(ui.Stretch).Children(func() {
			// 平铺而不是分组：mygo 的分组标题没法调样式，加一层反而看不出层级
			// 窄窗（<620）整个收掉：150 宽在 600 宽的窗口里要吃四分之一，正文会被挤成一条竖线。
			if !g.narrow() {
				ui.Sidebar(c, &g.page, func() {
					ui.SidebarItem(c, "installed", nil, g.t("已装工具", "Installed")).Children(func() {
						if n := len(g.tools.Outdated); n > 0 {
							ui.Badge(c, fmt.Sprint(n))
						}
					})
					ui.SidebarItem(c, "queue", nil, g.t("安装", "Install")).Children(func() {
						if n := g.queuePending(); n > 0 {
							ui.Badge(c, fmt.Sprint(n))
						}
					})
					ui.SidebarItem(c, "mirror", nil, g.t("镜像", "Mirrors"))
					ui.SidebarItem(c, "env", nil, g.t("环境", "Environment"))
					ui.SidebarItem(c, "update", nil, g.t("更新", "Update"))
					ui.SidebarItem(c, "doctor", nil, g.t("体检", "Doctor")).Children(func() {
						if n := len(g.doctor.Issues); n > 0 {
							ui.Badge(c, fmt.Sprint(n))
						}
					})
					ui.SidebarItem(c, "gc", nil, g.t("磁盘", "Storage"))
					ui.SidebarItem(c, "settings", nil, g.t("设置", "Settings"))
				}).Width(g.navWidth()).Transition(navResize)
			}
			if g.pageFills() {
				// 列表页：不套 Scroll，让 List 自己占满并滚动（首帧就画对，不会先画两三行）
				// Key=页 id + 入场动效：切页才重放，页内 ListState 在外部，不受影响。
				ui.Column(c).Fill().Grow(1).Padding(spaceLG, pagePadX).Gap(6).
					Key(g.page).Transition(pageEnter).Children(func() {
					g.pageView(c)
				})
			} else {
				ui.Scroll(c).Fill().Grow(1).Key(g.page).Transition(pageEnter).Children(func() {
					// 只填宽不填高：放在 Scroll 里时 Fill() 会把高度钉成视口高度，
					// 后面的表格就只剩表头可见（2026-11-15 实测踩到）
					ui.Column(c).FillWidth().Padding(spaceLG, pagePadX).Gap(6).Children(func() {
						g.pageView(c)
					})
				})
			}
		})
	})
	g.measure(root)

	g.confirmView(c)
}

// pageFills 判断当前页是不是"整页一张列表"（决定要不要套外层 Scroll）。
func (g *gui) pageFills() bool {
	for _, p := range pages {
		if p.id == g.page {
			return p.fill
		}
	}
	return false
}

// measure 记下这一帧量到的窗口宽度。Bounds 给的是布局结果，所以响应式分支
// 总是晚一帧：拖窗口时第一帧还按旧宽度画，第二帧才收放（不这么做就得到处传视口）。
func (g *gui) measure(root ui.Element) {
	if b := root.Bounds(); b.W > 0 {
		g.winWidth = b.W
	}
}

// narrow 是“窄到放不下侧栏”的阈值（<620）：改用顶栏下拉选页。
// 还没量到宽度时（第一帧）一律算宽：宁肯先用大布局，也别一开店就是窄窗版。
func (g *gui) narrow() bool { return g.winWidth > 0 && g.winWidth < narrowWidth }

// slim 是“侧栏先收一档”的阈值（780–620）：只压左侧留白，不动字号。
func (g *gui) slim() bool { return g.winWidth > 0 && g.winWidth < slimWidth }

func (g *gui) navWidth() float32 {
	if g.slim() {
		return sidebarSlimWidth
	}
	return sidebarFullWidth
}

// pagePicker 是窄窗下的页导航：侧栏收起来之后，页总得有个地方选。
//
// 绑定的是“当前页的文案”：Select 会写回 pick，Changed 时再反查 id。
// 文案随语言变，所以反查也按当前语言的文案比，不能存中文字面量。
func (g *gui) pagePicker(c *ui.Context) {
	labels, ids := g.navPages()
	pick := ""
	for i, id := range ids {
		if id == g.page {
			pick = labels[i]
		}
	}
	if pick == "" {
		// 当前页不在导航里（versions 只能从安装页跳进来）：空白下拉框会让人以为界面坏了。
		// 给触发器一个显示用的页名；选项仍是导航页，一选就跳走。
		pick = g.pageLabel(g.page)
	}
	ui.Select(c, &pick, labels).Width(118)
	if id := pageIDForLabel(labels, ids, pick); id != "" {
		g.page = id
	}
}

// pageIDForLabel 把顶栏下拉的**文案**反查回页 id：文案随语言变，不能存中文字面量。
// 抽成纯函数是为了能被测：窄窗下页切换完全依赖它（2026-12-05 审查发现没有用例覆盖）。
func pageIDForLabel(labels, ids []string, pick string) string {
	if pick == "" {
		return ""
	}
	for i, l := range labels {
		if l == pick {
			return ids[i]
		}
	}
	return ""
}

// pageLabel 返回某页当前语言的标题（不在导航里的页也要有显示文案）。
func (g *gui) pageLabel(id string) string {
	for _, p := range pages {
		if p.id == id {
			return g.t(p.zh, p.en)
		}
	}
	return id
}

// navPages 是“画在导航里”的那几页（versions 只能从安装页跳进来，不进导航）。
func (g *gui) navPages() (labels, ids []string) {
	for _, p := range pages {
		if p.id == "versions" {
			continue
		}
		labels = append(labels, g.t(p.zh, p.en))
		ids = append(ids, p.id)
	}
	return
}

// pageView 派发到当前页；第一次进某页时顺手把它的数据拉一次（每页只拉一次）。
func (g *gui) pageView(c *ui.Context) {
	g.ensureLoaded(g.page)
	for _, p := range pages {
		if p.id == g.page {
			p.build(g, c)
			return
		}
	}
	g.pageInstalled(c)
}

// refreshPage 重跑当前页的取数（顶栏刷新与进页懒加载共用）。
func (g *gui) refreshPage() {
	switch g.page {
	case "mirror":
		g.loadMirrors("")
	case "env":
		g.loadEnv(g.envProj)
	case "gc":
		g.runGC(false)
	case "update":
		g.checkUpdate() // 进页就查：空白页比"多一次请求"难看得多
	case "queue", "versions":
		g.reloadAvailable()
	case "installed":
		g.reloadTools()
	}
}

// ensureLoaded 是"进页就取数"的懒加载：镜像档、环境、磁盘预演、可装版本、更新检查各拉一次。
// 只有"会真的联网探测"的两个（源探测、体检）留给用户自己点 —— 它们慢且没必要自动跑。
func (g *gui) ensureLoaded(id string) {
	if g.visited == nil {
		g.visited = map[string]bool{}
	}
	if g.visited[id] {
		return
	}
	g.visited[id] = true
	switch id {
	case "mirror":
		g.loadMirrors("")
	case "env":
		g.loadEnv(g.envProj)
	case "gc":
		g.runGC(false)
	case "update":
		g.checkUpdate() // 进页就查：空白页比"多一次请求"难看得多
	case "queue", "versions":
		g.reloadAvailable()
	}
}

// header 是顶部状态条：CLI 状态 + 语言 + 主题 + 刷新。
//
// 只放"全局"的东西：每一页自己的刷新/操放在页标题行上，避免同一屏两个「刷新」。
func (g *gui) header(c *ui.Context) {
	ui.Row(c).FillWidth().Padding(spaceSM, spaceLG).Gap(10).AlignItems(ui.Center).Children(func() {
		ui.Text(c, "packnest").FontSize(fontTitle).Bold()
		if g.narrow() {
			g.pagePicker(c)
		}
		if g.status.OK && g.status.CLI != nil {
			if g.narrow() {
				// 窄窗：CLI 版本与路径都让给控件，否则“CLI 1.9.1”会被折成两行、
				// Refresh/语言/主题三个控件被挤到看不见（560 宽实测）。版本在设置页能看到。
				ui.Row(c).Grow(1).Children(func() {})
			} else {
				ui.Text(c, "CLI "+g.status.CLI.Version).TextColor(c.Theme().TextMuted)
				ui.Text(c, g.status.Path).TextColor(c.Theme().TextMuted).SingleLine().Grow(1)
			}
		} else {
			ui.Badge(c, g.t("未装 CLI", "CLI missing"))
			ui.Row(c).Grow(1).Children(func() {})
		}
		if g.busy["refresh"] {
			ui.Spinner(c)
		}
		ui.Button(c, g.t("刷新", "Refresh")).FontSize(fontButton).OnClick(g.refreshAll)
		lang := g.lang
		ui.Segmented(c, &g.langIdx, "中文", "EN") // langcheck:ignore “中文”是语言名自身的写法，不翻译
		if gotLang := langOf(g.langIdx); gotLang != lang {
			g.setLang(gotLang)
			g.prefsSave()
			g.relabelTray() // 托盘/菜单是原生元素，不重画就会一直是旧语言
		}
		ui.Segmented(c, &g.themeMode, g.t("跟随", "Auto"), g.t("浅", "Light"), g.t("深", "Dark"))
	}).Height(40)
	if g.themeMode != themeModeSeen {
		themeModeSeen = g.themeMode
		g.prefsSave()
	}

	// 没装 CLI 时给"对应平台"的安装命令（Windows 用户不该被塞一条 sh 命令）
	if !g.status.OK {
		ui.Row(c).FillWidth().Padding(0, pagePadX, spaceLG, pagePadX).Gap(8).Children(func() {
			ui.Text(c, g.t("首次使用先装 CLI：", "Install the CLI first:")).TextColor(c.Theme().Warning)
			ui.Text(c, installCmd(g.status.Platform)).Font("monospace").SingleLine()
			if ui.Button(c, g.t("复制", "Copy")).Clicked() {
				g.copyText(installCmd(g.status.Platform))
			}
		})
	}
}

// themeModeSeen / pageSeen 用来在控件直接改了绑定的值之后落盘偏好
// （Segmented 写 &g.themeMode、Sidebar 写 &g.page，都不经过我们的函数）。
var (
	themeModeSeen = 0
	pageSeen      = ""
)

// 主题按 (模式, 系统深浅) 缓存：视图每帧都要它，没必要每帧重新拼一遍调色板。
var themeCache = map[[2]int]*ui.Theme{}

// confirmView 画统一的确认框；action 只在用户点"确定"时执行。
func (g *gui) confirmView(c *ui.Context) {
	if !g.confirm.open {
		return
	}
	switch ui.AlertDialog(c, &g.confirm.open, g.confirm.title, g.confirm.message,
		g.t("取消", "Cancel"), g.t("确定", "Continue")) {
	case 1:
		act := g.confirm.action
		g.confirm.action = nil
		if act != nil {
			act()
		}
	}
}

// ask 弹确认框（会改用户机器/文件的操作必须先过这一关）。
func (g *gui) ask(title, msg string, action func()) {
	g.confirm = confirmBox{open: true, title: title, message: msg, action: action}
}

// refreshAll 刷新顶栏状态 + 已装清单，并重跑"当前页"的取数。
//
// 各页不再放自己的刷新按钮：一个刷新入口，点了就把眼前这页也刷了。
func (g *gui) refreshAll() {
	g.refreshPage()
	g.load("refresh", func() (commit, error) {
		st := g.svc.Status(g.appContext())
		auto := g.svc.Autostart()
		if !st.OK {
			return func() { g.status, g.auto = st, auto; g.relayout = true }, nil
		}
		tools, err := g.svc.Tools(g.appContext())
		if err != nil {
			return func() { g.status, g.auto = st, auto; g.relayout = true }, err
		}
		return func() { g.status, g.auto, g.tools = st, auto, tools; g.relayout = true }, nil
	})
}

// commit 是"后台算完、回主线程落值"的那一下：改 gui 的字段必须放在它里面。
type commit func()

// load 是"后台跑一次、回主线程收尾"的统一入口。
//
// key 相同的一次只跑一个（用户连点刷新不会起 10 个 pk 子进程）。
// work 在 goroutine 里跑、可以阻塞，但**不许碰 gui 的字段**：它只返回一个 commit，
// 由主线程执行——视图永远只在主线程读状态，这是 mygo 的线程模型（也是 -race 能过的前提）。
func (g *gui) load(key string, work func() (commit, error)) {
	if g.busy[key] || g.appContext().Err() != nil {
		return // 已在跑或已退出：不再起新的后台取数
	}
	if g.win == nil {
		// 测试环境（没有窗口）：同步执行，别起 goroutine —— 否则 commit 会与视图并发改状态，
		// -race 立刻红（而且测试本来就该是确定性的）。
		done, err := safeWork(work)
		if err == nil && done != nil {
			done()
		}
		return
	}
	g.busy[key] = true
	go func() {
		done, err := safeWork(work)
		g.onMain(func() {
			delete(g.busy, key) // 无论成功、失败还是 panic，这里一定要解掉
			if err != nil {
				g.flashErr = true
				g.flash = g.friendly(err)
				return
			}
			if done != nil {
				done()
			}
		})
	}()
}

// internalError 是 safeWork 兜住 panic 后包出来的错误：文案留给界面按语言渲染，
// 不在这里写死中文（否则英文界面会冒出一句中文）。
type internalError struct{ v any }

func (e internalError) Error() string { return fmt.Sprintf("panic: %v", e.v) }

// friendly 把错误翻译成用户能懂的话（退出码 5 = 另一个 pk 正在运行）。
func (g *gui) friendly(err error) string {
	var ie internalError
	switch {
	case err == nil:
		return ""
	case err == pkcli.ErrNotFound:
		return g.t("找不到 pk：这个界面需要先安装 CLI", "pk not found: this app needs the CLI installed first")
	case err == pkcli.ErrBusy:
		return g.t("另一个 pk 正在运行，稍后再试", "another pk is running; try again in a moment")
	case errors.Is(err, context.DeadlineExceeded):
		return g.t(
			"超时：这次请求 20 秒没完成（网络不通或源被墙），稍后再试或换镜像档",
			"timed out: this request did not finish in 20s (no network, or the source is blocked); retry later or switch mirrors")
	case errors.As(err, &ie):
		return g.t("内部错误：", "Internal error: ") + fmt.Sprint(ie.v)
	}
	return err.Error()
}

// safeWork 跑一次取数并兜住 panic：work 里崩了要变成一条错误交回去，
// 而不是让 goroutine 消失、busy 永久卡在 true —— 那在界面上就是"永远在转圈"。
func safeWork(work func() (commit, error)) (done commit, err error) {
	defer func() {
		if r := recover(); r != nil {
			err = internalError{v: r}
		}
	}()
	return work()
}

// onMain 把一段改状态的代码丢回主线程执行（测试里没有窗口时直接跑）。
//
// mygo 的约定：视图只在主线程读状态，所以任何后台 goroutine 改字段都必须过这里。
// onMain 把 fn 投递到 UI 主线程（**异步**：调用方不等它执行）。
func (g *gui) onMain(fn func()) {
	if g.win == nil {
		fn()
		return
	}
	g.win.Update(fn)
}

// onMainSync 是“要把主线程算出的结果拿回来”时用的：mygo.Window.Update 只投递不等待，
// 工作 goroutine 里“投递完立刻读那个变量”会读到零值（0.13.0 的安装队列就这么整队不装）。
// mygo.RunOnMain 会阻塞到 fn 执行完；没有窗口（ui.Tester）时直接内联执行。
func (g *gui) onMainSync(fn func()) {
	if g.win == nil {
		fn()
		return
	}
	mygo.RunOnMain(fn)
}

// browserURL 是“在浏览器里打开”要用的地址（跟 --addr 走，不硬编码端口）。
func (g *gui) browserURL() string {
	addr := g.addr
	if addr == "" {
		addr = "127.0.0.1:7799"
	}
	if host, port, err := net.SplitHostPort(addr); err == nil {
		if host == "" || host == "0.0.0.0" || host == "::" {
			host = "127.0.0.1"
		}
		addr = net.JoinHostPort(host, port)
	}
	return "http://" + addr + "/"
}

// flashNow 直接在主线程弹一条提示。
func (g *gui) flashNow(msg string) {
	g.flashErr = false
	g.flash = msg
}
