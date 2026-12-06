package archive

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/packnest/packnest/internal/testkit"
)

// BenchmarkArchiveExtract：解压是每个安装包必走的一步（node 的 tar.gz 里有多层目录与符号链接）。
// 夹具用 testkit 现造（不存二进制），每次解到同一个目录，`Extract` 自己会覆盖。
func BenchmarkArchiveExtract(b *testing.B) {
	data := testkit.MakeNode(testkit.NodeSpec{Version: "22.22.2", NPMVersion: "11.20.0"})
	dir := b.TempDir()
	arch := filepath.Join(dir, "node.tar.gz")
	if err := os.WriteFile(arch, data, 0o644); err != nil {
		b.Fatal(err)
	}
	dst := filepath.Join(dir, "tree")
	b.ReportAllocs()
	b.SetBytes(int64(len(data)))
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := Extract(arch, dst, FormatTarGz, Layout{Strip: 1, Bins: []string{"node", "npm", "npx"}}, "darwin"); err != nil {
			b.Fatal(err)
		}
	}
}
