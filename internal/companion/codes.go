package companion

// 伴生包解析的问题码（稳定；文案在 cmd/pk/present 的码表里）。
const (
	CodeNotInRegistry   = "companion.not_in_registry"
	CodeEnginesIncompat = "companion.engines_incompatible"
	// CodeEnginesIncompatCapped 同一条不兼容，但带"该 node 可用的 npm 上限"（多个 %s）。
	CodeEnginesIncompatCapped = "companion.engines_incompatible_capped"
	CodeEnginesUnparsable     = "companion.engines_unparsable"
	CodePinnedNeedsVersion    = "companion.pinned_needs_version"

	// 哨兵错误自己的码：哨兵只当 errors.Is 的身份用，人读句子由上面那些带参数的码渲染；
	// 这两条是"万一裸哨兵落到输出里"的兜底（不带参数，永远渲染得出来）。
	CodeErrNotInRegistry       = "companion.sentinel_not_in_registry"
	CodeErrEnginesIncompatible = "companion.sentinel_engines_incompatible"
)
