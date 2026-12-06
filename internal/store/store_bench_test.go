package store

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// BenchmarkLedgerLoad：每次 `pk list` / 任何写操作都先读台账，台账越大越要稳住。
// 这里造 30 条安装记录（接近真实重机器），跑真文件读 + JSON 解析。
func BenchmarkLedgerLoad(b *testing.B) {
	l := Ledger{Schema: LedgerSchema}
	for i := 0; i < 30; i++ {
		l.Installs = append(l.Installs, Install{
			Tool:        fmt.Sprintf("tool%d", i%8),
			Version:     fmt.Sprintf("1.%d.0", i),
			Path:        fmt.Sprintf("/root/tools/tool%d/1.%d.0", i%8, i),
			Verified:    "strong",
			Channel:     "manual",
			SizeBytes:   int64(1024 * i),
			InstalledAt: time.Unix(1700000000, 0).UTC(),
		})
	}
	data, err := json.Marshal(l)
	if err != nil {
		b.Fatal(err)
	}
	path := filepath.Join(b.TempDir(), "installs.json")
	if err := os.WriteFile(path, data, 0o644); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		got, err := LoadLedger(path)
		if err != nil {
			b.Fatal(err)
		}
		if len(got.Installs) != len(l.Installs) {
			b.Fatalf("读回 %d 条，期望 %d 条", len(got.Installs), len(l.Installs))
		}
	}
}
