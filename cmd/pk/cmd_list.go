package main

import (
	"errors"
	"fmt"
	"os"
	"slices"
	"strings"

	"github.com/packnest/packnest/cmd/pk/present"
	"github.com/packnest/packnest/internal/install"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/shim"
	"github.com/packnest/packnest/internal/spec"
	"github.com/packnest/packnest/internal/store"
)

// cmdList 列出已装工具（--available 时附带内嵌 provider 目录）。
func (a *app) cmdList(args []string) int {
	fs := a.newFlagSet("list")
	available := fs.Bool("available", false, tr("列出各工具的最新可用版本（索引默认 24h 缓存）", "list the latest available version per tool (index cached 24h)"))
	refresh := fs.Bool("refresh", false, tr("忽略索引缓存，强制重新拉取（配合 --available / 工具名）", "ignore the index cache and refetch (with --available / a tool name)"))
	all := fs.Bool("all", false, tr("配合工具名：列出全部可装版本（等于 --limit 0）", "with a tool name: list every installable version (= --limit 0)"))
	limit := fs.Int("limit", 20, tr("配合工具名：只列最近 N 个版本（0 = 全部）", "with a tool name: list the latest N versions (0 = all)"))
	major := fs.String("major", "", tr("配合工具名：只看某个大版本（如 --major 22；0.x 可写 0.10）", "with a tool name: only one major line (e.g. --major 22; use 0.10 for 0.x)"))
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}
	if fs.NArg() > 1 {
		return a.failUsage(errors.New(tr("用法: pk list [工具] [--available] [--refresh] [--all]", "usage: pk list [tool] [--available] [--refresh] [--all]")))
	}
	if tool := fs.Arg(0); tool != "" {
		n := *limit
		if *all || *major != "" {
			n = 0
		}
		if n < 0 {
			return a.failUsage(errors.New(tr("--limit 不能为负数", "--limit must not be negative")))
		}
		return a.listToolVersions(tool, *refresh, n, strings.TrimPrefix(*major, "v"))
	}

	ledger, recovered, err := store.LoadLedgerWithRecovery(a.paths.Ledger())
	if err != nil {
		return a.fail(err)
	}
	if recovered && !a.json {
		fmt.Fprintf(a.errOut, tr("pk: 台账损坏，已从 %s.bak 恢复（`pk doctor` 查看详情）\n", "pk: ledger was corrupt, recovered from %s.bak (see `pk doctor`)\n"), a.paths.Ledger())
	}

	entries := install.InstalledEntries(ledger, install.ActiveVersions(a.cfg, ledger))

	if a.json {
		if *available {
			a.refreshIndex = *refresh
			rows := a.availableRows()
			return a.emit(struct {
				Schema    int                     `json:"schema"`
				Mirror    string                  `json:"mirror"`
				Tools     []jsonout.ToolEntry     `json:"tools"`
				Available []provider.AvailableRow `json:"available"`
			}{jsonout.SchemaVersion, a.cfg.Mirror, entries, rows})
		}
		out := jsonout.NewList(entries)
		out.Outdated = install.OutdatedHints(a.context(), a.paths, a.cfg.Mirror, entries)
		return a.emit(out)
	}

	switch {
	case len(entries) == 0 && !*available:
		fmt.Fprintln(a.out, tr("还没装任何工具。`pk install node@22` 开始。", "No tools installed yet. Start with `pk install node@22`."))
	case len(entries) > 0:
		present.InstalledTable(a.out, entries)
	}

	if *available {
		a.refreshIndex = *refresh
		return a.printAvailable()
	}
	if hints := install.OutdatedHints(a.context(), a.paths, a.cfg.Mirror, entries); len(hints) > 0 {
		present.Upgrades(a.out, hints)
	}
	for _, e := range entries {
		if e.Source == provider.SourceExternal {
			fmt.Fprintln(a.out, tr("* 来自外部清单（", "* from an external manifest (")+strings.Join(provider.ExternalDirs(), string(os.PathListSeparator))+tr("）", ")"))
			break
		}
	}
	return jsonout.ExitOK
}

// availableRows 拉各工具的可用版本（失败只记录，不影响其他工具；并发在 provider 里）。
// 只给tr("最新 + 近几个 + LTS", "latest + recent + LTS")，所以走轻量索引（清单声明了 stable_urls 的工具会快一个数量级）。
func (a *app) availableRows() []provider.AvailableRow {
	loader := a.indexLoader()
	loader.Stable = true
	return provider.AvailableRows(a.context(), loader, nil, a.cfg.Mirror)
}

// printAvailable 打印各工具的最新可装版本（索引走缓存；离线时读 24h 内缓存）。
func (a *app) printAvailable() int {
	rows := a.availableRows()
	if a.json {
		return a.emit(struct {
			Schema int                     `json:"schema"`
			Mirror string                  `json:"mirror"`
			Tools  []provider.AvailableRow `json:"tools"`
		}{jsonout.SchemaVersion, a.cfg.Mirror, rows})
	}
	fmt.Fprintf(a.out, tr("可装版本（档位 %s；缓存 24h，离线读缓存）:\n", "installable versions (profile %s; cached 24h, offline reads cache):\n"), a.cfg.Mirror)
	for _, row := range rows {
		if row.Err != "" {
			fmt.Fprintf(a.out, tr("  %-7s 取不到索引: %s\n", "  %-7s index unavailable: %s\n"), row.Name, firstLine(row.Err))
			continue
		}
		extra := ""
		if row.LTS != "" {
			extra = " (lts " + row.LTS + ")"
		}
		if row.Stale {
			extra += tr(" [索引来自过期缓存]", " [index from stale cache]")
		}
		name := row.Name
		if row.Source == provider.SourceExternal {
			name += "*"
		}
		fmt.Fprintf(a.out, tr("  %-7s %-10s%s  近几个: %s\n", "  %-7s %-10s%s  recent: %s\n"),
			name, row.Latest, extra, strings.Join(row.Recent, ", "))
	}
	return jsonout.ExitOK
}

// indexLoader 造版本索引加载器（refreshIndex 为真时 0 = 每次回源，仍写缓存供 --offline 用）。
func (a *app) indexLoader() *provider.IndexLoader {
	ttl := provider.DefaultIndexTTL
	if a.refreshIndex {
		ttl = 0
	}
	return &provider.IndexLoader{Client: a.client, CacheDir: a.paths.CacheMeta(), TTL: ttl}
}

// listToolVersions 打印某一个工具的全部可装版本 + 本机已装（`pk list node`）。
//
// 单工具视图和 `--available` 的"每个工具一行"是两件事：这里要能看见完整版本集，
// 而不是只有最新版和"近几个"。三段：取数（provider/台账/索引）→ 过滤（大版本）→ 渲染
// （`--json` 与文本各一条出口；渲染见 printToolVersions / toolVersionsJSON）。
func (a *app) listToolVersions(name string, refresh bool, limit int, major string) int {
	p, err := provider.Get(name)
	if err != nil {
		return a.fail(err) // provider.Get 的报错里已经列了可用工具
	}
	ledger, _, lerr := store.LoadLedgerWithRecovery(a.paths.Ledger())
	if lerr != nil {
		return a.fail(lerr)
	}
	active := install.ActiveVersions(a.cfg, ledger)
	installed := make([]string, 0, 4)
	for _, in := range ledger.Installs {
		if in.Tool == name {
			installed = append(installed, in.Version)
		}
	}
	installed = spec.SortDesc(installed)

	_ = refresh // 缓存 TTL 由 a.refreshIndex 统一决定
	idx, err := a.indexLoader().Load(a.context(), p, a.cfg.Mirror)
	if err != nil {
		fmt.Fprintf(a.errOut, tr("pk: %s 的版本索引取不到: %v\n", "pk: cannot fetch the version index for %s: %v\n"), name, err)
		fmt.Fprintln(a.errOut, tr("试一试：pk list ", "try: pk list ")+name+tr(" --refresh（强制回源）· pk mirror probe（看哪个源通）· pk mirror use cn（换档）", " --refresh (force refetch) · pk mirror probe (which source works) · pk mirror use cn (switch profile)"))
		a.emitError(err, name, "", jsonout.ExitNetwork)
		return jsonout.ExitNetwork
	}

	ltsOf := make(map[string]string, len(idx.Versions))
	for _, v := range idx.Versions {
		if v.LTS != "" {
			ltsOf[v.Version] = v.LTS
		}
	}
	versions := spec.SortDesc(idx.VersionList()) // 降序、去预发布
	if major != "" {
		kept := make([]string, 0, len(versions))
		for _, v := range versions {
			if present.MajorOf(v) == major {
				kept = append(kept, v)
			}
		}
		if len(kept) == 0 {
			return a.failMsg(fmt.Sprintf(tr("pk: %s 没有 %s.x 的版本（pk list %s 看有哪些大版本）", "pk: %s has no %s.x versions (see `pk list %s` for majors)"), name, major, name), jsonout.ExitFail)
		}
		versions = kept
	}
	latest, hasLatest := idx.Latest()
	ltsLatest := ""
	if ltsVer, hasLTS := idx.LatestLTS(); hasLTS {
		ltsLatest = ltsVer.Version
	}

	v := present.ToolVersionsView{
		Name: name, Installed: installed, Active: active[name],
		Versions: versions, LTSOf: ltsOf, Latest: latest.Version,
		HasLatest: hasLatest, LTSLatest: ltsLatest, Limit: limit, Stale: idx.Stale, Major: major,
	}
	if a.json {
		return a.toolVersionsJSON(v)
	}
	present.ToolVersions(a.out, v)
	return jsonout.ExitOK
}

// toolView 是 `pk list <工具>` 的渲染输入（文本与 --json 共用同一份，避免两处各拼一遍）。
type toolView struct {
	name      string
	installed []string
	active    string // 当前默认版本（空 = 没有）
	versions  []string
	ltsOf     map[string]string
	latest    string
	hasLatest bool
	ltsLatest string
	limit     int
	stale     bool
	major     string // 只看某个大版本（空 = 全部）
}

// toolVersionsJSON 输出 `pk list <工具> --json`（schema 1；字段只增不改）。
func (a *app) toolVersionsJSON(v present.ToolVersionsView) int {
	type instEntry struct {
		Version string `json:"version"`
		Active  bool   `json:"active"`
	}
	type availEntry struct {
		Version   string `json:"version"`
		LTS       string `json:"lts,omitempty"`
		Installed bool   `json:"installed,omitempty"`
	}
	inst := make([]instEntry, 0, len(v.Installed))
	for _, ver := range v.Installed {
		inst = append(inst, instEntry{Version: ver, Active: v.Active == ver})
	}
	avail := make([]availEntry, 0, len(v.Versions))
	for _, ver := range v.Versions {
		avail = append(avail, availEntry{Version: ver, LTS: v.LTSOf[ver], Installed: slices.Contains(v.Installed, ver)})
	}
	return a.emit(struct {
		Schema    int          `json:"schema"`
		Tool      string       `json:"tool"`
		Latest    string       `json:"latest,omitempty"`
		LTS       string       `json:"lts,omitempty"`
		Total     int          `json:"total"`
		Installed []instEntry  `json:"installed"`
		Available []availEntry `json:"available"`
		Stale     bool         `json:"stale,omitempty"`
	}{jsonout.SchemaVersion, v.Name, v.Latest, v.LTSLatest, len(v.Versions), inst, avail, v.Stale})
}

// firstLine 取多行错误的第一行（列表里不刷屏）。
func firstLine(s string) string {
	if idx := strings.IndexByte(s, '\n'); idx > 0 {
		return s[:idx]
	}
	return s
}

// cmdWhich 解析 shim 到真实二进制路径（调试 shim / 双名一致性的唯一手段）。
func (a *app) cmdWhich(args []string) int {
	fs := a.newFlagSet("which")
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}
	if fs.NArg() != 1 {
		return a.failUsage(errors.New(tr("用法: pk which <命令>", "usage: pk which <command>")))
	}
	name := fs.Arg(0)
	path, isShim, err := shim.Resolve(a.paths.Bin(), name, goos())
	if err != nil {
		return a.fail(err)
	}
	if path == "" {
		return a.fail(errT(tr("命令 %q 不在 %s（`pk list` 看已装工具，`pk env` 检查 PATH）", "command %q is not in %s (see `pk list` for installed tools, `pk env` for PATH)"), name, a.paths.Bin()))
	}
	if a.json {
		return a.emit(struct {
			Schema int    `json:"schema"`
			Name   string `json:"name"`
			Path   string `json:"path"`
			Shim   bool   `json:"shim"`
		}{jsonout.SchemaVersion, name, path, isShim})
	}
	fmt.Fprintln(a.out, path)
	return jsonout.ExitOK
}
