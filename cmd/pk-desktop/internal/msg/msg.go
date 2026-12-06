// Package msg 是 GUI 子包的文案入口：中文即源串、英文内联（与界面层的 g.t 同一约定）。
//
// 为什么要有它：pkcli/state/update/autostart 里产出的错误与提示最终都会画到界面上，
// 而这些包在独立模块里、拿不到主包的 gui 对象；语言是全局的一个开关，
// 所以放一个极小的 global 语言位，主包在偏好加载与切语言时同步一次（SetLang）。
//
// 不引 key 表：源串就是中文，改文案即改这里，与 cmd/pk-desktop 的 g.t 保持一致。
package msg

import "sync/atomic"

var lang atomic.Value // string："" / "zh" / "en"

// SetLang 由主包在偏好加载、切语言时调用；传其它值等价于中文。
func SetLang(l string) {
	if l == "en" {
		lang.Store("en")
		return
	}
	lang.Store("zh")
}

// Lang 返回当前语言（"zh" / "en"）。
func Lang() string {
	if v, ok := lang.Load().(string); ok {
		return v
	}
	return "zh"
}

// T 把中文源串换成当前语言的文案。英文项留空时退回中文（渐进补翻译用）。
func T(zh, en string) string {
	if Lang() == "en" && en != "" {
		return en
	}
	return zh
}
