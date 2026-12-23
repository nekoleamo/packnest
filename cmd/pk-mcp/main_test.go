package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"go/ast"
	"go/parser"
	"go/printer"
	"go/token"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// TestMain：测试二进制自身也充当假 pk（复制/硬链到 pk-stub-* 名字后由 server 作为 PK_BIN 执行），
// 这样 stubs 在 Windows / Linux / macOS 都能直接跑（不依赖 /bin/sh）。
func TestMain(m *testing.M) {
	if base := filepath.Base(os.Args[0]); strings.HasPrefix(base, "pk-stub-") {
		os.Exit(runPKStub(base))
	}
	os.Exit(m.Run())
}

func runPKStub(base string) int {
	base = strings.TrimSuffix(base, ".exe")
	args := os.Args[1:]
	if base == "pk-stub-bad" {
		fmt.Println(`{"schema":2,"version":"9.9.9"}`)
		return 0
	}
	if len(args) > 0 && args[0] == "--version" {
		fmt.Println(`{"schema":1,"name":"packnest","version":"9.9.9"}`)
		return 0
	}
	if len(args) > 1 {
		switch args[1] {
		case "fail3":
			fmt.Println(`{"schema":1,"error":{"exit":3,"msg":"network"}}`)
			fmt.Fprintln(os.Stderr, "network down")
			return 3
		case "fail4":
			fmt.Println(`{"schema":1,"error":{"exit":4,"msg":"verify"}}`)
			fmt.Fprintln(os.Stderr, "checksum mismatch")
			return 4
		case "fail5":
			fmt.Println(`{"schema":1,"error":{"exit":5,"msg":"locked"}}`)
			fmt.Fprintln(os.Stderr, "lock busy")
			return 5
		}
	}
	joined := strings.Join(args, " ")
	if mode := strings.TrimPrefix(base, "pk-stub-slow-"); mode != base {
		if len(args) > 1 && args[0] == "install" && args[1] == "slow" {
			if pf := os.Getenv("PK_TEST_PIDFILE"); pf != "" {
				if err := os.WriteFile(pf, []byte(strconv.Itoa(os.Getpid())), 0o644); err != nil {
					fmt.Fprintf(os.Stderr, "pk-stub: write PID file %s: %v\n", pf, err)
					return 1
				}
			}
			fmt.Println(`{"ev":"resolve","tool":"slow"}`)
			if sec, err := strconv.ParseFloat(mode, 64); err == nil && sec > 0 {
				time.Sleep(time.Duration(sec * float64(time.Second)))
			}
			fmt.Println(`{"ev":"done","tool":"slow"}`)
			return 0
		}
		fmt.Printf(`{"schema":1,"args":"%s"}`+"\n", joined)
		return 0
	}
	if len(args) > 0 && args[0] == "install" {
		fmt.Println(`{"ev":"resolve","tool":"node","version":"22.23.4"}`)
		fmt.Printf(`{"ev":"done","tool":"node","version":"22.23.4","path":"%s"}`+"\n", joined)
		return 0
	}
	if len(args) > 0 && args[0] == "list" {
		fmt.Printf("{\n  \"schema\": 1,\n  \"tools\": [],\n  \"args\": \"%s\"\n}\n", joined)
		return 0
	}
	fmt.Printf(`{"schema":1,"args":"%s"}`+"\n", joined)
	return 0
}

func stubBin(t *testing.T, mode string) string {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	name := "pk-stub-" + mode
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	p := filepath.Join(t.TempDir(), name)
	if err := os.Link(exe, p); err != nil {
		data, rerr := os.ReadFile(exe)
		if rerr != nil {
			t.Fatal(rerr)
		}
		if werr := os.WriteFile(p, data, 0o755); werr != nil {
			t.Fatal(werr)
		}
	}
	return p
}

// writeStub 造一个假 pk：--version 握手 + install 发两条 NDJSON 事件 + 其它命令回显 argv，
// fail3/fail4/fail5 分别以对应退出码失败（验证 tool 错误透传）。
func writeStub(t *testing.T) string {
	t.Helper()
	return stubBin(t, "std")
}

func newStubServer(t *testing.T, stub string) (*Server, *syncBuffer) {
	t.Helper()
	buf := &syncBuffer{}
	s := newServer(context.Background(), func(k string) string {
		if k == "PK_BIN" {
			return stub
		}
		return ""
	}, buf)
	return s, buf
}

// countResponses 数响应行（非 notification）：JSON-RPC 通知行都带 "method" 字段。
func countResponses(lines []string) int {
	n := 0
	for _, l := range lines {
		if !strings.Contains(l, `"method":`) {
			n++
		}
	}
	return n
}

// serveInput 模拟真实 MCP 客户端：喂完所有行后 stdin 保持打开，直到 wantResponses 条
// 响应到齐再关。serve 现在把 stdin EOF 当客端断连（取消在跑调用），所以「一次性写完就关
// 管道再读结果」会让 tools/call 全变 cancelled。
func serveInput(t *testing.T, s *Server, buf *syncBuffer, input string, wantResponses int) int {
	t.Helper()
	inR, inW := io.Pipe()
	done := make(chan int, 1)
	go func() { done <- s.serve(inR) }()
	writeErr := make(chan error, 1)
	go func() {
		defer close(writeErr)
		for _, line := range strings.Split(strings.TrimSpace(input), "\n") {
			if strings.TrimSpace(line) == "" {
				continue
			}
			if _, err := inW.Write([]byte(line + "\n")); err != nil {
				writeErr <- fmt.Errorf("写 stdin 失败: %w", err)
				return
			}
		}
		writeErr <- nil
	}()
	deadline := time.Now().Add(5 * time.Second)
	wrote := false
	for countResponses(buf.lines()) < wantResponses {
		if !wrote {
			select {
			case werr := <-writeErr:
				wrote = true
				if werr != nil {
					_ = inW.Close()
					t.Fatalf("%v", werr)
				}
			default:
			}
		}
		if time.Now().After(deadline) {
			_ = inW.Close()
			t.Fatalf("等 %d 条响应超时（已有 %d）：%v", wantResponses, countResponses(buf.lines()), buf.lines())
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !wrote {
		select {
		case werr := <-writeErr:
			if werr != nil {
				_ = inW.Close()
				t.Fatalf("%v", werr)
			}
		case <-time.After(5 * time.Second):
			_ = inW.Close()
			t.Fatalf("写 stdin 未在 5s 内完成")
		}
	}
	if err := inW.Close(); err != nil {
		t.Fatalf("关闭 stdin 管道失败: %v", err)
	}
	select {
	case rc := <-done:
		return rc
	case <-time.After(5 * time.Second):
		t.Fatalf("serve 未在 5s 内退出")
		return -1
	}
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

// trustedWindowsRoot：与 internal/env.TrustedWindowsRoot 同口径（盘符锚定绝对路径，拒 UNC 与 '..'）。
// 测试在所有平台上编译，不能直接引用只带 windows 构建标签的实现，这里镜像一份。
func trustedWindowsRoot(root string) bool {
	if len(root) < 3 || root[1] != ':' || (root[2] != '\\' && root[2] != '/') {
		return false
	}
	c := root[0]
	if !(('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z')) || strings.Contains(root, "..") {
		return false
	}
	return true
}

// tasklistPath：Windows 只认系统目录的 tasklist.exe（与 proc_windows.go 的 taskkill 同口径，不经 PATH 查）。
// 解析逻辑只留一份（tasklistSelection）：不再手抄第二份路径选择代码，避免两份漂移后测到幻影逻辑。
func tasklistPath() string {
	return tasklistSelection(os.Getenv("SystemRoot"))
}

// tasklistSelection 是 tasklistPath 的可注入 root 版本（测试路径选择分支，不改环境变量）。
func tasklistSelection(root string) string {
	tk := `C:\Windows\System32\tasklist.exe`
	if trustedWindowsRoot(root) {
		if p := filepath.Join(root, "System32", "tasklist.exe"); func() bool { st, e := os.Stat(p); return e == nil && !st.IsDir() }() {
			tk = p
		}
	}
	return tk
}

// processAlive 判断进程是否还在（三平台都可执行）：
// Windows 用固定系统路径的 tasklist 查 PID（CSV 精确解析；查询失败时保守按“仍存活”让测试显式失败，不假绿）；
// Unix 用 Signal(0)。
func processAlive(pid int) bool {
	if runtime.GOOS == "windows" {
		out, err := exec.Command(tasklistPath(), "/FI", "PID eq "+strconv.Itoa(pid), "/FO", "CSV", "/NH").Output()
		if err != nil {
			return true
		}
		s := string(out)
		if strings.TrimSpace(s) == "" || strings.Contains(s, "INFO:") {
			return false
		}
		for _, line := range strings.Split(s, "\n") {
			parts := strings.Split(strings.TrimSpace(line), ",")
			if len(parts) >= 2 && strings.Trim(strings.TrimSpace(parts[1]), "\"") == strconv.Itoa(pid) {
				return true
			}
		}
		return false
	}
	p, err := os.FindProcess(pid)
	if err != nil {
		return false
	}
	return p.Signal(syscall.Signal(0)) == nil
}

// parseFuncBody 抽取 Go 源文件里指定函数的 AST body（去注释、规范化空白），用于镜像 parity 断言。
func parseFuncBody(t *testing.T, path, name string) string {
	t.Helper()
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, path, nil, 0)
	if err != nil {
		t.Fatalf("解析 %s 失败: %v", path, err)
	}
	for _, d := range f.Decls {
		fn, ok := d.(*ast.FuncDecl)
		if !ok || fn.Name.Name != name || fn.Body == nil {
			continue
		}
		var buf bytes.Buffer
		if err := printer.Fprint(&buf, fset, fn.Body); err != nil {
			t.Fatalf("打印 %s.%s 失败: %v", path, name, err)
		}
		return buf.String()
	}
	t.Fatalf("%s 里找不到函数 %s", path, name)
	return ""
}

// TestTrustedWindowsRootMirrorParity：trustedWindowsRoot 是跨平台测试镜像，必须与
// internal/env.TrustedWindowsRoot 实现逐字一致（防一边改了口径另一边不变导致假绿）。
func TestTrustedWindowsRootMirrorParity(t *testing.T) {
	_, self, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller 失败")
	}
	implPath := filepath.Join(filepath.Dir(self), "..", "..", "internal", "env", "winpath_windows.go")
	impl := parseFuncBody(t, implPath, "TrustedWindowsRoot")
	mirror := parseFuncBody(t, self, "trustedWindowsRoot")
	if impl != mirror {
		t.Fatalf("测试镜像 trustedWindowsRoot 与实现 TrustedWindowsRoot 漂移：\n实现=%s\n镜像=%s", impl, mirror)
	}
	for _, root := range []string{`C:\foo..bar`, `C:\a..b\c`, `C:\Windows\..\x`} {
		if trustedWindowsRoot(root) {
			t.Errorf("含 '..' 子串的 SystemRoot 必须拒绝：%q", root)
		}
	}
}

// TestTasklistPathMirrorParity：tasklistPath 是 proc_windows.go 固定目录解析的跨平台镜像，
// 确保两边都走 env.TrustedWindowsRoot + System32 子路径（目录名/回退串不被单边改掉）。
func TestTasklistPathMirrorParity(t *testing.T) {
	_, self, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller 失败")
	}
	dir := filepath.Dir(self)
	// 取函数体里「路径选择」那一段做结构化比较（排除 configureKill 后面的 exec.Command 等不可镜像部分）
	block := func(body, stop string, tasklist bool) string {
		t.Helper()
		i := strings.Index(body, "tk :=")
		if i < 0 {
			t.Fatalf("找不到 tk 初始化: %s", body)
		}
		j := strings.Index(body[i:], stop)
		if j < 0 {
			t.Fatalf("找不到结束标记 %q: %s", stop, body[i:])
		}
		b := body[i : i+j]
		if tasklist {
			b = strings.ReplaceAll(b, "tasklist", "taskkill")
		}
		b = strings.ReplaceAll(b, "trustedWindowsRoot", "env.TrustedWindowsRoot")
		// proc_windows.go 在 if 里直接取 env；镜像只收 root 参数（取值在 tasklistPath 层）——归一掉这层差别
		b = strings.ReplaceAll(b, `if root := os.Getenv("SystemRoot"); env.TrustedWindowsRoot(root)`, "if env.TrustedWindowsRoot(root)")
		return strings.Join(strings.Fields(b), " ")
	}
	procPath := filepath.Join(dir, "proc_windows.go")
	procBody := parseFuncBody(t, procPath, "configureKill")
	testBody := parseFuncBody(t, self, "tasklistSelection")
	pb := block(procBody, "kill :=", false)
	tb := block(testBody, "return tk", true)
	if pb != tb {
		t.Fatalf("tasklistSelection 与 proc_windows.go 的路径选择逻辑漂移：\nproc=%s\ntest=%s", pb, tb)
	}
	// tasklistPath 必须只是「取 SystemRoot + 转交 tasklistSelection」，不得另写一份解析逻辑
	wantBody := `{ return tasklistSelection(os.Getenv("SystemRoot")) }`
	if lp := strings.Join(strings.Fields(parseFuncBody(t, self, "tasklistPath")), " "); lp != wantBody {
		t.Fatalf("tasklistPath 应只转交 tasklistSelection(os.Getenv(\"SystemRoot\"))，实际：%s", lp)
	}
	// 行为断言：空/不可信 root 用默认路径；合法 root 下存在 System32/tasklist.exe 时选中它
	def := `C:\Windows\System32\tasklist.exe`
	if got := tasklistSelection(""); got != def {
		t.Errorf("空 root 应回默认路径，得到 %q", got)
	}
	if got := tasklistSelection(`C:\a\..\b`); got != def {
		t.Errorf("含 .. 的 root 必须拒绝，得到 %q", got)
	}
	var root string
	if runtime.GOOS == "windows" {
		root = t.TempDir()
	} else {
		t.Chdir(t.TempDir())
		root = "C:/root"
	}
	cand := filepath.Join(root, "System32", "tasklist.exe")
	if err := os.MkdirAll(filepath.Dir(cand), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cand, []byte("exe"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := tasklistSelection(root); got != cand {
		t.Errorf("可信 root 下应选中 %q，得到 %q", cand, got)
	}
	// tasklistPath 行为：SystemRoot 为空/不可信时回退默认路径
	t.Setenv("SystemRoot", "")
	if got := tasklistPath(); got != def {
		t.Errorf("SystemRoot 为空时 tasklistPath 应回默认路径，得到 %q", got)
	}
	t.Setenv("SystemRoot", `C:\a..b\c`)
	if got := tasklistPath(); got != def {
		t.Errorf("不可信 SystemRoot 时 tasklistPath 应回默认路径，得到 %q", got)
	}
	// tasklistPath 行为：合法 SystemRoot 且 System32/tasklist.exe 存在时必须走 env→命中分支
	t.Setenv("SystemRoot", root)
	if got := tasklistPath(); got != cand {
		t.Errorf("合法 SystemRoot 下 tasklistPath 应命中 %q，得到 %q", cand, got)
	}
}

func decodeRaw(t *testing.T, raw string) []map[string]any {
	t.Helper()
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(raw), "\n") {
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

func decodeLines(t *testing.T, buf *syncBuffer) []map[string]any {
	t.Helper()
	return decodeRaw(t, strings.Join(buf.lines(), "\n"))
}

// 断言取值助手（带 ok 检查）：响应形状异常时 Fatal 报出实际类型，不让裸断言 panic 掩盖真错误。
func tObj(t *testing.T, v any, what string) map[string]any {
	t.Helper()
	m, ok := v.(map[string]any)
	if !ok {
		t.Fatalf("%s 应为对象，实际 %T: %v", what, v, v)
	}
	return m
}

func tArr(t *testing.T, v any, what string) []any {
	t.Helper()
	a, ok := v.([]any)
	if !ok {
		t.Fatalf("%s 应为数组，实际 %T: %v", what, v, v)
	}
	return a
}

func tStr(t *testing.T, v any, what string) string {
	t.Helper()
	s, ok := v.(string)
	if !ok {
		t.Fatalf("%s 应为字符串，实际 %T: %v", what, v, v)
	}
	return s
}

func tNum(t *testing.T, v any, what string) float64 {
	t.Helper()
	n, ok := v.(float64)
	if !ok {
		t.Fatalf("%s 应为数字，实际 %T: %v", what, v, v)
	}
	return n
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
	if code := serveInput(t, s, buf, input, 3); code != 0 {
		t.Fatalf("serve exit=%d", code)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 3 { // notification 不回
		t.Fatalf("want 3 responses, got %d: %s", len(lines), buf.String())
	}
	init := tObj(t, lines[0]["result"], "initialize.result")
	if init["protocolVersion"] != "2024-11-05" {
		t.Errorf("protocolVersion = %v", init["protocolVersion"])
	}
	info := tObj(t, init["serverInfo"], "serverInfo")
	if info["name"] != "pk-mcp" || info["version"] != Version {
		t.Errorf("serverInfo = %v", info)
	}
	tools := tArr(t, tObj(t, lines[1]["result"], "tools/list.result")["tools"], "tools")
	if len(tools) != 10 {
		t.Fatalf("tools/list want 10, got %d", len(tools))
	}
	want := map[string]bool{"pk_install": true, "pk_uninstall": true, "pk_use": true, "pk_list": true,
		"pk_which": true, "pk_mirror": true, "pk_doctor": true, "pk_env": true, "pk_gc": true, "pk_upgrade": true}
	for _, it := range tools {
		tool := tObj(t, it, "tool")
		name := tStr(t, tool["name"], "tool.name")
		if !want[name] {
			t.Errorf("unexpected tool %q", name)
		}
		if _, ok := tool["inputSchema"].(map[string]any); !ok {
			t.Errorf("tool %s missing inputSchema", name)
		}
		delete(want, name)
	}
	if len(want) != 0 {
		t.Errorf("missing tools: %v", want)
	}
}

// MCP 生命周期规范：服务端不支持客户端请求的 protocolVersion 时 MUST 回自己支持的最新版本
// （由客户端决定是否继续），不是回错误。
func TestProtocolVersionFallback(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	input := request(1, "initialize", `{"protocolVersion":"1999-01-01"}`) + "\n" +
		request(2, "initialize", `{"protocolVersion":"2025-11-25"}`) + "\n"
	if code := serveInput(t, s, buf, input, 2); code != 0 {
		t.Fatalf("serve exit=%d", code)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 2 {
		t.Fatalf("want 2 responses, got %d", len(lines))
	}
	if got := tObj(t, lines[0]["result"], "initialize.result")["protocolVersion"]; got != supportedProtocols[0] {
		t.Errorf("unsupported version fallback = %v, want %v", got, supportedProtocols[0])
	}
	if tObj(t, lines[1]["result"], "initialize.result")["protocolVersion"] != "2025-11-25" {
		t.Errorf("server did not echo supported version: %v", lines[1])
	}
}

func TestToolCallInstallStreamsProgress(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	input := callToolReq(1, "pk_install", `{"tools":["node@22"],"dry_run":true}`, "tok-1") + "\n"
	if code := serveInput(t, s, buf, input, 1); code != 0 {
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
		params := tObj(t, lines[i]["params"], "progress.params")
		if params["progressToken"] != "tok-1" || int(tNum(t, params["progress"], "progress")) != i+1 {
			t.Errorf("progress params = %v", params)
		}
		if _, ok := tObj(t, params["event"], "progress.event")["ev"]; !ok {
			t.Errorf("progress event missing ev: %v", params)
		}
	}
	res := tObj(t, lines[2]["result"], "tools/call.result")
	if res["isError"] != false {
		t.Errorf("isError = %v", res["isError"])
	}
	sc := tObj(t, res["structuredContent"], "structuredContent")
	if int(tNum(t, sc["exit"], "exit")) != 0 {
		t.Errorf("exit = %v", sc["exit"])
	}
	events := tArr(t, sc["events"], "events")
	if len(events) != 2 {
		t.Fatalf("want 2 events, got %d", len(events))
	}
	argv := tStr(t, tObj(t, events[1], "done event")["path"], "done.path")
	if !strings.Contains(argv, "install node@22") || !strings.Contains(argv, "--dry-run") || !strings.Contains(argv, "--json") {
		t.Errorf("install argv = %q", argv)
	}
	contents := tArr(t, res["content"], "content")
	if len(contents) == 0 {
		t.Fatal("content 为空")
	}
	content := tObj(t, contents[0], "content[0]")
	if content["type"] != "text" || !strings.Contains(tStr(t, content["text"], "content[0].text"), `"ev": "done"`) {
		t.Errorf("content = %v", content)
	}
}

func TestToolErrorExitCodes(t *testing.T) {
	for _, code := range []int{3, 4, 5} {
		s, buf := newStubServer(t, writeStub(t))
		input := callToolReq(1, "pk_which", `{"command":"fail`+itoa(code)+`"}`, "") + "\n"
		if rc := serveInput(t, s, buf, input, 1); rc != 0 {
			t.Fatalf("serve exit=%d", rc)
		}
		lines := decodeLines(t, buf)
		if len(lines) != 1 {
			t.Fatalf("want 1 response, got %d", len(lines))
		}
		res := tObj(t, lines[0]["result"], "tools/call.result")
		if res["isError"] != true {
			t.Errorf("exit %d: isError = %v, want true", code, res["isError"])
		}
		sc := tObj(t, res["structuredContent"], "structuredContent")
		if int(tNum(t, sc["exit"], "exit")) != code {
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
		// pk_mirror 只有 action=use 允许带 profile（否则第二个位置参数被 CLI 静默吞掉）
		callToolReq(6, "pk_mirror", `{"action":"probe","profile":"cn"}`, ""),
		// 类型错误不得被当成“没传”绕过约束：profile/spec 传数组也一样拒
		callToolReq(7, "pk_mirror", `{"action":"list","profile":["cn"]}`, ""),
		callToolReq(8, "pk_mirror", `{"action":"use","profile":["cn"]}`, ""),
		callToolReq(9, "pk_uninstall", `{"spec":["node@20"],"all":true}`, ""),
		// 类型/枚举校验（schema 声明 string 的单值位置参数拒数组、array 参数拒字符串、pk_env enums）
		callToolReq(10, "pk_use", `{"spec":["node@20"]}`, ""),
		callToolReq(11, "pk_install", `{"tools":"node@22"}`, ""),
		callToolReq(12, "pk_env", `{"shell":"fish"}`, ""),
		callToolReq(13, "pk_env", `{"completion":"fish"}`, ""),
		// 空串位置参数（数组/单值）一律拒，不折叠成“未传”走全量默认
		callToolReq(14, "pk_install", `{"tools":[""]}`, ""),
		callToolReq(15, "pk_list", `{"tool":""}`, ""),
		callToolReq(16, "pk_mirror", `{"action":"list","profile":""}`, ""),
		callToolReq(17, "pk_upgrade", `{"tools":[""]}`, ""),
		callToolReq(18, "pk_uninstall", `{"all":true,"spec":""}`, ""),
		callToolReq(19, "pk_use", `{"lock":true,"spec":""}`, ""),
		callToolReq(20, "pk_which", `{"command":""}`, ""),
		callToolReq(21, "pk_mirror", `{"action":""}`, ""),
		`{not json`,
		`{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99}}`,
		`{"jsonrpc":"2.0","method":"notifications/cancelled"}`,
		request(5, "ping", ""),
	}, "\n") + "\n"
	if rc := serveInput(t, s, buf, input, 22); rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 22 {
		t.Fatalf("want 22 responses, got %d", len(lines))
	}
	// tools/call 并发执行，响应顺序不固定：按 id 认领（parse 错误 id=null）。
	byID := map[string]map[string]any{}
	parseErrs := 0
	for _, m := range lines {
		id, ok := m["id"].(float64)
		if !ok {
			if tNum(t, tObj(t, m["error"], "parse error")["code"], "error.code") != codeParse {
				t.Errorf("id=null 应为 parse error，得到 %v", m)
			}
			parseErrs++
			continue
		}
		byID[itoa(int(id))] = m
	}
	if parseErrs != 1 {
		t.Errorf("parse error 条数 = %d, want 1", parseErrs)
	}
	for _, id := range []string{"1", "2", "3", "4", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16", "17", "18", "19", "20", "21"} {
		m, ok := byID[id]
		if !ok {
			t.Errorf("id=%s 没有响应", id)
			continue
		}
		errObj, ok := m["error"].(map[string]any)
		if !ok {
			t.Errorf("id=%s 应为 error，得到 %v", id, m)
			continue
		}
		if tNum(t, errObj["code"], "error.code") != float64(codeInvalidParams) {
			t.Errorf("id=%s 应为 invalid params 错误，得到 %v", id, m)
		}
		if id >= "14" && id <= "19" && !strings.Contains(tStr(t, errObj["message"], "error.message"), "must not contain an empty string") {
			t.Errorf("id=%s 应报空串拒绝，得到 %v", id, m)
		}
		if (id == "20" || id == "21") && !strings.Contains(tStr(t, errObj["message"], "error.message"), "is required") {
			t.Errorf("id=%s 必填位置参数空串应报 is required，得到 %v", id, m)
		}
	}
	if m, ok := byID["5"]; !ok || m["result"] == nil {
		t.Errorf("parse error 后服务未继续：id=5 响应 = %v", byID["5"])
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
		{"pk_mirror", `{"action":"list"}`, "mirror list --json"},
		{"pk_mirror", `{"action":"use","profile":"cn"}`, "mirror use cn --json"},
		{"pk_mirror", `{"action":"USE","profile":"cn"}`, "mirror USE cn --json"}, // 枚举大小写不敏感（CLI 入口归一化）
		{"pk_doctor", `{"globals":true,"fix":true}`, "doctor --globals --fix --json"},
		{"pk_env", `{"shell":"bash","write":true}`, "env --write --shell bash --json"},
		// enum 收 CLI 全部合法别名，空串按缺省（--shell 不下发），大小写不敏感（同 env.ParseShell）
		{"pk_env", `{"shell":"sh"}`, "env --shell sh --json"},
		{"pk_env", `{"shell":"zsh"}`, "env --shell zsh --json"},
		{"pk_env", `{"shell":"posix"}`, "env --shell posix --json"},
		{"pk_env", `{"shell":"pwsh"}`, "env --shell pwsh --json"},
		{"pk_env", `{"shell":"ps"}`, "env --shell ps --json"},
		{"pk_env", `{"shell":"BASH"}`, "env --shell BASH --json"},
		{"pk_env", `{"shell":""}`, "env --json"},
		{"pk_env", `{"completion":"zsh"}`, "env --completion zsh --json"},
		{"pk_env", `{"completion":"ZSH"}`, "env --completion ZSH --json"}, // completion 同口径
		{"pk_env", `{"completion":"powershell"}`, "env --completion powershell --json"},
		{"pk_gc", `{"dry_run":true,"cache_max":"20G","keep":2}`, "gc --dry-run --cache-max 20G --keep 2 --json"},
		{"pk_upgrade", `{"tools":["node"],"dry_run":true,"offline":true}`, "upgrade node --dry-run --offline --json"},
	}
	for _, c := range cases {
		s, buf := newStubServer(t, stub)
		if rc := serveInput(t, s, buf, callToolReq(1, c.tool, c.args, "")+"\n", 1); rc != 0 {
			t.Fatalf("serve exit=%d", rc)
		}
		lines := decodeLines(t, buf)
		sc := tObj(t, tObj(t, lines[0]["result"], "tools/call.result")["structuredContent"], "structuredContent")
		got := tStr(t, tObj(t, sc["data"], "data")["args"], "data.args")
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
	lines := decodeRaw(t, buf.String())
	if len(lines) != 1 || lines[0]["error"] == nil {
		t.Fatalf("want initialize error, got %v", lines)
	}
	// schema 不是 1 的 pk 视为版本错配，握手失败。
	bad := stubBin(t, "bad")
	buf.Reset()
	s2 := newServer(context.Background(), func(k string) string { return bad }, &buf)
	_ = s2.serve(strings.NewReader(request(1, "initialize", `{}`) + "\n"))
	lines = decodeRaw(t, buf.String())
	if herr := tObj(t, lines[0]["error"], "handshake error"); !strings.Contains(tStr(t, herr["message"], "error.message"), "unexpected") {
		t.Fatalf("want handshake schema error, got %v", lines)
	}
}

// ── 并发与取消语义（读循环不阻塞 / cancelled 杀子进程 / 进度不再外推）──────────────

// syncBuffer 并发安全缓冲：serve 的 writer goroutine 写，测试主 goroutine 轮询读。
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) lines() []string {
	b.mu.Lock()
	defer b.mu.Unlock()
	if strings.TrimSpace(b.buf.String()) == "" {
		return nil
	}
	return strings.Split(strings.TrimSpace(b.buf.String()), "\n")
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// waitLine 轮询等第一条满足 pred 的输出行（serve 还没结束也要能读到）。
func (b *syncBuffer) waitLine(t *testing.T, what string, timeout time.Duration, pred func(string) bool) string {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for {
		for _, l := range b.lines() {
			if pred(l) {
				return l
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("等待 %s 超时（%v）；已有输出：%v", what, timeout, b.lines())
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// session 是交互式 serve：stdin 用管道，测试可以"跑着的时候"再喂 ping / cancelled。
type session struct {
	s    *Server
	in   *io.PipeWriter
	buf  *syncBuffer
	done chan struct{}
	rc   int
	once sync.Once
}

func startSession(t *testing.T, stub string, env ...string) *session {
	t.Helper()
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		t.Setenv(k, v)
	}
	buf := &syncBuffer{}
	s := newServer(context.Background(), func(k string) string {
		if k == "PK_BIN" {
			return stub
		}
		return os.Getenv(k)
	}, buf)
	inR, inW := io.Pipe()
	x := &session{s: s, in: inW, buf: buf, done: make(chan struct{})}
	go func() { x.rc = s.serve(inR); close(x.done) }()
	t.Cleanup(func() { x.finish(t) })
	return x
}

// finish 关 stdin 并等 serve 收尾（幂等）。
func (x *session) finish(t *testing.T) {
	t.Helper()
	x.once.Do(func() {
		if err := x.in.Close(); err != nil {
			t.Errorf("关闭 stdin 管道失败: %v", err)
		}
		select {
		case <-x.done:
		case <-time.After(5 * time.Second):
			t.Errorf("serve 未在 5s 内退出")
		}
	})
}

func (x *session) send(t *testing.T, line string) {
	t.Helper()
	if _, err := x.in.Write([]byte(line + "\n")); err != nil {
		t.Fatalf("写 stdin 失败: %v", err)
	}
}

// writeSlowStub 造一个慢 pk：`install slow` 先落 PID（PK_TEST_PIDFILE）再吐事件、
// 睡 sleepSec 秒后再吐事件，用来验证"长 install 期间 ping 秒回"与"cancelled 立刻杀子进程"。
func writeSlowStub(t *testing.T, sleepSec string) string {
	t.Helper()
	return stubBin(t, "slow-"+sleepSec)
}

func TestPingResponsiveDuringLongToolCall(t *testing.T) {
	x := startSession(t, writeSlowStub(t, "0.6"))
	x.send(t, request(1, "initialize", `{}`))
	x.buf.waitLine(t, "initialize 响应", 2*time.Second, func(l string) bool { return strings.Contains(l, `"id":1`) })

	x.send(t, callToolReq(2, "pk_install", `{"tools":["slow"]}`, "tok-slow"))
	x.buf.waitLine(t, "install 首条 progress", 2*time.Second, func(l string) bool {
		return strings.Contains(l, `"method":"notifications/progress"`)
	})

	// 长 install 正在跑：ping 与 tools/list 必须立即可答（serve 不再串行）。
	for _, c := range []struct {
		id     int
		method string
	}{{3, "ping"}, {4, "tools/list"}} {
		start := time.Now()
		x.send(t, request(c.id, c.method, ""))
		x.buf.waitLine(t, c.method+" 响应", 2*time.Second, func(l string) bool {
			return strings.Contains(l, `"id":`+itoa(c.id)+`,`) ||
				strings.Contains(l, `"id":`+itoa(c.id)+`}`)
		})
		if d := time.Since(start); d > 500*time.Millisecond {
			t.Fatalf("长 install 期间 %s 响应耗时 %v，应 <500ms", c.method, d)
		}
	}
	// 等 install 跑完：两条 progress + 一条结果。
	x.buf.waitLine(t, "install 结果", 3*time.Second, func(l string) bool {
		return strings.Contains(l, `"id":2,`) || strings.Contains(l, `"id":2}`)
	})
	if rc := x.finishRC(t); rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
}

// finishRC 收尾并返回 serve 退出码（幂等）。
func (x *session) finishRC(t *testing.T) int {
	t.Helper()
	x.finish(t)
	return x.rc
}

func TestCancelledKillsSubprocessAndStopsProgress(t *testing.T) {
	pidFile := filepath.Join(t.TempDir(), "pk.pid")
	x := startSession(t, writeSlowStub(t, "5"), "PK_TEST_PIDFILE="+pidFile)

	x.send(t, request(1, "initialize", `{}`))
	x.buf.waitLine(t, "initialize 响应", 2*time.Second, func(l string) bool { return strings.Contains(l, `"id":1`) })

	x.send(t, callToolReq(2, "pk_install", `{"tools":["slow"]}`, "tok-cancel"))
	x.buf.waitLine(t, "install 首条 progress", 2*time.Second, func(l string) bool {
		return strings.Contains(l, `"method":"notifications/progress"`)
	})
	// 等慢 pk 落 PID（证明子进程真的起来了）。
	pid := waitPidFile(t, pidFile, 2*time.Second)

	// 取消：不该等 sleep 5s 结束，而是立刻杀子进程并回取消错误。
	start := time.Now()
	x.send(t, `{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2,"reason":"user cancelled"}}`)
	line := x.buf.waitLine(t, "取消错误响应", 2*time.Second, func(l string) bool {
		return strings.Contains(l, `"id":2,`) || strings.Contains(l, `"id":2}`)
	})
	if d := time.Since(start); d > 1500*time.Millisecond {
		t.Fatalf("cancelled 后 %v 才收到响应（子进程没被杀？）", d)
	}
	var resp map[string]any
	if err := json.Unmarshal([]byte(line), &resp); err != nil {
		t.Fatalf("取消响应不是合法 JSON: %v (%q)", err, line)
	}
	errObj, ok := resp["error"].(map[string]any)
	if !ok {
		t.Fatalf("取消响应应为 error，得到 %q", line)
	}
	if code := int(tNum(t, errObj["code"], "error.code")); code != codeRequestCancelled {
		t.Errorf("取消错误码 = %d, want %d", code, codeRequestCancelled)
	}
	deadline := time.Now().Add(time.Second)
	for processAlive(pid) {
		if time.Now().After(deadline) {
			t.Fatalf("取消后 pk 子进程 %d 仍活着", pid)
		}
		time.Sleep(10 * time.Millisecond)
	}

	// 取消后服务照常：后续请求不挂死。
	x.send(t, request(3, "ping", ""))
	x.buf.waitLine(t, "取消后 ping", 2*time.Second, func(l string) bool {
		return strings.Contains(l, `"id":3,`) || strings.Contains(l, `"id":3}`)
	})

	rc := x.finishRC(t)
	if rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
	// 取消后不再推该 call 的 progress：错误响应那条之后不许再出现 progress 行。
	lines := x.buf.lines()
	errIdx := -1
	lastProgress := -1
	for i, l := range lines {
		if strings.Contains(l, `"id":2,`) || strings.Contains(l, `"id":2}`) {
			errIdx = i
		}
		if strings.Contains(l, `"method":"notifications/progress"`) {
			lastProgress = i
		}
	}
	if errIdx < 0 || lastProgress > errIdx {
		t.Fatalf("取消后仍有 progress 输出（errIdx=%d lastProgress=%d）：%v", errIdx, lastProgress, lines)
	}
}

func waitPidFile(t *testing.T, path string, timeout time.Duration) int {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for {
		if b, err := os.ReadFile(path); err == nil {
			if s := strings.TrimSpace(string(b)); s != "" {
				if pid, err := strconv.Atoi(s); err == nil {
					return pid
				}
			}
		}
		if time.Now().After(deadline) {
			t.Fatalf("慢 pk 未在 %v 内写 PID 到 %s", timeout, path)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// 客户端没给 progressToken 时不许伪造 token 推 unsolicited progress 通知。
func TestNoProgressWithoutProgressToken(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	if rc := serveInput(t, s, buf, callToolReq(1, "pk_install", `{"tools":["node@22"]}`, "")+"\n", 1); rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
	lines := decodeLines(t, buf)
	if len(lines) != 1 {
		t.Fatalf("未给 progressToken 时只想收到 1 条结果，得到 %d 条: %v", len(lines), lines)
	}
	if _, ok := lines[0]["result"]; !ok {
		t.Errorf("结果响应异常: %v", lines[0])
	}
}

// 并发 tools/call + ping：单 writer 保证每行都是完整 JSON（不交错），每个 id 只回一次。
func TestConcurrentToolCallsSingleWriter(t *testing.T) {
	s, buf := newStubServer(t, writeStub(t))
	var in []string
	for i := 1; i <= 8; i++ {
		in = append(in, callToolReq(i, "pk_install", `{"tools":["node@22"],"dry_run":true}`, "tok-"+itoa(i)))
	}
	in = append(in, request(100, "ping", ""), request(101, "tools/list", ""))
	if rc := serveInput(t, s, buf, strings.Join(in, "\n")+"\n", 10); rc != 0 {
		t.Fatalf("serve exit=%d", rc)
	}
	lines := decodeLines(t, buf) // 行级 json.Unmarshal 失败即说明交错写
	ids := map[int]bool{}
	results := 0
	for _, m := range lines {
		if m["method"] == "notifications/progress" {
			continue
		}
		id := int(tNum(t, m["id"], "id"))
		if ids[id] {
			t.Errorf("响应 id=%d 重复", id)
		}
		ids[id] = true
		if id >= 1 && id <= 8 {
			// 不只是数 id：8 个调用必须都是真结果（result + isError=false），全回 error 也算失败。
			res, ok := m["result"].(map[string]any)
			if !ok {
				t.Errorf("id=%d 应为 result，得到 %v", id, m["error"])
				continue
			}
			if isErr, _ := res["isError"].(bool); isErr {
				t.Errorf("id=%d isError=true: %v", id, res)
			}
			results++
		}
	}
	if results != 8 || len(ids) != 10 {
		t.Fatalf("并发调用响应不齐：results=%d ids=%d（期望 8 + 2）", results, len(ids))
	}
}

// waitID 等指定 id 的响应行（响应是单对象行，id 后面跟 , 或 }）。
func (b *syncBuffer) waitID(t *testing.T, id int, timeout time.Duration) string {
	t.Helper()
	return b.waitLine(t, "id="+itoa(id)+" 响应", timeout, func(l string) bool {
		return strings.Contains(l, `"id":`+itoa(id)+`,`) || strings.Contains(l, `"id":`+itoa(id)+`}`)
	})
}

// stdin EOF = 客户端断连：serve 必须取消在跑的 tools/call（杀 pk 子进程），不能陪它跑几分钟。
func TestEOFStdinCancelsInflightCall(t *testing.T) {
	pidFile := filepath.Join(t.TempDir(), "pk.pid")
	x := startSession(t, writeSlowStub(t, "5"), "PK_TEST_PIDFILE="+pidFile)
	x.send(t, callToolReq(1, "pk_install", `{"tools":["slow"]}`, "tok-eof"))
	x.buf.waitLine(t, "install 首条 progress", 2*time.Second, func(l string) bool {
		return strings.Contains(l, `"method":"notifications/progress"`)
	})
	pid := waitPidFile(t, pidFile, 2*time.Second)

	start := time.Now()
	x.finish(t) // 关 stdin → EOF
	if d := time.Since(start); d > 1500*time.Millisecond {
		t.Fatalf("stdin EOF 后 serve 耗时 %v（在跑调用没被取消，subprocess 陪着跑满 5s？）", d)
	}
	deadline := time.Now().Add(time.Second)
	for processAlive(pid) {
		if time.Now().After(deadline) {
			t.Fatalf("EOF 后 pk 子进程 %d 仍活着", pid)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// 并发上限：槽位只有 1 时两个 0.4s 的 slow 调用必须串行（总耗时 ≈ 0.8s，而不是 0.4s）。
func TestToolsCallConcurrencyBounded(t *testing.T) {
	old := callSlots
	callSlots = make(chan struct{}, 1)
	t.Cleanup(func() { callSlots = old })

	x := startSession(t, writeSlowStub(t, "0.4"))
	start := time.Now()
	x.send(t, callToolReq(1, "pk_install", `{"tools":["slow"]}`, ""))
	x.send(t, callToolReq(2, "pk_install", `{"tools":["slow"]}`, ""))
	x.buf.waitID(t, 1, 3*time.Second)
	x.buf.waitID(t, 2, 3*time.Second)
	if d := time.Since(start); d < 800*time.Millisecond {
		t.Fatalf("并发未被限流：两个 0.4s 调用总耗时 %v（应 ≥ 800ms：0.4s×2 串行）", d)
	}
	x.finish(t)
}

// 排队中的调用被 cancelled：立刻回 -32800，且不为它起第二个 pk 子进程。
func TestQueuedCallCancelledWithoutSpawning(t *testing.T) {
	old := callSlots
	callSlots = make(chan struct{}, 1)
	t.Cleanup(func() { callSlots = old })

	pidFile := filepath.Join(t.TempDir(), "pk.pid")
	x := startSession(t, writeSlowStub(t, "5"), "PK_TEST_PIDFILE="+pidFile)
	x.send(t, request(1, "initialize", `{}`))
	x.buf.waitID(t, 1, 2*time.Second)

	x.send(t, callToolReq(2, "pk_install", `{"tools":["slow"]}`, "")) // 占住唯一槽位
	pid := waitPidFile(t, pidFile, 2*time.Second)
	x.send(t, callToolReq(3, "pk_install", `{"tools":["slow"]}`, "")) // 排队（拿不到槽）
	x.send(t, `{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}`)

	line := x.buf.waitID(t, 3, 2*time.Second)
	if !strings.Contains(line, `"code":-32800`) {
		t.Fatalf("排队中被取消应立刻回 -32800，得到 %s", line)
	}
	b, err := os.ReadFile(pidFile)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.TrimSpace(string(b)); got != strconv.Itoa(pid) {
		t.Fatalf("排队就取消的调用不该起子进程：pidfile=%q（首个 pid=%d）", got, pid)
	}
	x.send(t, `{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}`)
	_ = x.buf.waitID(t, 2, 2*time.Second)
	x.finish(t)
}

// cancel-result-race 的判据：只有失败/被杀（isError=true）才改写成 cancelled；
// 子进程已 exit 0 的成功结果（isError=false）必须原样回，不能因取消被吃掉。
func TestCancelResultRaceDecision(t *testing.T) {
	if toolIsError(map[string]any{"isError": false}) {
		t.Fatal("isError=false 的成功结果不能被判定为失败/被杀（否则取消竞态会把成功改成 cancelled）")
	}
	if !toolIsError(map[string]any{"isError": true}) {
		t.Fatal("isError=true 的失败/被杀结果应判定为失败")
	}
	if toolIsError(nil) || toolIsError("not a map") {
		t.Fatal("非 map 结果不应判为 tool 错误")
	}
}

// 负向表驱动：每个含 positional / enum 的 tool 传错类型/非法枚举都必须回 invalid params。
func TestToolArgMappingNegative(t *testing.T) {
	// want 断言具体拒绝原因（不只查 -32602）：校验分支改坏/换错分支时能定位到哪一条
	cases := []struct{ tool, args, want string }{
		{"pk_install", `{"tools":"node@22"}`, "tools must be an array of strings"},               // array 声明收了裸字符串
		{"pk_install", `{"tools":[1,2]}`, "tools must be a string or array of strings"},          // 数组元素不是字符串
		{"pk_uninstall", `{"spec":["node@20"]}`, "spec must be a string"},                        // string 声明收了数组
		{"pk_uninstall", `{}`, "spec is required unless all=true"},                               // 缺必填
		{"pk_use", `{"spec":["node@20"]}`, "spec must be a string"},                              // string 声明收了数组
		{"pk_which", `{"command":["node"]}`, "command must be a string (not an array)"},          // string 声明收了数组
		{"pk_mirror", `{"action":"probe","profile":"cn"}`, "profile only applies to action=use"}, // 非 use 带 profile
		{"pk_mirror", `{"action":"probe","profile":["cn"]}`, "profile must be a string"},
		{"pk_mirror", `{"action":"nope"}`, "action must be one of list, probe, use, write"}, // 枚举外
		{"pk_env", `{"shell":"fish"}`, "shell must be one of"},                              // shell 枚举外
		{"pk_env", `{"completion":"fish"}`, "completion must be one of"},                    // completion 枚举外
		{"pk_env", `{"completion":"sh"}`, "completion must be one of"},                      // completion 不支持 sh（仅 bash/zsh/powershell，与 present 同口径）
		{"pk_env", `{"completion":"SH"}`, "completion must be one of"},                      // 大小写归一后同样拒绝
		{"pk_env", `{"shell":["bash"]}`, "shell must be a string"},                          // 类型错
		{"pk_gc", `{"keep":"3"}`, "keep must be an integer"},                                // 整数参数传字符串
		{"pk_doctor", `{"bogus":true}`, `unknown argument "bogus"`},                         // 未知参数
		// 位置参数以 '-' 开头会被 CLI 当开关（旗标注入），一律按非法参数拒
		{"pk_install", `{"tools":["--offline"]}`, "must not start with '-'"},
		{"pk_install", `{"tools":["node@22","-y"]}`, "must not start with '-'"},
		{"pk_uninstall", `{"spec":"--force"}`, "must not start with '-'"},
		{"pk_use", `{"spec":"-x"}`, "must not start with '-'"},
		{"pk_which", `{"command":"--help"}`, "must not start with '-'"},
		{"pk_mirror", `{"action":"use","profile":"-cn"}`, "must not start with '-'"},
		{"pk_list", `{"tool":"-x"}`, "must not start with '-'"},
		{"pk_upgrade", `{"tools":["--self"]}`, "must not start with '-'"},
	}
	for _, c := range cases {
		s, buf := newStubServer(t, writeStub(t))
		if rc := serveInput(t, s, buf, callToolReq(1, c.tool, c.args, "")+"\n", 1); rc != 0 {
			t.Fatalf("%s %s: serve exit=%d", c.tool, c.args, rc)
		}
		lines := decodeLines(t, buf)
		var errObj map[string]any
		if len(lines) == 1 {
			if e, ok := lines[0]["error"].(map[string]any); ok {
				errObj = e
			}
		}
		if errObj == nil {
			t.Errorf("%s %s: 应回 error，得到 %v", c.tool, c.args, lines)
			continue
		}
		if tNum(t, errObj["code"], "error.code") != float64(codeInvalidParams) {
			t.Errorf("%s %s: 应回 invalid params(-32602)，得到 %v", c.tool, c.args, lines)
		}
		if msg := tStr(t, errObj["message"], "error.message"); !strings.Contains(msg, c.want) {
			t.Errorf("%s %s: 报错应包含 %q，得到 %q", c.tool, c.args, c.want, msg)
		}
	}
}

// 无 id 的 notification 形态 tools/call 也要随 stdin EOF 被取消（不能漏登记）。
func TestEOFStdinCancelsNotificationCall(t *testing.T) {
	pidFile := filepath.Join(t.TempDir(), "pk.pid")
	x := startSession(t, writeSlowStub(t, "5"), "PK_TEST_PIDFILE="+pidFile)
	x.send(t, `{"jsonrpc":"2.0","method":"tools/call","params":{"name":"pk_install","arguments":{"tools":["slow"]}}}`)
	pid := waitPidFile(t, pidFile, 2*time.Second)
	start := time.Now()
	x.finish(t)
	if d := time.Since(start); d > 1500*time.Millisecond {
		t.Fatalf("EOF 后 serve 耗时 %v（无 id 调用没被取消？）", d)
	}
	deadline := time.Now().Add(time.Second)
	for processAlive(pid) {
		if time.Now().After(deadline) {
			t.Fatalf("EOF 后 pk 子进程 %d 仍活着", pid)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// 收尾不变量：EOF 时 writes 已满载（writer 卡在 out.Write）也不能让尾部行的同步 write 永久阻塞 readLoop。
func TestReadLoopEOFUnblocksFullWrites(t *testing.T) {
	s, _ := newStubServer(t, writeStub(t))
	// 模拟客户端停读 stdout：无 writer 消费，writes 填满
	for i := 0; i < cap(s.writes); i++ {
		s.writes <- []byte("x\n")
	}
	// 末尾行无换行符：ReadBytes 与 EOF 同时返回；旧实现先 handleLine，write 会阻塞在满通道上
	done := make(chan int, 1)
	go func() { done <- s.readLoop(strings.NewReader(`{"jsonrpc":"2.0","method":"ping","id":1}`)) }()
	select {
	case rc := <-done:
		if rc != 0 {
			t.Fatalf("EOF 应返回 0，得到 %d", rc)
		}
	case <-time.After(time.Second):
		t.Fatal("writes 满载时 EOF 尾部行把 readLoop 卡住了（shutdown 没先关）")
	}
	select {
	case <-s.shutdown:
	default:
		t.Fatal("EOF 后 readLoop 应已关闭 shutdown")
	}
	// serve 收尾再调 beginShutdown 必须幂等（不能重复 close panic）
	s.beginShutdown()
}

// pending 上限：未超时排队执行；超过时立刻回 server busy（不无限涨 goroutine/登记表）。
func TestPendingQueueBounded(t *testing.T) {
	oldC, oldP := callSlots, pendingSlots
	callSlots = make(chan struct{}, 1)
	pendingSlots = make(chan struct{}, 2)
	t.Cleanup(func() { callSlots, pendingSlots = oldC, oldP })

	x := startSession(t, writeSlowStub(t, "0.3"))
	x.send(t, callToolReq(1, "pk_install", `{"tools":["slow"]}`, ""))
	x.send(t, callToolReq(2, "pk_install", `{"tools":["slow"]}`, ""))
	x.send(t, callToolReq(3, "pk_install", `{"tools":["slow"]}`, "")) // 第 3 个超上限
	busy := x.buf.waitID(t, 3, 2*time.Second)
	if !strings.Contains(busy, `"code":-32603`) || !strings.Contains(busy, "server busy") {
		t.Fatalf("超 pending 上限应立刻回 server busy(-32603)，得到 %s", busy)
	}
	for _, id := range []int{1, 2} {
		line := x.buf.waitID(t, id, 3*time.Second)
		if !strings.Contains(line, `"result"`) {
			t.Fatalf("id=%d 应正常完成，得到 %s", id, line)
		}
	}
	// 名额释放后新调用恢复正常（上限不是永久封禁）
	x.send(t, callToolReq(4, "pk_install", `{"tools":["slow"]}`, ""))
	if line := x.buf.waitID(t, 4, 3*time.Second); !strings.Contains(line, `"result"`) {
		t.Fatalf("名额释放后 id=4 应成功，得到 %s", line)
	}
	x.finish(t)
}
