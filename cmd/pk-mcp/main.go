// Command pk-mcp 是 pk 的 MCP stdio server：零第三方依赖手写 JSON-RPC 2.0 的
// initialize / tools/list / tools/call 最小面，把 10 个命令映射成 10 个 tool；
// 每次调用子进程跑 `pk <args> --json`，NDJSON 事件转 progress，退出码透传成 tool 错误。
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
	"os/signal"
	"slices"
	"syscall"
)

// Version 是 serverInfo 的版本（发版构建可用 -X main.Version 覆盖）。
var Version = "1.0.0"

const (
	serverName = "pk-mcp"
	// jsonrpcVersion 固定 2.0。
	jsonrpcVersion = "2.0"
)

// supportedProtocols 是能协商的 MCP 协议版本（新的在前；与客户端求交集，缺省用最新）。
var supportedProtocols = []string{"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	s := newServer(ctx, os.Getenv, os.Stdout)
	os.Exit(s.serve(os.Stdin))
}

// rpcRequest 是一条 JSON-RPC 消息；ID 为空表示 notification（不写响应）。
type rpcRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
}

// JSON-RPC 错误码（标准值，不自造）。
const (
	codeParse          = -32700
	codeInvalidRequest = -32600
	codeMethodNotFound = -32601
	codeInvalidParams  = -32602
	codeInternal       = -32603
	// codeRequestCancelled 是 LSP/JSON-RPC 约定的 "Request cancelled"（cancelled 后的收尾码）。
	codeRequestCancelled = -32800
)

// serve 逐行读 JSON-RPC：tools/call 派 goroutine（长 install 期间 ping/tools/list 秒回），所有 stdout 写走 s.writes 单通道。
func (s *Server) serve(in io.Reader) int {
	writerDone := make(chan struct{})
	go func() {
		defer close(writerDone)
		for b := range s.writes {
			if s.out == nil {
				continue
			}
			if _, err := s.out.Write(b); err != nil {
				fmt.Fprintf(os.Stderr, "pk-mcp: write stdout: %v\n", err)
			}
		}
	}()
	rc := s.readLoop(in)
	// stdin EOF/读错 = 客户端走了：先取消所有在跑调用（杀 pk 子进程）再等收尾，不然会带着全局锁跑几分钟。
	s.cancelByKey("")
	s.wg.Wait()
	close(s.writes)
	<-writerDone
	return rc
}

func (s *Server) readLoop(in io.Reader) int {
	br := bufio.NewReaderSize(in, 64*1024)
	for {
		line, rerr := br.ReadBytes('\n')
		if line = bytes.TrimSpace(line); len(line) > 0 {
			s.handleLine(line)
		}
		if rerr != nil {
			if errors.Is(rerr, io.EOF) {
				return 0
			}
			fmt.Fprintf(os.Stderr, "pk-mcp: read stdin: %v\n", rerr)
			return 1
		}
	}
}
func (s *Server) handleLine(line []byte) {
	var req rpcRequest
	if err := json.Unmarshal(line, &req); err != nil {
		s.writeError(json.RawMessage("null"), codeParse, "parse error: "+err.Error())
		return
	}
	if req.JSONRPC != jsonrpcVersion {
		s.writeError(idOrNull(req.ID), codeInvalidRequest, `jsonrpc must be "2.0"`)
		return
	}
	hasID := len(req.ID) > 0
	switch req.Method {
	case "initialize":
		res, rerr := s.initialize(req.Params)
		if !hasID {
			return
		}
		if rerr != nil {
			s.writeError(req.ID, rerr.code, rerr.msg)
			return
		}
		s.writeResult(req.ID, res)
	case "notifications/initialized":
	case "notifications/cancelled":
		s.cancelCall(req.Params)
	case "ping":
		if hasID {
			s.writeResult(req.ID, map[string]any{})
		}
	case "tools/list":
		if hasID {
			s.writeResult(req.ID, map[string]any{"tools": s.toolList()})
		}
	case "tools/call":
		s.dispatchToolsCall(req.ID, hasID, req.Params)
	default:
		if hasID {
			s.writeError(req.ID, codeMethodNotFound, "method not found: "+req.Method)
		}
	}
}

type rpcErr struct {
	code int
	msg  string
}

func (s *Server) initialize(raw json.RawMessage) (any, *rpcErr) {
	var p struct {
		ProtocolVersion string `json:"protocolVersion"`
	}
	if len(raw) > 0 && json.Unmarshal(raw, &p) != nil {
		return nil, &rpcErr{codeInvalidParams, "initialize params must be an object"}
	}
	proto := p.ProtocolVersion
	if proto == "" || !slices.Contains(supportedProtocols, proto) {
		// MCP 规范：不支持的版本 MUST 回自己支持的最新版（不是回错误，否则严格客户端直接断开）。
		proto = supportedProtocols[0]
	}
	if s.handshakeErr != nil {
		return nil, &rpcErr{codeInternal, s.handshakeErr.Error()}
	}
	return map[string]any{
		"protocolVersion": proto,
		"capabilities":    map[string]any{"tools": map[string]any{"listChanged": false}},
		"serverInfo":      map[string]any{"name": serverName, "version": Version},
		"instructions": "pk runtime installer: call pk_* tools; all tools run `pk ... --json` " +
			"and return exit code plus parsed JSON/events. Read docs/agents.md for the command guide.",
	}, nil
}

// maxConcurrentCalls 是同时在跑的 tools/call 上限（每调用一个 goroutine + 子进程）；
// 队满排队（可被 cancelled 打断）。callSlots 是包级信号量（Server 字段定义在 pk.go）。
const maxConcurrentCalls = 8

var callSlots = make(chan struct{}, maxConcurrentCalls)

// dispatchToolsCall 派 goroutine 执行 tools/call，按 request id 登记 cancel（cancelled 用它杀子进程）。
func (s *Server) dispatchToolsCall(id json.RawMessage, hasID bool, params json.RawMessage) {
	key := ""
	if hasID {
		key = canonicalID(id)
	}
	cctx, cancel := context.WithCancel(s.ctx)
	if key != "" {
		s.mu.Lock()
		s.calls[key] = cancel
		s.mu.Unlock()
	}
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		defer func() {
			if key != "" {
				s.mu.Lock()
				delete(s.calls, key)
				s.mu.Unlock()
			}
			cancel()
		}()
		select {
		case callSlots <- struct{}{}:
			defer func() { <-callSlots }()
		case <-cctx.Done():
			if hasID {
				s.writeError(id, codeRequestCancelled, "request cancelled")
			}
			return
		}
		res, rerr := s.toolsCall(cctx, params)
		if !hasID {
			return
		}
		// 取消与收尾撞车：仅失败/被杀（isError=true）改写 cancelled；已 exit 0 的成功结果原样回。
		if cctx.Err() != nil && (rerr != nil || toolIsError(res)) {
			s.writeError(id, codeRequestCancelled, "request cancelled")
			return
		}
		if rerr != nil {
			s.writeError(id, rerr.code, rerr.msg)
			return
		}
		s.writeResult(id, res)
	}()
}

// toolIsError：toolResult 的 isError（子进程非 0 退出/被杀时为 true）。
func toolIsError(res any) bool {
	m, ok := res.(map[string]any)
	if !ok {
		return false
	}
	isErr, _ := m["isError"].(bool)
	return isErr
}

// cancelByKey 按 id 取消对应在跑调用；key 为空表示取消全部（stdin EOF 时用）。
func (s *Server) cancelByKey(key string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if key == "" {
		for _, c := range s.calls {
			c()
		}
		return
	}
	if c := s.calls[key]; c != nil {
		c()
	}
}

// cancelCall 处理 notifications/cancelled：按 params.requestId 取消对应在跑调用。
func (s *Server) cancelCall(raw json.RawMessage) {
	var p struct {
		RequestID json.RawMessage `json:"requestId"`
	}
	if len(raw) > 0 && json.Unmarshal(raw, &p) == nil && len(p.RequestID) > 0 {
		s.cancelByKey(canonicalID(p.RequestID))
	}
}

func canonicalID(raw json.RawMessage) string {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err == nil {
		if b, err := json.Marshal(v); err == nil {
			return string(b)
		}
	}
	return string(bytes.TrimSpace(raw))
}

func idOrNull(id json.RawMessage) json.RawMessage {
	if len(id) == 0 {
		return json.RawMessage("null")
	}
	return id
}
func (s *Server) writeResult(id json.RawMessage, result any) {
	s.write(map[string]any{"jsonrpc": jsonrpcVersion, "id": idOrNull(id), "result": result})
}
func (s *Server) writeError(id json.RawMessage, code int, msg string) {
	s.write(map[string]any{"jsonrpc": jsonrpcVersion, "id": idOrNull(id), "error": map[string]any{"code": code, "message": msg}})
}

func (s *Server) write(v any) {
	b, err := json.Marshal(v)
	if err != nil {
		fmt.Fprintf(os.Stderr, "pk-mcp: marshal response: %v\n", err)
		return
	}
	s.writes <- append(b, '\n')
}
