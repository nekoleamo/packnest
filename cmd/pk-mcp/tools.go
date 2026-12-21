package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"maps"
	"slices"
	"strings"
)

// toolSpec 描述一个 pk_* tool：名字、命令直映射、JSON Schema、参数 → CLI argv 的映射规则。
// argv 顺序：<cmd> <positional...> <bool/str/int flags...> <offline/yes> <--json 由调用方追加>。
type toolSpec struct {
	name, description, cmd string
	schema                 map[string]any
	positional             []string // 位置参数字段名（按顺序；string 或 []string）
	boolFlags, strFlags    []string // key, flag 成对
	intFlags               []string // key, flag 成对
	validate               func(map[string]any) error
}

// toolList 返回 tools/list 的 10 条（顺序与 CLI 命令面一致）。
func (s *Server) toolList() []map[string]any {
	out := make([]map[string]any, 0, len(tools))
	for _, t := range tools {
		out = append(out, map[string]any{"name": t.name, "description": t.description, "inputSchema": t.schema})
	}
	return out
}

func findTool(name string) *toolSpec {
	for i := range tools {
		if tools[i].name == name {
			return &tools[i]
		}
	}
	return nil
}

func ps(desc string) map[string]any { return map[string]any{"type": "string", "description": desc} }
func pb(desc string) map[string]any { return map[string]any{"type": "boolean", "description": desc} }
func pi(desc string) map[string]any { return map[string]any{"type": "integer", "description": desc} }
func pa(desc string) map[string]any {
	return map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": desc}
}

func objSchema(props map[string]any, required ...string) map[string]any {
	all := map[string]any{
		"offline": pb("forbid all network access (pk --offline)"),
		"yes":     pb("non-interactive confirmation (pk --yes)"),
	}
	maps.Copy(all, props)
	s := map[string]any{"type": "object", "properties": all, "additionalProperties": false}
	if len(required) > 0 {
		s["required"] = required
	}
	return s
}

func decodeArgs(raw json.RawMessage) (map[string]any, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || string(trimmed) == "null" {
		return map[string]any{}, nil
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.UseNumber()
	var m map[string]any
	if err := dec.Decode(&m); err != nil {
		return nil, fmt.Errorf("arguments must be a JSON object: %v", err)
	} else if m == nil {
		m = map[string]any{}
	}
	return m, nil
}

func optStr(m map[string]any, key string) (string, error) {
	v, ok := m[key]
	if !ok || v == nil {
		return "", nil
	}
	if s, ok := v.(string); ok {
		return s, nil
	}
	return "", fmt.Errorf("%s must be a string", key)
}

func optBool(m map[string]any, key string) (bool, error) {
	v, ok := m[key]
	if !ok || v == nil {
		return false, nil
	}
	if b, ok := v.(bool); ok {
		return b, nil
	}
	return false, fmt.Errorf("%s must be a boolean", key)
}

func optInt(m map[string]any, key string) (int, bool, error) {
	v, ok := m[key]
	if !ok || v == nil {
		return 0, false, nil
	}
	n, ok := v.(json.Number)
	if !ok {
		return 0, false, fmt.Errorf("%s must be an integer", key)
	}
	i, err := n.Int64()
	if err != nil {
		return 0, false, fmt.Errorf("%s must be an integer", key)
	}
	return int(i), true, nil
}

// positionalValues 按 schema 声明的 wantType（string/array）收位置参数：单值字段拒收数组、
// array 字段拒收裸字符串（否则能绕过 inputSchema 的类型声明，如 spec 传 ["node@20"]）。
func positionalValues(m map[string]any, key, wantType string) ([]string, error) {
	v, ok := m[key]
	if !ok || v == nil {
		return nil, nil
	}
	var out []string
	switch x := v.(type) {
	case string:
		if wantType == "array" {
			return nil, fmt.Errorf("%s must be an array of strings", key)
		}
		out = []string{x}
	case []any:
		if wantType == "string" {
			return nil, fmt.Errorf("%s must be a string (not an array)", key)
		}
		for _, e := range x {
			s, ok := e.(string)
			if !ok {
				return nil, fmt.Errorf("%s must be a string or array of strings", key)
			}
			out = append(out, s)
		}
	default:
		return nil, fmt.Errorf("%s must be a string or array of strings", key)
	}
	if len(out) == 0 {
		return nil, nil
	}
	for _, s := range out {
		// 空串位置参数按非法参数拒（CLI `pk install ""` 也是报错），不折叠成“未传”走全量安装。
		if s == "" {
			return nil, fmt.Errorf("%s must not contain an empty string", key)
		}
		// 位置参数以 '-' 开头会被 pk CLI 当成开关（如 spec="--all"），一律按非法参数拒。
		if strings.HasPrefix(s, "-") {
			return nil, fmt.Errorf("%s must not start with '-' (got %q)", key, s)
		}
	}
	return out, nil
}

// buildTool 按 toolSpec 把校验过的参数翻成 CLI argv（--json 由 callTool 统一追加）。
func buildTool(t *toolSpec, m map[string]any) ([]string, error) {
	props, _ := t.schema["properties"].(map[string]any)
	for k := range m {
		if _, ok := props[k]; !ok {
			return nil, fmt.Errorf("unknown argument %q", k)
		}
	}
	if req, ok := t.schema["required"].([]string); ok {
		for _, k := range req {
			v, present := m[k]
			if !present || v == nil {
				return nil, fmt.Errorf("%s is required", k)
			} else if s, ok := v.(string); ok && strings.TrimSpace(s) == "" {
				return nil, fmt.Errorf("%s is required", k)
			}
		}
	}
	// enum 校验（pk_mirror 的 action / pk_env 的 shell、completion 之类）。
	// 空串当“未传”放行（CLI 也如此）；大小写不敏感（与 internal/env.ParseShell 一致）。
	for k, v := range m {
		prop, _ := props[k].(map[string]any)
		vals, _ := prop["enum"].([]string)
		s, ok := v.(string)
		if !ok || len(vals) == 0 || s == "" {
			continue
		}
		if !slices.ContainsFunc(vals, func(e string) bool { return strings.EqualFold(e, s) }) {
			return nil, fmt.Errorf("%s must be one of %s", k, strings.Join(vals, ", "))
		}
	}
	if t.validate != nil {
		if err := t.validate(m); err != nil {
			return nil, err
		}
	}
	args := []string{t.cmd}
	for _, k := range t.positional {
		wantType := ""
		if prop, ok := props[k].(map[string]any); ok {
			wantType, _ = prop["type"].(string)
		}
		vals, err := positionalValues(m, k, wantType)
		if err != nil {
			return nil, err
		}
		args = append(args, vals...)
	}
	var err error
	for i := 0; i+1 < len(t.boolFlags); i += 2 {
		if b, err := optBool(m, t.boolFlags[i]); err != nil {
			return nil, err
		} else if b {
			args = append(args, t.boolFlags[i+1])
		}
	}
	for i := 0; i+1 < len(t.strFlags); i += 2 {
		if s, err := optStr(m, t.strFlags[i]); err != nil {
			return nil, err
		} else if s != "" {
			args = append(args, t.strFlags[i+1], s)
		}
	}
	for i := 0; i+1 < len(t.intFlags); i += 2 {
		if n, present, err := optInt(m, t.intFlags[i]); err != nil {
			return nil, err
		} else if present {
			args = append(args, t.intFlags[i+1], fmt.Sprintf("%d", n))
		}
	}
	if args, err = optCommonFlags(args, m); err != nil {
		return nil, err
	}
	return args, nil
}

func optCommonFlags(args []string, m map[string]any) ([]string, error) {
	for _, f := range []struct{ key, flag string }{{"offline", "--offline"}, {"yes", "--yes"}} {
		if b, err := optBool(m, f.key); err != nil {
			return nil, err
		} else if b {
			args = append(args, f.flag)
		}
	}
	return args, nil
}

// 10 个 tool 直映射（tool 名 = pk_<命令>）。
var tools = []toolSpec{
	{
		name: "pk_install", cmd: "install", positional: []string{"tools"},
		description: "Install runtimes (node/npm/pnpm/bun/go/python) or honor pk.toml/package.json engines; streams NDJSON events as progress.",
		schema: objSchema(map[string]any{
			"tools": pa(`tool specs, e.g. ["node@22", "pnpm"]`), "dry_run": pb("resolve and print plan only (--dry-run)"),
			"frozen": pb("strictly follow pk.lock (--frozen)"), "insecure": pb("allow unverified install (--insecure)"),
			"force": pb("reinstall existing version (--force)"), "force_rehash": pb("re-verify checksums ignoring TOFU (--force-rehash)"),
			"quiet": pb("errors only, no progress (--quiet)"), "jobs": pi("parallel download segments; 0 auto, 1 single stream (--jobs)"),
			"atomic": pb("all-or-nothing batch (--atomic)"), "corepack": pb("enable corepack after node (--corepack)"),
			"no_corepack": pb("disable corepack (--no-corepack)"),
		}),
		boolFlags: []string{"dry_run", "--dry-run", "frozen", "--frozen", "insecure", "--insecure", "force", "--force",
			"force_rehash", "--force-rehash", "quiet", "--quiet", "atomic", "--atomic",
			"corepack", "--corepack", "no_corepack", "--no-corepack"},
		intFlags: []string{"jobs", "--jobs"},
	},
	{
		name: "pk_uninstall", cmd: "uninstall", positional: []string{"spec"},
		description: "Ledger-driven uninstall of one tool/version (or all=true for everything pk installed).",
		schema: objSchema(map[string]any{
			"spec": ps("tool or tool@version (omit when all=true)"), "force": pb("delete even if referenced (--force)"),
			"all": pb("remove every runtime + shim + PATH/rc block (--all)"), "purge": pb("with all: also delete PK_ROOT (--purge)"),
			"keep_cache": pb("with all+purge: keep cache/ (--keep-cache)"), "self": pb("with all: remove pk binary too (--self)"),
		}),
		boolFlags: []string{"force", "--force", "all", "--all", "purge", "--purge", "keep_cache", "--keep-cache", "self", "--self"},
		validate: func(m map[string]any) error {
			// 类型错误必须当场报：忽略 opt* 的错误会让数组等错类型被当成“没传”而绕过约束。
			all, e1 := optBool(m, "all")
			spec, e2 := optStr(m, "spec")
			if e1 != nil {
				return e1
			} else if e2 != nil {
				return e2
			}
			if all && spec != "" {
				return fmt.Errorf("all=true takes no spec")
			}
			if !all && spec == "" {
				return fmt.Errorf("spec is required unless all=true")
			}
			return nil
		},
	},
	{
		name: "pk_use", cmd: "use", positional: []string{"spec"},
		description: "Switch global default to an installed version, pin into project pk.toml (--project), or refresh pk.lock (--lock).",
		schema: objSchema(map[string]any{
			"spec": ps("tool@version (omit when lock=true)"), "project": pb("pin into current project pk.toml + pk.lock (--project)"),
			"lock": pb("regenerate pk.lock from current pk.toml only (--lock)"),
		}),
		boolFlags: []string{"project", "--project", "lock", "--lock"},
		validate: func(m map[string]any) error {
			lock, e1 := optBool(m, "lock")
			spec, e2 := optStr(m, "spec")
			if e1 != nil {
				return e1
			} else if e2 != nil {
				return e2
			}
			if !lock && spec == "" {
				return fmt.Errorf("spec is required unless lock=true")
			}
			return nil
		},
	},
	{
		name: "pk_list", cmd: "list", positional: []string{"tool"},
		description: "List installed tools/versions (with outdated hints), available versions, or versions for one tool.",
		schema: objSchema(map[string]any{
			"tool": ps("optional tool name to inspect versions"), "available": pb("list latest available version per tool (--available)"),
			"refresh": pb("ignore index cache and refetch (--refresh)"), "all": pb("with tool: list every version (--all)"),
			"limit": pi("with tool: latest N versions, 0 = all (--limit)"), "major": ps("with tool: only one major line, e.g. 22 (--major)"),
		}),
		boolFlags: []string{"available", "--available", "refresh", "--refresh", "all", "--all"},
		strFlags:  []string{"major", "--major"}, intFlags: []string{"limit", "--limit"},
	},
	{
		name: "pk_which", cmd: "which", positional: []string{"command"},
		description: "Resolve a command name (shim) to the real binary path.",
		schema:      objSchema(map[string]any{"command": ps("command name to resolve, e.g. node or npm")}, "command"),
	},
	{
		name: "pk_mirror", cmd: "mirror", positional: []string{"action", "profile"},
		description: "Mirror profiles: action=list|probe|use|write (use needs profile; probe optional tool; write optional file).",
		schema: objSchema(map[string]any{
			"action": map[string]any{"type": "string", "enum": []string{"list", "probe", "use", "write"}, "description": "mirror subcommand"}, "profile": ps("mirror profile for action=use"),
			"tool": ps("with action=probe: probe only one tool (--tool)"), "file": ps("with action=write: target npmrc (--file)"),
		}, "action"),
		strFlags: []string{"tool", "--tool", "file", "--file"},
		validate: func(m map[string]any) error {
			// 类型错误必须检查：profile 传 ["cn"] 时忽略 optStr 错误会把数组当空串放行。
			action, e1 := optStr(m, "action")
			profile, e2 := optStr(m, "profile")
			if e1 != nil {
				return e1
			} else if e2 != nil {
				return e2
			}
			if strings.EqualFold(action, "use") && strings.TrimSpace(profile) == "" {
				return fmt.Errorf("profile is required for action=use")
			}
			// profile 是 mirror 的第二个位置参数：其它 action 带了会被 CLI 当多余参数静默吞掉，
			// 用户以为改了档实际没改 —— 这里直接报错。
			if !strings.EqualFold(action, "use") && strings.TrimSpace(profile) != "" {
				return fmt.Errorf("profile only applies to action=use (action=%s)", action)
			}
			return nil
		},
	},
	{
		name: "pk_doctor", cmd: "doctor",
		description: "Environment check (PATH/shim/ledger/mirror/globals/other managers); fix=true auto-fixes what it can.",
		schema: objSchema(map[string]any{
			"globals": pb("check global packages (--globals)"), "foreign": pb("detect other version managers (--foreign)"),
			"probe": pb("probe mirror reachability / dlopen native modules (--probe)"), "fix": pb("auto-fix fixable issues (--fix)"),
		}),
		boolFlags: []string{"globals", "--globals", "foreign", "--foreign", "probe", "--probe", "fix", "--fix"},
	},
	{
		name: "pk_env", cmd: "env",
		description: "Print shell env snippet, or write/remove the managed rc block; project=true prints direnv env.",
		schema: objSchema(map[string]any{
			"shell":      map[string]any{"type": "string", "enum": []string{"bash", "zsh", "sh", "posix", "powershell", "pwsh", "ps"}, "description": "shell dialect (--shell; aliases pwsh/ps/posix, case-insensitive, empty = default)"},
			"write":      pb("write managed block into shell rc (--write)"),
			"unset":      pb("remove managed block from rc (--unset)"),
			"completion": map[string]any{"type": "string", "enum": []string{"bash", "zsh", "powershell"}, "description": "print completion script (--completion; supported: bash/zsh/powershell)"},
			"rc":         ps("which rc file to edit (--rc)"), "project": pb("print project-level env from pk.toml/pk.lock (--project)"),
		}),
		boolFlags: []string{"write", "--write", "unset", "--unset", "project", "--project"},
		strFlags:  []string{"shell", "--shell", "completion", "--completion", "rc", "--rc"},
	},
	{
		name: "pk_gc", cmd: "gc",
		description: "Reclaim zero-reference versions and over-quota cache; dry_run=true only reports.",
		schema: objSchema(map[string]any{
			"dry_run": pb("report only, delete nothing (--dry-run)"), "cache_max": ps("override artifact cache quota, e.g. 20G (--cache-max)"),
			"keep": pi("keep the latest N versions per tool (--keep)"),
		}),
		boolFlags: []string{"dry_run", "--dry-run"}, strFlags: []string{"cache_max", "--cache-max"}, intFlags: []string{"keep", "--keep"},
	},
	{
		name: "pk_upgrade", cmd: "upgrade", positional: []string{"tools"},
		description: "Upgrade installed tools to latest index version (old versions kept, npm follows node); self=true handles pk itself.",
		schema: objSchema(map[string]any{
			"tools": pa("optional tool names to upgrade"), "dry_run": pb("only report from -> to (--dry-run)"),
			"self": pb("check/upgrade pk itself (--self)"), "check": pb("with self: only check for a newer release (--check)"),
			"force": pb("with self: ignore install channel (--force)"),
		}),
		boolFlags: []string{"dry_run", "--dry-run", "self", "--self", "check", "--check", "force", "--force"},
	},
}
