package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/packnest/packnest/internal/store"
)

// TestAcceptance_GO_InstallHint：装了 go 时 doctor 只提示 `go install` 的产物不在 PATH，
// 绝不替用户设 GOBIN（方案 B.4：默认不动环境）。
func TestAcceptance_GO_InstallHint(t *testing.T) {
	root := t.TempDir()
	writeFakeLedger(t, root, "go", "1.27.3")
	// PATH 里没有 ~/go/bin，且 GOBIN 保持未设置
	t.Setenv("GOBIN", "")
	t.Setenv("PATH", filepath.Join(root, "bin"))

	code, out, _ := execCLI(t, "--root", root, "--json", "doctor")
	if code != 0 {
		t.Fatalf("GO_INSTALL_NOT_IN_PATH 是 info，不该让 doctor 非 0: %d\n%s", code, out)
	}
	if !strings.Contains(out, "GO_INSTALL_NOT_IN_PATH") {
		t.Fatalf("应报 GO_INSTALL_NOT_IN_PATH:\n%s", out)
	}
	if got := os.Getenv("GOBIN"); got != "" {
		t.Fatalf("doctor 不许改 GOBIN，实际 %q", got)
	}

	// GOBIN 已经在 PATH 里时不再提示
	t.Setenv("GOBIN", filepath.Join(root, "bin"))
	if _, out, _ := execCLI(t, "--root", root, "--json", "doctor"); strings.Contains(out, "GO_INSTALL_NOT_IN_PATH") {
		t.Fatalf("GOBIN 在 PATH 里时不该提示:\n%s", out)
	}
}

// TestAcceptance_PIP_UserSiteHint：装了 python 时诚实说明 pip 用户级安装不在治理范围。
func TestAcceptance_PIP_UserSiteHint(t *testing.T) {
	root := t.TempDir()
	writeFakeLedger(t, root, "python", "3.13.18")
	if _, out, _ := execCLI(t, "--root", root, "--json", "doctor"); !strings.Contains(out, "PIP_USER_SITE_UNMANAGED") {
		t.Fatalf("应报 PIP_USER_SITE_UNMANAGED:\n%s", out)
	}
}

// writeFakeLedger 造一份"该工具已装"的台账（目录真实建出来，避免台账自洽检查报错）。
func writeFakeLedger(t *testing.T, root, tool, version string) {
	t.Helper()
	dir := filepath.Join(root, "tools", tool, version)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	ledger := store.Ledger{Schema: store.LedgerSchema, Installs: []store.Install{{
		Tool: tool, Version: version, Path: dir, Verified: "strong", Channel: "manual",
	}}}
	data, err := json.Marshal(ledger)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "state", "installs.json")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
}

// TestAcceptance_SEC_BackupLooseWarn：老机器上残留的 0644 备份要被 doctor 抓出来，
// 并给可直接执行的 chmod；收紧后不再报（改代码只管新备份，残留靠这条兜）。
func TestAcceptance_SEC_BackupLooseWarn(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("ENV_BACKUP_LOOSE 依赖 POSIX 权限，Windows 上 doctor 不查（os.Stat 恒报 0666）")
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	bak := filepath.Join(home, ".npmrc.pk.bak")
	if err := os.WriteFile(bak, []byte("//r/:_authToken=x\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "--json", "doctor")
	if code != 0 {
		t.Fatalf("ENV_BACKUP_LOOSE 是 warn，不该让 doctor 非 0: %d\n%s", code, out)
	}
	if !strings.Contains(out, "ENV_BACKUP_LOOSE") || !strings.Contains(out, "chmod 600") {
		t.Fatalf("应报 ENV_BACKUP_LOOSE 并给 chmod 建议:\n%s", out)
	}
	// 收紧之后不再报（doctor 不能被自己的建议重复烦到）
	if err := os.Chmod(bak, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, out2, _ := execCLI(t, "--root", root, "--json", "doctor"); strings.Contains(out2, "ENV_BACKUP_LOOSE") {
		t.Fatalf("0600 的备份不该再报:\n%s", out2)
	}
	// --fix 能自己收拾（备份是 pk 写的文件，收紧它不改用户配置）
	if err := os.Chmod(bak, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, out3, _ := execCLI(t, "--root", root, "--json", "doctor", "--fix"); !strings.Contains(out3, "tightened backup") && !strings.Contains(out3, "收紧到 0600") {
		t.Fatalf("--fix 应把备份收紧到 0600:\n%s", out3)
	}
	if fi, err := os.Stat(bak); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("--fix 后备份权限应是 0600，实际 %v %v", fi.Mode().Perm(), err)
	}
}

// TestIsPkBackupPath：--fix 只认 pk 自己的 4 个备份名字，别的一律不碰。
// 反向验证：把这个函数改成 `return true`，下面的反例用例立即变红。
func TestIsPkBackupPath(t *testing.T) {
	// isPkBackupPath 在 windows 上恒返回 false（POSIX 权限在 Windows 无意义，chmod 是空操作）。
	// 正例按平台取期望值、反例两平台都跑：把它改成 `return true` 时 windows 上的正例（期望 false）也会变红，
	// 不会在 Windows 白丢回归断言。
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	t.Setenv("SHELL", "/bin/zsh")
	got := isPkBackupPath(filepath.Join(home, ".npmrc.pk.bak"))
	if runtime.GOOS == "windows" {
		if got {
			t.Fatal("windows 上 isPkBackupPath 应恒为 false（chmod 是空操作）")
		}
	} else if !got {
		t.Fatal("~/.npmrc.pk.bak 是 pk 的备份名字，应认")
	}
	for _, bad := range []string{
		"",
		filepath.Join(home, ".npmrc"),
		filepath.Join(home, ".npmrc.bak"),
		filepath.Join(t.TempDir(), ".npmrc.pk.bak"), // 不在本机 home 下
		filepath.Join(home, "docs", ".npmrc.pk.bak"),
	} {
		if isPkBackupPath(bad) {
			t.Fatalf("%q 不是 pk 的备份，--fix 不该去改它", bad)
		}
	}
}

// TestAcceptance_SEC_BackupLooseSymlinkSkipped：候选路径是符号链接时不报也不改权限。
// chmod 会跟着链走到链那头的文件，那是别人的文件，不属于「pk 写下的备份」。
func TestAcceptance_SEC_BackupLooseSymlinkSkipped(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("软链权限断言依赖 POSIX 语义（Windows 上 doctor 不查备份权限）")
	}
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	victim := filepath.Join(home, "unrelated.conf")
	if err := os.WriteFile(victim, []byte("not a backup\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(victim, filepath.Join(home, ".npmrc.pk.bak")); err != nil {
		t.Skipf("这个平台不支持软链: %v", err)
	}
	root := t.TempDir()
	if _, out, _ := execCLI(t, "--root", root, "--json", "doctor"); strings.Contains(out, "ENV_BACKUP_LOOSE") {
		t.Fatalf("软链不该当成 pk 的备份来报:\n%s", out)
	}
	if _, out, _ := execCLI(t, "--root", root, "--json", "doctor", "--fix"); strings.Contains(out, "tightened backup") || strings.Contains(out, "收紧到 0600") {
		t.Fatalf("--fix 不该去收紧软链:\n%s", out)
	}
	if fi, err := os.Stat(victim); err != nil || fi.Mode().Perm() != 0o644 {
		t.Fatalf("链那头文件的权限必须原样: %v %v", fi.Mode().Perm(), err)
	}
}

// TestDoctorNewCodes_1_2：1.2 新增的三个问题码（同步盘根目录 / 台账 schema 过新 / 双名入口不一致）。
func TestDoctorNewCodes_1_2(t *testing.T) {
	// ① PK_ROOT 在云同步目录里
	root := filepath.Join(t.TempDir(), "OneDrive", "pkroot")
	if err := os.MkdirAll(root, 0o755); err != nil {
		t.Fatal(err)
	}
	// warn 级不改变退出码（doctor 只有 error 级才退出 1）
	if code, out, _ := execCLI(t, "--root", root, "--json", "doctor"); code != 0 || !strings.Contains(out, "ROOT_ON_SYNC_DIR") {
		t.Fatalf("同步盘根目录应报 ROOT_ON_SYNC_DIR: %d %q", code, out)
	}

	// ② 台账 schema 比程序新（降级运行）
	root2 := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root2, "state"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root2, "state", "installs.json"), []byte(`{"schema":99,"installs":[]}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, out, _ := execCLI(t, "--root", root2, "--json", "doctor"); code != 1 || !strings.Contains(out, "LEDGER_SCHEMA_NEWER") {
		t.Fatalf("台账 schema 过新应报 LEDGER_SCHEMA_NEWER: %d %q", code, out)
	}

	// ③ pk 与 packnest 指向不同的文件
	root3 := t.TempDir()
	bin := filepath.Join(root3, "bin")
	if err := os.MkdirAll(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"pk", "packnest"} {
		target := filepath.Join(root3, name+"-target")
		if err := os.WriteFile(target, []byte("#!/bin/sh\n"), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, filepath.Join(bin, name)); err != nil {
			t.Skipf("这个平台不支持软链: %v", err)
		}
	}
	if code, out, _ := execCLI(t, "--root", root3, "--json", "doctor"); code != 0 || !strings.Contains(out, "SHIM_ALIAS_MISMATCH") {
		t.Fatalf("双名入口不一致应报 SHIM_ALIAS_MISMATCH: %d %q", code, out)
	}
}
