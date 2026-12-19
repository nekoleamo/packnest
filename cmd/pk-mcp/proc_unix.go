//go:build !windows

package main

import (
	"os/exec"
	"syscall"
)

// configureKill 让取消时按**进程组**杀 pk 子进程：node 安装会再起解压/校验子进程，
// 只杀父进程会留孤儿（并继续占着 stdout 管道，让 Wait 挂住）。
// 约定：SysProcAttr.Setpgid 让子进程自成一组，kill(-pid) 打整组。
func configureKill(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error {
		if cmd.Process == nil {
			return nil
		}
		return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	}
}
