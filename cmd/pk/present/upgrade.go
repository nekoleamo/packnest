package present

// `pk upgrade` 与 `pk upgrade --self` 的人读输出（E6 第二片：一次搬一个命令）。
//
// 纪律：这里只做排版，取数与退出码留在 cmd/pk；搬移前后 `cmd/pk/testdata/human` 的快照必须逐字节不变。

import (
	"fmt"
	"io"

	"github.com/packnest/packnest/internal/install"
	"github.com/packnest/packnest/internal/selfupdate"
)

// UpgradeRun 打印 `pk upgrade` 的逐条结果与收尾提示。
//
// skipText 由调用方给（内部包只给码，渲染走 present.Text —— 由 cmd/pk 传一个已渲染好的函数进来，
// 这样 present 不必知道 UpgradeItem.SkipErr 该用哪种语言）。
func UpgradeRun(w io.Writer, items []install.UpgradeItem, skipText func(install.UpgradeItem) string, dryRun bool, changed, failed int) {
	if len(items) == 0 {
		fmt.Fprintln(w, T("还没装任何工具：先 `pk install node@22`。", "No tools installed yet: run `pk install node@22` first."))
		return
	}
	for _, it := range items {
		switch {
		case it.ErrCoded != nil || it.Err != "":
			failText := it.Err
			if it.ErrCoded != nil {
				failText = Text(it.ErrCoded) // 内部包只给码：别把 install.network(...) 糊到屏幕上
			}
			fmt.Fprintf(w, T("  ✘ %-6s %s 升级失败：%s\n", "  x  %-6s %s upgrade failed: %s\n"), it.Tool, it.From, failText)
		case it.SkipErr != nil || it.Skipped != "":
			fmt.Fprintf(w, "  ·  %-6s %s  %s\n", it.Tool, it.From, skipText(it))
		case dryRun:
			fmt.Fprintf(w, T("  → %-6s %s → %s（dry-run，未下载）\n", "  -> %-6s %s -> %s (dry-run, nothing downloaded)\n"), it.Tool, it.From, it.To)
		default:
			fmt.Fprintf(w, "  ✔ %-6s %s → %s\n", it.Tool, it.From, it.To)
		}
	}
	if dryRun {
		fmt.Fprintln(w, T("dry-run：没有下载任何东西；去掉 --dry-run 才真升。", "dry-run: nothing was downloaded; drop --dry-run to really upgrade."))
		return
	}
	if changed > 0 {
		fmt.Fprintf(w, T("已升级 %d 个工具（旧版本保留，`pk gc --keep 2` 可清理）\n", "upgraded %d tool(s) (old versions kept; clean up with `pk gc --keep 2`)\n"), changed)
	}
}

// UpgradeFailedLine 是失败收尾那句（写 stderr，所以单独给）。
func UpgradeFailedLine(w io.Writer, failed int) {
	fmt.Fprintf(w, T("pk: %d 个工具升级失败（见上），其余已完成\n", "pk: %d tool(s) failed to upgrade (see above), the rest completed\n"), failed)
}

// UpgradeSelf 打印 `pk upgrade --self` 的结果（查完或升完之后）。
//
// 三种收尾：真的升了 / 已经最新 / 有新版本但这次只查不装。
func UpgradeSelf(w io.Writer, info selfupdate.Info) {
	fmt.Fprintf(w, T("当前 %s，最新 %s（源：%s）\n", "current %s, latest %s (source: %s)\n"), info.Current, info.Latest, info.Source)
	switch {
	case info.Applied:
		fmt.Fprintln(w, T("已升级完成，重新执行命令即可用上新版本。", "upgraded; the next command already uses the new binary."))
	case !info.UpdateAvailable:
		fmt.Fprintln(w, T("已经是最新版本。", "already up to date."))
	default:
		fmt.Fprintf(w, T("有新版本可用：pk upgrade --self（渠道：%s）\n", "a newer release is available: pk upgrade --self (channel: %s)\n"), info.Channel)
	}
}
