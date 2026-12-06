package provider

import (
	"encoding/json"
	"fmt"
	"testing"
)

// BenchmarkProviderIndexParse：索引解析是安装/升级的第一跳。
// 门禁阈值在 tools/benchcheck.awk；这里造的是 node 官方索引那种一屏版本（60 条）。
func BenchmarkProviderIndexParse(b *testing.B) {
	type row struct {
		Version string `json:"version"`
		LTS     any    `json:"lts"`
		Date    string `json:"date"`
	}
	rows := make([]row, 0, 60)
	for i := 0; i < 60; i++ {
		lts := any(false)
		if i%5 == 0 {
			lts = "Jod"
		}
		rows = append(rows, row{Version: fmt.Sprintf("v20.%d.0", i), LTS: lts, Date: "2026-09-01"})
	}
	data, err := json.Marshal(rows)
	if err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.SetBytes(int64(len(data)))
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := parseIndex(IndexJSON, data); err != nil {
			b.Fatal(err)
		}
	}
}
