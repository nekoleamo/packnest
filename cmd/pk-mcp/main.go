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
type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

// JSON-RPC 错误码（标准值，不自造）。
const (
	codeParse          = -32700
	codeInvalidRequest = -32600
	codeMethodNotFound = -32601
	codeInvalidParams  = -32602
	codeInternal       = -32603
	// codeRequestCancelled 是 JSON-RPC/LSP 约定的 "Request cancelled"：客户端发
	// notifications/cancelled 后，在跑的调用以它收尾（不挂死、不假装成功）。
	codeRequestCancelled = -32800
)

// serve 逐行读 JSON-RPC 消息（MCP stdio 是换行分隔 JSON），坏消息只回错误不崩。
// 读循环只做解析与分派：tools/call 派 goroutine 执行，长 install 期间 ping/tools/list 照常秒回；
// 所有 stdout 写经 s.writes 单通道交给唯一 writer goroutine，避免并发交错写。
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
	s.wg.Wait() // 等所有在跑的 tools/call 收尾，保证响应不丢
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
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &p); err != nil {
			return nil, &rpcErr{codeInvalidParams, "initialize params must be an object"}
		}
	}
	proto := p.ProtocolVersion
	if proto == "" || !slices.Contains(supportedProtocols, proto) {
		// MCP 生命周期规范：服务端不支持客户端请求的版本时 MUST 回自己支持的最新版本
		// （由客户端决定是否继续），不是回错误 —— 否则严格客户端直接断开。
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

// dispatchToolsCall 把 tools/call 派到 goroutine：读循环继续收 ping/tools/list/cancelled。
// 进行中的调用按 request id 登记 cancel，收到 notifications/cancelled 即杀其 pk 子进程。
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
		res, rerr := s.toolsCall(cctx, params)
		if !hasID {
			return
		}
		if cctx.Err() != nil {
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

// cancelCall 处理 notifications/cancelled：按 params.requestId 取消对应在跑调用。
func (s *Server) cancelCall(raw json.RawMessage) {
	var p struct {
		RequestID json.RawMessage `json:"requestId"`
	}
	if len(raw) == 0 || json.Unmarshal(raw, &p) != nil || len(p.RequestID) == 0 {
		return
	}
	s.mu.Lock()
	cancel := s.calls[canonicalID(p.RequestID)]
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// canonicalID 把 JSON-RPC id 归一成 map key（`2` 与 `2` 一致、`"a"` 与 `"a"` 一致）。
func canonicalID(raw json.RawMessage) string {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return string(bytes.TrimSpace(raw))
	}
	b, err := json.Marshal(v)
	if err != nil {
		return string(bytes.TrimSpace(raw))
	}
	return string(b)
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
	s.write(map[string]any{"jsonrpc": jsonrpcVersion, "id": idOrNull(id), "error": rpcError{Code: code, Message: msg}})
}

// write 把一条消息交给唯一 writer goroutine（并发调用安全：只有 channel 发送）。
func (s *Server) write(v any) {
	b, err := json.Marshal(v)
	if err != nil {
		fmt.Fprintf(os.Stderr, "pk-mcp: marshal response: %v\n", err)
		return
	}
	s.writes <- append(b, '\n')
}
