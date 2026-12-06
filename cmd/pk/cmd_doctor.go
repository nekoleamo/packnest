package main

import (
	"fmt"
	"io"
	"slices"

	"github.com/packnest/packnest/cmd/pk/present"
	"github.com/packnest/packnest/internal/coded"
	"github.com/packnest/packnest/internal/env"
	foreignmgr "github.com/packnest/packnest/internal/foreign"
	"github.com/packnest/packnest/internal/install"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/mirror"
	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/shim"
	"github.com/packnest/packnest/internal/store"
	"github.com/packnest/packnest/internal/verify"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// cmdDoctor 体检并给可执行建议（M0 覆盖：配置/镜像档/provider/台账/shim/PATH 顺序）。
//
// 各段拆成 doctor* 方法：原来一个 286 行的函数，改一处要读完整个体检流程才能确认上下文。
// 分段顺序就是用户看到的顺序（provider → 配置/镜像 → 根目录 → 台账 → 入口 → PATH →
// （可选）探测 / 全局包 / 其他管理器），每段只往同一个 issues 列表里塞问题。
func (a *app) cmdDoctor(args []string) int {
	fs := a.newFlagSet("doctor")
	globals := fs.Bool("globals", false, tr("检查全局包（engines / 原生 ABI / 命令遮蔽）", "check global packages (engines / native ABI / command shadowing)"))
	foreign := fs.Bool("foreign", false, tr("检测其他管理器（proto/nvm/volta/asdf/mise/fnm 等）并列版本", "detect other managers (proto/nvm/volta/asdf/mise/fnm etc.) and list versions"))
	probe := fs.Bool("probe", false, tr("探测镜像可达性；配合 --globals 还会用 node 实测 dlopen 原生模块", "probe mirror reachability; with --globals also dlopen native modules via node"))
	fix := fs.Bool("fix", false, tr("自动修可自动修的问题（PATH 托管块、pk/packnest 入口），并打印做了什么", "auto-fix what can be fixed (PATH block, pk/packnest entries) and print what was done"))
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}

	var issues []jsonout.Issue
	add := func(sev jsonout.Severity, code, msg string, detail map[string]any) {
		issues = append(issues, jsonout.Issue{Code: code, Severity: sev, Message: msg, Detail: detail})
	}

	a.doctorProviders(add)
	a.doctorConfigAndMirror(add)
	a.doctorRoot(add)
	ledger := a.doctorLedger(add)
	a.doctorShims(add)
	a.doctorPath(add)
	if *probe {
		a.doctorProbe(add)
	}
	a.doctorGoAndPython(add, ledger)
	if *globals {
		a.doctorGlobals(add, ledger, *probe)
	}
	if *foreign {
		a.doctorForeign(add)
	}
	a.doctorOtherManagers(add)

	out := jsonout.NewDoctor(issues)
	if *fix {
		out.Fixed = a.fixIssues(issues)
		// 修 PATH 托管块 / 用户 Path 后，当前 shell 拿不到新环境：把"怎么生效"一并给出去，
		// 让 GUI 与脚本能提示重开 shell 或 source 一次（1.8.2）。
		out.Reload = a.lastReload
	}
	if a.json {
		if err := jsonout.WriteJSON(a.out, out); err != nil {
			return a.fail(err)
		}
	} else {
		present.Issues(a.out, issues)
		if *fix {
			present.Fixed(a.out, out.Fixed)
			if out.Reload != nil {
				present.Reload(a.out, out.Reload)
			}
		}
	}
	if !out.OK {
		return jsonout.ExitFail
	}
	return jsonout.ExitOK
}

// issueAdder 是 doctor 各段往同一个 issues 列表里追加问题的回调（拆函数时只传它）。
type issueAdder func(sev jsonout.Severity, code, msg string, detail map[string]any)

// doctorProviders 查 provider 清单自洽性与内置发布公钥（不联网）。
func (a *app) doctorProviders(add issueAdder) {
	// 1. provider 清单（内嵌 TOML 自洽性 + 外部清单）
	if _, err := provider.All(); err != nil {
		add(jsonout.SeverityErr, "PROVIDERS_BAD", err.Error(), nil)
	}
	add(jsonout.SeverityInfo, "PROVIDERS_DIRS", tr("外部清单目录（不存在即未配置）", "external manifest dirs (absent = not configured)"), map[string]any{"dirs": provider.ExternalDirs(), "env": provider.ProvidersDirEnv})
	for _, is := range provider.ExternalIssues() {
		sev := jsonout.SeverityErr
		if is.Code == provider.IssueExternalConflict {
			sev = jsonout.SeverityWarn
		}
		msg := is.Message
		if is.Err != nil {
			msg = present.Text(is.Err) // 文案在 present；provider 只给码 + 参数
		}
		add(sev, is.Code, msg, map[string]any{"file": is.File})
	}
	if all, err := provider.All(); err == nil {
		for _, p := range all {
			if p.Source == provider.SourceExternal && p.InsecureTransport {
				add(jsonout.SeverityWarn, "PROVIDER_HTTP_URL",
					p.ID+tr(" 的清单里有 http:// 源（已由 ", " manifest has an http:// source (allowed by ")+provider.AllowHTTPEnv+tr("=1 放行，校验强度最高 weak）", "=1; verification can only be weak)"),
					map[string]any{"tool": p.ID, "file": p.Dir})
			}
		}
	}

	// 1c. 发布签名公钥：自托管源的产物验签靠它（install.sh 里另有一份，两处必须一致）
	if keys := verify.TrustedKeys(); len(keys) == 0 {
		add(jsonout.SeverityInfo, "TRUST_KEYS_UNCONFIGURED",
			tr("内置发布签名公钥为空：自己构建的正常，官方发布版应带 1-2 把", "no built-in release signing key: normal for self-built binaries, official releases ship 1-2"), nil)
	} else {
		add(jsonout.SeverityInfo, "TRUST_KEYS",
			fmt.Sprintf(tr("内置 %d 把发布签名公钥（sshsig，namespace %s）", "%d built-in release signing key(s) (sshsig, namespace %s)"), len(keys), verify.SSHSigNamespace), nil)
	}

	// 1b. 配置可读性
}

// doctorConfigAndMirror 查配置可读性、老机器遗留的 0644 备份、镜像档名。
func (a *app) doctorConfigAndMirror(add issueAdder) {
	if a.cfgErr != nil {
		add(jsonout.SeverityErr, "CONFIG_BROKEN", a.cfgErr.Error(), map[string]any{"path": a.paths.Config()})
	}

	// 1d. 备份文件权限：老版本 pk 用 0644 复制 0600 的 .npmrc / rc（里面有 token）。
	// 改代码只管新备份，老机器上的 0644 残留得靠这里抓出来并给可执行的 chmod。
	//
	// Windows 不查：os.Stat 对普通文件恒报 0666（ACL 才是真权限），查了就是永久误报，
	// 而且建议的 chmod / os.Chmod 在 Windows 是空操作，永远消不掉。
	// 匹配面只有 4 个 pk 专用文件名（~/.npmrc.pk.bak + rc 的 .pk.bak），归属靠名字判定；
	// 用 Lstat 且只认普通文件：符号链接一律跳过，免得顺着链去改别人文件的权限。
	if home, err := os.UserHomeDir(); err == nil && goos() != "windows" {
		for _, bak := range env.LooseBackupCandidates(home, goos(), os.Getenv) {
			fi, err := os.Lstat(bak)
			if err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm()&0o044 == 0 {
				continue
			}
			perm := fi.Mode().Perm()
			add(jsonout.SeverityWarn, "ENV_BACKUP_LOOSE",
				fmt.Sprintf(tr("%s 是 %04o：这份备份里可能有 npm token，同机其他用户可读", "%s is %04o: this backup may hold npm tokens readable by other local users"), bak, perm),
				map[string]any{"path": bak, "mode": fmt.Sprintf("%04o", perm), "advice": "chmod 600 " + bak})
		}
	}

	// 2. 镜像档
	if _, err := mirror.Get(a.cfg.Mirror); err != nil {
		add(jsonout.SeverityErr, "MIRROR_PROFILE_INVALID", err.Error(), map[string]any{"profile": a.cfg.Mirror})
	}
	if p, err := mirror.Get(a.cfg.Mirror); err == nil && p.Name == mirror.AutoProfile {
		add(jsonout.SeverityInfo, "MIRROR_AUTO", tr("镜像档为 auto：首次安装会探测并缓存 6h", "mirror profile is auto: the first install probes and caches for 6h"), nil)
	}

	// 3. 根目录状态（首次运行不算错）
}

// doctorRoot 查根目录存在性与云同步目录（首次运行不算错）。
func (a *app) doctorRoot(add issueAdder) {
	if _, err := os.Stat(a.paths.Root); err != nil {
		add(jsonout.SeverityInfo, "ROOT_ABSENT", tr("还没有安装过任何工具（目录不存在）", "nothing installed yet (directory does not exist)"), map[string]any{"root": a.paths.Root})
	}
	// 3a. 根目录落在云同步盘：同步进程会和 pk 抢文件（锁失效、台账可能被回滚成旧版本）
	if env.OnSyncDir(a.paths.Root) {
		add(jsonout.SeverityWarn, "ROOT_ON_SYNC_DIR",
			fmt.Sprintf(tr("%s 在云同步目录里：同步进程会与 pk 抢文件（锁可能失效、台账可能被回滚）", "%s is inside a cloud-sync folder: the sync process races pk for files (locks may break, the ledger may roll back)"), a.paths.Root),
			map[string]any{"root": a.paths.Root, "advice": tr("换到本机盘：PK_ROOT=~/.packnest，或 `pk --root <本机路径>`", "move to a local disk: PK_ROOT=~/.packnest, or `pk --root <local path>`")})
	}

	// 4. 台账自洽
}

// doctorLedger 读台账并自洽校验，返回台账（读不出来返回 nil，后续段据此跳过）。
func (a *app) doctorLedger(add issueAdder) *store.Ledger {
	ledger, recovered, err := store.LoadLedgerWithRecovery(a.paths.Ledger())
	if err != nil {
		add(jsonout.SeverityErr, "LEDGER_BROKEN", err.Error(), map[string]any{"path": a.paths.Ledger()})
	} else if recovered {
		add(jsonout.SeverityWarn, "LEDGER_RECOVERED",
			tr("台账主文件损坏，已用 .bak 恢复；下次写入会重建主文件", "ledger file was corrupt, restored from .bak; the next write rebuilds it"), map[string]any{"path": a.paths.Ledger()})
	}
	if err == nil {
		for _, issue := range ledger.Validate() {
			add(jsonout.SeverityErr, "LEDGER_INCONSISTENT", present.Text(coded.New(issue.Code, issue.Args...)), nil)
		}
		// 台账 schema 比本程序新：多半是用旧版 pk 打开了新版写过的数据（降级运行）
		if ledger.Schema > store.LedgerSchema {
			add(jsonout.SeverityErr, "LEDGER_SCHEMA_NEWER",
				fmt.Sprintf(tr("台账 schema 是 %d，本程序只支持到 %d：先升级 pk 再操作", "ledger schema is %d, this build supports up to %d: upgrade pk first"), ledger.Schema, store.LedgerSchema),
				map[string]any{"schema": ledger.Schema, "supported": store.LedgerSchema,
					"advice": tr("brew upgrade packnest，或重跑安装脚本拿最新版", "brew upgrade packnest, or rerun the install script for the latest")})
		}
	}

	// 5. 自身双名 shim
	return ledger
}

// doctorShims 查 pk/packnest 双名入口（缺失、损坏、指向不一致）。
func (a *app) doctorShims(add issueAdder) {
	selfTarget := map[string]string{}
	for _, name := range []string{shim.SelfName, shim.AliasName} {
		path, isShim, err := shim.Resolve(a.paths.Bin(), name, goos())
		if err == nil && path != "" {
			selfTarget[name] = path
		}
		switch {
		case err != nil:
			add(jsonout.SeverityWarn, "SHIM_BROKEN", fmt.Sprintf("%s: %v", name, err), map[string]any{"name": name})
		case path == "":
			add(jsonout.SeverityWarn, "SHIM_MISSING", fmt.Sprintf(tr("缺少 %s 入口（`pk install` 会补齐）", "missing the %s entry (`pk install` recreates it)"), name), map[string]any{"name": name})
		case !isShim:
			add(jsonout.SeverityInfo, "SHIM_PLAIN", fmt.Sprintf(tr("%s 是普通文件，不是我们建的入口", "%s is a regular file, not an entry we created"), name), map[string]any{"name": name, "path": path})
		}
	}

	// 5a. pk 与 packnest 指向不同二进制：双名入口被别的安装覆盖了一半
	if pkPath, ok := selfTarget[shim.SelfName]; ok {
		if aliasPath, ok2 := selfTarget[shim.AliasName]; ok2 && pkPath != aliasPath {
			add(jsonout.SeverityWarn, "SHIM_ALIAS_MISMATCH",
				fmt.Sprintf(tr("pk 与 packnest 指向不同的文件：%s / %s", "pk and packnest point to different files: %s / %s"), pkPath, aliasPath),
				map[string]any{"pk": pkPath, "packnest": aliasPath, "advice": tr("`pk install` 或 `pk uninstall --all` 后重装，让两个入口重指", "reinstall with `pk install` or `pk uninstall --all` so both entries repoint")})
		}
	}

	// 6. PATH 顺序（bin 必须在最前，方案 §6.7）
}

// doctorPath 查 PATH 顺序：bin 目录必须在最前（方案 §6.7）。
func (a *app) doctorPath(add issueAdder) {
	segs := splitPath(os.Getenv("PATH"))
	want := a.paths.Bin()
	if len(segs) == 0 || segs[0] != want {
		detail := map[string]any{"want_first": want,
			"hint": fmt.Sprintf(tr("PATH 需要（顺序固定）: %s", "PATH order (fixed): %s"), env.PathHint(a.paths.PathSegments()))}
		if slices.Contains(segs, want) {
			add(jsonout.SeverityWarn, "PATH_ORDER", fmt.Sprintf(tr("%s 不在 PATH 最前", "%s is not first on PATH"), want), detail)
		} else {
			add(jsonout.SeverityWarn, "PATH_MISSING", fmt.Sprintf(tr("%s 不在 PATH 里（`pk env --shell bash` 取片段）", "%s is not on PATH (`pk env --shell bash` prints a snippet)"), want), detail)
		}
	}

	// 6a. 镜像可达性（--probe 才探网，默认零网络）
}

// doctorProbe 探镜像可达性（只有 --probe 才会联网，默认零网络）。
func (a *app) doctorProbe(add issueAdder) {
	loader := &mirror.Prober{Client: a.client, Path: a.paths.Probe(), TTL: mirror.DefaultTTL}
	all, err := provider.All()
	if err == nil {
		for _, p := range all {
			urls := p.IndexURLs(a.cfg.Mirror)
			if len(urls) == 0 {
				continue
			}
			res := loader.ProbeOne(a.context(), urls[0])
			if !res.OK {
				add(jsonout.SeverityErr, "MIRROR_UNREACHABLE",
					fmt.Sprintf(tr("%s 的索引源不可达：%s", "index source unreachable for %s: %s"), p.ID, urls[0]),
					map[string]any{"tool": p.ID, "url": urls[0], "err": res.Err,
						"advice": tr("用 `pk mirror use cn` 换档，或用 PK_MIRROR 指向内网源", "switch with `pk mirror use cn`, or point PK_MIRROR at an internal source")})
			}
		}
	}
}

// doctorGoAndPython 查 go 的 GOTOOLCHAIN / GOBIN 与 pip 用户级安装（只提示，不改环境）。
func (a *app) doctorGoAndPython(add issueAdder, ledger *store.Ledger) {
	// 6b. go 的 GOTOOLCHAIN（方案 §6.6：不是 local 就多一个下载面）
	if ledger != nil && len(ledger.Versions("go")) > 0 {
		if env.GoToolchainNotLocal(os.Getenv) {
			add(jsonout.SeverityWarn, "GO_TOOLCHAIN_NOT_LOCAL",
				tr("GOTOOLCHAIN 不是 local：go 会按 go.mod 的 toolchain 声明自己再下一次工具链（多一个下载面）。用 `eval \"$(pk env --shell bash)\"` 让 GOTOOLCHAIN=local 生效",
					"GOTOOLCHAIN is not local: go re-downloads a toolchain declared in go.mod (one more download surface). Run `eval \"$(pk env --shell bash)\"` to get GOTOOLCHAIN=local"),
				map[string]any{"current": os.Getenv("GOTOOLCHAIN")})
		}
	}

	// 6b2. go install 的产物落在 GOBIN（默认 ~/go/bin），不在 pk 治理范围内：只提示，不改 GOBIN。
	if ledger != nil && len(ledger.Versions("go")) > 0 {
		bin := os.Getenv("GOBIN")
		if bin == "" {
			home, _ := os.UserHomeDir()
			bin = filepath.Join(home, "go", "bin")
		}
		if !slices.Contains(splitPath(os.Getenv("PATH")), bin) {
			add(jsonout.SeverityInfo, "GO_INSTALL_NOT_IN_PATH",
				fmt.Sprintf(tr("`go install` 的命令会落到 %s，但它不在 PATH（我们不替你设 GOBIN）", "`go install` writes to %s, which is not on PATH (we do not set GOBIN for you)"), bin),
				map[string]any{"dir": bin, "advice": tr("把该目录加进 PATH，或 `GOBIN=<某个已在 PATH 的目录> go install ...`", "add that dir to PATH, or `GOBIN=<a dir already on PATH> go install ...`")})
		}
	}

	// 6b3. pip 用户级安装（~/.local/lib/pythonX）不在治理范围：诚实说明，不接管 site-packages。
	if ledger != nil && len(ledger.Versions("python")) > 0 {
		add(jsonout.SeverityInfo, "PIP_USER_SITE_UNMANAGED",
			tr("pip 的用户级安装（~/.local/lib/pythonX）不归 pk 管；要隔离请用 venv（我们不改 site-packages）", "pip user installs (~/.local/lib/pythonX) are outside pk's scope; use a venv to isolate (we never touch site-packages)"), nil)
	}

}

// doctorGlobals 查全局包 engines / 原生 ABI / 命令遮蔽（方案 §8.5，只读不改）；
// probe 为真时还会用 node 的 dlopen 实测原生模块。
func (a *app) doctorGlobals(add issueAdder, ledger *store.Ledger, probe bool) {
	nodeVersion := a.cfg.Tools["node"]
	// ledger 可能为 nil（台账损坏且没有可用 .bak，doctorLedger 已经把问题报过了）：
	// 这里不能再崩一次，退化成"不知道 node 版本"即可。
	if nodeVersion == "" && ledger != nil {
		nodeVersion = ledger.Active("node")
	}
	for _, m := range a.globalPrefixes(nodeVersion) {
		pkgs, err := env.ScanGlobals(m.prefix, goos())
		if err != nil {
			add(jsonout.SeverityWarn, "GLOBALS_SCAN_FAILED", err.Error(), map[string]any{"prefix": m.prefix, "manager": m.name})
		}
		for _, problem := range env.CheckGlobals(pkgs, nodeVersion) {
			problem.Detail["manager"] = m.name // 码沿用 GLOBAL_*，来源靠 detail.manager 区分
			add(jsonout.SeverityWarn, problem.Code, globalProblemText(tr, problem), problem.Detail)
		}
		for _, problem := range env.CheckShadowing(pkgs, projectBins(a.cwd())) {
			problem.Detail["manager"] = m.name
			add(jsonout.SeverityInfo, problem.Code, globalProblemText(tr, problem), problem.Detail)
		}
		if probe { // --probe：真用 node 的 dlopen 试加载 .node（只加载二进制，不跑包代码）
			for _, problem := range env.ProbeNative(pkgs, a.nodeBin(ledger), 5*time.Second) {
				problem.Detail["manager"] = m.name
				add(jsonout.SeverityWarn, problem.Code, globalProblemText(tr, problem), problem.Detail)
			}
		}
		if len(pkgs) == 0 && m.name == "npm" {
			add(jsonout.SeverityInfo, "GLOBALS_NONE", fmt.Sprintf(tr("全局包目录里没有包（%s）", "no global packages (%s)"), m.prefix), map[string]any{"prefix": m.prefix})
		}
	}
}

// doctorForeign 列出其他管理器里的 node 版本与 PATH 抢占（--foreign 才跑）。
func (a *app) doctorForeign(add issueAdder) {
	home, _ := os.UserHomeDir()
	managers := foreignmgr.Scan(home)
	if len(managers) == 0 {
		add(jsonout.SeverityInfo, "FOREIGN_NONE", tr("没有检测到 proto/nvm/volta/asdf/mise/fnm/nodenv 的 node 版本目录", "no proto/nvm/volta/asdf/mise/fnm/nodenv node version dirs detected"), nil)
	}
	for _, m := range managers {
		add(jsonout.SeverityInfo, "FOREIGN_MANAGER",
			fmt.Sprintf(tr("%s 里有 %d 个 node 版本（%s…）", "%s has %d node versions (%s...)"), m.Name, len(m.Versions), strings.Join(tailVersions(m.Versions, 3), ", ")),
			map[string]any{"manager": m.Name, "path": m.Path, "versions": m.Versions,
				"advice": tr("只让一方管 node：把 ~/.packnest/bin 放到它前面，或移除对方的 shell 初始化行（我们不会自动改别人目录）", "let only one manager own node: put ~/.packnest/bin ahead of it, or drop the other tool's shell init line (we never modify other tools' dirs)")})
	}
	if conflicts := foreignmgr.PathConflicts(os.Getenv("PATH"), a.paths.Bin()); len(conflicts) > 0 {
		add(jsonout.SeverityWarn, "FOREIGN_SHIM_PRIORITY",
			tr("PATH 里这些目录排在 pk 前面，会抢走 node 命令：", "these dirs come before pk on PATH and will shadow node:")+strings.Join(conflicts, ", "),
			map[string]any{"dirs": conflicts, "advice": tr("把 ~/.packnest/bin 移到 PATH 最前（pk env --write 会加托管块）", "move ~/.packnest/bin to the front of PATH (`pk env --write` adds a managed block)")})
	}
}

// doctorOtherManagers 只看一眼常见目录是否存在（不读版本，只 stat 5 次）。
func (a *app) doctorOtherManagers(add issueAdder) {
	// 7. 其他管理器共存提示（只读，不自动改，方案 §18.10）
	for _, other := range []string{".proto", ".nvm", ".volta", ".asdf", ".mise"} {
		home, err := os.UserHomeDir()
		if err != nil {
			continue
		}
		dir := filepath.Join(home, other)
		if st, err := os.Stat(dir); err == nil && st.IsDir() {
			add(jsonout.SeverityInfo, "FOREIGN_MANAGER",
				fmt.Sprintf(tr("检测到 %s；两者都管 node 时请明确优先级（我们不自动改别人目录）", "detected %s; when both manage node, pick a priority explicitly (we never modify other tools' dirs)"), dir),
				map[string]any{"path": dir})
		}
	}
}

// isPkBackupPath 是 --fix 的归属判据：路径必须落在 pk 自己的备份命名集合
// （`~/.npmrc.pk.bak` + shell rc 的 `.pk.bak`）里才允许动权限。
// 这让 chmod 不再依赖“谁把路径塞进了 Detail”，也不依赖“用户没建过同名文件”这种巧合：
// 候选集是固定的 4 个名字，且必须与本机 home / shell 算出来的一致。
func isPkBackupPath(p string) bool {
	if p == "" || goos() == "windows" {
		return false // Windows 上 chmod 是空操作，也不存在 POSIX 权限
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return false
	}
	for _, c := range env.LooseBackupCandidates(home, goos(), os.Getenv) {
		if c == p {
			return true
		}
	}
	return false
}

// fixIssues 只修能安全自愈的三类：PATH 托管块（复用 `pk env --write`）、pk/packnest 入口、
// 以及我们自己写下的 `.pk.bak` 备份的权限。其余问题（锁、镜像不可达、台账损坏等）绝不自动改。
func (a *app) fixIssues(issues []jsonout.Issue) []string {
	needPath, needShim, done := false, false, []string{}
	var looseBak []string
	for _, is := range issues {
		switch is.Code {
		case "PATH_ORDER", "PATH_MISSING":
			needPath = true
		case "SHIM_MISSING", "SHIM_BROKEN", "SHIM_ALIAS_MISMATCH":
			needShim = true
		case "ENV_BACKUP_LOOSE":
			// 不直接信 Detail 里的路径：--fix 自己重算候选集，只有落在 pk 备份命名集合
			// （4 个固定文件名）里的才处理。将来谁往 detail 里塞别的路径也不会被 chmod。
			if p, ok := is.Detail["path"].(string); ok && isPkBackupPath(p) {
				looseBak = append(looseBak, p)
			}
		}
	}
	// 备份是我们自己写下的文件，收紧权限不会改任何用户配置。
	// chmod 只作用在普通文件上：符号链接跳过（否则等于改链那头的文件）。
	for _, p := range looseBak {
		if fi, err := os.Lstat(p); err != nil || !fi.Mode().IsRegular() {
			done = append(done, tr("跳过非普通文件: ", "skipped non-regular file: ")+p)
			continue
		}
		if err := os.Chmod(p, 0o600); err != nil {
			done = append(done, tr("收紧备份权限失败: ", "failed to tighten the backup mode: ")+p+": "+err.Error())
		} else {
			done = append(done, fmt.Sprintf(tr("把备份 %s 收紧到 0600", "tightened backup %s to 0600"), p))
		}
	}
	if needShim {
		if err := a.ensureSelfShims(); err != nil {
			done = append(done, tr("重建 pk/packnest 入口失败: ", "failed to rebuild the pk/packnest entries: ")+err.Error())
		} else {
			done = append(done, tr("重建 pk/packnest 入口（指向当前二进制）", "rebuild pk/packnest entries (point at the current binary)"))
		}
	}
	if needPath {
		// cmdEnv 会往 a.out 写人看的文案（--json 时还会写 JSON）：调到静默呈再调，避免污染 doctor 输出。
		out, j := a.out, a.json
		a.out, a.json = io.Discard, false
		code := a.cmdEnv([]string{"--write"})
		a.out, a.json = out, j
		if code == jsonout.ExitOK {
			done = append(done, tr("重写 shell 的 PATH 托管块（`pk env --write`，幂等）", "rewrite the shell PATH managed block (`pk env --write`, idempotent)"))
		}
	}
	return done
}

type globalPrefix struct {
	name   string
	prefix string
}

// nodeBin 返回当前生效 node 的真实路径（--probe 用它加载原生模块，走 shim 会多一层）。
func (a *app) nodeBin(ledger *store.Ledger) string {
	v := a.cfg.Tools["node"]
	if v == "" && ledger != nil {
		v = ledger.Active("node")
	}
	if v == "" {
		return ""
	}
	name := "node"
	if goos() == "windows" {
		name = "node.exe"
	}
	return filepath.Join(a.paths.ToolVersion("node", v), "bin", name)
}

// globalPrefixes 列出要体检的全局前缀：npm（含 per-version）→ pnpm（global/<N>）→ bun；
// 三者都是 node_modules 布局，复用同一套 GLOBAL_* 码，用 detail.manager 标来源（方案 B.5）。
func (a *app) globalPrefixes(nodeVersion string) []globalPrefix {
	prefix := a.paths.Global()
	if a.cfg.GlobalMode == "per-version" && nodeVersion != "" {
		prefix = filepath.Join(a.paths.Root, "global", "node-"+nodeVersion)
	}
	out := []globalPrefix{{"npm", prefix}}
	// pnpm 的 store 版本号不固定，逐个扫，不猜
	if entries, err := os.ReadDir(filepath.Join(prefix, "pnpm", "global")); err == nil {
		for _, e := range entries {
			if e.IsDir() {
				out = append(out, globalPrefix{"pnpm", filepath.Join(prefix, "pnpm", "global", e.Name())})
			}
		}
	}
	// bun：<BUN_INSTALL>/install/global
	return append(out, globalPrefix{"bun", filepath.Join(prefix, "bun", "install", "global")})
}

func projectBins(dir string) map[string]string {
	binDir := filepath.Join(dir, "node_modules", ".bin")
	entries, err := os.ReadDir(binDir)
	if err != nil {
		return nil
	}
	out := map[string]string{}
	for _, e := range entries {
		out[e.Name()] = "node_modules/.bin"
	}
	return out
}

// tailVersions 取最后 n 个版本（列表太长时只显示最新的几个）。
func tailVersions(versions []string, n int) []string {
	if len(versions) <= n {
		return versions
	}
	return versions[len(versions)-n:]
}

func splitPath(p string) []string {
	if p == "" {
		return nil
	}
	sep := string(os.PathListSeparator)
	parts := strings.Split(p, sep)
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

// projectPathSegments 读取当前目录的 pk.toml / pk.lock，返回项目锁定版本的 bin 目录。
//
// 用法：项目里 `.envrc` 写 `eval "$(pk env --project)"`，direnv 会在 cd 进来时把该项目的
// node/pnpm 等前置到 PATH —— 这就是tr("项目级覆盖全局默认", "project-level overrides the global default")的落地方式，不必把 shim 改成
// 每次调用都跑一遍解析的壳脚本（那会给每个 node 调用加几毫秒）。
func (a *app) projectPathSegments() ([]string, error) {
	project, err := install.LoadProject(a.cwd())
	if err != nil || len(project) == 0 {
		return nil, err
	}
	lock, err := install.LoadLock(a.cwd())
	if err != nil {
		return nil, err
	}
	ledger, err := store.LoadLedger(a.paths.Ledger())
	if err != nil {
		return nil, err
	}
	var segs []string
	for tool := range project {
		if tool == "npm" {
			continue // npm 跟着 node 的 prefix 走
		}
		version := ""
		if entry, ok := lock.Find(tool); ok {
			version = entry.Version
		} else if v := a.cfg.Tools[tool]; v != "" {
			version = v
		}
		if version == "" {
			continue
		}
		in := ledger.Find(tool, version)
		if in == nil {
			continue // 锁了但还没装：跳过，不阻断其余工具
		}
		segs = append(segs, filepath.Join(in.Path, "bin"))
	}
	return segs, nil
}

// globalProblemText 把 internal/env 的全局包告警（码 + detail）渲染成当前语言的一句话。
//
// 为什么不放在 internal/env：那里不许写界面文案（E1 的 L2），否则翻不了。
func globalProblemText(tr func(zh, en string) string, p env.GlobalProblem) string {
	str := func(k string) string { v, _ := p.Detail[k].(string); return v }
	switch p.Code {
	case "GLOBAL_ENGINES_UNMET":
		return fmt.Sprintf(tr("全局包 %s 要求 node %s，当前生效的是 %s",
			"global package %s needs node %s, but %s is active"),
			str("pkg"), str("needs"), str("have"))
	case "GLOBAL_SHADOWS_PROJECT":
		return fmt.Sprintf(tr("全局命令 %s（来自 %s）会遮蔽项目的 %s；`npm run` 不受影响",
			"global command %s (from %s) shadows %s from the project; `npm run` is unaffected"),
			str("bin"), str("global_pkg"), str("project_pkg"))
	case "GLOBAL_NATIVE_ABI":
		if file := str("file"); file != "" {
			// --probe 真加载失败那一条：detail.file 一定在
			return fmt.Sprintf(tr("全局包 %s 的原生模块在当前 node 上加载失败（%s）",
				"the native module of global package %s fails to load on the current node (%s)"),
				str("pkg"), filepath.Base(file))
		}
		return fmt.Sprintf(tr("全局包 %s 含原生模块（与 node ABI 绑定），切到其他 node 版本会失效；可 `npm rebuild %s`（离线）",
			"global package %s ships native modules (bound to the node ABI) and breaks after switching node versions; run `npm rebuild %s` (offline)"),
			str("pkg"), str("pkg"))
	}
	return p.Code
}
