// upgrade：把已装工具升到索引最新（M7 / 1.4）。命令面第 10 个命令的编排层。
package install

import (
	"context"
	"slices"
	"sort"
	"strings"

	"github.com/packnest/packnest/internal/fetch"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/paths"
	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/spec"
	"github.com/packnest/packnest/internal/store"

	"github.com/packnest/packnest/internal/coded"
)

// UpgradeItem 是一个工具的升级结果。
type UpgradeItem struct {
	Tool    string `json:"tool"`
	From    string `json:"from"`
	To      string `json:"to"`
	Changed bool   `json:"changed"`
	// Skipped 说明为什么没升（已是最新 / 不参与升级 / 索引里没有稳定版）。
	// 由 cmd/pk 按 SkipErr 渲染后填进来（--json 的字段形状不变）。
	Skipped string `json:"skipped,omitempty"`
	// SkipErr 是"没升"的原因（码 + 参数）；文案在 cmd/pk/present。
	SkipErr error `json:"-"`
	// Err 是这一个工具失败的原因（其他工具继续）。--json 字段；文案由 cmd 渲染后填。
	Err string `json:"error,omitempty"`
	// ErrCoded 是同一个失败的码版（文案在 cmd/pk/present；内部包不写人话）。
	ErrCoded error `json:"-"`
}

// Upgrade 把 tools 里的工具升到索引最新版；tools 为空时用台账里所有已装工具。
//
// 语义（刻意与 `install` 不同）：
//   - **不动旧版本**：升级 = 装新版本 + 把默认切过去，旧版本留着，想清就 `pk gc --keep N`；
//   - **npm 不参与**：npm 是 node 的伴生包，按 node 精确版本配对（方案 §18.9），
//     跟着 node 一起换；单独升 npm 会配错 engines，所以这里跳过并给提示；
//   - **dry-run 只算不装**：返回每个工具将要从哪升到哪。
func (i *Installer) Upgrade(ctx context.Context, tools []string, dryRun bool) ([]UpgradeItem, error) {
	targets, skipped := i.upgradeTargets(tools)
	// 先把待升工具的索引一起拉回来（网络并行），后面逐个升时才不会排队等索引。
	i.PrefetchIndexes(ctx, targets)

	items := make([]UpgradeItem, 0, len(targets)+len(skipped))
	items = append(items, skipped...)

	for _, tool := range targets {
		// 只用预发布版本装过时，SortDesc 会把它们全丢掉 → 空列表（以前这里直接下标越界 panic）。
		from := ""
		if vs := spec.SortDesc(i.installedVersions(tool)); len(vs) > 0 {
			from = vs[0]
		}
		item := UpgradeItem{Tool: tool, From: from}
		p, err := i.opt.LookupProvider(tool)
		if err != nil {
			item.ErrCoded = err
			items = append(items, item)
			continue
		}
		idx, err := i.loadOrTakeIndex(ctx, p)
		if err != nil {
			item.ErrCoded = err
			items = append(items, item)
			continue
		}
		latest, ok := idx.Latest()
		if !ok {
			item.SkipErr = coded.New(CodeSkipNoStable, p.ID)
			items = append(items, item)
			continue
		}
		item.To = latest.Version
		if spec.SortDesc([]string{from, latest.Version})[0] != latest.Version || from == latest.Version {
			item.SkipErr = coded.New(CodeSkipUpToDate)
			items = append(items, item)
			continue
		}
		if dryRun {
			item.Changed = true
			items = append(items, item)
			continue
		}
		if _, err := i.Install(ctx, tool, latest.Version); err != nil {
			item.ErrCoded = err // 只给码：文案由 present.Text 渲染，别把 install.network(...) 糊上屏
			items = append(items, item)
			continue
		}
		// install 不抢已有全局默认（方案 §8.2），升级必须显式切过去，否则"升了但没生效"。
		if err := i.Activate(tool, latest.Version); err != nil {
			item.ErrCoded = err
			items = append(items, item)
			continue
		}
		item.Changed = true
		items = append(items, item)
	}
	sort.SliceStable(items, func(a, b int) bool { return items[a].Tool < items[b].Tool })
	return items, nil
}

// upgradeTargets 决定升哪些工具：显式参数优先，否则台账里所有工具（去重、排序、npm 例外）。
func (i *Installer) upgradeTargets(tools []string) (targets []string, skipped []UpgradeItem) {
	seen := map[string]bool{}
	add := func(tool string) {
		if seen[tool] {
			return
		}
		seen[tool] = true
		if tool == "npm" {
			from := ""
			if vs := spec.SortDesc(i.installedVersions("npm")); len(vs) > 0 {
				from = vs[0]
			}
			skipped = append(skipped, UpgradeItem{Tool: "npm", From: from,
				SkipErr: coded.New(CodeSkipNpmCompanion)})
			return
		}
		if len(i.installedVersions(tool)) == 0 {
			skipped = append(skipped, UpgradeItem{Tool: tool, SkipErr: coded.New(CodeSkipNotInstalled, tool)})
			return
		}
		targets = append(targets, tool)
	}
	if len(tools) > 0 {
		for _, t := range tools {
			add(t)
		}
		return targets, skipped
	}
	names := make([]string, 0, len(i.ledger.Installs))
	for _, in := range i.ledger.Installs {
		names = append(names, in.Tool)
	}
	sort.Strings(names)
	for _, t := range names {
		add(t)
	}
	return targets, skipped
}

// UpgradeSummary 给文案用的一行摘要。
func UpgradeSummary(items []UpgradeItem) (changed, failed int) {
	for _, it := range items {
		switch {
		case it.ErrCoded != nil || it.Err != "":
			failed++
		case it.Changed:
			changed++
		}
	}
	return changed, failed
}

// ---- 只读视图（原 listview.go）：台账 → 列表行、"可升级"提示 ----

// ActiveVersions 汇总"当前生效版本"：config 的全局默认优先，台账里的全局引用兜底。
func ActiveVersions(cfg *store.Config, ledger *store.Ledger) map[string]string {
	active := make(map[string]string, len(ledger.Installs))
	if cfg != nil {
		for tool, version := range cfg.Tools {
			active[tool] = version
		}
	}
	for _, in := range ledger.Installs {
		if _, ok := active[in.Tool]; ok {
			continue
		}
		for _, ref := range in.References {
			if ref.Kind == store.RefGlobal {
				active[in.Tool] = in.Version
				break
			}
		}
	}
	return active
}

// InstalledEntries 把台账变成列表行（按工具名 + 版本排序，输出稳定）。
func InstalledEntries(ledger *store.Ledger, active map[string]string) []jsonout.ToolEntry {
	entries := make([]jsonout.ToolEntry, 0, len(ledger.Installs))
	for _, in := range ledger.Installs {
		p, _ := provider.Get(in.Tool)
		entry := jsonout.ToolEntry{
			Name:     in.Tool,
			Version:  in.Version,
			Active:   active[in.Tool] == in.Version,
			Path:     in.Path,
			Requires: provider.Requires(p),
			Verified: in.Verified,
			Source:   provider.SourceOf(p),
		}
		if in.Tool == "node" {
			entry.NPM = &jsonout.ToolNPM{Version: in.NpmVersion, Replaced: in.NpmBundled}
		}
		// 台账里记着大小就直接用；1.5 之前的台账没有这个字段，退回 walk 一次。
		entry.SizeBytes = in.SizeBytes
		if entry.SizeBytes == 0 && in.Path != "" {
			entry.SizeBytes = store.DirSize(in.Path)
		}
		entries = append(entries, entry)
	}
	slices.SortFunc(entries, func(a, b jsonout.ToolEntry) int {
		if c := strings.Compare(a.Name, b.Name); c != 0 {
			return c
		}
		return strings.Compare(a.Version, b.Version)
	})
	return entries
}

// OutdatedHints 算"已装版本落后于索引最新"：只读索引缓存（离线客户端，零网络），没缓存就不提示。
func OutdatedHints(ctx context.Context, p paths.Paths, profile string, entries []jsonout.ToolEntry) []jsonout.OutdatedEntry {
	byTool := map[string][]string{}
	for _, e := range entries {
		byTool[e.Name] = append(byTool[e.Name], e.Version)
	}
	cacheOnly := &provider.IndexLoader{
		Client: &fetch.Client{Offline: true}, CacheDir: p.CacheMeta(), TTL: provider.DefaultIndexTTL,
	}
	var out []jsonout.OutdatedEntry
	for name, versions := range byTool {
		prov, err := provider.Get(name)
		if err != nil {
			continue
		}
		idx, err := cacheOnly.Load(ctx, prov, profile)
		if err != nil {
			continue
		}
		latest, ok := idx.Latest()
		cur := spec.SortDesc(versions)[0]
		if !ok || cur == latest.Version {
			continue
		}
		if spec.SortDesc([]string{cur, latest.Version})[0] == latest.Version {
			out = append(out, jsonout.OutdatedEntry{Name: name, Installed: cur, Latest: latest.Version, Advice: "pk upgrade " + name})
		}
	}
	slices.SortFunc(out, func(a, b jsonout.OutdatedEntry) int { return strings.Compare(a.Name, b.Name) })
	return out
}
