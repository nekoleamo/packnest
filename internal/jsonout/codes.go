package jsonout

// `--json` 输出层的人读文案码（规矩同其它内部包：这里只给码，中英模板在 cmd/pk/present）。
const (
	// CodeEncode 表示序列化 JSON 失败（内部 bug 或被传入不可编码的值）。
	CodeEncode = "json.encode"
)
