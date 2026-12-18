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
	"strings"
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
)

// serve 逐行读 JSON-RPC 消息（MCP stdio 是换行分隔 JSON），坏消息只回错误不崩。
func (s *Server) serve(in io.Reader) int {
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
	case "notifications/initialized", "notifications/cancelled":
	case "ping":
		if hasID {
			s.writeResult(req.ID, map[string]any{})
		}
	case "tools/list":
		if hasID {
			s.writeResult(req.ID, map[string]any{"tools": s.toolList()})
		}
	case "tools/call":
		res, rerr := s.toolsCall(req.Params)
		if !hasID {
			return
		}
		if rerr != nil {
			s.writeError(req.ID, rerr.code, rerr.msg)
			return
		}
		s.writeResult(req.ID, res)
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
	if proto == "" {
		proto = supportedProtocols[0]
	} else if !slices.Contains(supportedProtocols, proto) {
		// 版本协商宽容：不认的版本回错误，但 server 继续服务后续请求。
		return nil, &rpcErr{codeInvalidParams, fmt.Sprintf("unsupported protocolVersion %q (supported: %s)",
			proto, strings.Join(supportedProtocols, ", "))}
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
func (s *Server) write(v any) {
	if s.out == nil {
		return
	}
	b, err := json.Marshal(v)
	if err != nil {
		fmt.Fprintf(os.Stderr, "pk-mcp: marshal response: %v\n", err)
		return
	}
	b = append(b, '\n')
	if _, err := s.out.Write(b); err != nil {
		fmt.Fprintf(os.Stderr, "pk-mcp: write stdout: %v\n", err)
	}
}
