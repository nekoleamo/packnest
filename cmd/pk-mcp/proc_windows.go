//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"

	"github.com/packnest/packnest/internal/env"
)

// configureKill：取消时用 taskkill /T /F 杀进程树（绝对路径；失败退回只杀父进程）。
func configureKill(cmd *exec.Cmd) {
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		tk := `C:\Windows\System32\taskkill.exe`
		// SystemRoot 信任边界统一走 internal/env.TrustedWindowsRoot（与 ps1 门禁同口径，单点测试覆盖）
		if root := os.Getenv("SystemRoot"); env.TrustedWindowsRoot(root) {
			if p := filepath.Join(root, "System32", "taskkill.exe"); func() bool { st, e := os.Stat(p); return e == nil && !st.IsDir() }() {
				tk = p
			}
		}
		kill := exec.Command(tk, "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid))
		if err := kill.Run(); err != nil {
			return cmd.Process.Kill()
		}
		return nil
	}
}
