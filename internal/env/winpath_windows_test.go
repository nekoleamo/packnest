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
	if err == nil || !strings.Contains(err.Error(), "SystemRoot untrusted") {
		t.Fatalf("不可信 SystemRoot 下的 PATH 命中应拒绝：%v", err)
	}
}

// resolvePowerShell 正例：可信 SystemRoot 下命中 System32 里的 powershell.exe；
// System32 缺文件时只有落在 SystemRoot\System32 下的 PATH 命中才准回退。
func TestResolvePowerShellTrustedRoot(t *testing.T) {
	root := t.TempDir()
	psDir := filepath.Join(root, "System32", "WindowsPowerShell", "v1.0")
	if err := os.MkdirAll(psDir, 0o755); err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(psDir, "powershell.exe")
	if err := os.WriteFile(want, []byte("fake"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SystemRoot", root)
	t.Setenv("PATH", t.TempDir())
	got, err := resolvePowerShell()
	if err != nil || got != want {
		t.Fatalf("可信 root 应命中 System32 下的 powershell.exe：got=%q err=%v", got, err)
	}

	// System32\WindowsPowerShell 缺文件，PATH 命中在 root\System32 下 → 允许回退
	if err := os.Remove(want); err != nil {
		t.Fatal(err)
	}
	fallbackDir := filepath.Join(root, "System32", "fakebin")
	if err := os.MkdirAll(fallbackDir, 0o755); err != nil {
		t.Fatal(err)
	}
	fallback := filepath.Join(fallbackDir, "powershell.exe")
	if err := os.WriteFile(fallback, []byte("fake"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", fallbackDir)
	got, err = resolvePowerShell()
	if err != nil || got != fallback {
		t.Fatalf("SystemRoot\\System32 下的 PATH 回退应被采信：got=%q err=%v", got, err)
	}
}
