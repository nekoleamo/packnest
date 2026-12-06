// 安装记录的生命周期：全局默认切换（Activate）、引用计数、GC 与启动清扫、卸载提示
// （方案 §8.2 / §12.1 M4）。文件名按职责取，不再按里程碑编号 —— 编号会让人以为
// "M4 之后这里就不再动"，而 GC 与清扫几乎每版都在改。
package install

import (
	"context"
	"fmt"
	"github.com/packnest/packnest/internal/coded"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/packnest/packnest/internal/shim"
	"github.com/packnest/packnest/internal/spec"
	"github.com/packnest/packnest/internal/store"
	"github.com/packnest/packnest/internal/verify"
)

// Activate 把某工具某个已装版本设为全局默认：写 config.toml + 台账引用 + 重指 shim。
func (i *Installer) Activate(tool, version string) error {
	version = i.ResolveInstalled(tool, version)
	in := i.ledger.Find(tool, version)
	if in == nil {
		return coded.Wrap(ErrNotInstalled, CodeNotInstalled, tool, version, tool, version)
	}
	p, err := i.opt.LookupProvider(tool)
	if err != nil {
		return err
	}

	// 1. 台账引用：清掉该工具其他版本的全局引用，再给这个版本加上。
	for idx := range i.ledger.Installs {
		if i.ledger.Installs[idx].Tool != tool {
			continue
		}
		i.ledger.Installs[idx].References = dropRefKind(i.ledger.Installs[idx].References, store.RefGlobal)
	}
	if err := i.ledger.AddRef(tool, version, store.Ref{Kind: store.RefGlobal}); err != nil {
		return err
	}
	// 2. 配置里的全局默认。
	if i.opt.Cfg.Tools == nil {
		i.opt.Cfg.Tools = map[string]string{}
	}
	i.opt.Cfg.Tools[tool] = version
	// 3. shim 重指到该版本。
	return i.installShims(p, in.Path)
}

// installedVersion 把说明符解析到"已装"的版本：pk use node@24 → 实际装的 24.22.3。
// 精确命中优先；否则按 spec 在已装版本里取最优（不联网、不从索引解析）。
func (i *Installer) ResolveInstalled(tool, specStr string) string {
	return i.installedVersion(tool, specStr)
}

func (i *Installer) installedVersion(tool, specStr string) string {
	if i.ledger.Find(tool, specStr) != nil {
		return specStr
	}
	cands := make([]string, 0, 4)
	for _, in := range i.ledger.Installs {
		if in.Tool == tool {
			cands = append(cands, in.Version)
		}
	}
	sp, err := spec.Parse(specStr)
	if err != nil {
		return specStr
	}
	if best, ok := spec.Best(cands, sp); ok {
		return best
	}
	return specStr
}

// ActiveVersion 返回某工具当前生效的全局默认版本（空串表示没有）。
func (i *Installer) ActiveVersion(tool string) string {
	if v, ok := i.opt.Cfg.Tools[tool]; ok && v != "" {
		return v
	}
	return i.ledger.Active(tool)
}

// GCResult 是 gc 的结果。
type GCResult struct {
	// Removed 是被删掉的版本目录（"node@1.2.3"）。
	Removed []string
	// CacheRemoved 是被淘汰的缓存文件路径。
	CacheRemoved []string
	// KeptRef 是因为仍有引用而保留的版本。
	KeptRef []string
	// KeptRecent 是因为 `--keep N` 而保留的版本。
	KeptRecent []string
	// FreedBytes 是释放的字节数。
	FreedBytes int64
	DryRun     bool
	// Failures 是跳过的条目及原因（例如台账路径越界，拒绝删除）。
	Failures []error
}

// GC 回收零引用版本与超限缓存。
//
// 铁律（方案 §8.2 第 3/4 条）：只删台账里的记录；被引用（global/project/tool）的版本
// 必须有 --force 才删，`gc` 永远只清"零引用"的。
func (i *Installer) GC(ctx context.Context, cacheMax int64, dryRun, force bool) (GCResult, error) {
	res := GCResult{DryRun: dryRun}
	recent := i.keepRecentSet()

	// 1. 零引用版本。
	var keep []store.Install
	for _, in := range i.ledger.Installs {
		if recent[in.Tool+"@"+in.Version] {
			res.KeptRecent = append(res.KeptRecent, in.Tool+"@"+in.Version)
			keep = append(keep, in)
			continue
		}
		if len(in.References) > 0 && !force {
			for _, ref := range in.References {
				res.KeptRef = append(res.KeptRef, fmt.Sprintf("%s@%s (%s)", in.Tool, in.Version, ref.Kind))
			}
			keep = append(keep, in)
			continue
		}
		// 与 Uninstall 对称：台账是可手改的文件，路径不在 tools/ 下绝不删
		// （--root 指错或记录被改成 "../.." 时，没有这条就是"gc 删任意目录"）。
		if !i.insideTools(in.Path) {
			res.Failures = append(res.Failures, coded.New(CodePathOutsideTools, in.Path))
			keep = append(keep, in)
			continue
		}
		res.Removed = append(res.Removed, in.Tool+"@"+in.Version)
		res.FreedBytes += store.DirSize(in.Path)
		if dryRun {
			keep = append(keep, in)
			continue
		}
		if err := removeDirWithRetry(in.Path, 3); err != nil {
			// 删不掉就留着（Windows 上进程占用是常态），台账不动。
			res.Removed = res.Removed[:len(res.Removed)-1]
			keep = append(keep, in)
			continue
		}
		pruneEmptyDirs(filepath.Dir(in.Path), i.opt.Paths.Root)
		if err := i.removeShimsFor(in.Path); err != nil {
			return res, err
		}
		if i.ActiveVersion(in.Tool) == in.Version {
			i.clearActive(in.Tool)
			// 清掉默认版本后必须重新指向剩下的版本，否则 shim 被删光、命令静默从 PATH 消失
			// （与 Uninstall 的收尾对齐）。
			if err := i.repointAfterRemoval(in.Tool); err != nil {
				return res, err
			}
		}
	}
	if !dryRun {
		i.ledger.Installs = keep
	}

	// 2. 缓存上限。
	if cacheMax > 0 {
		prune, err := store.PruneCache(i.opt.Paths, cacheMax, i.now(), dryRun)
		if err != nil {
			return res, err
		}
		res.CacheRemoved = append(res.CacheRemoved, prune.Removed...)
		res.FreedBytes += prune.Bytes
	}
	sort.Strings(res.Removed)
	sort.Strings(res.CacheRemoved)
	sort.Strings(res.KeptRef)
	sort.Strings(res.KeptRecent)
	return res, nil
}

// keepRecentSet 返回 `--keep N` 要保留的 "tool@version" 集合（每个工具的最新 N 个）。
func (i *Installer) keepRecentSet() map[string]bool {
	n := i.opt.KeepVersions
	if n <= 0 {
		return nil
	}
	byTool := map[string][]string{}
	for _, in := range i.ledger.Installs {
		byTool[in.Tool] = append(byTool[in.Tool], in.Version)
	}
	out := map[string]bool{}
	for tool, versions := range byTool {
		for _, v := range spec.SortDesc(versions) {
			if n == 0 {
				break
			}
			out[tool+"@"+v] = true
			n--
		}
		n = i.opt.KeepVersions // 每个工具各自算
	}
	return out
}

// pruneEmptyDirs 自下而上删空目录（遇到非空立即停，绝不强删）。
//
// 卸载/GC 之后 tools/<tool>/ 往往剩下一个空壳，用户看到的不是“零残留”。
func pruneEmptyDirs(dir, stopAt string) {
	for dir != "" && dir != stopAt && strings.HasPrefix(dir, stopAt+string(filepath.Separator)) {
		if err := os.Remove(dir); err != nil {
			return
		}
		dir = filepath.Dir(dir)
	}
}

// clearActive 清掉某工具的全局默认（配置与台账引用）。
func (i *Installer) clearActive(tool string) {
	delete(i.opt.Cfg.Tools, tool)
	for idx := range i.ledger.Installs {
		if i.ledger.Installs[idx].Tool == tool {
			i.ledger.Installs[idx].References = dropRefKind(i.ledger.Installs[idx].References, store.RefGlobal)
		}
	}
}

// SweepStale 清扫崩溃残留（install/gc 之前调用）。
func (i *Installer) SweepStale() (store.SweepResult, error) {
	return store.SweepStale(i.opt.Paths, i.now(), store.StaleMaxAge)
}

// ResolveProjectShims 在"当前默认版本被删掉"后，把 shim 指向剩余的最新版本。
func (i *Installer) repointAfterRemoval(tool string) error {
	if i.ActiveVersion(tool) != "" {
		return nil
	}
	versions := i.installedVersions(tool)
	if len(versions) == 0 {
		return nil
	}
	newest := spec.SortDesc(versions)[0]
	return i.Activate(tool, newest)
}

func dropRefKind(refs []store.Ref, kind string) []store.Ref {
	out := refs[:0]
	for _, r := range refs {
		if r.Kind != kind {
			out = append(out, r)
		}
	}
	return out
}

// resolvePair 供 --frozen 使用：直接取锁里的精确版本（不做索引解析）。
func (i *Installer) lockedVersion(lock *Lock, tool string) (string, string, error) {
	entry, ok := lock.Find(tool)
	if !ok {
		return "", "", coded.New(CodeLockToolMissing, tool)
	}
	return entry.Version, entry.SHA256, nil
}

// recordCacheTouch 记录缓存使用时间（LRU 依据）。
//
// 并行安装时多个 worker 会同时走到这里：必须把 Load→Touch→Save 整体纳入锁，
// 否则两边各读到同一份旧索引、各写回一条，后写的把先写的盖掉（丢更新）。
func (i *Installer) recordCacheTouch(name string, now time.Time) {
	if i.cacheMu != nil {
		i.cacheMu.Lock()
		defer i.cacheMu.Unlock()
	}
	idx, err := store.LoadCacheIndex(i.opt.Paths.CacheIndex())
	if err != nil {
		return
	}
	path := filepath.Join(i.opt.Paths.CacheArchives(), name)
	st, statErr := os.Stat(path)
	if statErr != nil {
		return
	}
	idx.Touch(name, st.Size(), now)
	_ = idx.Save(i.opt.Paths.CacheIndex())
}

// verifyLockedSHA 校验产物是否与锁里的 sha256 一致。
func verifyLockedSHA(archivePath, want string) error {
	if want == "" {
		return nil
	}
	got, err := verify.SHA256File(archivePath)
	if err != nil {
		return err
	}
	if !strings.EqualFold(got, want) {
		return coded.Wrap(verify.ErrChecksum, CodeLockSHAMismatch, want, got)
	}
	return nil
}

// InstallChannel 说明"这个 pk 二进制是怎么装进来的" —— 不同渠道要用不同的命令才能删干净。
type InstallChannel struct {
	Name string // brew / npm / scoop / script-posix / script-windows / manual
	Hint string // 给用户照抄的命令（含中文注解；进 --json 的 channel_hint 契约字段）
	// HintEN 是给人读输出用的英文版（json:"-"：不动 --json 契约，同 mirror 的 DisplayEN）。
	HintEN string `json:"-"`
	Dir    string // 已知的安装目录（来自 state/install.json）
}

// 渠道识别：pk 自己是怎么装进来的（纯函数，`pk uninstall --all` 与 GUI 共用）。

// SelfRemoveHint 生成"删掉 pk 自己"的命令（按平台）。
func SelfRemoveHint(dir, goos string) string {
	if goos == "windows" {
		return `Remove-Item -Recurse -Force "` + dir + `"   （在该目录下的 pk.exe 被占用时先关掉所有窗口）` // langcheck:ignore 命令+中文注解，英文版见 HintEN
	}
	return "rm -f " + filepath.Join(dir, "pk") + " " + filepath.Join(dir, "packnest")
}

// DetectInstallChannel 按可执行文件的路径判断渠道（纯函数，便于单测）。
//
// 判不出来不算错：自托管/手动拷贝就是这种，直接告诉用户删哪个文件。

func DetectInstallChannel(exePath, goos string) InstallChannel {
	// 手工归一化：filepath.ToSlash 在非 Windows 上不会把 "\\" 转成 "/"，
	// 而渠道判断必须是跨平台的（同一套规则要能识别 cnpm/scoop 的路径）。
	p := strings.ToLower(strings.ReplaceAll(exePath, `\`, "/"))
	switch {
	case strings.Contains(p, "/cellar/packnest/") || strings.Contains(p, "/homebrew/cellar/packnest/"):
		return InstallChannel{Name: "brew", Hint: "brew uninstall packnest && brew untap nekoleamo/packnest"}
	case strings.Contains(p, "/node_modules/packnest/") || strings.Contains(p, "/node_modules/@packnest/"):
		return InstallChannel{Name: "npm", Hint: "npm uninstall -g packnest"}
	case strings.Contains(p, "/scoop/apps/packnest/"):
		return InstallChannel{Name: "scoop", Hint: "scoop uninstall packnest && scoop bucket rm nekoleamo"}
	case goos == "windows" && strings.Contains(p, "/packnest/bin/"):
		return InstallChannel{Name: "script-windows",
			Hint:   `删除 "%LOCALAPPDATA%\packnest\bin"（pk env --unset 会把 PATH 项一并去掉）`,
			HintEN: `remove "%LOCALAPPDATA%\packnest\bin" (pk env --unset also drops the PATH entry)`}
	case goos != "windows" && (strings.Contains(p, "/.local/bin/") || strings.Contains(p, "/.packnest/bin/")):
		return InstallChannel{Name: "script-posix",
			Hint:   "rm -f ~/.local/bin/pk ~/.local/bin/packnest（若是自托管目录，删对应文件）",
			HintEN: "rm -f ~/.local/bin/pk ~/.local/bin/packnest (for a self-hosted dir, delete the file there)"}
	}
	return InstallChannel{Name: "manual",
		Hint:   "直接删除这个文件：" + exePath, // langcheck:ignore 拼接式（英文版在 HintEN）
		HintEN: "delete this file: " + exePath}
}

// ---------------------------------------------------------------------------
// `pk uninstall --all` 的决策与执行层（原 uninstallplan.go）：只算"删什么"（PlanUninstallAll），
// 再动手（ApplyUninstallAll）。放在 m4（台账驱动的生命周期）里，是因为它们共用同一套引用计数规则。
// ---------------------------------------------------------------------------

// UninstallAllOptions 是 `pk uninstall --all` 的开关。
// `--self`（连 pk 二进制一起删）不在这里：它要用当前进程的可执行路径，属 cmd 的事。
type UninstallAllOptions struct {
	Purge     bool // 连 PK_ROOT 一起删
	KeepCache bool // 配合 Purge：保留 cache/（离线可重装）
}

// UninstallPlan 描述"会删什么"，只看台账与配置、**不动盘**（打印、预览、单测都用它）。
type UninstallPlan struct {
	Tools  []string          // "node@22.23.5"，已排序
	Active map[string]string // 工具 → 当前全局默认版本（打印 * 标记用）
	BinDir string
	Root   string
	// Cache 是 PK_CACHE 指定的独立缓存目录（空 = 缓存在 <Root>/cache 里，随之一起删）。
	Cache     string
	Purge     bool
	KeepCache bool
}

// UninstallResult 是 ApplyUninstallAll 的结果。
type UninstallResult struct {
	Removed  []string // 成功删掉的 "tool@version"
	Failures []string // 逐条失败原因（其余照常继续；--json 字段，发送前由 cmd/pk 渲染）
	// FailureErrs 是 FailureErrs 的码版：文案在 cmd/pk/present，内部包只给码 + 参数。
	FailureErrs []error `json:"-"`
	Purged      bool    // PK_ROOT 是否真的删掉了
}

// PlanUninstallAll 汇总要删的版本与路径，不碰盘。
func (i *Installer) PlanUninstallAll(opts UninstallAllOptions) UninstallPlan {
	p := UninstallPlan{
		Active: map[string]string{}, BinDir: i.opt.Paths.Bin(), Root: i.opt.Paths.Root,
		Cache: i.opt.Paths.CacheRoot, Purge: opts.Purge, KeepCache: opts.KeepCache,
	}
	for _, in := range i.ledger.Installs {
		p.Tools = append(p.Tools, in.Tool+"@"+in.Version)
		if _, ok := p.Active[in.Tool]; !ok {
			p.Active[in.Tool] = i.ActiveVersion(in.Tool)
		}
	}
	sort.Strings(p.Tools)
	return p
}

// ApplyUninstallAll 按 plan 动手：删运行时（引用不再拦路）+ 自入口 shim + （可选）连根删 PK_ROOT。
// 单条失败只记进 Failures，不中断其余删除。
func (i *Installer) ApplyUninstallAll(p UninstallPlan) UninstallResult {
	res := UninstallResult{Removed: make([]string, 0, len(p.Tools))}
	for _, t := range p.Tools {
		idx := strings.LastIndex(t, "@")
		if idx <= 0 {
			continue
		}
		if err := i.Uninstall(t[:idx], t[idx+1:], true); err != nil {
			res.FailureErrs = append(res.FailureErrs, fmt.Errorf("%s: %w", t, err))
			continue
		}
		res.Removed = append(res.Removed, t)
	}

	// 自入口（pk / packnest）在 bin 里，留着会指向一个马上被删的二进制。
	for _, name := range []string{shim.SelfName, shim.AliasName} {
		if i.opt.GOOS == "windows" {
			_ = os.Remove(shim.CmdPath(p.BinDir, name))
			_ = os.Remove(filepath.Join(p.BinDir, name+".exe"))
			continue
		}
		_ = os.Remove(filepath.Join(p.BinDir, name))
	}

	if !p.Purge {
		if err := i.Finalize(); err != nil {
			res.FailureErrs = append(res.FailureErrs, err)
		}
		return res
	}
	if !p.KeepCache {
		if err := os.RemoveAll(p.Root); err != nil {
			res.FailureErrs = append(res.FailureErrs, coded.Wrap(err, CodeRemoveFailed, p.Root))
			return res
		}
		res.Purged = true
		return res
	}
	// 连根删但保留 cache/（离线可重装）
	entries, rerr := os.ReadDir(p.Root)
	if rerr != nil {
		// 读不到根目录（不存在 / 不可读）时什么也没删，不能骗用户说"已连根删除"
		res.FailureErrs = append(res.FailureErrs, coded.Wrap(rerr, CodeRemoveFailed, p.Root))
		return res
	}
	for _, e := range entries {
		if e.Name() == "cache" {
			continue
		}
		if err := os.RemoveAll(filepath.Join(p.Root, e.Name())); err != nil {
			res.FailureErrs = append(res.FailureErrs, coded.Wrap(err, CodeRemoveFailed, e.Name()))
		}
	}
	res.Purged = true
	return res
}
