// Command pk 是 packnest 的 CLI 入口。
//
// 命令面固定 9 个（方案 §4.4）：install / uninstall / use / list / which /
// mirror / doctor / env / gc / upgrade。`pk` 与 `packnest` 是同一二进制的两个名字，
// argv[0] 不改变任何行为。
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/packnest/packnest/cmd/pk/present"
	"github.com/packnest/packnest/internal/coded"
	"github.com/packnest/packnest/internal/fetch"
	"github.com/packnest/packnest/internal/install"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/paths"
	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/selfupdate"
	"github.com/packnest/packnest/internal/store"
)

// Version 是 CLI 版本（渠道发布号由构建注入）。
var Version = "1.2.0"

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

type app struct {
	out     io.Writer
	errOut  io.Writer
	json    bool
	offline bool
	yes     bool
	root    string
	paths   paths.Paths
	cfg     *store.Config
	cfgErr  error
	client  *fetch.Client
	now     func() time.Time
	ctx     context.Context
	// refreshIndex 为 true 时忽略索引缓存（list --available --refresh）
	refreshIndex bool
	// lastReload 是最近一次"改了环境（rc 托管块 / 用户 Path）"后的生效建议（`pk env --write`
	// 与 `pk doctor --fix` 共用：doctor 只是静默调用 env --write，不能自己再猜一遍）。
	lastReload *jsonout.ReloadAdvice
}

// context 返回命令上下文（Ctrl-C 会取消，M1 的下载用它做中断清理）。
func (a *app) context() context.Context {
	if a.ctx != nil {
		return a.ctx
	}
	return context.Background()
}

// run 是可测试的入口：返回退出码（0 成功 / 1 通用 / 2 用法 / 3 网络 / 4 校验 / 5 锁占用）。
func run(args []string, out, errOut io.Writer) int {
	if err := initLangFromEnv(); err != nil {
		fmt.Fprintf(errOut, "pk: %s\n", present.Text(err))
		return jsonout.ExitUsage
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	a := &app{out: out, errOut: errOut, now: time.Now, ctx: ctx}
	// 上次自我升级在 Windows 上留下的 `<exe>.old*`：启动时清掉（失败无妨）
	if exe, err := os.Executable(); err == nil {
		selfupdate.CleanupOld(exe, runtime.GOOS)
	}

	rest, err := a.parseGlobals(args)
	if err != nil {
		return a.failUsage(err)
	}

	if a.root != "" {
		a.paths, err = paths.New(a.root)
	} else {
		a.paths, err = paths.Resolve()
	}
	if err != nil {
		return a.fail(err)
	}
	// 外部 provider 清单目录跟着实际根目录走（--root 与 PK_ROOT 都算）。
	provider.SetRoot(a.paths.Root)

	a.client = fetch.New()
	a.client.Offline = a.offline
	a.client.Jobs = fetch.JobsFromEnv(os.Getenv) // PK_JOBS 作默认值，--jobs 会覆盖

	// 配置坏了不让所有命令瘫痪：doctor 要把问题报出来，其余命令直接失败。
	a.cfg, a.cfgErr = store.LoadConfig(a.paths.Config())
	if a.cfg == nil {
		a.cfg = store.DefaultConfig()
	}

	if len(rest) == 0 {
		printUsage(out)
		return jsonout.ExitOK
	}

	cmd, cmdArgs := rest[0], rest[1:]
	if a.cfgErr != nil && cmd != "doctor" && cmd != "help" && cmd != "-h" && cmd != "--help" && cmd != "version" && cmd != "--version" {
		return a.fail(errT(tr("配置不可用，先修好再操作: %s", "config unusable, fix it first: %s"), present.Text(a.cfgErr)))
	}
	switch cmd {
	case "help", "-h", "--help":
		if len(cmdArgs) > 0 && present.CommandHelp(out, cmdArgs[0]) {
			return jsonout.ExitOK
		}
		printUsage(out)
		present.Summary(out)
		return jsonout.ExitOK
	case "version", "--version":
		return a.cmdVersion()
	case "install":
		return a.cmdInstall(cmdArgs)
	case "uninstall":
		return a.cmdUninstall(cmdArgs)
	case "use":
		return a.cmdUse(cmdArgs)
	case "list":
		return a.cmdList(cmdArgs)
	case "which":
		return a.cmdWhich(cmdArgs)
	case "mirror":
		return a.cmdMirror(cmdArgs)
	case "doctor":
		return a.cmdDoctor(cmdArgs)
	case "env":
		return a.cmdEnv(cmdArgs)
	case "gc":
		return a.cmdGC(cmdArgs)
	case "upgrade":
		return a.cmdUpgrade(cmdArgs)
	}
	return a.failUsage(errT(tr("未知命令 %q", "unknown command %q"), cmd))
}

// parseGlobals 取出全局开关（可出现在任意位置），其余原样返回。
func (a *app) parseGlobals(args []string) ([]string, error) {
	rest := make([]string, 0, len(args))
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch {
		case arg == "--":
			rest = append(rest, args[i:]...)
			return rest, nil
		case arg == "--json":
			a.json = true
		case arg == "--offline":
			a.offline = true
		case arg == "--yes" || arg == "-y":
			a.yes = true
		case arg == "--lang":
			if i+1 >= len(args) {
				return nil, errors.New(tr("--lang 需要 en|zh", "--lang needs en|zh"))
			}
			i++
			if err := setLang(args[i]); err != nil {
				return nil, err
			}
		case strings.HasPrefix(arg, "--lang="):
			if err := setLang(strings.TrimPrefix(arg, "--lang=")); err != nil {
				return nil, err
			}
		case arg == "--root":
			if i+1 >= len(args) {
				return nil, errors.New(tr("--root 需要路径参数", "--root needs a path argument"))
			}
			i++
			a.root = args[i]
		case strings.HasPrefix(arg, "--root="):
			a.root = strings.TrimPrefix(arg, "--root=")
		case arg == "--version" || arg == "-v":
			rest = append(rest, "version")
		case (arg == "--help" || arg == "-h") && len(rest) == 0:
			rest = append(rest, "help")
		default:
			rest = append(rest, arg)
		}
	}
	return rest, nil
}

func (a *app) cmdVersion() int {
	line := fmt.Sprintf("packnest v%s (%s, %s/%s)", Version, runtime.Version(), runtime.GOOS, runtime.GOARCH)
	if a.json {
		return a.emit(struct {
			Schema  int    `json:"schema"`
			Name    string `json:"name"`
			Version string `json:"version"`
			Go      string `json:"go"`
			OS      string `json:"os"`
			Arch    string `json:"arch"`
		}{jsonout.SchemaVersion, "packnest", Version, runtime.Version(), runtime.GOOS, runtime.GOARCH})
	}
	fmt.Fprintln(a.out, line)
	return jsonout.ExitOK
}

func (a *app) fail(err error) int {
	if errors.Is(err, store.ErrLocked) { // 全局锁被另一个 pk 占着（方案 §错误码 5）
		fmt.Fprintln(a.errOut, tr("pk: 另一个 pk 正在运行（退出码 5）", "pk: another pk is running (exit code 5)"))
		a.emitError(err, "", "", jsonout.ExitLocked)
		return jsonout.ExitLocked
	}
	fmt.Fprintf(a.errOut, "pk: %s\n", present.Text(err))
	a.emitError(err, "", "", exitCodeFor(err))
	return jsonout.ExitFail
}

// usageFor 给子命令设 Usage（`pk install --help` 输出详细说明）。
func (a *app) usageFor(fs *flag.FlagSet, name string) {
	fs.Usage = func() {
		if !present.CommandHelp(a.errOut, name) {
			fmt.Fprintf(a.errOut, tr("用法见 `pk help %s`\n", "usage: see `pk help %s`\n"), name)
		}
		fmt.Fprintln(a.errOut, tr("\n开关（默认值见括号）：", "\nFlags (defaults in parentheses):"))
		fs.PrintDefaults()
	}
}

// writeProjectLock 按 pk.toml + 台账重新生成 pk.lock（install 与 use --lock 共用同一段）。
func (a *app) writeProjectLock(project map[string]string, inst *install.Installer) (*install.Lock, error) {
	active := make(map[string]string, len(a.cfg.Tools))
	for tool, version := range a.cfg.Tools {
		active[tool] = version
	}
	lock, err := install.BuildProjectLock(project, inst.Ledger(), active)
	if err != nil {
		return nil, err
	}
	return lock, lock.Save(a.cwd())
}

// newFlagSet 建子命令的 FlagSet：错误输出走 a.errOut，Usage 打印 `pk help <name>` + flag 默认值。
func (a *app) newFlagSet(name string) *flag.FlagSet {
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(a.errOut)
	a.usageFor(fs, name)
	return fs
}

// failMsg 打印一句人话并按给定退出码失败；`--json` 下同时补一条无码的 error 记录。
// 人读输出（包括 `pk: ` 前缀）保持原样，只是多给机器一份。
func (a *app) failMsg(msg string, exit int) int {
	fmt.Fprintln(a.errOut, msg)
	a.emitError(errors.New(strings.TrimPrefix(msg, "pk: ")), "", "", exit)
	return exit
}

func (a *app) failUsage(err error) int {
	if errors.Is(err, flag.ErrHelp) {
		return jsonout.ExitOK // 子命令的 --help 是正常请求
	}
	fmt.Fprintf(a.errOut, "pk: %s\n", present.Text(err))
	fmt.Fprintln(a.errOut, tr("运行 `pk help` 查看用法", "run `pk help` for usage"))
	a.emitError(err, "", "", jsonout.ExitUsage)
	return jsonout.ExitUsage
}

func (a *app) emit(v any) int {
	if err := jsonout.WriteJSON(a.out, v); err != nil {
		return a.fail(err)
	}
	return jsonout.ExitOK
}

// jsonError 是 `--json` 模式下的失败记录（1.8 新契约：只增不改，schema 仍为 1）。
//
// 为什么要有：错误码过去只出现在**人读 stderr**，脚本/GUI 只能靠退出码猜（3 网络 / 4 校验 /
// 5 锁占）或对中文做字符串匹配。现在多一条机器可读记录，与既有的 NDJSON 事件流同流不同形：
// 它没有 `ev` 字段，消费方按“未知形状就忽略”处理（与 `ev` 只增不改的纪律一致）。
type jsonError struct {
	Schema int `json:"schema"`
	Error  struct {
		// Code 是稳定问题码（`install.requires_missing` 之类）；没有码时省略，脚本必须容忍缺失。
		Code string `json:"code,omitempty"`
		// Args 是码表模板的参数（全部字符串化），方便脚本原样拼自己的提示。
		Args []string `json:"args,omitempty"`
		// Tool / Spec 只在多工具批量安装时有值（哪个目标失败了）。
		Tool string `json:"tool,omitempty"`
		Spec string `json:"spec,omitempty"`
		// Msg 只是人话：可能中文、可能改措辞、可能不出现；**不许**对它做字符串匹配。
		Msg string `json:"msg,omitempty"`
		// Exit 与进程退出码一致（0/1/2/3/4/5）。
		Exit int `json:"exit"`
	} `json:"error"`
}

// emitError 在 `--json` 模式下把一次失败写成一行（stdout）；非 --json 时什么也不做。
// 人读 stderr 保持原样（退出码也不变），这里只是给机器多一份。
func (a *app) emitError(err error, tool, spec string, exit int) {
	if !a.json {
		return
	}
	rec := jsonError{Schema: jsonout.SchemaVersion}
	rec.Error.Exit = exit
	rec.Error.Tool, rec.Error.Spec = tool, spec
	if err != nil {
		rec.Error.Msg = present.Text(err)
		if ce, ok := coded.Of(err); ok {
			rec.Error.Code = ce.Code
			for _, arg := range ce.Args {
				rec.Error.Args = append(rec.Error.Args, fmt.Sprint(arg))
			}
		}
	}
	if werr := jsonout.WriteJSON(a.out, rec); werr != nil {
		fmt.Fprintf(a.errOut, "pk: %s\n", present.Text(werr))
	}
}

func printUsage(w io.Writer) {
	fmt.Fprintln(w, tr(`packnest · 国内网络开箱可用的运行时安装器

用法: pk <命令> [参数] [--json] [--offline] [--yes]

命令:
  install [工具@版本]     安装（无参数按 pk.toml；6 个内嵌工具）
  uninstall 工具@版本     台账驱动卸载（被引用需 --force）
  use 工具@版本           切换全局默认版本                  [M4]
  list [--available]      已装/可装工具
  which <命令>            解析 shim 到真实二进制
  mirror list|probe|use   镜像档：列出 / 探测 / 切换
  doctor                  环境体检（PATH/shim/台账/镜像）
  env [--shell S] [--write] 输出 shell 环境片段
  gc [--dry-run] [--cache-max]  回收零引用版本与超限缓存
  upgrade [工具…] [--dry-run]   把已装工具升到索引最新（旧版本保留，npm 随 node）

全局开关:
  --json      机器可读输出（GUI 与脚本的唯一入口）
  --offline   禁止一切网络访问
  --yes       不交互确认
  --root DIR  覆盖 PK_ROOT（调试用）
  --lang en   英文输出（默认中文；也可 PK_LANG=en）`, `packnest · runtime installer that works out of the box behind the GFW

usage: pk <command> [args] [--json] [--offline] [--yes]

commands:
  install [tool[@version]]  install (no args = read pk.toml; 6 built-in tools)
  uninstall tool@version    ledger-driven uninstall (referenced versions need --force)
  use tool@version          switch the global default version
  list [--available]        installed / installable tools
  which <command>           resolve a shim to the real binary
  mirror list|probe|use     mirror profiles: list / probe / switch
  doctor                    environment check (PATH/shim/ledger/mirror)
  env [--shell S] [--write] print a shell environment snippet
  gc [--dry-run] [--cache-max]  reclaim zero-reference versions and over-quota cache
  upgrade [tool...] [--dry-run]  upgrade installed tools to the latest (old versions kept, npm follows node)

global flags:
  --json      machine-readable output (the only contract for GUI and scripts)
  --offline   forbid all network access
  --yes       no interactive confirmation
  --root DIR  override PK_ROOT (debugging)
  --lang en   output in English (default: zh; PK_LANG also works)`))
}

// parseFlexible 允许开关出现在位置参数之后（`pk install bun --insecure`）。
//
// 标准库 flag 遇到第一个非开关参数就停止解析，CLI 用户却习惯"命令 目标 --开关"，
// 所以这里先做一遍分离：开关（含需要值的）排到前面，位置参数排在后面。
func parseFlexible(fs *flag.FlagSet, args []string) error {
	var flags, positional []string
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if arg == "--" {
			positional = append(positional, args[i:]...)
			break
		}
		if !strings.HasPrefix(arg, "-") || arg == "-" {
			positional = append(positional, arg)
			continue
		}
		flags = append(flags, arg)
		name := strings.TrimLeft(arg, "-")
		if idx := strings.Index(name, "="); idx >= 0 {
			continue // --flag=value 自带值
		}
		f := fs.Lookup(name)
		if f == nil {
			continue // 未知开关交给 fs.Parse 报错
		}
		if bf, ok := f.Value.(interface{ IsBoolFlag() bool }); !ok || !bf.IsBoolFlag() {
			if i+1 < len(args) {
				i++
				flags = append(flags, args[i])
			}
		}
	}
	return fs.Parse(append(flags, positional...))
}
