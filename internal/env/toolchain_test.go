package env

import "testing"

// 这一条只判"要不要告警"：文案（含处置建议）在 cmd/pk 渲染，internal 里不写中文。
func TestCheckGoToolchain(t *testing.T) {
	// 没设 → 要告警
	if !GoToolchainNotLocal(func(string) string { return "" }) {
		t.Fatal("未设置 GOTOOLCHAIN 时应告警")
	}
	if GoToolchainNotLocal(func(string) string { return "local" }) {
		t.Fatal("local 时不该告警")
	}
	if !GoToolchainNotLocal(func(string) string { return "auto" }) {
		t.Fatal("auto 也应告警（会多下一次工具链）")
	}
	if GoToolchainNotLocal(nil) {
		t.Fatal("nil lookup 应安全返回 false")
	}
	if GoToolchainEnv != "GOTOOLCHAIN=local" {
		t.Fatalf("常量必须与方案一致: %q", GoToolchainEnv)
	}
}

// PathHint 只给"顺序"，句子（"PATH 需要（顺序固定）: %s"）在 cmd/pk。
func TestPathHintOrder(t *testing.T) {
	got := PathHint([]string{"/a/bin", "/b/bin"})
	if got != "/a/bin → /b/bin" {
		t.Fatalf("PathHint 应只给顺序: %q", got)
	}
}
