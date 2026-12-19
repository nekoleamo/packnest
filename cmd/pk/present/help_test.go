package present

import (
	"bytes"
	"strings"
	"testing"
)

// TestWriteCompletion：三种 shell 都要能出脚本且含命令名；大小写/首尾空白归一；
// 不支持的 shell（含大写写法）报 env.shell_unsupported。
func TestWriteCompletion(t *testing.T) {
	for _, shell := range []string{"bash", "zsh", "powershell", "BASH", " Zsh ", " PowerShell "} {
		var buf bytes.Buffer
		if err := WriteCompletion(&buf, shell); err != nil {
			t.Fatalf("%s 补全脚本生成失败: %v", shell, err)
		}
		if !strings.Contains(buf.String(), "install") {
			t.Fatalf("%s 补全里应包含命令名:\n%s", shell, buf.String())
		}
	}
	for _, bad := range []string{"fish", "FISH", " Tcsh "} {
		if err := WriteCompletion(&bytes.Buffer{}, bad); err == nil {
			t.Fatalf("不支持的 shell %q 应报错", bad)
		}
	}
}

// TestCommandHelp：每个命令都有帮助文本，英文用 help/en 那一份。
func TestCommandHelp(t *testing.T) {
	if len(CommandNames()) < 9 {
		t.Fatalf("帮助文本太少: %v", CommandNames())
	}
	for _, name := range CommandNames() {
		var buf bytes.Buffer
		if !CommandHelp(&buf, name) || buf.Len() == 0 {
			t.Fatalf("%s 没有帮助文本", name)
		}
	}
	if CommandHelp(&bytes.Buffer{}, "zzz") {
		t.Fatal("不存在的命令应返回 false")
	}
}
