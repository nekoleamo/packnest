//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
)

func fileExistsWin(p string) bool { // 系统二进制在位（目录/不可访问算不在）
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}

// configureKill：取消时用 taskkill /T /F 杀进程树（绝对路径；失败退回只杀父进程）。
func configureKill(cmd *exec.Cmd) {
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		// SystemRoot 可受调用方环境变量影响：只在它是绝对路径且 System32\taskkill.exe
		// 真的存在时才采信，否则回退固定 C:\Windows\System32\taskkill.exe。
		tk := `C:\Windows\System32\taskkill.exe`
		if root := os.Getenv("SystemRoot"); root != "" && filepath.IsAbs(root) {
			if p := filepath.Join(root, "System32", "taskkill.exe"); fileExistsWin(p) {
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
