package foreign

import (
	"os"
	"path/filepath"
	"testing"
)

// TestScan：空 home 返回空；造一个 nvm 目录后按版本排序返回（只读，不建任何东西）。
func TestScan(t *testing.T) {
	if got := Scan(t.TempDir()); len(got) != 0 {
		t.Fatalf("空 home 应返回空: %+v", got)
	}
	home := t.TempDir()
	dir := filepath.Join(home, ".nvm", "versions", "node", "v22.1.0")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(home, ".nvm", "versions", "node", "v20.11.0"), 0o755); err != nil {
		t.Fatal(err)
	}
	got := Scan(home)
	if len(got) != 1 || got[0].Name != "nvm" {
		t.Fatalf("应只报 nvm: %+v", got)
	}
	if len(got[0].Versions) != 2 || got[0].Versions[0] != "20.11.0" {
		t.Fatalf("版本应去掉 v 前缀并按序: %v", got[0].Versions)
	}
}

// TestPathConflicts：只算排在 pk 之前的目录；能认出 proto/nvm 等 shim 目录。
func TestPathConflicts(t *testing.T) {
	if got := PathConflicts("", "/x/bin"); len(got) != 0 {
		t.Fatalf("空 PATH 应返回空: %+v", got)
	}
	path := "/home/u/.nvm/versions/node/v22/bin:/pk/bin:/home/u/.proto/shims"
	got := PathConflicts(path, "/pk/bin")
	if len(got) != 1 || got[0] != "/home/u/.nvm/versions/node/v22/bin" {
		t.Fatalf("只应报 pk 之前的 nvm 目录: %v", got)
	}
}

// TestScanSkipsNoise：版本目录里的普通文件、非版本名的目录都要跳过（只看 <数字> 开头）。
func TestScanSkipsNoise(t *testing.T) {
	home := t.TempDir()
	base := filepath.Join(home, ".proto", "tools", "node")
	if err := os.MkdirAll(filepath.Join(base, "22.1.0"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(base, "lts-latest"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(base, "README.md"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	got := Scan(home)
	if len(got) != 1 || got[0].Name != "proto" || len(got[0].Versions) != 1 || got[0].Versions[0] != "22.1.0" {
		t.Fatalf("只应留下 22.1.0: %+v", got)
	}
}

// TestPathConflictsMarkers：每种管理器的 shim 目录都认得出；pk 之后的目录不算。
func TestPathConflictsMarkers(t *testing.T) {
	sep := string(os.PathListSeparator)
	for _, marker := range []string{
		"/home/u/.proto/shims", "/home/u/.volta/bin", "/home/u/.asdf/shims",
		"/home/u/.mise/shims", "/home/u/.fnm/node-versions", "/home/u/.nodenv/shims",
		"/home/u/.local/share/mise/shims", "/home/u/.nvm/versions/node/v22/bin",
	} {
		path := marker + sep + "/pk/bin" + sep + "/home/u/.proto/shims"
		got := PathConflicts(path, "/pk/bin")
		if len(got) != 1 || got[0] != marker {
			t.Fatalf("%s 应被判为冲突（pk 之后那个不算）: %v", marker, got)
		}
	}
	// 空的 PATH 分量要跳过，不能当成一个目录
	if got := PathConflicts(sep+"/a"+sep, "/pk/bin"); len(got) != 0 {
		t.Fatalf("空分量与普通目录都不该报: %v", got)
	}
}
