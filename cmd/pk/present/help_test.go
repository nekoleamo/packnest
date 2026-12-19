package present

import (
	"bytes"
	"strings"
	"testing"

	"github.com/packnest/packnest/internal/coded"
)

// TestWriteCompletion：三种 shell 都要能出脚本且含命令名；大小写/首尾空白归一后输出须与小写原版逐字节一致；
// 不支持的 shell（含大写写法）报 env.shell_unsupported 错误码。
func TestWriteCompletion(t *testing.T) {
	canon := map[string]string{}
	for _, shell := range []string{"bash", "zsh", "powershell"} {
		var buf bytes.Buffer
		if err := WriteCompletion(&buf, shell); err != nil {
			t.Fatalf("%s 补全脚本生成失败: %v", shell, err)
		}
		if !strings.Contains(buf.String(), "install") {
			t.Fatalf("%s 补全里应包含命令名:\n%s", shell, buf.String())
		}
		canon[shell] = buf.String()
	}
	for _, v := range []struct{ in, want string }{
		{"BASH", "bash"}, {" Zsh ", "zsh"}, {" PowerShell ", "powershell"},
	} {
		var buf bytes.Buffer
		if err := WriteCompletion(&buf, v.in); err != nil {
			t.Fatalf("%q 补全脚本生成失败: %v", v.in, err)
		}
		if buf.String() != canon[v.want] {
			t.Fatalf("%q 输出应与 %s 逐字节一致", v.in, v.want)
		}
	}
	for _, bad := range []string{"fish", "FISH", " Tcsh "} {
		err := WriteCompletion(&bytes.Buffer{}, bad)
		ce, ok := coded.Of(err)
		if !ok || ce.Code != "env.shell_unsupported" {
			t.Fatalf("不支持的 shell %q 应报 env.shell_unsupported，得到 %v", bad, err)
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
