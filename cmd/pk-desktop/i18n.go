package main

import "github.com/packnest/packnest/cmd/pk-desktop/internal/msg"

// 界面文案：中文即源串、英文内联（不用 key 表，改文案即改这里）。

// t 是界面文案的唯一入口：中文即源串，英文内联（不用 key 表，改文案即改这里）。
func (g *gui) t(zh, en string) string {
	if g.lang == "en" {
		return en
	}
	return zh
}

// setLang 是"切语言"的唯一开关：界面文案（g.t）与 GUI 子包的文案（msg.T）必须同时切，
// 否则界面上会中英混排（子包产出的错误行会一直是中文）。
func (g *gui) setLang(l string) {
	g.lang = l
	g.langIdx = 0
	if l == "en" {
		g.langIdx = 1
	}
	msg.SetLang(l)
}

// langOf 把 Segmented 的下标换成语言代码。
func langOf(idx int) string {
	if idx == 1 {
		return "en"
	}
	return "zh"
}

// relabelTray 把托盘菜单的标签改成当前语言。
//
// 视图是每帧重画的函数，但托盘是原生元素：不主动改标签就会一直停在启动时的语言。
// 没托盘（Linux 缺 appindicator）或还在测试里时为 nil，直接跳过。
func (g *gui) relabelTray() {
	if g.trayOpen != nil {
		g.trayOpen.SetLabel(g.t("打开 packnest", "Open packnest"))
	}
	if g.trayQuit != nil {
		g.trayQuit.SetLabel(g.t("退出", "Quit"))
	}
}

// installCmd 给没装 CLI 的用户一条"对应平台"的命令。
//
// 2026-12-23：两分支都改成「落盘校验非空再执行」（与 README/文档同口径）；旧的裸管道
// （curl … | sh / irm … | iex）会把 404/断网吞成退出 0，截断的响应还会被直接执行。
func installCmd(platform string) string {
	switch platform {
	case "windows":
		return `$f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }`
	default:
		return `f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]`
	}
}
