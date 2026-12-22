package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// TestAcceptance_AgentsDocCommands：docs/agents.md 冻结 agent 视角的口径 ——
// 10 个命令必须全部出现，且不能在示例/正文里冒出命令面之外的 pk 子命令。
// 英文版 docs/en/agents.md 同步守同一道闸（两份漂移会立刻红）。
func TestAcceptance_AgentsDocCommands(t *testing.T) {
	commands := []string{"install", "uninstall", "use", "list", "which", "mirror", "doctor", "env", "gc", "upgrade"}
	allowed := make(map[string]bool, len(commands))
	for _, c := range commands {
		allowed[c] = true
	}
	// 只抓 `pk <小写词>`：`pk --json`、`pk.toml`、中文从句都不算子命令。
	re := regexp.MustCompile(`\bpk\s+([a-z][a-z0-9-]*)`)

	for _, rel := range []string{"../../docs/agents.md", "../../docs/en/agents.md"} {
		p := filepath.Clean(rel)
		raw, err := os.ReadFile(p)
		if err != nil {
			t.Fatalf("读 %s 失败: %v", p, err)
		}
		text := string(raw)
		if text == "" {
			t.Fatalf("%s 为空", p)
		}
		seen := map[string]bool{}
		for _, m := range re.FindAllStringSubmatch(text, -1) {
			tok := m[1]
			if !allowed[tok] {
				t.Errorf("%s 出现命令面之外的 pk 子命令 %q", p, tok)
			}
			seen[tok] = true
		}
		for _, c := range commands {
			if !seen[c] {
				t.Errorf("%s 缺少命令 %q（10 个命令必须全部出现在 agent 口径里）", p, c)
			}
		}
		// MCP 参数校验口径必须写进两份文档：位置参数空串拒收、'-' 开头拒收、参数面是 CLI 子集
		var must []string
		if strings.Contains(rel, "en/") {
			must = []string{"subset", "must not be empty", "must not start with `-`", "invalid params"}
		} else {
			must = []string{"子集", "位置参数不许为空串", "不许以 `-` 开头", "invalid params"}
		}
		for _, m := range must {
			if !strings.Contains(text, m) {
				t.Errorf("%s 缺少 MCP 参数校验口径 %q（docs/agents.md 与英文版必须同步）", p, m)
			}
		}
	}
}
