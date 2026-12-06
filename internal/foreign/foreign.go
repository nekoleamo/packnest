// Package foreign 只读探测"其他版本管理器"（proto / nvm / volta / asdf / mise / fnm / nodenv）。
//
// 铁律：**只读、只提示、不删不改**别人的目录。用户很可能同时在用 proto 或 nvm，
// 我们的价值是"告诉他 PATH 上谁在生效"，而不是"帮他清理"（方案 §18.10）。
//
// 为什么单独成包：这是文件系统探测，不是呈现；`pk doctor` 只是它的第一个调用方。
package foreign

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// Manager 是探测到的一个其他管理器。
type Manager struct {
	Name     string
	Path     string
	Versions []string
}

// Candidates 是各管理器放 node 版本的常见路径（相对 $HOME）。
var Candidates = []struct {
	Name   string
	Dir    string
	Prefix string // 版本目录前缀（nvm / fnm 带 v）
}{
	{"proto", ".proto/tools/node", ""},
	{"nvm", ".nvm/versions/node", "v"},
	{"volta", ".volta/tools/image/node", ""},
	{"asdf", ".asdf/installs/nodejs", ""},
	{"mise", ".mise/installs/node", ""},
	{"fnm", ".fnm/node-versions", "v"},
	{"nodenv", ".nodenv/versions", ""},
}

// Scan 扫描其他管理器的 node 版本（只读；没有的目录直接跳过）。
func Scan(home string) []Manager {
	out := make([]Manager, 0, len(Candidates))
	for _, c := range Candidates {
		dir := filepath.Join(home, filepath.FromSlash(c.Dir))
		entries, err := os.ReadDir(dir)
		if err != nil {
			continue
		}
		var versions []string
		for _, e := range entries {
			if !e.IsDir() {
				continue
			}
			name := strings.TrimPrefix(e.Name(), c.Prefix)
			if name == "" || name[0] < '0' || name[0] > '9' {
				continue
			}
			versions = append(versions, name)
		}
		if len(versions) == 0 {
			continue
		}
		sortVersions(versions)
		out = append(out, Manager{Name: c.Name, Path: dir, Versions: versions})
	}
	slices.SortFunc(out, func(a, b Manager) int { return strings.Compare(a.Name, b.Name) })
	return out
}

// PathConflicts 找出 PATH 里排在 pk 前面的"别人的 bin"（它们会让 pk 的 shim 不生效）。
func PathConflicts(pathEnv, pkBin string) []string {
	var conflicts []string
	for _, seg := range filepath.SplitList(pathEnv) {
		if seg == "" {
			continue
		}
		if seg == pkBin {
			break // 只有 pk 之前的才算冲突
		}
		lower := strings.ToLower(filepath.ToSlash(seg))
		for _, marker := range []string{"/.proto/shims", "/.nvm/", "/.volta/bin", "/.asdf/shims", "/.mise/shims", "/.fnm/", "/.nodenv/shims", "/.local/share/mise/shims"} {
			if strings.Contains(lower, strings.TrimSuffix(marker, "/")) {
				conflicts = append(conflicts, seg)
				break
			}
		}
	}
	return conflicts
}

func sortVersions(v []string) {
	slices.Sort(v)
}
