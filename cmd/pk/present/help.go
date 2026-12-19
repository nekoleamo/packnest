package present

import (
	"embed"
	"fmt"
	"io"
	"sort"
	"strings"

	"github.com/packnest/packnest/internal/coded"
)

// 帮助文本与补全脚本都是**数据**，不是代码：正文在 .txt 里，跟 providers/*.toml 一个思路
// （所以它们不占代码行数预算）。它们是终端呈现的一部分，所以住在 present：
// `cmd/pk` 只该剩参数解析与退出码（完善路线 §E6）。
//
//go:embed help/*.txt
var helpFS embed.FS

// 英文帮助也是数据：`--lang=en` 时优先用它。
//
//go:embed help/en/*.txt
var helpENFS embed.FS

// 补全脚本同理（`pk env --completion bash|zsh|powershell`）。
//
//go:embed completion/*.txt
var completionFS embed.FS

var commandHelp = loadHelp(helpFS, "help")
var commandHelpEN = loadHelp(helpENFS, "help/en")

// loadHelp 把一个 embed 目录读成 命令名 → 文本。
func loadHelp(fsys embed.FS, dir string) map[string]string {
	entries, err := fsys.ReadDir(dir)
	if err != nil {
		return map[string]string{}
	}
	out := make(map[string]string, len(entries))
	for _, e := range entries {
		data, err := fsys.ReadFile(dir + "/" + e.Name())
		if err != nil {
			continue
		}
		out[strings.TrimSuffix(e.Name(), ".txt")] = strings.TrimRight(string(data), "\n")
	}
	return out
}

// CommandHelp 打印某个命令的详细帮助；该命令没有文本时返回 false（调用方回落到总览）。
func CommandHelp(w io.Writer, cmd string) bool {
	text, ok := commandHelp[cmd]
	if !ok {
		return false
	}
	if LangIsEN() {
		if en, has := commandHelpEN[cmd]; has {
			text = en
		}
	}
	fmt.Fprintln(w, text)
	fmt.Fprintf(w, T("\n开关与默认值：pk %s --help\n", "\nFlags and defaults: pk %s --help\n"), cmd)
	return true
}

// CommandNames 返回有详细帮助的命令名（排序）。
func CommandNames() []string {
	names := make([]string, 0, len(commandHelp))
	for name := range commandHelp {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// Summary 是 `pk help` 的总览（与用法总览一致，但列出可查询的命令）。
func Summary(w io.Writer) {
	fmt.Fprintln(w, T("详细用法: pk help <命令>，可用命令: ", "details: pk help <command>; available commands: ")+strings.Join(CommandNames(), " / "))
}

// 补全只补命令名、子命令与常用开关，不引入任何运行时依赖。
var completionCommands = []string{
	"install", "uninstall", "use", "list", "which", "mirror", "doctor", "env", "gc", "upgrade", "version", "help",
}

// WriteCompletion 输出某 shell 的补全脚本（模板在 completion/<shell>.txt）。
// shell 大小写不敏感（与 env.ParseShell / MCP enum 口径一致）。
func WriteCompletion(w io.Writer, shell string) error {
	shell = strings.ToLower(strings.TrimSpace(shell))
	data, err := completionFS.ReadFile("completion/" + shell + ".txt")
	if err != nil {
		return coded.New("env.shell_unsupported", shell)
	}
	arg := strings.Join(completionCommands, " ")
	if shell == "powershell" { // PowerShell 的数组要带引号
		arg = quoteList(completionCommands)
	}
	_, err = fmt.Fprintf(w, string(data), arg)
	return err
}

func quoteList(items []string) string {
	out := make([]string, 0, len(items))
	for _, item := range items {
		out = append(out, "'"+item+"'")
	}
	return strings.Join(out, ", ")
}
