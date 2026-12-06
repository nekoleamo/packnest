package msg

import "testing"

func TestLang(t *testing.T) {
	t.Cleanup(func() { SetLang("zh") })

	// 默认中文（不设任何东西时不能静默变英文）
	SetLang("")
	if got := T("中文", "English"); got != "中文" {
		t.Fatalf("默认应为中文，得到 %q", got)
	}

	SetLang("en")
	if got := Lang(); got != "en" {
		t.Fatalf("Lang() = %q，应为 en", got)
	}
	if got := T("中文", "English"); got != "English" {
		t.Fatalf("英文模式取中文源串，得到 %q", got)
	}
	// 英文项留空时退回中文（渐进补翻译不留空行）
	if got := T("只有中文", ""); got != "只有中文" {
		t.Fatalf("英文项为空应退回中文，得到 %q", got)
	}

	// 未知语言等价于中文
	SetLang("fr")
	if got := T("中文", "English"); got != "中文" {
		t.Fatalf("未知语言应退回中文，得到 %q", got)
	}
}
