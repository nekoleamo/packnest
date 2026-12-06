package present

import (
	"bytes"
	"strings"
	"testing"
)

// TestToolVersions：`pk list <工具>` 的人读渲染（从 cmd/pk 搬来，快照之外的边界在这里守）。
func TestToolVersions(t *testing.T) {
	base := ToolVersionsView{
		Name:      "node",
		Installed: []string{"22.1.0"},
		Active:    "22.1.0",
		Versions:  []string{"20.11.0", "22.1.0"},
		LTSOf:     map[string]string{"20.11.0": "Iron", "22.1.0": "Jod"},
		Latest:    "22.1.0",
		HasLatest: true,
		LTSLatest: "22.1.0",
	}
	var buf bytes.Buffer
	ToolVersions(&buf, base)
	out := buf.String()
	for _, want := range []string{"node：可装 2 个版本", "索引最新 22.1.0", "lts 22.1.0", "已装", "20.11.0", "想装某个版本"} {
		if !strings.Contains(out, want) {
			t.Fatalf("缺少 %q:\n%s", want, out)
		}
	}

	// 什么都没装：给出"本机还没装"而不是空段
	buf.Reset()
	v := base
	v.Installed, v.Active = nil, ""
	ToolVersions(&buf, v)
	if !strings.Contains(buf.String(), "本机还没装") {
		t.Fatalf("没装时应提示本机还没装:\n%s", buf.String())
	}

	// 索引里没有稳定版本：只打印已装就返回
	buf.Reset()
	v = base
	v.Versions, v.Latest, v.HasLatest = nil, "", false
	ToolVersions(&buf, v)
	if strings.Contains(buf.String(), "可装   （全部") {
		t.Fatalf("没有可装版本时不该打印列表头:\n%s", buf.String())
	}
}

// TestToolVersionsGrid：≤25 个版本一版一行，>25 走网格；--limit 截断时给出"还有几个更旧的"。
func TestToolVersionsGrid(t *testing.T) {
	t.Setenv("COLUMNS", "100")
	vers := make([]string, 0, 40)
	lts := map[string]string{}
	for i := 0; i < 40; i++ {
		v := "26." + itoa(i) + ".0"
		vers = append(vers, v)
		if i%3 == 0 {
			lts[v] = "Jod"
		}
	}
	v := ToolVersionsView{
		Name: "node", Versions: vers, LTSOf: lts,
		Latest: "26.39.0", HasLatest: true, Stale: true, Limit: 10,
	}
	// ① 限到 10 个：一版一行 + 截断提示 + 过期缓存标记
	var buf bytes.Buffer
	ToolVersions(&buf, v)
	out := buf.String()
	for _, want := range []string{"显示最近 10 个", "还有前面 30 个更旧的版本", "[索引来自过期缓存]", "lts: Jod"} {
		if !strings.Contains(out, want) {
			t.Fatalf("缺少 %q:\n%s", want, out)
		}
	}

	// ② 不限量（40 个 > gridThreshold）：改网格 + 图例
	buf.Reset()
	v.Limit = 0
	ToolVersions(&buf, v)
	for _, want := range []string{"图例：* 最新", "26.x"} {
		if !strings.Contains(buf.String(), want) {
			t.Fatalf("网格模式缺少 %q:\n%s", want, buf.String())
		}
	}

	// ③ 窗口极窄：列数被夹到 1，网格仍要出得来（不能除零或空输出）
	t.Setenv("COLUMNS", "20")
	buf.Reset()
	ToolVersions(&buf, v)
	if !strings.Contains(buf.String(), "26.x") {
		t.Fatalf("窄终端下网格仍应可读:\n%s", buf.String())
	}
}

// TestToolVersionsMajor：只看某个大版本时标题带 "26.x"，且 major 分组键对 0.x 用 major.minor。
func TestToolVersionsMajor(t *testing.T) {
	var buf bytes.Buffer
	ToolVersions(&buf, ToolVersionsView{Name: "node", Major: "26", Versions: []string{"26.1.0"}, LTSOf: map[string]string{}})
	if !strings.Contains(buf.String(), "node 26.x：1 个版本") {
		t.Fatalf("大版本标题不对:\n%s", buf.String())
	}
	if got := MajorOf("0.12.18"); got != "0.12" {
		t.Fatalf("0.x 的 major 应是 0.12，得到 %s", got)
	}
	if got := MajorOf("22.1.0"); got != "22" {
		t.Fatalf("常规版本 major 应是 22，得到 %s", got)
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}
