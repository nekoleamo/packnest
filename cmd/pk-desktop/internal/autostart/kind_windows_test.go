//go:build windows

package autostart

import (
	"testing"

	"golang.org/x/sys/windows/registry"
)

// TestWindowsRegistryAutostart：Windows 自启走 HKCU\...\Run 一条值（不是文件），
// 覆盖 enabled / add / remove 与重复 remove 的幂等；先备份旧值，测完原样恢复。
func TestWindowsRegistryAutostart(t *testing.T) {
	// 先探键是否已存在：干净系统上测完要把自建的 Run 键也删掉，不留空键。
	probe, existedErr := registry.OpenKey(registry.CURRENT_USER, runKey, registry.QUERY_VALUE|registry.SET_VALUE)
	keyExisted := existedErr == nil
	// registry.Key 是值类型（uintptr），不能用 nil 判空；靠 OpenKey 的 err 判断是否拿到句柄。
	if existedErr == nil {
		if err := probe.Close(); err != nil {
			t.Fatalf("关闭探测句柄失败: %v", err)
		}
	}
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runKey, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		t.Fatalf("打开 Run 键失败: %v", err)
	}
	oldVal, _, oldErr := k.GetStringValue(Label)
	hadOld := oldErr == nil
	restore := func() {
		if hadOld {
			_ = k.SetStringValue(Label, oldVal)
		} else {
			_ = k.DeleteValue(Label)
		}
		_ = k.Close()
		if !keyExisted {
			if err := registry.DeleteKey(registry.CURRENT_USER, runKey); err != nil && err != registry.ErrNotExist {
				t.Errorf("清理自建的 Run 键失败: %v", err)
			}
		}
	}
	t.Cleanup(restore)

	// 起点干净：先删掉自己写的那条
	if err := k.DeleteValue(Label); err != nil && err != registry.ErrNotExist {
		t.Fatalf("清理旧自启项失败: %v", err)
	}
	if enabled(Status{}) {
		t.Fatal("删掉后 enabled 应为 false")
	}

	self := `C:\Program Files\packnest\pk-desktop.exe`
	if err := add(Status{Self: self}); err != nil {
		t.Fatalf("写自启项失败: %v", err)
	}
	if !enabled(Status{}) {
		t.Fatal("写完后 enabled 应为 true")
	}
	got, _, err := k.GetStringValue(Label)
	if err != nil {
		t.Fatalf("读回自启项失败: %v", err)
	}
	if got != `"`+self+`"` {
		t.Fatalf("自启项值应为带引号的可执行路径，实际 %q", got)
	}

	if err := remove(Status{}); err != nil {
		t.Fatalf("删除自启项失败: %v", err)
	}
	if enabled(Status{}) {
		t.Fatal("删除后 enabled 应为 false")
	}
	if _, _, err := k.GetStringValue(Label); err != registry.ErrNotExist {
		t.Fatalf("删除后值应不存在，实际 err=%v", err)
	}
	// 再删一次：幂等，不该报错
	if err := remove(Status{}); err != nil {
		t.Fatalf("重复删除应幂等: %v", err)
	}
}
