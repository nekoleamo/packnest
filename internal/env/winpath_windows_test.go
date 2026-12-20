//go:build windows

package env

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TrustedWindowsRoot 是 SystemRoot 信任边界：只放行盘符锚定的绝对路径（C:\... 或 C:/...），
// 拒 UNC（\\server 与 //server）、盘符相对（C:evil）、单根/相对路径与含 '..' 子串的值（不是只拒路径段）；
// 与 scripts/install.ps1 / install-gui.ps1 的 ^[A-Za-z]:[\\/] + 含 '..' 子串门禁同口径（三处 Go 调用共用本函数）。
func TestTrustedWindowsRoot(t *testing.T) {
	cases := []struct {
		root string
		want bool
	}{
		{`C:\Windows`, true},
		{`c:/windows`, true},
		{`D:\Tools\OpenSSH`, true},
		{``, false},
		{`\Windows`, false},
		{`C:`, false},
		{`C:evil`, false},
		{`1:\x`, false},
		{`\\server\share`, false},
		{`//server/share`, false},
		{`C:\Windows\..\x`, false},
		{`C:\foo..bar`, false},
		{`C:\a..b\c`, false},
		{`relative\path`, false},
	}
	for _, c := range cases {
		if got := TrustedWindowsRoot(c.root); got != c.want {
			t.Errorf("TrustedWindowsRoot(%q) = %v，期望 %v", c.root, got, c.want)
		}
	}
}

// runPowerShell 不采信 PATH 上的伪装 powershell.exe：SystemRoot 不可信时必须报错拒绝，不执行假 exe。
func TestRunPowerShellRefusesUntrustedPath(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "powershell.exe"), []byte("fake"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("SystemRoot", `C:\Windows\..\evil`)
	_, err := runPowerShell("Write-Host x")
	if err == nil || !strings.Contains(err.Error(), "refusing untrusted PATH") {
		t.Fatalf("不可信 SystemRoot 下的 PATH 命中应拒绝：%v", err)
	}
}
