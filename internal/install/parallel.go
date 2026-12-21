package install

import (
	"context"
	"fmt"
	"github.com/packnest/packnest/internal/coded"
	"os"
	"sync"

	"github.com/packnest/packnest/internal/archive"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/store"
	"github.com/packnest/packnest/internal/verify"
)

// prepared 是一次安装的"前半段"结果：校验、解压、伴生包都落在自己的 tmp 树里，
// 不碰台账、TOFU 主表、配置与 shim。并行只跑这一段，落盘统一由 commit 在主协程做。
type prepared struct {
	res    Result
	tmpDir string
	// skip 表示无需落盘（已装 / --dry-run）；plan 表示这是预览结果。
	skip bool
	plan bool
	p    *provider.Provider
	// events 是 prepare 阶段产生的事件（并行时不直接 emit，由 commit 按序补发）。
	// 必须是指针：切片头是值语义，缓存的 `[]Event{}` 在 append 重新分配后不会同步回 prep，
	// 于是 download/cache/verify 这些事件被静默丢掉（2026-11-15 实测：多工具安装的 NDJSON 只剩
	// resolve/done，GUI 就没进度条了）。
	events *eventSink
	// known 是本次校验用的 TOFU 副本（verify.Verify 会写 map，共享主表会并发写崩）。
	known    *verify.Known
	knownKey string
}

// eventSink 收集某个 worker 在 prepare 阶段产生的事件（只被那一个 goroutine 写，commit 时才读）。
type eventSink struct{ evs []jsonout.Event }

// worker 复制一份"只带自己 TOFU 副本"的视图：台账只读共享（层内没人写），
// prefetch 表互斥共享（同一个索引别拉 N 次），client 共享（fetch.Client 无可变状态）。
func (i *Installer) worker(events *eventSink) *Installer {
	sub := *i
	sub.known = cloneKnown(i.known)
	// client 的字段除了 Progress 都是只读的，值拷贝一份就能安全地挂自己的进度回调
	// （downloadFromChain 会临时改 Client.Progress，共享指针会互相覆盖）。
	if i.opt.Client != nil {
		cl := *i.opt.Client
		sub.opt.Client = &cl
	}
	if events != nil {
		sub.opt.Events = func(ev jsonout.Event) { events.evs = append(events.evs, ev) }
	}
	return &sub
}

func cloneKnown(k *verify.Known) *verify.Known {
	out := &verify.Known{Schema: k.Schema, Entries: make(map[string]verify.Entry, len(k.Entries))}
	for key, e := range k.Entries {
		out.Entries[key] = e
	}
	return out
}

// prepare 执行"能并行"的全部步骤：先问版本 → 已装/演练就返回 → 交给 stage 落盘。
// emitNow 为 true 时事件即时发出（单工具路径），为 false 时收集到 prepared.events 由 commit 补发。
func (i *Installer) prepare(ctx context.Context, tool, specStr string, emitNow bool) (*prepared, error) {
	p, err := i.opt.LookupProvider(tool)
	if err != nil {
		return nil, err
	}
	if err := i.checkRequires(p); err != nil {
		return nil, err
	}

	sub, evs := i.subInstall(tool, emitNow)

	// prep 先建好：任何一步失败都要带回给调用方（已发出的事件不能整段丢）。
	prep := &prepared{p: p, events: evs, known: sub.known}

	version, lockedSHA, resolved, idx, err := sub.resolveFor(ctx, p, tool, specStr)
	if err != nil {
		return prep, err
	}
	sub.emit(jsonout.Event{Ev: "resolve", Tool: tool, Version: version})

	target := i.opt.Paths.ToolVersion(tool, version)
	prep.res = Result{Tool: tool, Version: version, Path: target}
	if existing := i.ledger.Find(tool, version); existing != nil && !i.opt.Force {
		if _, statErr := os.Stat(target); statErr == nil {
			prep.res.Verified = existing.Verified
			prep.res.AlreadyInstalled = true
			prep.res.NPMVersion = existing.NpmVersion
			prep.res.NPMReplaced = existing.NpmBundled
			prep.skip = true
			return prep, nil
		}
	}

	if i.opt.DryRun {
		urls, err := p.ArtifactURLsFor(resolved, i.opt.GOOS, i.opt.GOARCH, i.opt.Profile)
		if err != nil {
			return prep, err
		}
		prep.res.Planned, prep.res.PlanURL, prep.res.PlanFormat = true, urls[0], extOrDefault(p, i.opt.GOOS)
		prep.res.PlanChecksum = fmt.Sprintf("%s(%s)", p.Checksum.Format, p.Checksum.Mode)
		sub.emit(jsonout.Event{Ev: "plan", Tool: tool, Version: version, Source: prep.res.PlanURL, Mode: prep.res.PlanChecksum})
		prep.skip, prep.plan = true, true
		return prep, nil
	}

	if err := sub.stage(ctx, p, resolved, idx, tool, version, lockedSHA, prep); err != nil {
		return prep, err
	}
	return prep, nil
}

// subInstall 造"子安装器"与事件出口：并行路径下每个工具一份 Client 副本与自己的进度回调，
// 单工具路径（emitNow）沿用 CLI 设在共享 Client 上的回调。
func (i *Installer) subInstall(tool string, emitNow bool) (*Installer, *eventSink) {
	if emitNow {
		return i, nil
	}
	evs := &eventSink{}
	sub := i.worker(evs)
	if i.opt.ProgressFor != nil && sub.opt.Client != nil {
		if cb := i.opt.ProgressFor(tool); cb != nil {
			prev := sub.opt.Client.Progress
			sub.opt.Client.Progress = func(done, total int64) {
				if prev != nil {
					prev(done, total)
				}
				cb(done, total)
			}
		}
	}
	return sub, evs
}

// resolveFor 决定装哪个版本（冻结读锁 / 探测后查索引），并统一过一遍最低版本检查。
func (i *Installer) resolveFor(ctx context.Context, p *provider.Provider, tool, specStr string) (string, string, provider.Version, *provider.Index, error) {
	var lockedSHA string
	var resolved provider.Version
	var idx *provider.Index
	if i.opt.Frozen {
		version, sha, err := i.lockedVersion(i.opt.Lock, tool)
		if err != nil {
			return "", "", provider.Version{}, nil, err
		}
		lockedSHA = sha
		resolved = provider.Version{Version: version}
	} else {
		i.resolveAutoProfile(ctx, p)
		var err error
		resolved, idx, err = i.resolveVersion(ctx, p, specStr)
		if err != nil {
			return "", "", provider.Version{}, nil, err
		}
	}
	version := resolved.Version
	if err := checkMinVersion(p, version); err != nil {
		return "", "", provider.Version{}, nil, err
	}
	return version, lockedSHA, resolved, idx, nil
}

// stage 把产物落到 <target>.tmp.<rand>（下载 → 校验 → 解压 → 伴生包），失败删临时目录。
func (i *Installer) stage(ctx context.Context, p *provider.Provider, resolved provider.Version, idx *provider.Index, tool, version, lockedSHA string, prep *prepared) error {
	archivePath, _, sha, vr, err := i.fetchArtifactVerified(ctx, p, resolved, idx)
	if err != nil {
		return err
	}
	prep.res.SHA256, prep.res.Verified = sha, vr.Verified
	i.emit(jsonout.Event{Ev: "verify", Tool: tool, Version: version, Mode: vr.Mode, OK: boolPtr(true),
		Msg: vr.Note, MsgCode: vr.NoteCode, MsgArgs: vr.NoteArgs})
	if i.opt.Frozen && lockedSHA != "" {
		if err := verifyLockedSHA(archivePath, lockedSHA); err != nil {
			return err
		}
	}

	target := prep.res.Path
	tmpDir := target + ".tmp." + randomSuffix()
	layout := archive.Layout{Strip: p.Layout.Strip, Single: p.Layout.Single, Bins: p.Layout.Bins, BinTargets: p.Layout.BinTargets}
	format, err := archive.FormatFor(extOrDefault(p, i.opt.GOOS))
	if err != nil {
		return err
	}
	// 解压要 1s 上下（纯 CPU），这段时间把伴生包索引先拉回来。
	i.prefetchCompanionIndex(ctx, p)

	placed := false
	defer func() {
		if !placed {
			_ = os.RemoveAll(tmpDir)
		}
	}()
	if err := archive.Extract(archivePath, tmpDir, format, layout, i.opt.GOOS); err != nil {
		_ = os.Remove(archivePath) // 归档损坏：缓存也删掉，下次重下
		return coded.Wrap(err, CodeExtractFailed)
	}

	npmVersion, npmBundled, err := i.applyCompanion(ctx, p, version, tmpDir, idx)
	if err != nil {
		return err
	}
	prep.res.NPMVersion, prep.res.NPMReplaced = npmVersion, npmBundled

	if err := i.applyGenericCompanions(ctx, p, version, tmpDir); err != nil {
		return err
	}

	prep.tmpDir = tmpDir
	prep.knownKey = verify.Key(p.ID, version, i.opt.GOOS+"-"+i.opt.GOARCH)
	placed = true // 交给 commit 决定去留
	return nil
}

// commit 是单写者阶段：改名落盘、写台账/TOFU、切默认、装 shim、corepack。
func (i *Installer) commit(ctx context.Context, prep *prepared) (Result, error) {
	res := prep.res
	// 并行路径的事件在 prepare 阶段被收集，这里按发生顺序补发（单工具路径 events 为 nil，已直接发出）。
	if prep.events != nil {
		for _, ev := range prep.events.evs {
			i.emit(ev)
		}
	}
	if prep.plan {
		return res, nil
	}
	if prep.skip {
		if prep.p.ID == "node" && i.opt.Corepack && !i.opt.DryRun {
			enabled, err := i.enableCorepack(ctx, res.Path)
			if err != nil {
				return res, err
			}
			res.Corepack = enabled
		}
		// 已经是最新版本也要发 done：`--json` 契约说“结束看 done”，
		// 少这一条会让脚本/GUI 队列行永远停在 resolve 上（0.14 前就是这样）。
		i.emit(jsonout.Event{Ev: "done", Tool: res.Tool, Version: res.Version, Path: res.Path})
		return res, nil
	}
	placed := false
	defer func() {
		if !placed {
			_ = os.RemoveAll(prep.tmpDir)
		}
	}()
	if err := i.replace(res.Path, prep.tmpDir); err != nil {
		return res, err
	}
	placed = true

	// 只并回"宿主自己那条"TOFU 记录（knownKey）。
	//
	// 曾经想整体合并 worker 副本（那样 npm 伴生的条目也能留下来、省一次求校验和），
	// 但实测会炸：npm 伴生包在有 shasum 时用 sha1、独立 npm 包用 sha512 integrity，
	// 同一个 key（npm@<ver>/<platform>）两种算法，整体合并后下一个校验就报
	// `sum.algo_changed`（TestAcceptance_Par_NPMConflict）。要合并必须先统一两条路径的算法，
	// 那是另一件事，记在 docs/progress.md 的待办里。
	if prep.known != nil && prep.knownKey != "" {
		if e, ok := prep.known.Get(prep.knownKey); ok {
			i.known.Entries[prep.knownKey] = e
		}
	}
	i.ledger.Upsert(store.Install{
		Tool: res.Tool, Version: res.Version, Path: res.Path,
		Source: i.opt.Profile, SHA256: res.SHA256, Verified: res.Verified, Transport: transportOf(prep.p),
		NpmBundled: res.NPMReplaced, NpmVersion: res.NPMVersion,
		Channel: "manual", SizeBytes: store.DirSize(res.Path),
	})
	if i.ActiveVersion(res.Tool) == "" {
		if err := i.Activate(res.Tool, res.Version); err != nil {
			return res, err
		}
		res.BecameDefault = true
	} else if i.ActiveVersion(res.Tool) == res.Version {
		if err := i.installShims(prep.p, res.Path); err != nil {
			return res, err
		}
	}
	if prep.p.ID == "node" && i.opt.Corepack {
		enabled, err := i.enableCorepack(ctx, res.Path)
		if err != nil {
			return res, err
		}
		res.Corepack = enabled
	}
	i.emit(jsonout.Event{Ev: "done", Tool: res.Tool, Version: res.Version, Path: res.Path})
	return res, nil
}

// Outcome 是一个目标的安装结果（与输入同序）。
type Outcome struct {
	Tool string
	Spec string
	Res  Result
	Err  error
}

// InstallMany 按"跨工具并行、同工具串行"安装一批目标：层内并发 prepare，层间按序 commit。
// 单目标时退化为串行 Install（行为与旧版一致，含进度条与事件时序）。
func (i *Installer) InstallMany(ctx context.Context, targets []Target) []Outcome {
	if len(targets) == 1 {
		res, err := i.Install(ctx, targets[0].Tool, targets[0].Spec)
		return []Outcome{{Tool: targets[0].Tool, Spec: targets[0].Spec, Res: res, Err: err}}
	}
	// 多目标：worker 会起后台索引预取，同样不能比这次操作活得更久（见 Installer.pfWG）。
	defer i.waitPrefetch()
	out := make([]Outcome, len(targets))
	for k, t := range targets {
		out[k] = Outcome{Tool: t.Tool, Spec: t.Spec}
	}
	// auto 档位必须在并发前定下来（resolveAutoProfile 会写 opt.Profile）。
	for _, t := range targets {
		if p, err := i.opt.LookupProvider(t.Tool); err == nil {
			i.resolveAutoProfile(ctx, p)
		}
	}
	levels := i.planLevels(targets)
	if i.opt.Atomic {
		return i.installAtomic(ctx, targets, out, levels)
	}
	for _, lvl := range levels {
		if err := ctx.Err(); err != nil {
			for _, k := range lvl {
				out[k].Err = err
			}
			continue
		}
		preps := make([]*prepared, len(lvl))
		errs := make([]error, len(lvl))
		// 固定 worker 池（≤3）按槽位下标准备：goroutine 数不随层内目标数线性增长。
		jobs := make(chan int, len(lvl))
		for s := range lvl {
			jobs <- s
		}
		close(jobs)
		var wg sync.WaitGroup
		for w := 0; w < maxDownloadWorkers && w < len(lvl); w++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for s := range jobs {
					k := lvl[s]
					preps[s], errs[s] = i.prepare(ctx, targets[k].Tool, targets[k].Spec, false)
				}
			}()
		}
		wg.Wait()
		for s, k := range lvl {
			if errs[s] != nil {
				// 失败目标已经发生的事件（resolve/download/verify）也要发出去：
				// --json 契约里 abort / 失败排在"该目标其它事件之后"，整段丢弃会让
				// 消费方以为这个工具什么都没发生。统一在主 goroutine 发，避免并发写事件流。
				i.flushEvents(preps[s])
				out[k].Err = errs[s]
				continue
			}
			out[k].Res, out[k].Err = i.commit(ctx, preps[s])
		}
	}
	return out
}

// planLevels 把目标分层：层内可并行，层间串行。
//
// 三条约束（都来自现有语义，不是新发明）：
//   - requires：pnpm/bun 需要 node，依赖方必须在下一层；
//   - 同一工具多 spec：Activate/shim 互相覆盖，必须按命令行顺序串行；
//   - shim 同名：node 的 bins 含 npm，npx/npm 与独立 npm 冲突，必须错层。
func (i *Installer) planLevels(targets []Target) [][]int {
	type meta struct {
		tool string
		rank int
		bins map[string]bool
	}
	metas := make([]meta, len(targets))
	rank := map[string]int{}
	var rankOf func(tool string, depth int) int
	rankOf = func(tool string, depth int) int {
		if depth > 8 { // 清单里不可能有环，防御一下
			return 0
		}
		if r, ok := rank[tool]; ok {
			return r
		}
		p, err := i.opt.LookupProvider(tool)
		if err != nil {
			return 0
		}
		r := 0
		for _, need := range p.Requires {
			if nr := rankOf(need, depth+1) + 1; nr > r {
				r = nr
			}
		}
		rank[tool] = r
		return r
	}
	for k, t := range targets {
		m := meta{tool: t.Tool, bins: map[string]bool{}}
		if p, err := i.opt.LookupProvider(t.Tool); err == nil {
			for _, b := range p.Layout.Bins {
				m.bins[b] = true
			}
		}
		m.rank = rankOf(t.Tool, 0)
		metas[k] = m
	}

	levels := make([][]int, 0, 4)
	lastOf := map[string]int{} // 同工具最后出现的层
	conflict := func(level int, m meta) bool {
		for _, other := range levels[level] {
			om := metas[other]
			if om.tool == m.tool {
				return true
			}
			for b := range m.bins {
				if om.bins[b] {
					return true
				}
			}
		}
		return false
	}
	for k, m := range metas {
		want := m.rank
		if lv, ok := lastOf[m.tool]; ok && lv+1 > want {
			want = lv + 1
		}
		for len(levels) <= want {
			levels = append(levels, nil)
		}
		for conflict(want, m) {
			want++
			for len(levels) <= want {
				levels = append(levels, nil)
			}
		}
		levels[want] = append(levels[want], k)
		lastOf[m.tool] = want
	}
	out := make([][]int, 0, len(levels))
	for _, l := range levels {
		if len(l) > 0 {
			out = append(out, l)
		}
	}
	return out
}

// installAtomic 是 --atomic 的实现：**先全部 prepare，再全部 commit**。
//
// 任一 prepare 失败 → 删掉所有已就绪的临时目录（磁盘零残留）、不写台账、不切默认版本，
// 并给每个未提交的目标发一条 `{"ev":"abort"}`（GUI/脚本据此知道"这一批整体没生效"）。
// commit 阶段失败时不回滚已落盘的目标（rename 是原子的，但跨工具没有真事务）——
// 文档里写清了这一点，别让 --atomic 听起来比它做到的更多。
func (i *Installer) installAtomic(ctx context.Context, targets []Target, out []Outcome, levels [][]int) []Outcome {
	i.planned = make(map[string]bool, len(targets))
	for _, t := range targets {
		i.planned[t.Tool] = true
	}

	preps := make([]*prepared, len(targets))
	errs := make([]error, len(targets))
	for _, lvl := range levels {
		if err := ctx.Err(); err != nil {
			for _, k := range lvl {
				errs[k] = err
			}
			break
		}
		// 与 installMany 同构：固定 worker 池（≤3）消费层内索引，不按目标数开 goroutine。
		jobs := make(chan int, len(lvl))
		for _, k := range lvl {
			jobs <- k
		}
		close(jobs)
		var wg sync.WaitGroup
		for w := 0; w < maxDownloadWorkers && w < len(lvl); w++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for k := range jobs {
					preps[k], errs[k] = i.prepare(ctx, targets[k].Tool, targets[k].Spec, false)
				}
			}()
		}
		wg.Wait()
		if firstErr(errs) != nil {
			break // 后续层不再 prepare：这一批要整体放弃
		}
	}

	// 全部 prepare 成功 → 按层提交（层内顺序即依赖顺序）
	committed := make([]bool, len(targets))
	if firstErr(errs) == nil {
		for _, lvl := range levels {
			for _, k := range lvl {
				out[k].Res, out[k].Err = i.commit(ctx, preps[k])
				if out[k].Err != nil {
					// 已 commit 的保持（无法回滚），其余转 abort
					errs[k] = out[k].Err
					break
				}
				committed[k] = true
			}
			if firstErr(errs) != nil {
				break
			}
		}
	}

	if err := firstErr(errs); err != nil {
		// prepare 阶段的失败先落到各自的 outcome 上（它们自己就是"失败"，不是"被放弃"）
		for k, perr := range errs {
			if perr != nil && out[k].Err == nil {
				out[k].Err = perr
			}
		}
		i.abortAll(targets, out, preps, committed, err)
	}
	return out
}

// abortAll 收拾残局：删临时目录（磁盘零残留）+ 为未提交目标发 abort 事件。
// committed 里的目标是"已经落盘的"：不回滚、不发 abort（commit 阶段失败只影响后面的人）。
func (i *Installer) abortAll(targets []Target, out []Outcome, preps []*prepared, committed []bool, cause error) {
	for k := range targets {
		// 不管这个目标是自己失败还是被放弃，prepare 阶段已经发生的事件都要先补发，
		// abort 必须排在它们之后（否则消费方按 tool 分组时会看到"先 abort 后 resolve"）。
		i.flushEvents(preps[k])
		if out[k].Err != nil { // 自己就失败了：保留它自己的错误，不再发 abort
			continue
		}
		if committed != nil && k < len(committed) && committed[k] {
			continue // 已经提交过了，不算"被放弃"
		}
		if preps[k] != nil && preps[k].tmpDir != "" {
			_ = os.RemoveAll(preps[k].tmpDir)
		}
		out[k].Err = coded.Wrap(&AbortError{Tool: targets[k].Tool, Cause: cause}, CodeAbortNotInstalled, targets[k].Tool)
		i.emit(jsonout.Event{Ev: "abort", Tool: targets[k].Tool,
			MsgCode: CodeAbortBatch, MsgArgs: []any{cause.Error()}})
	}
}

// flushEvents 把 prepare 阶段收集到的事件补发出去（**只在主 goroutine 调用**）。
// 并行路径的事件先攒在 prepared.events 里，正常由 commit 补发；失败/放弃的目标
// 以前直接丢掉这一份，等于把"这个工具下过载、验过签"的事实抹掉。
func (i *Installer) flushEvents(prep *prepared) {
	if prep == nil || prep.events == nil {
		return
	}
	for _, ev := range prep.events.evs {
		i.emit(ev)
	}
	prep.events.evs = nil // 防重复：commit 之后还会再补一次
}

// AbortError 表示"因为同一批里别的工具失败，这个目标没被落盘"（--atomic）。
type AbortError struct {
	Tool  string
	Cause error
}

// Error 只给日志/调试：用户看到的是 install.abort_not_installed 的模板
// （创建点用 coded.Wrap 包码，errors.As 仍能拿到 AbortError）。
func (e *AbortError) Error() string {
	return e.Tool + ": not installed: " + e.Cause.Error()
}

func (e *AbortError) Unwrap() error { return e.Cause }

// firstErr 返回第一个非 nil 错误（按 targets 顺序，保证可复现）。
func firstErr(errs []error) error {
	for _, err := range errs {
		if err != nil {
			return err
		}
	}
	return nil
}
