package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
)

type Server struct {
	ctx          context.Context
	out          io.Writer
	pk           string
	pkVersion    string
	handshakeErr error

	// writes 是 stdout 的唯一入口：所有响应/通知经 channel 交给 serve 的 writer goroutine，
	// 并发 tools/call 不会交错写一行。
	writes chan []byte
	// shutdown 在 stdin 收尾时关闭：write 据此放弃发送，避免满载 writes 通道把 wg.Wait 永久挂死。
	shutdown     chan struct{}
	shutdownOnce sync.Once
	// calls 登记进行中的 tools/call（key=request id），notifications/cancelled 用它杀子进程。
	mu    sync.Mutex
	calls map[string]context.CancelFunc
	wg    sync.WaitGroup
}

// newServer 启动即握手：定位 pk（PK_BIN > PATH）并跑 `pk --version --json`；失败留给 initialize 报错。
func newServer(ctx context.Context, getenv func(string) string, out io.Writer) *Server {
	if ctx == nil {
		ctx = context.Background()
	}
	s := &Server{ctx: ctx, out: out, writes: make(chan []byte, 64), shutdown: make(chan struct{}), calls: map[string]context.CancelFunc{}}
	pk, err := locatePk(getenv)
	if err != nil {
		s.handshakeErr = err
		return s
	}
	s.pk = pk
	v, err := handshake(ctx, pk)
	if err != nil {
		s.handshakeErr = err
		return s
	}
	s.pkVersion = v
	return s
}

// locatePk 按 PK_BIN > PATH 上的 pk 定位可执行文件。
func locatePk(getenv func(string) string) (string, error) {
	if p := strings.TrimSpace(getenv("PK_BIN")); p != "" {
		if st, err := os.Stat(p); err != nil || st.IsDir() {
			return "", fmt.Errorf("pk executable not found: PK_BIN=%q is not an executable file", p)
		}
		return p, nil
	}
	p, err := exec.LookPath("pk")
	if err != nil {
		return "", errors.New("pk executable not found: set PK_BIN or put pk on PATH")
	}
	return p, nil
}

// handshake 跑 `pk --version --json`，确认子进程契约版本对得上（schema:1 + 非空 version）。
func handshake(ctx context.Context, pk string) (string, error) {
	cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	out, err := exec.CommandContext(cctx, pk, "--version", "--json").Output()
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			return "", fmt.Errorf("pk handshake failed (`pk --version --json` exit %d): %s", ee.ExitCode(), strings.TrimSpace(string(ee.Stderr)))
		}
		return "", fmt.Errorf("pk handshake failed (`pk --version --json`): %v", err)
	}
	var v struct {
		Schema  int    `json:"schema"`
		Name    string `json:"name"`
		Version string `json:"version"`
	}
	if err := json.Unmarshal(out, &v); err != nil {
		return "", fmt.Errorf("pk handshake failed: invalid JSON from `pk --version --json`: %v", err)
	}
	if v.Schema != 1 || strings.TrimSpace(v.Version) == "" {
		return "", fmt.Errorf("pk handshake failed: unexpected `pk --version --json` response (schema=%d version=%q)", v.Schema, v.Version)
	}
	return v.Version, nil
}
func (s *Server) toolsCall(ctx context.Context, raw json.RawMessage) (any, *rpcErr) {
	var p struct {
		Name      string          `json:"name"`
		Arguments json.RawMessage `json:"arguments"`
		Meta      map[string]any  `json:"_meta"`
	}
	if len(raw) > 0 {
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.UseNumber()
		if err := dec.Decode(&p); err != nil {
			return nil, &rpcErr{codeInvalidParams, "tools/call params must be an object: " + err.Error()}
		}
	}
	if p.Name == "" {
		return nil, &rpcErr{codeInvalidParams, "tools/call requires params.name"}
	}
	spec := findTool(p.Name)
	if spec == nil {
		return nil, &rpcErr{codeInvalidParams, fmt.Sprintf("unknown tool %q (see tools/list)", p.Name)}
	}
	am, err := decodeArgs(p.Arguments)
	if err != nil {
		return nil, &rpcErr{codeInvalidParams, err.Error()}
	}
	args, err := buildTool(spec, am)
	if err != nil {
		return nil, &rpcErr{codeInvalidParams, fmt.Sprintf("invalid arguments for %s: %v", p.Name, err)}
	}
	if s.handshakeErr != nil {
		return nil, &rpcErr{codeInternal, s.handshakeErr.Error()}
	}
	// progressToken 只在客户端给了才发 progress 通知（MCP：未请求不该推 unsolicited notification）。
	var token any
	if p.Meta != nil {
		if v, ok := p.Meta["progressToken"]; ok && v != nil {
			token = v
		}
	}
	return s.callTool(ctx, args, token), nil
}

// callTool 跑 `pk <args> --json`：NDJSON 事件转 progress，非 0 退出码标记 isError 并聚合结果。
func (s *Server) callTool(ctx context.Context, args []string, progressToken any) map[string]any {
	cmd := exec.CommandContext(ctx, s.pk, append(args, "--json")...)
	configureKill(cmd) // 取消时杀整棵子进程树（含 node 安装起的子进程）
	// 子进程被杀但管道还被孙子进程占着时，WaitDelay 让 Wait 不挂死。
	cmd.WaitDelay = 2 * time.Second
	stdout, err := cmd.StdoutPipe()
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err != nil {
		return toolResult(1, nil, nil, nil, "spawn pk: "+err.Error(), true)
	}
	if err := cmd.Start(); err != nil {
		return toolResult(1, nil, nil, nil, "spawn pk: "+err.Error(), true)
	}
	var events, data []any
	var raw []string
	br := bufio.NewReaderSize(stdout, 64*1024)
	for {
		line, rerr := br.ReadBytes('\n')
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			if v, ok := decodeOneJSON(line); ok {
				if obj, isObj := v.(map[string]any); isObj {
					if _, hasEv := obj["ev"]; hasEv {
						events = append(events, v)
						s.notifyProgress(ctx, progressToken, len(events), v)
						goto next
					}
				}
				data = append(data, v)
			} else {
				raw = append(raw, string(line))
			}
		}
	next:
		if rerr != nil {
			if !errors.Is(rerr, io.EOF) {
				stderr.WriteString("\nread stdout: " + rerr.Error())
			}
			break
		}
	}
	// 单文档命令（pk list --json 等）输出的是多行 pretty JSON：把没能按行解析的
	// 片段合起来再试一次，成功就当成一个 data 对象。
	if len(raw) > 0 {
		dec := json.NewDecoder(strings.NewReader(strings.Join(raw, "\n")))
		dec.UseNumber()
		var doc any
		if err := dec.Decode(&doc); err == nil {
			data = append(data, doc)
			raw = nil
		}
	}
	werr := cmd.Wait()
	exit := 0
	if werr != nil {
		var ee *exec.ExitError
		if errors.As(werr, &ee) {
			exit = ee.ExitCode()
		} else {
			exit = 1
			stderr.WriteString("\nwait pk: " + werr.Error())
		}
	}
	return toolResult(exit, events, data, raw, stderr.String(), exit != 0)
}

// notifyProgress 只在客户端给了 progressToken 且调用未被取消时发；取消后不再推。
func (s *Server) notifyProgress(ctx context.Context, token any, n int, event any) {
	if token == nil || ctx.Err() != nil {
		return
	}
	params := map[string]any{"progressToken": token, "progress": n, "event": event}
	s.write(map[string]any{"jsonrpc": jsonrpcVersion, "method": "notifications/progress", "params": params})
}

func decodeOneJSON(line []byte) (any, bool) {
	dec := json.NewDecoder(bytes.NewReader(line))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return nil, false
	}
	var extra any
	if err := dec.Decode(&extra); !errors.Is(err, io.EOF) {
		return nil, false
	}
	return v, true
}

// toolResult 聚合成 MCP CallToolResult（content + structuredContent + isError）。
func toolResult(exit int, events, data []any, raw []string, stderr string, isError bool) map[string]any {
	structured := map[string]any{"exit": exit}
	if len(events) > 0 {
		structured["events"] = events
	}
	switch {
	case len(data) == 1:
		structured["data"] = data[0]
	case len(data) > 1:
		structured["data"] = data
	}
	if len(raw) > 0 {
		structured["text"] = raw
	}
	if strings.TrimSpace(stderr) != "" {
		structured["stderr"] = strings.TrimSpace(stderr)
	}
	var text string
	if exit == 0 && len(events) == 0 && len(raw) == 0 && len(data) == 1 {
		text = marshalText(data[0])
	} else if exit == 0 && len(data) == 0 && len(raw) == 0 && len(events) > 0 {
		text = marshalText(events)
	} else {
		text = marshalText(structured)
	}
	return map[string]any{
		"content":           []map[string]any{{"type": "text", "text": text}},
		"structuredContent": structured,
		"isError":           isError,
	}
}
func marshalText(v any) string {
	if b, err := json.MarshalIndent(v, "", "  "); err == nil {
		return string(b)
	}
	return fmt.Sprintf("%v", v)
}
