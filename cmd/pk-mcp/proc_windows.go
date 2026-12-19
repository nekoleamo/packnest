//go:build windows

package main

import (
	"os/exec"
	"strconv"
)

// configureKill：Windows 没有进程组信号，取消时用 taskkill /T /F 杀整棵进程树；
// taskkill 不可用（或失败）时退回只杀父进程。
func configureKill(cmd *exec.Cmd) {
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		kill := exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid))
		if err := kill.Run(); err != nil {
			return cmd.Process.Kill()
		}
		return nil
	}
}
