// 用户配置的安全面验收：备份不许把 0600 的配置降权成同机可读，--unset 不许丢原子性与权限。
//
// 为什么值两条用例：`.npmrc` 里的 `_authToken`、shell rc 里的私有源凭据，
// 一旦被 0644 复制出去，改代码修好也只管新备份——所以这里同时守行为（新备份 0600）
// 和反向可验证性（把 paths.WriteBackup 的 mode 改回 0644，这两条必红）。
//
// ⚠️ 夹具里的 token 必须是假值（现在的 `sekrit`）：这里写的字会进 git 历史，
// 永远不要为了"跑得像真的"把真实凭据粘进来（真要调试就在 t.TempDir() 里现造）。
package acceptance

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// TestAcceptance_Sec_BackupKeepsMode：0600 的假 .npmrc → `pk mirror write` → 备份仍是 0600。
func TestAcceptance_Sec_BackupKeepsMode(t *testing.T) {
	bin := pkBinary(t)
	home := t.TempDir()
	npmrc := filepath.Join(home, ".npmrc")
	original := "# 私有源凭据\n//registry.npmjs.org/:_authToken=sekrit\nregistry=https://registry.npmjs.org/\n"
	if err := os.WriteFile(npmrc, []byte(original), 0o600); err != nil {
		t.Fatal(err)
	}

	cmd := exec.Command(bin, "mirror", "write")
	cmd.Env = append(os.Environ(), "HOME="+home, "PK_ROOT="+filepath.Join(home, "root"))
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("mirror write 失败: %v\n%s", err, out)
	}

	bak := npmrc + ".pk.bak"
	fi, err := os.Stat(bak)
	if err != nil {
		t.Fatalf("没有生成备份 %s: %v", bak, err)
	}
	if perm := fi.Mode().Perm(); perm != 0o600 {
		t.Fatalf("备份权限是 %04o，必须跟随原文件 0600（0644 等于把 token 给同机所有用户）", perm)
	}
	data, err := os.ReadFile(bak)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != original {
		t.Fatalf("备份内容不是原文件:\n%q\n%q", data, original)
	}
}

// TestAcceptance_Sec_UnsetAtomicKeepsMode：0600 的 rc → `env --write` → `env --write --unset`
// → 权限不变、块已删、没有残留临时文件。
func TestAcceptance_Sec_UnsetAtomicKeepsMode(t *testing.T) {
	bin := pkBinary(t)
	home := t.TempDir()
	rc := filepath.Join(home, ".bashrc")
	if err := os.WriteFile(rc, []byte("export FOO=1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	env := append(os.Environ(), "HOME="+home, "PK_ROOT="+filepath.Join(home, "root"))

	write := exec.Command(bin, "env", "--write", "--shell", "bash", "--rc", rc)
	write.Env = env
	if out, err := write.CombinedOutput(); err != nil {
		t.Fatalf("env --write 失败: %v\n%s", err, out)
	}
	fi, err := os.Stat(rc)
	if err != nil {
		t.Fatalf("env --write 后 rc 不存在: %v", err)
	}
	if fi.Mode().Perm() != 0o600 {
		t.Fatalf("env --write 后 rc 权限变了: %04o", fi.Mode().Perm())
	}
	// 记下写之前的文件身份：原子写 = 新临时文件 rename 覆盖（换 inode），
	// 就地截断写会保留同一个 inode。这是"真的原子"在可观测层面唯一稳的判据。
	before, err := os.Stat(rc)
	if err != nil {
		t.Fatal(err)
	}

	unset := exec.Command(bin, "env", "--write", "--unset", "--shell", "bash", "--rc", rc)
	unset.Env = env
	if out, err := unset.CombinedOutput(); err != nil {
		t.Fatalf("env --write --unset 失败: %v\n%s", err, out)
	}

	fi, err = os.Stat(rc)
	if err != nil {
		t.Fatal(err)
	}
	if perm := fi.Mode().Perm(); perm != 0o600 {
		t.Fatalf("--unset 后权限是 %04o，必须保留原文件 0600", perm)
	}
	if os.SameFile(before, fi) {
		t.Fatal("--unset 就地截断写了原文件：必须是 temp + rename，否则 Ctrl-C / 断电会留下半个 rc")
	}
	body, err := os.ReadFile(rc)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(body), "# >>> packnest >>>") {
		t.Fatalf("--unset 后托管块还在: %q", body)
	}
	entries, err := os.ReadDir(home)
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.Contains(e.Name(), ".tmp") {
			t.Fatalf("留下临时文件 %s（原子写失败没清理）", e.Name())
		}
	}
}
