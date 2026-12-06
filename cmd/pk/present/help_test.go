package present

import (
	"bytes"
	"strings"
	"testing"
)

// TestWriteCompletion：三种 shell 都要能出脚本且含命令名；不支持的 shell 报 env.shell_unsupported。
func TestWriteCompletion(t *testing.T) {
	for _, shell := range []string{"bash", "zsh", "powershell"} {
		var buf bytes.Buffer
		if err := WriteCompletion(&buf, shell); err != nil {
			t.Fatalf("%s 补全脚本生成失败: %v", shell, err)
		}
		if !strings.Contains(buf.String(), "install") {
			t.Fatalf("%s 补全里应包含命令名:\n%s", shell, buf.String())
		}
	}
	if err := WriteCompletion(&bytes.Buffer{}, "fish"); err == nil {
		t.Fatal("不支持的 shell 应报错")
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
