//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

// trustedSystemRoot：只采信盘符根（C:\ 或 C:/），拒 UNC（\\ 与 //）、盘符相对 C:evil、相对路径与 '..' 段。
func trustedSystemRoot(root string) bool {
	return len(root) >= 3 && root[1] == ':' && (root[2] == '\\' || root[2] == '/') &&
		(('A' <= root[0] && root[0] <= 'Z') || ('a' <= root[0] && root[0] <= 'z')) && !strings.Contains(root, "..")
}

// configureKill：取消时用 taskkill /T /F 杀进程树（绝对路径；失败退回只杀父进程）。
func configureKill(cmd *exec.Cmd) {
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		tk := `C:\Windows\System32\taskkill.exe`
		if root := os.Getenv("SystemRoot"); trustedSystemRoot(root) {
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
