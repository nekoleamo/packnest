package main

import (
	"errors"
	"fmt"
	"github.com/packnest/packnest/cmd/pk/present"
	"github.com/packnest/packnest/internal/env"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/mirror"
	"github.com/packnest/packnest/internal/paths"
	"github.com/packnest/packnest/internal/provider"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// `pk env` 与它用到的 shell/rc 判定（从 cmd_doctor.go 拆出来，单文件别长过 600 行）。

// cmdEnv 输出 shell 环境片段（默认只打印，不落盘）。
func (a *app) cmdEnv(args []string) int {
	fs := a.newFlagSet("env")
	shellName := fs.String("shell", "", tr("shell 方言: bash|zsh|sh|powershell（默认看 $SHELL）", "shell dialect: bash|zsh|sh|powershell (default: $SHELL)"))
	write := fs.Bool("write", false, tr("把托管块写进 shell rc（幂等，只改自己那一段）", "write the managed block into your shell rc (idempotent, only that block)"))
	unset := fs.Bool("unset", false, tr("删掉 rc 里的托管块", "remove the managed block from rc"))
	completion := fs.String("completion", "", tr("输出 shell 补全脚本: bash|zsh|powershell", "print a shell completion script: bash|zsh|powershell"))
	rcFile := fs.String("rc", "", tr("写哪个 rc 文件（默认按 $SHELL 猜，如 ~/.zshrc）", "which rc file to edit (default: guessed from $SHELL, e.g. ~/.zshrc)"))
	projectScope := fs.Bool("project", false, tr("输出项目级环境：把 pk.toml/pk.lock 锁定的版本目录前置到 PATH（配合 direnv 用）", "print project env: prepend the versions pinned by pk.toml/pk.lock to PATH (for direnv)"))
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}
	if *completion != "" {
		if err := present.WriteCompletion(a.out, *completion); err != nil {
			return a.failUsage(err)
		}
		return jsonout.ExitOK
	}
	dialect := *shellName
	if dialect == "" {
		dialect = env.DetectShell()
	}
	sh, err := env.ParseShell(dialect)
	if err != nil {
		return a.failUsage(err)
	}

	vars := append(env.RegistryVars(a.cfg.Mirror), env.SharedVars(a.paths, env.NpmCacheDir(a.paths))...)
	if p, err := provider.Get("go"); err == nil && p.Toolchain != nil {
		vars = append(vars, env.ToolchainVars(p.Toolchain.Env)...)
	}
	vars = env.MergeVars(vars)

	pathSegs := a.paths.PathSegments()
	if *projectScope {
		projectSegs, err := a.projectPathSegments()
		if err != nil {
			return a.fail(err)
		}
		if len(projectSegs) == 0 {
			fmt.Fprintln(a.errOut, tr("pk: 当前目录没有 pk.toml，或锁定的工具还没安装", "pk: no pk.toml in the current directory, or a pinned tool is not installed"))
		}
		pathSegs = append(projectSegs, pathSegs...)
	}

	if *write || *unset {
		return a.envWrite(sh, vars, pathSegs, *rcFile, *unset)
	}

	if a.json {
		return a.emit(struct {
			Schema     int      `json:"schema"`
			Shell      string   `json:"shell"`
			Path       []string `json:"path"`
			Env        []env.KV `json:"env"`
			ScriptHint string   `json:"script_hint"`
		}{
			Schema:     jsonout.SchemaVersion,
			Shell:      string(sh),
			Path:       a.paths.PathSegments(),
			Env:        vars,
			ScriptHint: "eval \"$(pk env --shell " + string(sh) + ")\"",
		})
	}
	fmt.Fprint(a.out, env.ExportScript(vars, pathSegs, sh))
	return jsonout.ExitOK
}

// envWrite 是 `pk env --write|--unset` 的落盘路径：写/删 rc 里的托管块，
// Windows 上还走注册表的用户 Path（见 envWindowsPath）。
func (a *app) envWrite(sh env.Shell, vars []env.KV, pathSegs []string, rcFile string, unset bool) int {
	home, err := os.UserHomeDir()
	if err != nil {
		return a.fail(err)
	}
	targets := env.WriteTargets(rcFile, sh, goos(), home, os.Getenv)

	// Windows：PATH 走注册表里用户环境变量（不受 ExecutionPolicy 影响，cmd/PowerShell/Git Bash 都认）。
	if goos() == "windows" && rcFile == "" {
		a.envWindowsPath(pathSegs, unset)
	}

	blocked, targets := a.envEffectiveTargets(targets, sh)

	if unset {
		for _, rc := range targets {
			if err := env.RemoveManagedBlock(rc); err != nil {
				return a.fail(err)
			}
			if !a.json {
				fmt.Fprintf(a.out, tr("已删掉 %s 里的 packnest 托管块\n", "removed the packnest block from %s\n"), rc)
			}
		}
		if blocked && !a.json {
			fmt.Fprintln(a.out, tr("（PowerShell 执行策略禁止脚本，profile 里的块本来就不会生效）", "(PowerShell execution policy blocks scripts, so a profile block would never apply)"))
		}
		return jsonout.ExitOK
	}
	block := env.ExportScript(vars, pathSegs, sh)
	if len(targets) == 0 && !a.json {
		fmt.Fprintln(a.out, tr("没有可写的 profile；PATH 已经交给系统环境变量。", "no writable profile; PATH is handled by the system environment."))
		fmt.Fprintln(a.out, tr("要让 registry/GOPROXY 这些变量也常驻，二选一：", "to persist registry/GOPROXY too, pick one:"))
		fmt.Fprintln(a.out, tr("  1) Set-ExecutionPolicy -Scope CurrentUser RemoteSigned   然后重跑 pk env --write", "  1) Set-ExecutionPolicy -Scope CurrentUser RemoteSigned   then rerun pk env --write"))
		fmt.Fprintln(a.out, tr("  2) 每次会话：pk env --shell powershell | Invoke-Expression", "  2) every session: pk env --shell powershell | Invoke-Expression"))
		fmt.Fprintln(a.out, tr("（本次已生效的部分：用户 Path；改动只涉及 packnest 自己的目录）", "(applied this time: user Path only; changes are limited to packnest's own dirs)"))
	}
	for _, rc := range targets {
		if err := env.WriteManagedBlock(rc, block); err != nil {
			return a.fail(err)
		}
		if !a.json {
			fmt.Fprintf(a.out, tr("已写入 %s 的托管块（块外内容未改动；备份在 %s.pk.bak）\n", "wrote the managed block into %s (nothing outside it changed; backup at %s.pk.bak)\n"), rc, rc)
		}
	}
	// targets 可能被 envEffectiveTargets 过滤空（PowerShell 执行策略禁止脚本、只剩 PS5 profile）：
	// 那样没有"要写的文件"，但也不该 panic —— --json 契约要求总是给出结构。
	rc := ""
	if len(targets) > 0 {
		rc = targets[0]
	}
	a.lastReload = reloadAdviceFor(sh, goos(), targets, os.Getenv("SHELL"))
	if a.json {
		return a.emit(struct {
			Schema int                   `json:"schema"`
			RC     string                `json:"rc"`
			RCs    []string              `json:"rcs"`
			Block  string                `json:"block"`
			Reload *jsonout.ReloadAdvice `json:"reload,omitempty"`
		}{jsonout.SchemaVersion, rc, targets, block, a.lastReload})
	}
	if sh == env.ShellPowerShell {
		fmt.Fprintln(a.out, tr("新开一个 PowerShell 窗口生效（当前窗口可先执行上面的片段，或用 `pk env --shell powershell | Invoke-Expression`）", "open a new PowerShell window (or run the snippet above / `pk env --shell powershell | Invoke-Expression`)"))
		fmt.Fprint(a.out, tr("确认写到哪个 profile：pwsh 里执行 `$PROFILE`；Windows PowerShell 5.1 是另一个路径（两块都已写）\n", "to confirm which profile: run `$PROFILE` in pwsh; Windows PowerShell 5.1 uses another path (both blocks were written)\n"))
	} else {
		fmt.Fprintln(a.out, tr("新开一个 shell，或 `source ", "open a new shell, or `source ")+rc+tr("` 生效", "`"))
	}
	return jsonout.ExitOK
}

// envWindowsPath 在 Windows 上把 PATH 段写进注册表的「用户变量 Path」：改前备份旧值，
// 改后给"重开窗口"的提示（注册表只对新进程生效）。
func (a *app) envWindowsPath(pathSegs []string, unset bool) {
	changed, before, after, perr := env.RemoveUserPath(pathSegs)
	if !unset {
		changed, before, after, perr = env.AddUserPath(pathSegs)
	}
	if perr == nil && changed {
		// 兜底：改用户 PATH 前留一份旧值，出问题能照着抄回去；备份没写成要如实告警，不能谎称已备份。
		bak := filepath.Join(a.paths.State(), "user-path.bak.txt")
		berr := os.MkdirAll(filepath.Dir(bak), 0o755)
		if berr == nil {
			berr = os.WriteFile(bak, []byte(before+"\n"), 0o644)
		}
		if berr != nil {
			fmt.Fprintf(a.errOut, tr("pk: 警告：旧 Path 备份失败（%v）；改动已生效，但无法自动回滚到旧值\n",
				"pk: warning: failed to back up the old Path (%v); the change is applied but cannot be rolled back automatically\n"), berr)
		} else if !a.json {
			fmt.Fprintf(a.out, tr("旧 Path 已备份到 %s\n", "old Path backed up to %s\n"), bak)
		}
	}
	_ = after
	if perr != nil {
		fmt.Fprintf(a.errOut, tr("pk: 更新用户 PATH 失败（可手动把 %s 加进「用户变量 Path」）: %v\n", "pk: failed to update the user PATH (add %s to the user Path variable manually): %v\n"),
			strings.Join(pathSegs, ";"), perr)
	}
	if !a.json {
		if changed {
			fmt.Fprintln(a.out, tr("已更新用户 Path（注册表用户环境变量，新开窗口生效）", "user Path updated (registry user env; effective in new windows)"))
		} else {
			fmt.Fprintln(a.out, tr("用户 Path 里已经有这些目录（无需改动）", "user Path already contains these dirs (nothing to do)"))
		}
	}
	if changed {
		// 注册表用户 Path 只对**新进程**生效：当前窗口必须重开（或临时 eval 一次）。
		a.lastReload = &jsonout.ReloadAdvice{
			Needed:  true,
			Shell:   "powershell",
			Command: "",
			Files:   []string{"registry:user-path"},
			Msg: tr("已改注册表里的用户 Path，只对新开的窗口生效：重开一个终端；当前窗口可临时 `pk env --shell powershell | Invoke-Expression`",
				"the user Path in the registry was updated and only applies to new windows: reopen a terminal, or run `pk env --shell powershell | Invoke-Expression` in the current one"),
		}
	}
}

// envEffectiveTargets 过滤出实际要写的 profile：PowerShell 执行策略禁止加载脚本时，
// Windows PowerShell 5.1 的 profile 写了只会让每个新窗口报错 —— 不写，并把旧块清掉。
func (a *app) envEffectiveTargets(targets []string, sh env.Shell) (bool, []string) {
	blocked := sh == env.ShellPowerShell && goos() == "windows" && env.PowerShellScriptsBlocked()
	effective := make([]string, 0, len(targets))
	for _, t := range targets {
		if blocked && strings.Contains(strings.ToLower(t), "windowspowershell") {
			// 清不掉旧块不该阻断本次写入，但不能静默吞：这个目标已被排除出 effective，
			// 后面不会再碰它，不报就永远没人知道旧块还在。
			if err := env.RemoveManagedBlock(t); err != nil {
				fmt.Fprintf(a.errOut, tr("警告：清理 %s 里的 packnest 托管块失败：%v\n", "warning: failed to remove the packnest block from %s: %v\n"), t, err)
			}
			if !a.json {
				fmt.Fprintf(a.out, tr("跳过 %s（执行策略禁止加载脚本；已清掉其中的 packnest 托管块）\n", "skipping %s (execution policy blocks scripts; the packnest block was removed)\n"), t)
			}
			continue
		}
		effective = append(effective, t)
	}
	return blocked, effective
}

// npmCacheDir 沿用已有 ~/.npm（绝不迁移不复制），不存在才用自己的缓存目录。

// ---------------------------------------------------------------------------
// `pk mirror`（原 cmd_mirror.go）：与 `pk env` 同属tr("环境配置", "environment")这一组。
// ---------------------------------------------------------------------------

func goos() string { return runtime.GOOS }

// cmdMirror 是镜像档的门面命令：list / probe / use（write 属 M5）。
func (a *app) cmdMirror(args []string) int {
	if len(args) == 0 {
		return a.failUsage(errors.New(tr("用法: pk mirror list|probe|use <档位>", "usage: pk mirror list|probe|use <profile>")))
	}
	sub, rest := strings.ToLower(args[0]), args[1:] // 与文档/MCP 一致：子命令大小写不敏感
	switch sub {
	case "list":
		return a.mirrorList()
	case "probe":
		return a.mirrorProbe(rest)
	case "use":
		return a.mirrorUse(rest)
	case "write":
		return a.mirrorWrite(rest)
	}
	return a.failUsage(errT(tr("未知子命令 pk mirror %s", "unknown subcommand pk mirror %s"), sub))
}

func (a *app) mirrorList() int {
	current := a.cfg.Mirror
	if a.json {
		type row struct {
			Name     string `json:"name"`
			Display  string `json:"display"`
			Registry string `json:"registry"`
			Current  bool   `json:"current"`
		}
		rows := make([]row, 0, len(mirror.Profiles()))
		for _, p := range mirror.Profiles() {
			rows = append(rows, row{p.Name, p.Display, p.Registry, p.Name == current})
		}
		return a.emit(struct {
			Schema  int    `json:"schema"`
			Current string `json:"current"`
			Mirror  []row  `json:"mirrors"`
		}{jsonout.SchemaVersion, current, rows})
	}
	fmt.Fprintf(a.out, tr("当前档位: %s\n", "active profile: %s\n"), current)
	for _, p := range mirror.Profiles() {
		mark := " "
		if p.Name == current {
			mark = "*"
		}
		display, note := p.Localized(present.LangIsEN())
		fmt.Fprintf(a.out, "  %s %-8s %-16s %s\n      %s\n", mark, p.Name, display, p.Registry, note)
	}
	fmt.Fprintln(a.out, tr("  (auto 表示自动探测：普通命令只探首选 + 上轮最优，结果缓存 6h)", "  (auto = detect automatically: regular commands probe the preferred source plus last round's best; cached 6h)"))
	if current == mirror.AutoProfile {
		if p, err := provider.Get("node"); err == nil {
			prober := &mirror.Prober{Client: a.client, Path: a.paths.Probe()}
			if resolved := mirror.CachedProfile(prober, p.Index.URLs["default"], p.Index.URLs["cn"], a.now(), mirror.DefaultTTL); resolved != "" {
				fmt.Fprintf(a.out, tr("  auto 当前判定: %s（来自探测缓存；国外环境会判 default）\n", "  auto currently resolves to: %s (from the probe cache; outside China it picks default)\n"), resolved)
			} else {
				fmt.Fprintln(a.out, tr("  auto 当前判定: 未探测（第一次 install 时会探，并把结果缓存）", "  auto currently resolves to: not probed yet (the first install probes and caches it)"))
			}
		}
	}
	return jsonout.ExitOK
}

func (a *app) mirrorProbe(args []string) int {
	fs := a.newFlagSet("mirror probe")
	only := fs.String("tool", "", tr("只探测某个工具的索引源", "probe only one tool's index source"))
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}

	all, err := provider.All()
	if err != nil {
		return a.fail(err)
	}
	prober := &mirror.Prober{Client: a.client, Path: a.paths.Probe(), TTL: mirror.DefaultTTL}

	var urls []string
	for _, p := range all {
		if *only != "" && p.ID != *only {
			continue
		}
		urls = append(urls, p.IndexURLs(a.cfg.Mirror)...)
	}
	if len(urls) == 0 {
		return a.fail(errors.New(tr("没有可探测的源（检查 --tool 与 provider 清单）", "no source to probe (check --tool and the provider manifests)")))
	}
	results := prober.Probe(a.context(), urls)

	if a.json {
		return a.emit(struct {
			Schema  int             `json:"schema"`
			Results []mirror.Result `json:"results"`
		}{jsonout.SchemaVersion, results})
	}
	ok := 0
	for _, r := range results {
		status := "OK  "
		if !r.OK {
			status = "FAIL"
		} else {
			ok++
		}
		fmt.Fprintf(a.out, "  %s %5dms %s\n", status, r.LatencyMS, r.URL)
		if !r.OK && r.Err != "" {
			advice := ""
			if r.Advice {
				advice = tr("（建议：`pk mirror use cn` 或检查代理 HTTPS_PROXY）",
					" (suggestion: `pk mirror use cn` or check the HTTPS_PROXY setting)")
			}
			fmt.Fprintf(a.out, "       └ %s%s\n", r.Err, advice)
		}
	}
	fmt.Fprintf(a.out, tr("\n%d/%d 可用（结果缓存 6h 于 %s）\n", "\n%d/%d reachable (cached 6h in %s)\n"), ok, len(results), a.paths.Probe())
	if ok == 0 {
		return jsonout.ExitNetwork
	}
	return jsonout.ExitOK
}

// mirrorWrite 把 registry 写进 ~/.npmrc：写前备份、只增不改（方案 §6.6）。
func (a *app) mirrorWrite(args []string) int {
	fs := a.newFlagSet("mirror write")
	target := fs.String("file", "", tr("目标 npmrc（默认 ~/.npmrc）", "target npmrc (default ~/.npmrc)"))
	if err := parseFlexible(fs, args); err != nil {
		return a.failUsage(err)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return a.fail(err)
	}
	path := *target
	if path == "" {
		path = filepath.Join(home, ".npmrc")
	}
	registry := mirror.RegistryFor(a.cfg.Mirror)

	existing, err := os.ReadFile(path)
	if err != nil && !os.IsNotExist(err) {
		return a.fail(err)
	}
	if len(existing) > 0 {
		if err := paths.WriteBackup(path+".pk.bak", existing, path); err != nil {
			return a.fail(errT(tr("备份 %s 失败: %w", "failed to back up %s: %w"), path, err))
		}
	}
	// 已有 registry= 就改那一行，没有就追加（绝不删别的配置）
	lines := strings.Split(strings.TrimRight(string(existing), "\n"), "\n")
	replaced := false
	for i, line := range lines {
		if strings.HasPrefix(strings.TrimSpace(line), "registry=") {
			lines[i] = "registry=" + registry
			replaced = true
		}
	}
	if !replaced {
		if len(lines) == 1 && lines[0] == "" {
			lines = nil
		}
		lines = append(lines, "registry="+registry)
	}
	body := strings.Join(lines, "\n") + "\n"
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return a.fail(err)
	}
	// 原子写 + 保留原权限（.npmrc 里常有 token，可能是 0600）
	if err := paths.WriteAtomicMode(path, []byte(body), 0); err != nil {
		return a.fail(err)
	}

	if a.json {
		return a.emit(struct {
			Schema   int    `json:"schema"`
			File     string `json:"file"`
			Registry string `json:"registry"`
			Replaced bool   `json:"replaced"`
		}{jsonout.SchemaVersion, path, registry, replaced})
	}
	fmt.Fprintf(a.out, tr("已写入 %s（registry=%s；备份在 %s.pk.bak）\n", "wrote %s (registry=%s; backup at %s.pk.bak)\n"), path, registry, path)
	return jsonout.ExitOK
}

func (a *app) mirrorUse(args []string) int {
	if len(args) != 1 {
		return a.failUsage(errT(tr("用法: pk mirror use <%s>", "usage: pk mirror use <%s>"), strings.Join(mirror.Names(), "|")))
	}
	name := strings.ToLower(strings.TrimSpace(args[0]))
	if _, err := mirror.Get(name); err != nil {
		return a.failUsage(err)
	}
	a.cfg.Mirror = name
	if err := a.cfg.Save(a.paths.Config()); err != nil {
		return a.fail(err)
	}
	if a.json {
		return a.emit(struct {
			Schema int    `json:"schema"`
			Mirror string `json:"mirror"`
			Config string `json:"config"`
		}{jsonout.SchemaVersion, name, a.paths.Config()})
	}
	fmt.Fprintf(a.out, tr("镜像档已切到 %s（写入 %s）\n", "mirror profile switched to %s (written to %s)\n"), name, a.paths.Config())
	fmt.Fprintln(a.out, tr("下次安装即生效；`pk env --shell bash` 可查看随之变化的 registry 变量", "effective on the next install; `pk env --shell bash` shows the resulting registry variables"))
	return jsonout.ExitOK
}

// reloadAdviceFor 把"写了哪些 rc"翻译成"怎么让它生效"（1.8.2）。
//
// 不同 shell 的"重新载入"完全不一样：posix 系是 source 那个文件，PowerShell 是 dot-source
// 自己的 profile，cmd.exe 没有 source 概念只能重开窗口。GUI 与 `--json` 消费方都靠这里。
// 方言从**实际写过的文件名** + `$SHELL` 一起判断（env.Shell 只区分 posix / powershell）。
func reloadAdviceFor(sh env.Shell, goos string, files []string, envShell string) *jsonout.ReloadAdvice {
	if len(files) == 0 {
		return nil
	}
	rc := files[0]
	adv := &jsonout.ReloadAdvice{Needed: true, Files: files}
	if sh == env.ShellPowerShell {
		adv.Shell = "powershell"
		adv.Command = ". " + rc // dot-source profile 就是 PowerShell 的"重新载入"
		if goos == "windows" {
			adv.Msg = tr("已改 PowerShell profile，只对新开的窗口生效：新开一个 PowerShell 窗口，或在当前窗口执行下面这条",
				"the PowerShell profile was updated and only applies to new windows: open a new PowerShell window, or run the command below")
		} else {
			adv.Msg = tr("新开一个 shell，或在当前 shell 执行下面这条", "open a new shell, or run the command below in the current one")
		}
		return adv
	}
	// 以**实际写过的文件名**为准（那是事实），$SHELL 只当兜底：
	// fish 用户目前也会落到 .bashrc（pk 的 env 只支持 posix/powershell 两种语法），
	// 这时候说"bash: source ~/.bashrc"才是诚实的。
	name := strings.ToLower(filepath.Base(rc))
	shellName := strings.ToLower(envShell)
	switch {
	case strings.Contains(name, "fish"):
		adv.Shell = "fish"
		adv.Command = "source " + rc
	case strings.Contains(name, "zsh"):
		adv.Shell = "zsh"
		adv.Command = "source " + rc
	case strings.Contains(name, "bash"):
		adv.Shell = "bash"
		adv.Command = "source " + rc
	default:
		// 文件名认不出时再看 $SHELL；都不认识（或 cmd.exe）就只让用户重开终端。
		switch {
		case strings.Contains(shellName, "zsh"):
			adv.Shell = "zsh"
			adv.Command = "source " + rc
			break
		case strings.Contains(shellName, "bash"):
			adv.Shell = "bash"
			adv.Command = "source " + rc
			break
		case strings.Contains(shellName, "fish"):
			adv.Shell = "fish"
			adv.Command = "source " + rc
			break
		}
		if adv.Command != "" {
			break
		}
		adv.Shell = "other"
		adv.Msg = tr("重开一个终端窗口生效（当前窗口不会自动更新环境变量）",
			"reopen your terminal for this to take effect (the current window will not pick it up)")
		return adv
	}
	adv.Msg = fmt.Sprintf(tr("已写进 %s，只对新开的 shell 生效：新开一个终端窗口，或在当前终端执行下面这条",
		"written to %s and only applies to new shells: open a new terminal, or run the command below"), rc)
	return adv
}
