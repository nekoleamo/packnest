package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// writeStub 造一个假 pk：--version 握手 + install 发两条 NDJSON 事件 + 其它命令回显 argv，
// fail3/fail4/fail5 分别以对应退出码失败（验证 tool 错误透传）。
func writeStub(t *testing.T) string {
	t.Helper()
	script := `#!/bin/sh
if [ "$1" = "--version" ]; then
  printf '%s\n' '{"schema":1,"name":"packnest","version":"9.9.9"}'
  exit 0
fi
case "$2" in
  fail3) echo '{"schema":1,"error":{"exit":3,"msg":"network"}}'; echo 'network down' >&2; exit 3;;
  fail4) echo '{"schema":1,"error":{"exit":4,"msg":"verify"}}'; echo 'checksum mismatch' >&2; exit 4;;
  fail5) echo '{"schema":1,"error":{"exit":5,"msg":"locked"}}'; echo 'lock busy' >&2; exit 5;;
esac
if [ "$1" = "install" ]; then
  echo '{"ev":"resolve","tool":"node","version":"22.23.4"}'
  printf '{"ev":"done","tool":"node","version":"22.23.4","path":"%s"}\n' "$*"
  exit 0
fi
if [ "$1" = "list" ]; then
  printf '{\n  "schema": 1,\n  "tools": [],\n  "args": "%s"\n}\n' "$*"
  exit 0
fi
printf '{"schema":1,"args":"%s"}\n' "$*"
`
	p := filepath.Join(t.TempDir(), "pk")
	if err := os.WriteFile(p, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return p
}

func newStubServer(t *testing.T, stub string) (*Server, *bytes.Buffer) {
	t.Helper()
	var buf bytes.Buffer
	s := newServer(context.Background(), func(k string) string {
		if k == "PK_BIN" {
			return stub
		}
		return ""
	}, &buf)
	return s, &buf
}

func request(id int, method string, params string) string {
	if params == "" {
		return `{"jsonrpc":"2.0","id":` + itoa(id) + `,"method":"` + method + `"}`
	}
	return `{"jsonrpc":"2.0","id":` + itoa(id) + `,"method":"` + method + `","params":` + params + `}`
}

func itoa(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func decodeLines(t *testing.T, buf *bytes.Buffer) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(buf.String()), "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			t.Fatalf("bad output line %q: %v", line, err)
		}
		out = append(out, m)
	}
	return out
}

func callToolReq(id int, name, args, token string) string {
	meta := ""
	if token != "" {
		meta = `,"_meta":{"progressToken":"` + token + `"}`
	}
	return request(id, "tools/call", `{"name":"`+name+`","arguments":`+args+meta+`}`)
}

func TestInitializeAndToolList(t *testing.T) {
	stub := writeStub(t)
	s, buf := newStubServer(t, stub)
	input := strings.Join([]string{
		request(1, "initialize", `{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"t","version":"1"}}`),
		`{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		request(2, "tools/list", ""),
		request(3, "ping", ""),
	}, "\n") + "\n"
	if code := s.serve(strings.NewReader(input)); code != 0 {
		t.Fatalf("serve exit=%d", code)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 3 { // notification 不回
		t.Fatalf("want 3 responses, got %d: %s", len(lines), buf.String())
	}
	init := lines[0]["result"].(map[string]any)
	if init["protocolVersion"] != "2024-11-05" {
		t.Errorf("protocolVersion = %v", init["protocolVersion"])
	}
	info := init["serverInfo"].(map[string]any)
	if info["name"] != "pk-mcp" || info["version"] != Version {
		t.Errorf("serverInfo = %v", info)
	}
	tools := lines[1]["result"].(map[string]any)["tools"].([]any)
	if len(tools) != 10 {
		t.Fatalf("tools/list want 10, got %d", len(tools))
	}
	want := map[string]bool{"pk_install": true, "pk_uninstall": true, "pk_use": true, "pk_list": true,
		"pk_which": true, "pk_mirror": true, "pk_doctor": true, "pk_env": true, "pk_gc": true, "pk_upgrade": true}
	for _, it := range tools {
		name := it.(map[string]any)["name"].(string)
		if !want[name] {
			t.Errorf("unexpected tool %q", name)
		}
		if _, ok := it.(map[string]any)["inputSchema"].(map[string]any); !ok {
			t.Errorf("tool %s missing inputSchema", name)
		}
		delete(want, name)
	}
	if len(want) != 0 {
		t.Errorf("missing tools: %v", want)
	}
}

func TestProtocolVersionNegativeStillServes(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	input := request(1, "initialize", `{"protocolVersion":"1999-01-01"}`) + "\n" +
		request(2, "initialize", `{"protocolVersion":"2025-11-25"}`) + "\n"
	if code := s.serve(strings.NewReader(input)); code != 0 {
		t.Fatalf("serve exit=%d", code)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 2 {
		t.Fatalf("want 2 responses, got %d", len(lines))
	}
	werr := lines[0]["error"].(map[string]any)
	if int(werr["code"].(float64)) != codeInvalidParams {
		t.Errorf("error code = %v", werr["code"])
	}
	if lines[1]["result"].(map[string]any)["protocolVersion"] != "2025-11-25" {
		t.Errorf("server did not recover: %v", lines[1])
	}
}

func TestToolCallInstallStreamsProgress(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	input := callToolReq(1, "pk_install", `{"tools":["node@22"],"dry_run":true}`, "tok-1") + "\n"
	if code := s.serve(strings.NewReader(input)); code != 0 {
		t.Fatalf("serve exit=%d", code)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 3 {
		t.Fatalf("want 2 progress + 1 result, got %d: %s", len(lines), buf.String())
	}
	for i := 0; i < 2; i++ {
		if lines[i]["method"] != "notifications/progress" {
			t.Fatalf("line %d not progress: %v", i, lines[i])
		}
		params := lines[i]["params"].(map[string]any)
		if params["progressToken"] != "tok-1" || int(params["progress"].(float64)) != i+1 {
			t.Errorf("progress params = %v", params)
		}
		if _, ok := params["event"].(map[string]any)["ev"]; !ok {
			t.Errorf("progress event missing ev: %v", params)
		}
	}
	res := lines[2]["result"].(map[string]any)
	if res["isError"] != false {
		t.Errorf("isError = %v", res["isError"])
	}
	sc := res["structuredContent"].(map[string]any)
	if int(sc["exit"].(float64)) != 0 {
		t.Errorf("exit = %v", sc["exit"])
	}
	events := sc["events"].([]any)
	if len(events) != 2 {
		t.Fatalf("want 2 events, got %d", len(events))
	}
	done := events[1].(map[string]any)
	if !strings.Contains(done["path"].(string), "install node@22") || !strings.Contains(done["path"].(string), "--dry-run") ||
		!strings.Contains(done["path"].(string), "--json") {
		t.Errorf("install argv = %q", done["path"])
	}
	content := res["content"].([]any)[0].(map[string]any)
	if content["type"] != "text" || !strings.Contains(content["text"].(string), `"ev": "done"`) {
		t.Errorf("content = %v", content)
	}
}

func TestToolErrorExitCodes(t *testing.T) {
	for _, code := range []int{3, 4, 5} {
		s, buf := newStubServer(t, writeStub(t))
		input := callToolReq(1, "pk_which", `{"command":"fail`+itoa(code)+`"}`, "") + "\n"
		if rc := s.serve(strings.NewReader(input)); rc != 0 {
			t.Fatalf("serve exit=%d", rc)
		}
		lines := decodeLines(t, buf)
		if len(lines) != 1 {
			t.Fatalf("want 1 response, got %d", len(lines))
		}
		res := lines[0]["result"].(map[string]any)
		if res["isError"] != true {
			t.Errorf("exit %d: isError = %v, want true", code, res["isError"])
		}
		sc := res["structuredContent"].(map[string]any)
		if int(sc["exit"].(float64)) != code {
			t.Errorf("exit = %v, want %d", sc["exit"], code)
		}
		if _, ok := sc["stderr"].(string); !ok {
			t.Errorf("exit %d: stderr missing in %v", code, sc)
		}
	}
}

func TestValidationAndParseErrors(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	input := strings.Join([]string{
		request(1, "tools/call", `{"name":"pk_nope","arguments":{}}`),
		request(2, "tools/call", `{"name":"pk_which","arguments":{}}`),
		callToolReq(3, "pk_install", `{"bogus":true}`, ""),
		callToolReq(4, "pk_uninstall", `{"spec":"node@20","all":true}`, ""),
		`{not json`,
		request(5, "ping", ""),
	}, "\n") + "\n"
	if rc := s.serve(strings.NewReader(input)); rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 6 {
		t.Fatalf("want 6 responses, got %d", len(lines))
	}
	for i := 0; i < 4; i++ {
		if lines[i]["error"].(map[string]any)["code"].(float64) != codeInvalidParams {
			t.Errorf("line %d error = %v", i, lines[i]["error"])
		}
	}
	if lines[4]["error"].(map[string]any)["code"].(float64) != codeParse {
		t.Errorf("parse error = %v", lines[4]["error"])
	}
	if _, ok := lines[5]["result"]; !ok {
		t.Errorf("server did not keep serving after parse error: %v", lines[5])
	}
}

func TestToolArgvMapping(t *testing.T) {
	stub := writeStub(t)
	cases := []struct {
		tool, args, want string
	}{
		{"pk_uninstall", `{"spec":"node@20","force":true}`, "uninstall node@20 --force --json"},
		{"pk_use", `{"spec":"node@22.1.0","project":true}`, "use node@22.1.0 --project --json"},
		{"pk_use", `{"lock":true}`, "use --lock --json"},
		{"pk_list", `{"tool":"node","available":true,"limit":5,"major":"22"}`, "list node --available --major 22 --limit 5 --json"},
		{"pk_which", `{"command":"node"}`, "which node --json"},
		{"pk_mirror", `{"action":"probe","tool":"node"}`, "mirror probe --tool node --json"},
		{"pk_mirror", `{"action":"use","profile":"cn"}`, "mirror use cn --json"},
		{"pk_doctor", `{"globals":true,"fix":true}`, "doctor --globals --fix --json"},
		{"pk_env", `{"shell":"bash","write":true}`, "env --write --shell bash --json"},
		{"pk_gc", `{"dry_run":true,"cache_max":"20G","keep":2}`, "gc --dry-run --cache-max 20G --keep 2 --json"},
		{"pk_upgrade", `{"tools":["node"],"dry_run":true,"offline":true}`, "upgrade node --dry-run --offline --json"},
	}
	for _, c := range cases {
		s, buf := newStubServer(t, stub)
		if rc := s.serve(strings.NewReader(callToolReq(1, c.tool, c.args, "") + "\n")); rc != 0 {
			t.Fatalf("serve exit=%d", rc)
		}
		lines := decodeLines(t, buf)
		sc := lines[0]["result"].(map[string]any)["structuredContent"].(map[string]any)
		got := sc["data"].(map[string]any)["args"].(string)
		if got != c.want {
			t.Errorf("%s %s: argv = %q, want %q", c.tool, c.args, got, c.want)
		}
	}
}

func TestMissingPkAndBadHandshake(t *testing.T) {
	var buf bytes.Buffer
	s := newServer(context.Background(), func(k string) string {
		if k == "PK_BIN" {
			return "/nonexistent/pk-mcp-test"
		}
		return ""
	}, &buf)
	if s.handshakeErr == nil {
		t.Fatal("expected handshake error when pk is missing")
	}
	// 缺 pk 时 initialize 回内部错误，进程不崩。
	_ = s.serve(strings.NewReader(request(1, "initialize", `{}`) + "\n"))
	lines := decodeLines(t, &buf)
	if len(lines) != 1 || lines[0]["error"] == nil {
		t.Fatalf("want initialize error, got %v", lines)
	}
	// schema 不是 1 的 pk 视为版本错配，握手失败。
	bad := filepath.Join(t.TempDir(), "pk")
	if err := os.WriteFile(bad, []byte("#!/bin/sh\necho '{\"schema\":2,\"version\":\"9.9.9\"}'\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	buf.Reset()
	s2 := newServer(context.Background(), func(k string) string { return bad }, &buf)
	_ = s2.serve(strings.NewReader(request(1, "initialize", `{}`) + "\n"))
	lines = decodeLines(t, &buf)
	if lines[0]["error"] == nil || !strings.Contains(lines[0]["error"].(map[string]any)["message"].(string), "unexpected") {
		t.Fatalf("want handshake schema error, got %v", lines)
	}
}
