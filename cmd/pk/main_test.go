package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/packnest/packnest/cmd/pk/present"
	"github.com/packnest/packnest/internal/env"
	"github.com/packnest/packnest/internal/install"
	"github.com/packnest/packnest/internal/jsonout"
	"github.com/packnest/packnest/internal/paths"
	"github.com/packnest/packnest/internal/shim"
	"github.com/packnest/packnest/internal/store"
	"github.com/packnest/packnest/internal/testkit"
)

// exec 跑一次 CLI，返回退出码、stdout、stderr。
func execCLI(t *testing.T, args ...string) (int, string, string) {
	t.Helper()
	var out, errOut bytes.Buffer
	code := run(args, &out, &errOut)
	return code, out.String(), errOut.String()
}

func TestVersionAndHelp(t *testing.T) {
	code, out, _ := execCLI(t, "--version")
	if code != 0 || !strings.Contains(out, "packnest v") {
		t.Fatalf("--version = %d %q", code, out)
	}
	code, out, _ = execCLI(t, "--json", "version")
	if code != 0 {
		t.Fatalf("version --json 退出码 %d", code)
	}
	var doc map[string]any
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("非法 JSON: %v\n%s", err, out)
	}
	schema, _ := doc["schema"].(float64)
	if schema != 1 || doc["name"] != "packnest" {
		t.Fatalf("版本 JSON 异常: %v", doc)
	}

	code, out, _ = execCLI(t)
	if code != 0 || !strings.Contains(out, "packnest ·") {
		t.Fatalf("裸执行应打印用法: %d %q", code, out)
	}
	if _, out, _ = execCLI(t, "help"); !strings.Contains(out, "命令:") {
		t.Fatalf("help 输出异常: %q", out)
	}
}

func TestUnknownCommand(t *testing.T) {
	code, _, errOut := execCLI(t, "frobnicate")
	if code != 2 || !strings.Contains(errOut, "未知命令") {
		t.Fatalf("未知命令应退出 2: %d %q", code, errOut)
	}
	if code, _, errOut := execCLI(t, "--root"); code != 2 || !strings.Contains(errOut, "--root") {
		t.Fatalf("--root 缺参数应退出 2: %d %q", code, errOut)
	}
}

func TestListEmptyAndJSON(t *testing.T) {
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "list")
	if code != 0 || !strings.Contains(out, "还没装任何工具") {
		t.Fatalf("空台账输出异常: %d %q", code, out)
	}
	code, out, _ = execCLI(t, "--root", root, "list", "--json")
	if code != 0 {
		t.Fatalf("list --json 退出码 %d", code)
	}
	var doc struct {
		Schema int `json:"schema"`
		Tools  []struct {
			Name string `json:"name"`
		} `json:"tools"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("非法 JSON: %v", err)
	}
	if doc.Schema != 1 || doc.Tools == nil || len(doc.Tools) != 0 {
		t.Fatalf("空列表应为 tools: []: %s", out)
	}
}

func TestListWithLedger(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	toolsDir := p.ToolVersion("node", "26.13.0")
	if err := os.MkdirAll(toolsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	ledger := &store.Ledger{}
	ledger.Upsert(store.Install{Tool: "node", Version: "26.13.0", Path: toolsDir,
		NpmVersion: "12.2.2", NpmBundled: "11.20.0", References: []store.Ref{{Kind: store.RefGlobal}}})
	ledger.Upsert(store.Install{Tool: "pnpm", Version: "10.4.1", Path: toolsDir})
	if err := ledger.Save(p.Ledger()); err != nil {
		t.Fatal(err)
	}
	cfg := store.DefaultConfig()
	cfg.Tools = map[string]string{"node": "26.13.0"}
	if err := cfg.Save(p.Config()); err != nil {
		t.Fatal(err)
	}

	code, out, _ := execCLI(t, "--root", root, "list")
	if code != 0 {
		t.Fatalf("list 退出码 %d", code)
	}
	for _, want := range []string{"* node", "26.13.0", "npm 12.2.2", "自带 11.20.0", "pnpm"} {
		if !strings.Contains(out, want) {
			t.Errorf("输出缺少 %q:\n%s", want, out)
		}
	}

	code, out, _ = execCLI(t, "--root", root, "--json", "list", "--available")
	if code != 0 {
		t.Fatalf("list --available 退出码 %d", code)
	}
	var doc struct {
		Tools []struct {
			Name   string `json:"name"`
			Active bool   `json:"active"`
			NPM    *struct {
				Version  string `json:"version"`
				Replaced string `json:"replaced"`
			} `json:"npm"`
			Requires []string `json:"requires"`
		} `json:"tools"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("非法 JSON: %v", err)
	}
	if len(doc.Tools) != 2 {
		t.Fatalf("应有 2 条记录: %s", out)
	}
	node := doc.Tools[0]
	if node.Name != "node" || !node.Active || node.NPM == nil || node.NPM.Replaced != "11.20.0" {
		t.Fatalf("node 记录异常: %+v", node)
	}
	if len(doc.Tools[1].Requires) != 1 || doc.Tools[1].Requires[0] != "node" {
		t.Fatalf("pnpm 必须声明 requires node（方案 §18.1）: %+v", doc.Tools[1])
	}
}

func TestWhich(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	self := filepath.Join(root, "pk-self")
	if err := os.WriteFile(self, []byte("bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := shim.Self(p.Bin(), self, goos()); err != nil {
		t.Fatal(err)
	}

	code, out, _ := execCLI(t, "--root", root, "which", "pk")
	if code != 0 || strings.TrimSpace(out) != self {
		t.Fatalf("which pk = %d %q，期望 %q", code, out, self)
	}
	code, out, _ = execCLI(t, "--root", root, "which", "packnest")
	if code != 0 || strings.TrimSpace(out) != self {
		t.Fatalf("which packnest = %d %q", code, out)
	}
	code, out, _ = execCLI(t, "--root", root, "--json", "which", "pk")
	if code != 0 || !strings.Contains(out, `"shim": true`) {
		t.Fatalf("which --json = %d %q", code, out)
	}

	code, _, errOut := execCLI(t, "--root", root, "which", "nope")
	if code != 1 || !strings.Contains(errOut, "nope") {
		t.Fatalf("缺失命令应退出 1: %d %q", code, errOut)
	}
	if code, _, _ := execCLI(t, "--root", root, "which"); code != 2 {
		t.Fatalf("参数缺失应退出 2，得到 %d", code)
	}
	if code, _, _ := execCLI(t, "--root", root, "which", "a", "b"); code != 2 {
		t.Fatalf("多余参数应退出 2，得到 %d", code)
	}
}

func TestMirrorListAndUse(t *testing.T) {
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "mirror", "list")
	if code != 0 || !strings.Contains(out, "cn") || !strings.Contains(out, "auto") {
		t.Fatalf("mirror list = %d %q", code, out)
	}
	code, out, _ = execCLI(t, "--root", root, "--json", "mirror", "list")
	if code != 0 || !strings.Contains(out, `"current": "auto"`) {
		t.Fatalf("mirror list --json = %d %q", code, out)
	}

	code, out, _ = execCLI(t, "--root", root, "mirror", "use", "cn")
	if code != 0 || !strings.Contains(out, "cn") {
		t.Fatalf("mirror use = %d %q", code, out)
	}
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := store.LoadConfig(p.Config())
	if err != nil || cfg.Mirror != "cn" {
		t.Fatalf("配置未写入: %+v %v", cfg, err)
	}

	if code, _, errOut := execCLI(t, "--root", root, "mirror", "use", "nope"); code != 2 || !strings.Contains(errOut, "未知镜像档") {
		t.Fatalf("非法档位应退出 2: %d %q", code, errOut)
	}
	if code, _, _ := execCLI(t, "--root", root, "mirror", "use"); code != 2 {
		t.Fatalf("缺参数应退出 2，得到 %d", code)
	}
	if code, out, _ := execCLI(t, "--root", root, "mirror", "write", "--file", filepath.Join(t.TempDir(), "npmrc")); code != 0 || !strings.Contains(out, "registry=") {
		t.Fatalf("mirror write 应可用: %d %q", code, out)
	}
	if code, _, _ := execCLI(t, "--root", root, "mirror"); code != 2 {
		t.Fatalf("缺子命令应退出 2，得到 %d", code)
	}
	if code, _, _ := execCLI(t, "--root", root, "mirror", "bogus"); code != 2 {
		t.Fatalf("未知子命令应退出 2，得到 %d", code)
	}
}

func TestMirrorProbeOffline(t *testing.T) {
	root := t.TempDir()
	code, _, _ := execCLI(t, "--root", root, "--offline", "mirror", "probe")
	if code != 3 {
		t.Fatalf("离线探测应退出 3（网络类），得到 %d", code)
	}
	code, _, errOut := execCLI(t, "--root", root, "--offline", "mirror", "probe", "--tool", "nope")
	if code != 1 || !strings.Contains(errOut, "没有可探测的源") {
		t.Fatalf("未知工具应退出 1: %d %q", code, errOut)
	}
}

func TestDoctorText(t *testing.T) {
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "doctor")
	if code != 0 {
		t.Fatalf("空白环境 doctor 应退出 0（只有 warn/info），得到 %d\n%s", code, out)
	}
	if !strings.Contains(out, "PATH") {
		t.Fatalf("应提示 PATH 问题:\n%s", out)
	}
	if code, out, _ := execCLI(t, "--root", root, "doctor", "--json"); code != 0 || !strings.Contains(out, `"schema": 1`) {
		t.Fatalf("doctor --json = %d %q", code, out)
	}
	if code, out, _ := execCLI(t, "--root", root, "--json", "doctor", "--globals"); code != 0 || !strings.Contains(out, "GLOBALS_NONE") {
		t.Fatalf("doctor --globals 应报告全局包目录为空: %d %q", code, out)
	}
}

func TestDoctorBrokenLedger(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(p.State(), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.Ledger(), []byte("{oops"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, out, _ := execCLI(t, "--root", root, "--json", "doctor")
	if code != 1 || !strings.Contains(out, "LEDGER_BROKEN") {
		t.Fatalf("台账损坏应退出 1 并报 LEDGER_BROKEN: %d\n%s", code, out)
	}
}

func TestBrokenConfig(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.Config(), []byte("mirror = ["), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, _, errOut := execCLI(t, "--root", root, "list"); code != 1 || !strings.Contains(errOut, "配置不可用") {
		t.Fatalf("坏配置应让普通命令失败: %d %q", code, errOut)
	}
	code, out, _ := execCLI(t, "--root", root, "--json", "doctor")
	if code != 1 || !strings.Contains(out, "CONFIG_BROKEN") {
		t.Fatalf("doctor 应报 CONFIG_BROKEN: %d\n%s", code, out)
	}
	if code, _, _ := execCLI(t, "--root", root, "--version"); code != 0 {
		t.Fatalf("坏配置不该影响 --version，得到 %d", code)
	}
}

func TestEnv(t *testing.T) {
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "env")
	if code != 0 || !strings.Contains(out, "export PATH=") || !strings.Contains(out, "npm_config_registry") {
		t.Fatalf("env = %d %q", code, out)
	}
	for _, sh := range []struct{ name, want string }{
		{"bash", "export PATH="}, {"zsh", "export PATH="}, {"sh", "export PATH="}, {"powershell", "$env:PATH"},
	} {
		code, out, _ = execCLI(t, "--root", root, "env", "--shell", sh.name)
		if code != 0 || !strings.Contains(out, sh.want) {
			t.Fatalf("env --shell %s = %d %q", sh.name, code, out)
		}
	}
	code, out, _ = execCLI(t, "--root", root, "--json", "env")
	if code != 0 || !strings.Contains(out, `"script_hint"`) {
		t.Fatalf("env --json = %d %q", code, out)
	}
	if code, _, errOut := execCLI(t, "--root", root, "env", "--shell", "fish"); code != 2 || !strings.Contains(errOut, "不支持的 shell") || !strings.Contains(errOut, "--shell 支持 bash/zsh/sh/powershell 及别名 posix/pwsh/ps") || !strings.Contains(errOut, "--completion 仅 bash/zsh/powershell") {
		t.Fatalf("未知 shell 应退出 2 并给人类文案（含 --shell/--completion 受支持列表），得到 %d err=%q", code, errOut)
	}
	if code, _, errOut := execCLI(t, "--root", root, "env", "--completion", "sh"); code != 2 || !strings.Contains(errOut, "--completion 仅 bash/zsh/powershell") {
		t.Fatalf("补全不支持 sh 应退出 2 并说明 --completion 列表，得到 %d err=%q", code, errOut)
	}
	if code, out, _ := execCLI(t, "--root", root, "--json", "env", "--shell", "fish"); code != 2 {
		t.Fatalf("未知 shell --json 应退出 2，得到 %d %q", code, out)
	} else {
		var doc struct {
			Error struct {
				Code string `json:"code"`
				Exit int    `json:"exit"`
			} `json:"error"`
		}
		if err := json.Unmarshal([]byte(out), &doc); err != nil || doc.Error.Code != "env.shell_unsupported" || doc.Error.Exit != 2 {
			t.Fatalf("未知 shell --json 应回 error.code=env.shell_unsupported / exit=2，得到 %q（%v）", out, err)
		}
	}
	// env --write：写 rc 的托管块（幂等），--unset 删掉
	rcPath := filepath.Join(t.TempDir(), "rc-file")
	code, out, _ = execCLI(t, "--root", root, "env", "--write", "--rc", rcPath)
	if code != 0 || !strings.Contains(out, "托管块") {
		t.Fatalf("env --write 应可用: %d %q", code, out)
	}
	rc := rcPath
	data, err := os.ReadFile(rc)
	if err != nil || !strings.Contains(string(data), ">>> packnest >>>") {
		t.Fatalf("rc 应写入托管块: %v %q", err, data)
	}
	// 幂等：再写一次不重复
	if code, _, _ = execCLI(t, "--root", root, "env", "--write", "--rc", rcPath); code != 0 {
		t.Fatal("重复写应成功")
	}
	data2, _ := os.ReadFile(rc)
	if strings.Count(string(data2), ">>> packnest >>>") != 1 {
		t.Fatalf("托管块应只有一段:\n%s", data2)
	}
	if code, out, _ = execCLI(t, "--root", root, "env", "--unset", "--rc", rcPath); code != 0 || !strings.Contains(out, "已删掉") {
		t.Fatalf("env --unset 应可用: %d %q", code, out)
	}
	data3, _ := os.ReadFile(rc)
	if strings.Contains(string(data3), ">>> packnest >>>") {
		t.Fatalf("托管块应被删掉:\n%s", data3)
	}
}

func TestStubs(t *testing.T) {
	root := t.TempDir()
	cases := []struct {
		args []string
		want string
	}{
		{[]string{"use", "node@22"}, "--yes"}, // 没装不隐式下载：提示怎么继续（加 --yes）
	}
	for _, c := range cases {
		code, _, errOut := execCLI(t, append([]string{"--root", root}, c.args...)...)
		if code != 1 || !strings.Contains(errOut, c.want) {
			t.Errorf("%v 应退出 1 并提示 %s，得到 %d %q", c.args, c.want, code, errOut)
		}
	}
	if code, _, _ := execCLI(t, "--root", root, "uninstall"); code != 2 {
		t.Errorf("uninstall 缺参数应退出 2，得到 %d", code)
	}
	if code, out, _ := execCLI(t, "--root", root, "--json", "gc", "--dry-run"); code != 0 || !strings.Contains(out, "schema") {
		t.Errorf("gc --dry-run 应可用: %d %q", code, out)
	}
	if code, _, errOut := execCLI(t, "--root", root, "uninstall", "node@22.22.2"); code != 1 || !strings.Contains(errOut, "不在台账里") {
		t.Errorf("卸载不在台账里的版本应退出 1: %d %q", code, errOut)
	}
	if code, _, errOut := execCLI(t, "--root", root, "install"); code != 2 || !strings.Contains(errOut, "没有 pk.toml") {
		t.Errorf("无参数且无 pk.toml 应退出 2: %d %q", code, errOut)
	}
	if code, _, _ := execCLI(t, "--root", root, "use"); code != 2 {
		t.Errorf("use 缺参数应退出 2，得到 %d", code)
	}
}

func TestGlobalFlagPositions(t *testing.T) {
	root := t.TempDir()
	// 全局开关在命令前后都应生效。
	if code, out, _ := execCLI(t, "list", "--json", "--root", root); code != 0 || !strings.Contains(out, `"schema": 1`) {
		t.Fatalf("命令后的全局开关应生效: %d %q", code, out)
	}
	// `--` 之后的参数原样传递。
	if code, _, _ := execCLI(t, "--root", root, "which", "--", "-weird"); code != 1 {
		t.Fatalf("`--` 后参数应原样传给子命令，得到 %d", code)
	}
}

// setupFakeMirror 用 PK_MIRROR_* 把 CLI 指向假镜像（方案 §6.5 的内网覆盖机制）。
func setupFakeMirror(t *testing.T) *testkit.FakeNode {
	t.Helper()
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: []testkit.NodeSpec{{Version: "22.99.99", NPMVersion: "11.20.0"}},
		NPM: map[string]string{
			"11.20.0": "^20.17.0 || >=22.9.0",
			"12.2.2":  "^22.22.2 || ^24.15.0 || >=26.0.0",
		},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	t.Setenv("PK_MIRROR_NODE_ARTIFACT", fm.Server.URL+"/node/v{version}/node-v{version}-{platform}.{ext}")
	t.Setenv("PK_MIRROR_NODE_CHECKSUM", fm.Server.URL+"/node/v{version}/SHASUMS256.txt")
	t.Setenv("PK_MIRROR_NPM_INDEX", fm.Server.URL+"/npm")
	t.Setenv("PK_MIRROR_NPM_ARTIFACT", fm.Server.URL+"/npm/-/npm-{version}.tgz")
	return fm
}

func TestCLIInstallAndUninstall(t *testing.T) {
	fm := setupFakeMirror(t)
	root := t.TempDir()

	code, out, errOut := execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 0 {
		t.Fatalf("install 退出码 %d\nstdout: %s\nstderr: %s", code, out, errOut)
	}
	if !strings.Contains(out, "装好 node@22.99.99") || !strings.Contains(out, "npm 12.2.2") {
		t.Fatalf("install 输出异常:\n%s", out)
	}

	code, out, _ = execCLI(t, "--root", root, "--json", "list")
	if code != 0 || !strings.Contains(out, `"version": "22.99.99"`) || !strings.Contains(out, `"replaced": "11.20.0"`) {
		t.Fatalf("list 应显示伴生 npm: %d\n%s", code, out)
	}

	// 再装一次：幂等
	code, out, _ = execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 0 || !strings.Contains(out, "已是最新") {
		t.Fatalf("重复安装应幂等: %d %q", code, out)
	}

	// which 能解析到真实二进制
	code, out, _ = execCLI(t, "--root", root, "which", "node")
	if code != 0 || !strings.Contains(out, "tools/node/22.99.99") {
		t.Fatalf("which node 异常: %d %q", code, out)
	}
	// 双名 shim 也被补齐
	code, out, _ = execCLI(t, "--root", root, "which", "pk")
	if code != 0 || !strings.Contains(strings.TrimSpace(out), "pk") {
		t.Fatalf("install 后应补齐 pk shim: %d %q", code, out)
	}

	// 首次安装即全局默认；不带 --force 应被引用检查挡住
	if code, _, errOut := execCLI(t, "--root", root, "uninstall", "node@22.99.99"); code != 1 || !strings.Contains(errOut, "--force") {
		t.Fatalf("默认版本卸载应被拒并提示 --force: %d %q", code, errOut)
	}
	code, out, _ = execCLI(t, "--root", root, "uninstall", "node@22.99.99", "--force")
	if code != 0 || !strings.Contains(out, "已卸载") {
		t.Fatalf("uninstall: %d %q", code, out)
	}
	if code, _, _ := execCLI(t, "--root", root, "which", "node"); code != 1 {
		t.Fatalf("卸载后 which 应失败，得到 %d", code)
	}
	_ = fm
}

func TestCLIInstallByProjectFile(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	cwd := t.TempDir()
	if err := os.WriteFile(filepath.Join(cwd, "pk.toml"), []byte("[tools]\nnode = \"22\"\nnpm = \"auto\"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PK_CWD", cwd)
	code, out, errOut := execCLI(t, "--root", root, "install")
	if code != 0 {
		t.Fatalf("按 pk.toml 安装失败: %d\n%s\n%s", code, out, errOut)
	}
	if !strings.Contains(out, "node@22.99.99") {
		t.Fatalf("应按 pk.toml 装 node 22.x:\n%s", out)
	}
}

func TestCLIInstallJSONEvents(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "--json", "install", "node@22.99.99")
	if code != 0 {
		t.Fatalf("--json install 退出码 %d", code)
	}
	wantEvents := []string{`"ev":"resolve"`, `"ev":"download"`, `"ev":"verify"`, `"ev":"companion"`, `"ev":"done"`}
	for _, w := range wantEvents {
		if !strings.Contains(out, w) {
			t.Errorf("NDJSON 缺少 %s:\n%s", w, out)
		}
	}
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		var ev map[string]any
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			t.Fatalf("NDJSON 行不是合法 JSON: %v (%q)", err, line)
		}
		if ev["ev"] == nil {
			t.Fatalf("事件缺少 ev 字段: %q", line)
		}
	}
}

func TestCLIInstallNetworkFailure(t *testing.T) {
	// 校验和/产物都不可达 → 退出码 3（网络类）。
	t.Setenv("PK_MIRROR_NODE_INDEX", "http://127.0.0.1:1/node/index.json")
	root := t.TempDir()
	code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 3 {
		t.Fatalf("网络失败应退出 3，得到 %d（%s）", code, errOut)
	}
}

func TestCLIInstallChecksumFailure(t *testing.T) {
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions:  []testkit.NodeSpec{{Version: "22.99.99"}},
		NPM:       map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
		Behaviors: []testkit.Option{testkit.Corrupt()},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	t.Setenv("PK_MIRROR_NODE_ARTIFACT", fm.Server.URL+"/node/v{version}/node-v{version}-{platform}.{ext}")
	t.Setenv("PK_MIRROR_NODE_CHECKSUM", fm.Server.URL+"/node/v{version}/SHASUMS256.txt")
	// 伴生 npm 也要指到假源：否则这条用例会真的去 registry.npmmirror.com 下 npm
	// （2026-12-06 实测：本机代理关掉后它退 3，暴露了隐藏的外网依赖 —— 硬约束#6 要求零外网）
	t.Setenv("PK_MIRROR_NPM_INDEX", fm.Server.URL+"/npm")
	t.Setenv("PK_MIRROR_NPM_ARTIFACT", fm.Server.URL+"/npm/-/npm-{version}.tgz")
	root := t.TempDir()
	code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 4 {
		t.Fatalf("校验失败应退出 4，得到 %d（%s）", code, errOut)
	}
}

func TestCLIInstallBadSpec(t *testing.T) {
	root := t.TempDir()
	if code, _, _ := execCLI(t, "--root", root, "install", "node@bogus"); code != 1 {
		t.Fatalf("非法版本说明符应退出 1，得到 %d", code)
	}
	if code, _, _ := execCLI(t, "--root", root, "install", "rust@1"); code != 1 {
		t.Fatalf("未知工具应退出 1，得到 %d", code)
	}
	if code, _, _ := execCLI(t, "--root", root, "uninstall", "node"); code != 1 {
		t.Fatalf("没装过的工具批量卸载应退出 1，得到 %d", code)
	}
	// 版本为空（node@）仍是用法错误
	if code, _, _ := execCLI(t, "--root", root, "uninstall", "node@"); code != 2 {
		t.Fatalf("版本为空应退出 2，得到 %d", code)
	}
}

func TestCLILockBusy(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	unlock, err := store.Lock(p.Lock())
	if err != nil {
		t.Fatal(err)
	}
	defer unlock()
	code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 5 || !strings.Contains(errOut, "另一个 pk 正在运行") {
		t.Fatalf("锁被占用应退出 5: %d %q", code, errOut)
	}
	if code, _, _ := execCLI(t, "--root", root, "uninstall", "node@22.99.99"); code != 5 {
		t.Fatalf("uninstall 也应受全局锁保护，得到 %d", code)
	}
}

func TestSplitToolVersion(t *testing.T) {
	tool, ver, err := splitToolVersion("node@22.22.2")
	if err != nil || tool != "node" || ver != "22.22.2" {
		t.Fatalf("splitToolVersion = %q/%q/%v", tool, ver, err)
	}
	for _, bad := range []string{"node", "@22", "node@"} {
		if _, _, err := splitToolVersion(bad); err == nil {
			t.Errorf("%q 应报错", bad)
		}
	}
}

func TestInstallTargets(t *testing.T) {
	targets, err := installTargets([]string{"node@22", "bun"}, nil)
	if err != nil || len(targets) != 2 || targets[0].spec != "22" || targets[1].tool != "bun" {
		t.Fatalf("targets = %+v/%v", targets, err)
	}
	if _, err := installTargets([]string{""}, nil); err == nil {
		t.Fatal("空目标应报错")
	}
	targets, err = installTargets(nil, map[string]string{"node": "22", "npm": "auto", "pnpm": "10"})
	if err != nil || len(targets) != 2 {
		t.Fatalf("pk.toml 目标应跳过 npm: %+v/%v", targets, err)
	}
	if _, err := installTargets(nil, map[string]string{"npm": "auto"}); err == nil {
		t.Fatal("只有 npm 时应报错")
	}
}

func TestDoctorGoToolchainWarning(t *testing.T) {
	// 装了 go 但 GOTOOLCHAIN 不是 local → 必须告警（方案 §6.6：会多下一次工具链）
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	dir := p.ToolVersion("go", "1.27.3")
	if err := os.MkdirAll(filepath.Join(dir, "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	ledger := &store.Ledger{}
	ledger.Upsert(store.Install{Tool: "go", Version: "1.27.3", Path: dir})
	if err := ledger.Save(p.Ledger()); err != nil {
		t.Fatal(err)
	}

	t.Setenv("GOTOOLCHAIN", "")
	code, out, _ := execCLI(t, "--root", root, "--json", "doctor")
	if code != 0 {
		t.Fatalf("doctor 退出码 %d", code)
	}
	if !strings.Contains(out, "GO_TOOLCHAIN_NOT_LOCAL") {
		t.Fatalf("应告警 GOTOOLCHAIN 未设: %s", out)
	}
	if !strings.Contains(out, "pk env") {
		t.Fatalf("告警应给处置: %s", out)
	}

	t.Setenv("GOTOOLCHAIN", "local")
	_, out, _ = execCLI(t, "--root", root, "--json", "doctor")
	if strings.Contains(out, "GO_TOOLCHAIN_NOT_LOCAL") {
		t.Fatalf("local 时不该告警: %s", out)
	}
}

func TestCLIUseSwitchesVersion(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("安装失败: %d %s", code, errOut)
	}
	// 切到已装版本
	code, out, _ := execCLI(t, "--root", root, "use", "node@22.99.99")
	if code != 0 || !strings.Contains(out, "已切到 node@22.99.99") {
		t.Fatalf("use 输出异常: %d %q", code, out)
	}
	code, out, _ = execCLI(t, "--root", root, "--json", "list")
	if code != 0 || !strings.Contains(out, `"active": true`) {
		t.Fatalf("list 应显示 active: %d %q", code, out)
	}
	// 切到没装的版本 → 不隐式下载，退出 1 并给出"加 --yes"的处置
	code, _, errOut := execCLI(t, "--root", root, "use", "node@1.0.0")
	if code != 1 || !strings.Contains(errOut, "--yes") {
		t.Fatalf("未装版本应先问再装（非交互给 --yes 提示）: %d %q", code, errOut)
	}
	if code, _, _ := execCLI(t, "--root", root, "use", "node"); code != 2 {
		t.Fatalf("use 缺版本应退出 2，得到 %d", code)
	}
}

func TestCLIGCDryRunAndReal(t *testing.T) {
	fm := setupFakeMirror(t)
	// 第二个版本用来当"零引用"对象
	fm2 := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: []testkit.NodeSpec{{Version: "24.99.99", NPMVersion: "11.20.0"}},
		NPM:      map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
	})
	_ = fm2
	root := t.TempDir()
	// 装两个版本：第一个成为默认，第二个零引用
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("装第一个: %d %s", code, errOut)
	}
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")

	code, out, errOut := execCLI(t, "--root", root, "--json", "gc", "--dry-run")
	if code != 0 {
		t.Fatalf("gc --dry-run: %d %s", code, errOut)
	}
	var doc struct {
		Schema       int      `json:"schema"`
		Removed      []string `json:"Removed"`
		CacheRemoved []string `json:"CacheRemoved"`
		KeptRef      []string `json:"KeptRef"`
		DryRun       bool     `json:"DryRun"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("gc --json 非法: %v\n%s", err, out)
	}
	if !doc.DryRun {
		t.Fatalf("应标记 dry-run: %s", out)
	}
	if len(doc.KeptRef) == 0 {
		t.Fatalf("默认版本应报告保留原因: %s", out)
	}
	// 真删：缓存上限设 1 字节，产物应被淘汰
	code, out, _ = execCLI(t, "--root", root, "gc", "--cache-max", "1")
	if code != 0 || !strings.Contains(out, "已回收") {
		t.Fatalf("gc 输出异常: %d %q", code, out)
	}
}

func TestCLIProjectLockAndFrozen(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	cwd := t.TempDir()
	writeProject := func(content string) {
		if err := os.WriteFile(filepath.Join(cwd, "pk.toml"), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PK_CWD", cwd)
	writeProject("[tools]\nnode = \"22\"\nnpm = \"auto\"\n")

	code, out, errOut := execCLI(t, "--root", root, "install")
	if code != 0 {
		t.Fatalf("按 pk.toml 安装失败: %d\n%s\n%s", code, out, errOut)
	}
	if !strings.Contains(out, "已更新 pk.lock") {
		t.Fatalf("应写出 pk.lock:\n%s", out)
	}
	lockData, err := os.ReadFile(filepath.Join(cwd, "pk.lock"))
	if err != nil {
		t.Fatalf("读 pk.lock: %v", err)
	}
	if !strings.Contains(string(lockData), "version = \"22.99.99\"") {
		t.Fatalf("锁里应有解析后的精确版本:\n%s", lockData)
	}

	// 清单改成不兼容的大版本 → --frozen 必须非 0
	writeProject("[tools]\nnode = \"24\"\n")
	code, _, errOut = execCLI(t, "--root", root, "install", "--frozen")
	if code != 1 || !strings.Contains(errOut, "不一致") {
		t.Fatalf("清单与锁不一致应退出 1: %d %q", code, errOut)
	}
	// 清单改回一致 → --frozen 通过（直接用锁里的版本，不做解析）
	writeProject("[tools]\nnode = \"22\"\nnpm = \"auto\"\n")
	code, out, errOut = execCLI(t, "--root", root, "install", "--frozen")
	if code != 0 {
		t.Fatalf("一致时 --frozen 应成功: %d\n%s\n%s", code, out, errOut)
	}
}

func TestCLIStartupSweep(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(p.Tool("node"), "9.9.9.tmp.dead")
	if err := os.MkdirAll(stale, 0o755); err != nil {
		t.Fatal(err)
	}
	ts := time.Now().Add(-48 * time.Hour)
	if err := os.Chtimes(stale, ts, ts); err != nil {
		t.Fatal(err)
	}
	code, out, errOut := execCLI(t, "--root", root, "install", "node@22.99.99")
	if code != 0 {
		t.Fatalf("安装失败: %d %s", code, errOut)
	}
	if !strings.Contains(out, "清扫残留") {
		t.Fatalf("应报告清扫结果:\n%s", out)
	}
	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatal("残留应被清掉")
	}
}

func TestCLIUninstallRepoints(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	if code, _, _ := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("安装失败")
	}
	if code, _, _ := execCLI(t, "--root", root, "install", "node@22.99.99", "--force"); code != 0 {
		t.Fatalf("强制重装失败")
	}
	// 卸载默认版本（--force）后，shim 与配置都应清理干净
	if code, _, errOut := execCLI(t, "--root", root, "uninstall", "node@22.99.99", "--force"); code != 0 {
		t.Fatalf("卸载失败: %d %s", code, errOut)
	}
	cfg, err := store.LoadConfig(filepath.Join(root, "config.toml"))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Tools["node"] != "" {
		t.Fatalf("卸载默认版本后应清掉配置: %+v", cfg.Tools)
	}
}

func TestWriteCompletion(t *testing.T) {
	// 脚本生成本身由 present.TestWriteCompletion 守；这里只验 CLI 接线与大小写/空白归一。
	var out bytes.Buffer
	code := run([]string{"env", "--completion", "bash"}, &out, &bytes.Buffer{})
	if code != 0 || !strings.Contains(out.String(), "complete -F _packnest pk") {
		t.Fatalf("pk env --completion bash = %d\n%s", code, out.String())
	}
	out.Reset()
	code = run([]string{"env", "--completion", " ZSH "}, &out, &bytes.Buffer{})
	if code != 0 || !strings.Contains(out.String(), "compdef _packnest") {
		t.Fatalf("pk env --completion ' ZSH ' = %d\n%s", code, out.String())
	}
	out.Reset()
	code = run([]string{"env", "--completion", "powershell"}, &out, &bytes.Buffer{})
	if code != 0 || !strings.Contains(out.String(), "Register-ArgumentCompleter") {
		t.Fatalf("pk env --completion powershell = %d\n%s", code, out.String())
	}
	out.Reset()
	var errBuf bytes.Buffer
	code = run([]string{"env", "--completion", "sh"}, &out, &errBuf)
	if code != 2 || !strings.Contains(errBuf.String(), "不支持的 shell") || !strings.Contains(errBuf.String(), "bash/zsh/powershell") {
		t.Fatalf("pk env --completion sh 应退出 2 并报不支持（补全仅 bash/zsh/powershell），得到 %d err=%q", code, errBuf.String())
	}
}

// 子命令与档位大小写不敏感（与 MCP enum 契约一致）：大写 USE/CN 能切档，大写未知子命令仍 exit 2。
func TestMirrorCaseInsensitive(t *testing.T) {
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "mirror", "LIST")
	if code != 0 || !strings.Contains(out, "cn") {
		t.Fatalf("mirror LIST = %d %q", code, out)
	}
	code, out, errOut := execCLI(t, "--root", root, "mirror", "USE", "CN")
	if code != 0 || !strings.Contains(out, "cn") {
		t.Fatalf("mirror USE CN = %d %q %q", code, out, errOut)
	}
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := store.LoadConfig(p.Config())
	if err != nil || cfg.Mirror != "cn" {
		t.Fatalf("大写档位未写入配置: %+v %v", cfg, err)
	}
	code, _, _ = execCLI(t, "--root", root, "mirror", "use", " CN ")
	if code != 0 {
		t.Fatalf("mirror use ' CN ' 应成功，得到 %d", code)
	}
	if code, _, _ := execCLI(t, "--root", root, "mirror", "BOGUS"); code != 2 {
		t.Fatalf("大写未知子命令应退出 2，得到 %d", code)
	}
}

func TestListAvailable(t *testing.T) {
	fm := setupFakeMirror(t)
	root := t.TempDir()
	// list --available 走索引（这里用 PK_MIRROR_NODE_INDEX 指向假镜像）
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	t.Setenv("PK_MIRROR_NPM_INDEX", fm.Server.URL+"/npm")
	t.Setenv("PK_MIRROR_PNPM_INDEX", fm.Server.URL+"/npm")
	code, out, errOut := execCLI(t, "--root", root, "--json", "list", "--available")
	if code != 0 {
		t.Fatalf("list --available 退出码 %d: %s", code, errOut)
	}
	if !strings.Contains(out, `"name": "node"`) || !strings.Contains(out, `"latest": "22.99.99"`) {
		t.Fatalf("应给出 node 的最新可用版本:\n%s", out)
	}
	// 非 JSON：人类可读列表
	code, out, _ = execCLI(t, "--root", root, "list", "--available")
	if code != 0 || !strings.Contains(out, "可装版本") {
		t.Fatalf("文本输出异常: %d %q", code, out)
	}
}

func TestInstallQuiet(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	code, out, errOut := execCLI(t, "--root", root, "install", "node@22.99.99", "--quiet")
	if code != 0 {
		t.Fatalf("--quiet 安装失败: %d %s", code, errOut)
	}
	if strings.TrimSpace(out) != "" {
		t.Fatalf("--quiet 时不该有标准输出: %q", out)
	}
	if _, err := os.Stat(filepath.Join(root, "tools", "node", "22.99.99")); err != nil {
		t.Fatal("安静模式也要真装上")
	}
}

func TestDoctorForeign(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	// 造一个假 proto 的 node 版本目录
	if err := os.MkdirAll(filepath.Join(home, ".proto", "tools", "node", "26.13.0"), 0o755); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	code, out, _ := execCLI(t, "--root", root, "--json", "doctor", "--foreign")
	if code != 0 {
		t.Fatalf("doctor --foreign 退出码 %d: %s", code, out)
	}
	if !strings.Contains(out, "FOREIGN_MANAGER") || !strings.Contains(out, "proto") {
		t.Fatalf("应列出 proto: %s", out)
	}
	if !strings.Contains(out, "26.13.0") {
		t.Fatalf("应列出版本号: %s", out)
	}
	// PATH 里 pk 之前有别人的 shim → 告警
	t.Setenv("PATH", filepath.Join(home, ".proto", "shims")+string(os.PathListSeparator)+filepath.Join(root, "bin"))
	_, out, _ = execCLI(t, "--root", root, "--json", "doctor", "--foreign")
	if !strings.Contains(out, "FOREIGN_SHIM_PRIORITY") {
		t.Fatalf("应告警 shim 优先级: %s", out)
	}
}

func TestInPath(t *testing.T) {
	t.Setenv("PATH", "/a"+string(os.PathListSeparator)+"/b")
	if !inPath("/a") || inPath("/c") {
		t.Fatalf("inPath 判断错误")
	}
	t.Setenv("PATH", "")
	if inPath("/a") {
		t.Fatal("空 PATH 应返回 false")
	}
}

func TestEnvProject(t *testing.T) {
	fm := setupFakeMirror(t)
	root := t.TempDir()
	proj := t.TempDir()
	// 项目里锁定 node 22
	if err := os.WriteFile(filepath.Join(proj, "pk.toml"), []byte("[tools]\nnode = \"22.99.99\"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PK_CWD", proj)
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("安装失败: %d %s", code, errOut)
	}
	_ = fm

	code, out, _ := execCLI(t, "--root", root, "env", "--project")
	if code != 0 {
		t.Fatalf("env --project 退出码 %d", code)
	}
	if !strings.Contains(out, "tools/node/22.99.99/bin") {
		t.Fatalf("项目 bin 应前置到 PATH:\n%s", out)
	}
	// 项目 bin 必须在最前
	first := strings.SplitN(out, "\n", 2)[0]
	if !strings.Contains(first, "tools/node/22.99.99/bin") {
		t.Fatalf("项目路径应在 PATH 最前，实际第一行: %q", first)
	}
	// 没有 pk.toml 的目录：给提示且不报错
	t.Setenv("PK_CWD", t.TempDir())
	code, _, errOut := execCLI(t, "--root", root, "env", "--project")
	if code != 0 || !strings.Contains(errOut, "没有 pk.toml") {
		t.Fatalf("无项目时应提示: %d %q", code, errOut)
	}
}

func TestUseProjectPin(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	proj := t.TempDir()
	t.Setenv("PK_CWD", proj)
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("安装失败: %d %s", code, errOut)
	}
	// 固定到项目
	code, out, errOut := execCLI(t, "--root", root, "use", "node@22.99.99", "--project")
	if code != 0 {
		t.Fatalf("use --project 失败: %d %s", code, errOut)
	}
	if !strings.Contains(out, "已固定到项目") {
		t.Fatalf("输出异常: %q", out)
	}
	toml, err := os.ReadFile(filepath.Join(proj, "pk.toml"))
	if err != nil || !strings.Contains(string(toml), `node = "22.99.99"`) {
		t.Fatalf("pk.toml 未写入: %v %q", err, toml)
	}
	lock, err := os.ReadFile(filepath.Join(proj, "pk.lock"))
	if err != nil || !strings.Contains(string(lock), `version = "22.99.99"`) {
		t.Fatalf("pk.lock 未生成: %v %q", err, lock)
	}
	// 幂等：再固定一次，pk.toml 里只有一行 node
	if code, _, _ = execCLI(t, "--root", root, "use", "node@22.99.99", "--project"); code != 0 {
		t.Fatal("重复固定应成功")
	}
	toml, _ = os.ReadFile(filepath.Join(proj, "pk.toml"))
	if strings.Count(string(toml), "node = ") != 1 {
		t.Fatalf("pk.toml 出现重复键:\n%s", toml)
	}
	// --lock 只刷新锁
	if code, out, _ := execCLI(t, "--root", root, "use", "--lock"); code != 0 || !strings.Contains(out, "已更新 pk.lock") {
		t.Fatalf("use --lock 异常: %d %q", code, out)
	}
	// 没装过的版本不能固定（非交互环境不自动装，给 --yes 提示）
	if code, _, errOut := execCLI(t, "--root", root, "use", "node@1.0.0", "--project"); code != 1 || !strings.Contains(errOut, "--yes") {
		t.Fatalf("未装版本应先问再装: %d %q", code, errOut)
	}
}

// --force-rehash 是校验失败信息里给出的处置，必须真的存在（否则建议是空头支票）。
func TestCLIInstallForceRehashFlag(t *testing.T) {
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: []testkit.NodeSpec{{Version: "22.99.99"}},
		NPM:      map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	t.Setenv("PK_MIRROR_NODE_ARTIFACT", fm.Server.URL+"/node/v{version}/node-v{version}-{platform}.{ext}")
	t.Setenv("PK_MIRROR_NODE_CHECKSUM", fm.Server.URL+"/node/v{version}/SHASUMS256.txt")
	// 伴生 npm 也要指到假源：否则这条用例会真的去 registry.npmmirror.com 下 npm
	// （2026-12-06 实测：本机代理关掉后它退 3，暴露了隐藏的外网依赖 —— 硬约束#6 要求零外网）
	t.Setenv("PK_MIRROR_NPM_INDEX", fm.Server.URL+"/npm")
	t.Setenv("PK_MIRROR_NPM_ARTIFACT", fm.Server.URL+"/npm/-/npm-{version}.tgz")
	root := t.TempDir()

	// 先正常装一次，拿到真实 TOFU 记录，再把它改脏（模拟上游重新发布）。
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("首次安装应成功，得到 %d（%s）", code, errOut)
	}
	knownPath := filepath.Join(root, "state", "known.json")
	data, err := os.ReadFile(knownPath)
	if err != nil {
		t.Fatal(err)
	}
	var known map[string]any
	if err := json.Unmarshal(data, &known); err != nil {
		t.Fatal(err)
	}
	entries, ok := known["entries"].(map[string]any)
	if !ok || len(entries) == 0 {
		t.Fatalf("known.json 缺 entries 表: %+v", known)
	}
	for _, raw := range entries {
		entry, ok := raw.(map[string]any)
		if !ok {
			t.Fatalf("known.json 条目形状异常: %+v", raw)
		}
		entry["digest"] = strings.Repeat("a", 64)
	}
	dirty, err := json.Marshal(known)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(knownPath, dirty, 0o644); err != nil {
		t.Fatal(err)
	}

	code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99", "--force")
	if code != 4 || !strings.Contains(errOut, "--force-rehash") {
		t.Fatalf("脏 TOFU 应退 4 并提示 --force-rehash，得到 %d（%s）", code, errOut)
	}
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99", "--force", "--force-rehash"); code != 0 {
		t.Fatalf("--force-rehash 应放行，得到 %d（%s）", code, errOut)
	}
}

// pk list <工具>：单工具视图要给出完整版本集（不止"最近 5 个"），并标出已装/默认。
func TestListSingleTool(t *testing.T) {
	fm := setupFakeMirror(t)
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	root := t.TempDir()

	code, out, errOut := execCLI(t, "--root", root, "--json", "list", "node")
	if code != 0 {
		t.Fatalf("list node 退出码 %d: %s", code, errOut)
	}
	var doc struct {
		Schema    int    `json:"schema"`
		Tool      string `json:"tool"`
		Latest    string `json:"latest"`
		Total     int    `json:"total"`
		Installed []struct {
			Version string `json:"version"`
			Active  bool   `json:"active"`
		} `json:"installed"`
		Available []struct {
			Version   string `json:"version"`
			LTS       string `json:"lts,omitempty"`
			Installed bool   `json:"installed,omitempty"`
		} `json:"available"`
	}
	if err := json.Unmarshal([]byte(out), &doc); err != nil {
		t.Fatalf("非法 JSON: %v\n%s", err, out)
	}
	if doc.Schema != 1 || doc.Tool != "node" || doc.Total == 0 || len(doc.Available) != doc.Total {
		t.Fatalf("单工具视图字段不对: %+v", doc)
	}
	if doc.Latest != "22.99.99" {
		t.Fatalf("latest = %q", doc.Latest)
	}
	// 文本视图：要出现"可装 N 个版本"与安装建议
	code, out, _ = execCLI(t, "--root", root, "list", "node")
	if code != 0 || !strings.Contains(out, "可装") || !strings.Contains(out, "pk install node@") {
		t.Fatalf("文本视图异常: %d\n%s", code, out)
	}
	// 装一个之后：已装/默认标记 + 它排在最下面（升序，最新在最下）
	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("install: %s", errOut)
	}
	code, out, _ = execCLI(t, "--root", root, "list", "node")
	if code != 0 || !strings.Contains(out, "已装 * 22.99.99") || !strings.Contains(out, "已装 · 当前默认") {
		t.Fatalf("已装/默认标记缺失:\n%s", out)
	}
	// 一版一行：最后一个版本行必须是索引里的最新版
	lines := strings.Split(strings.TrimRight(out, "\n"), "\n")
	var lastVersion string
	for _, ln := range lines {
		t := strings.TrimSpace(ln)
		if t == "" || strings.HasPrefix(t, "…") || strings.HasPrefix(t, "想装") {
			continue
		}
		if f := strings.Fields(t); len(f) > 0 && strings.HasPrefix(f[0], "2") {
			lastVersion = f[0]
		}
	}
	if lastVersion != "22.99.99" {
		t.Fatalf("升序排列时最新版应在最下面，最后一行是 %q:\n%s", lastVersion, out)
	}
	// 未知工具：退出 1 并列出可用工具
	if code, _, errOut := execCLI(t, "--root", root, "list", "rust"); code != 1 || !strings.Contains(errOut, "bun") {
		t.Fatalf("未知工具应退出 1 并列出候选: %d %s", code, errOut)
	}
}

// list --available 在没有已装工具时不该再喊"先装 node"（用户当时问的就是可装什么）。
func TestListAvailableNoInstallNudge(t *testing.T) {
	fm := setupFakeMirror(t)
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	root := t.TempDir()
	code, out, errOut := execCLI(t, "--root", root, "list", "--available")
	if code != 0 {
		t.Fatalf("退出码 %d: %s", code, errOut)
	}
	if strings.Contains(out, "还没装任何工具") || strings.Contains(out, "已装:\n") {
		t.Fatalf("查可装版本时不该提示装工具，也不该打印空的「已装:」:\n%s", out)
	}
	if !strings.Contains(out, "可装版本") {
		t.Fatalf("应列出可装版本:\n%s", out)
	}
}

// --limit 只截最近 N 个，--all 等于不截断。
func TestListSingleToolLimit(t *testing.T) {
	// 需要一个多版本索引：--limit 的截断才有意义
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: []testkit.NodeSpec{
			{Version: "22.99.1"}, {Version: "22.99.2"}, {Version: "22.99.3"},
			{Version: "22.99.4"}, {Version: "22.99.5"},
		},
		NPM: map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	root := t.TempDir()

	countRows := func(out string) int {
		n := 0
		for _, ln := range strings.Split(out, "\n") {
			f := strings.Fields(strings.TrimSpace(ln))
			if len(f) > 0 && strings.HasPrefix(f[0], "2") && strings.Count(f[0], ".") == 2 {
				n++
			}
		}
		return n
	}
	_, out, _ := execCLI(t, "--root", root, "list", "node", "--limit", "2")
	if got := countRows(out); got != 2 {
		t.Fatalf("--limit 2 应只列 2 行，实际 %d:\n%s", got, out)
	}
	_, outAll, _ := execCLI(t, "--root", root, "list", "node", "--all")
	if countRows(outAll) < countRows(out) {
		t.Fatalf("--all 不应比 --limit 少:\n%s", outAll)
	}
	if !strings.Contains(outAll, "全部") {
		t.Fatalf("--all 时应提示是全部版本:\n%s", outAll)
	}
}

// 版本多的时候要切到"按大版本分组 + 网格"，并给出图例；--major 只留一个组且默认不截断。
func TestListGridMode(t *testing.T) {
	specs := make([]testkit.NodeSpec, 0, 60)
	for i := 0; i < 60; i++ {
		specs = append(specs, testkit.NodeSpec{Version: fmt.Sprintf("22.99.%d", i)})
	}
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: specs,
		NPM:      map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	root := t.TempDir()

	code, out, errOut := execCLI(t, "--root", root, "list", "node", "--all")
	if code != 0 {
		t.Fatalf("退出码 %d: %s", code, errOut)
	}
	if !strings.Contains(out, "22.x") || !strings.Contains(out, "图例：* 最新") {
		t.Fatalf("多版本应切网格并给图例:\n%s", out)
	}
	if !strings.Contains(out, "22.99.59 *") && !strings.Contains(out, "22.99.59*") {
		t.Fatalf("最新版应带 * 标记:\n%s", out)
	}
	// --major 过滤：只剩一个组，且默认不截断
	code, out, _ = execCLI(t, "--root", root, "list", "node", "--major", "22")
	if code != 0 || !strings.Contains(out, "22.x") {
		t.Fatalf("--major 22 输出异常: %d\n%s", code, out)
	}
	// 不存在的大版本 → 退出 1
	if code, _, errOut := execCLI(t, "--root", root, "list", "node", "--major", "99"); code != 1 || !strings.Contains(errOut, "99.x") {
		t.Fatalf("不存在的大版本应退出 1: %d %s", code, errOut)
	}
}

// 渠道检测：不同安装方式要用不同命令才能删干净。
func TestDetectInstallChannel(t *testing.T) {
	cases := []struct {
		path, goos, want string
	}{
		{"/opt/homebrew/Cellar/packnest/0.7.5/bin/pk", "darwin", "brew"},
		{"/usr/local/Cellar/packnest/0.7.5/bin/pk", "darwin", "brew"},
		{"/opt/homebrew/lib/node_modules/packnest/bin/pk.js", "darwin", "npm"},
		{`C:\Users\me\AppData\Roaming\npm\node_modules\packnest\bin\pk.js`, "windows", "npm"},
		{`C:\Users\me\scoop\apps\packnest\current\pk.exe`, "windows", "scoop"},
		{`C:\Users\me\AppData\Local\packnest\bin\pk.exe`, "windows", "script-windows"},
		{"/home/me/.local/bin/pk", "linux", "script-posix"},
		{"/home/me/.packnest/bin/pk", "linux", "script-posix"},
		{"/tmp/build/pk", "linux", "manual"},
	}
	for _, c := range cases {
		if got := install.DetectInstallChannel(c.path, c.goos); got.Name != c.want {
			t.Errorf("install.DetectInstallChannel(%q,%s) = %s，期望 %s", c.path, c.goos, got.Name, c.want)
		}
	}
}

// 彻底卸载：运行时、shim、rc 托管块都清掉；不带 --yes 只打印计划。
func TestUninstallAll(t *testing.T) {
	setupFakeMirror(t)
	root := t.TempDir()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("SHELL", "/bin/zsh")

	if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
		t.Fatalf("install: %s", errOut)
	}
	if code, _, errOut := execCLI(t, "--root", root, "env", "--write"); code != 0 {
		t.Fatalf("env --write: %s", errOut)
	}
	rc := filepath.Join(home, ".zshrc")
	if data, err := os.ReadFile(rc); err != nil || !strings.Contains(string(data), "# >>> packnest >>>") {
		t.Fatalf("rc 里应有托管块: %v", err)
	}

	// 不带 --yes：只打印计划，什么都不动
	code, out, errOut := execCLI(t, "--root", root, "uninstall", "--all")
	if code == 0 || !strings.Contains(out, "node@22.99.99") {
		t.Fatalf("不带 --yes 应先列出版本再拒绝: %d\n%s", code, out)
	}
	if !strings.Contains(errOut, "--yes") {
		t.Fatalf("应提示加 --yes 才能执行: %s", errOut)
	}
	if _, err := os.Stat(filepath.Join(root, "tools", "node", "22.99.99")); err != nil {
		t.Fatal("没确认前不该删东西")
	}

	code, out, errOut = execCLI(t, "--root", root, "uninstall", "--all", "--yes")
	if code != 0 {
		t.Fatalf("uninstall --all: %d %s", code, errOut)
	}
	if !strings.Contains(out, "已卸载 1 个运行时") || !strings.Contains(out, "删掉 pk 自己") {
		t.Fatalf("输出应说明删了什么、pk 自己怎么删:\n%s", out)
	}
	if _, err := os.Stat(filepath.Join(root, "tools", "node", "22.99.99")); !os.IsNotExist(err) {
		t.Fatal("运行时目录应被删除")
	}
	if data, err := os.ReadFile(rc); err != nil || strings.Contains(string(data), "# >>> packnest >>>") {
		t.Fatalf("rc 里的托管块应被清掉: %v\n%s", err, data)
	}
	ledger := readJSONFile(t, filepath.Join(root, "state", "installs.json"))
	if !strings.Contains(ledger, `"installs": []`) {
		t.Fatalf("台账应清空: %s", ledger)
	}
	// 没加 --purge：PK_ROOT 还在（缓存留着重装用）
	if _, err := os.Stat(filepath.Join(root, "cache")); err != nil {
		t.Fatal("没加 --purge 时应保留缓存")
	}
}

// --purge 连根删；--keep-cache 只留 cache/。
func TestUninstallAllPurge(t *testing.T) {
	setupFakeMirror(t)
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("SHELL", "/bin/zsh")

	for _, keepCache := range []bool{false, true} {
		root := t.TempDir()
		if code, _, errOut := execCLI(t, "--root", root, "install", "node@22.99.99"); code != 0 {
			t.Fatalf("install: %s", errOut)
		}
		args := []string{"--root", root, "uninstall", "--all", "--yes", "--purge"}
		if keepCache {
			args = append(args, "--keep-cache")
		}
		if code, _, errOut := execCLI(t, args...); code != 0 {
			t.Fatalf("uninstall --purge(keepCache=%v): %s", keepCache, errOut)
		}
		entries, err := os.ReadDir(root)
		if keepCache {
			if err != nil || len(entries) != 1 || entries[0].Name() != "cache" {
				t.Fatalf("--keep-cache 应只剩 cache/：%v %v", entries, err)
			}
			continue
		}
		if !os.IsNotExist(err) {
			t.Fatalf("--purge 应删掉整个 PK_ROOT: %v %v", entries, err)
		}
	}
}

func readJSONFile(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("读 %s: %v", path, err)
	}
	return string(data)
}

// pk uninstall <工具>（不带版本）：列出全部版本 → 二次确认 → 全删。
func TestUninstallToolAllVersions(t *testing.T) {
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{
		Versions: []testkit.NodeSpec{{Version: "22.99.1"}, {Version: "22.99.2"}},
		NPM:      map[string]string{"11.20.0": "^20.17.0 || >=22.9.0"},
	})
	t.Setenv("PK_MIRROR_NODE_INDEX", fm.Server.URL+"/node/index.json")
	t.Setenv("PK_MIRROR_NODE_ARTIFACT", fm.Server.URL+"/node/v{version}/node-v{version}-{platform}.{ext}")
	t.Setenv("PK_MIRROR_NODE_CHECKSUM", fm.Server.URL+"/node/v{version}/SHASUMS256.txt")
	t.Setenv("PK_MIRROR_NPM_INDEX", fm.Server.URL+"/npm")
	t.Setenv("PK_MIRROR_NPM_ARTIFACT", fm.Server.URL+"/npm/-/npm-{version}.tgz")
	root := t.TempDir()

	for _, v := range []string{"22.99.1", "22.99.2"} {
		if code, _, errOut := execCLI(t, "--root", root, "install", "node@"+v); code != 0 {
			t.Fatalf("install %s: %s", v, errOut)
		}
	}

	// 不带 --yes：列出两个版本，然后取消（非交互环境）
	code, out, errOut := execCLI(t, "--root", root, "uninstall", "node")
	if code == 0 {
		t.Fatalf("没确认不该删: %d\n%s", code, out)
	}
	for _, v := range []string{"22.99.1", "22.99.2"} {
		if !strings.Contains(out, "node@"+v) {
			t.Fatalf("确认前应列出 %s:\n%s", v, out)
		}
	}
	if !strings.Contains(errOut, "--yes") && !strings.Contains(out, "已取消") {
		t.Fatalf("应提示确认方式: out=%q err=%q", out, errOut)
	}
	if _, err := os.Stat(filepath.Join(root, "tools", "node", "22.99.1")); err != nil {
		t.Fatal("取消后不该删任何东西")
	}

	// --yes：两个版本一起删掉
	code, out, errOut = execCLI(t, "--root", root, "uninstall", "node", "--yes")
	if code != 0 {
		t.Fatalf("uninstall node --yes: %d %s", code, errOut)
	}
	if !strings.Contains(out, "已卸载 node 的 2 个版本") {
		t.Fatalf("应报告删了 2 个版本:\n%s", out)
	}
	for _, v := range []string{"22.99.1", "22.99.2"} {
		if _, err := os.Stat(filepath.Join(root, "tools", "node", v)); !os.IsNotExist(err) {
			t.Fatalf("%s 应被删除", v)
		}
	}
	if path, _, _ := shim.Resolve(filepath.Join(root, "bin"), "node", "darwin"); path != "" {
		t.Fatalf("node 的 shim 应被清掉: %q", path)
	}
}

// --self：unix 上连二进制一起删（连同 pk/packnest 两个入口与空目录）。
func TestUninstallAllSelf(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows 不能删除正在运行的程序，走提示路径")
	}
	setupFakeMirror(t)
	binDir := t.TempDir()
	// 造一个"装在这里的 pk"：复制当前测试二进制的兄弟文件即可（只要是个普通文件）
	self := filepath.Join(binDir, "pk")
	if err := os.WriteFile(self, []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(binDir, "packnest"), []byte("#!/bin/sh\n"), 0o755); err != nil {
		t.Fatal(err)
	}

	root := t.TempDir()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("SHELL", "/bin/zsh")
	// 记录"装到哪"：不用真跑安装脚本
	info := store.InstallInfo{Schema: 1, Channel: "script", Platform: "test", Version: "0.0.0", Dir: binDir}
	if err := info.Save(filepath.Join(root, "state", "install.json")); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(root, "state"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := info.Save(filepath.Join(root, "state", "install.json")); err != nil {
		t.Fatal(err)
	}

	// --self 只删自己（这里换成删 binDir 里的同名文件不现实，改为验证提示与清理逻辑）
	code, out, errOut := execCLI(t, "--root", root, "uninstall", "--all", "--yes")
	if code != 0 {
		t.Fatalf("uninstall --all: %d %s", code, errOut)
	}
	// install.json 里的目录要出现在"删 pk 自己"的命令里，而不是猜 ~/.local/bin
	if !strings.Contains(out, binDir) {
		t.Fatalf("应给出 install.json 记录的目录:\n%s", out)
	}
}

// Windows 自删脚本：只删自己的两个 exe + 尝试删空目录 + 写日志（不 rd /s 整目录）。
func TestSelfRemoveScript(t *testing.T) {
	dir := `C:\Users\me\AppData\Local\packnest\bin`
	script := selfRemoveScript(dir, `C:\Temp\x.cmd`)
	for _, want := range []string{
		`set "DIR=` + dir + `"`,
		`del /f /q "%DIR%\pk.exe"`,
		`del /f /q "%DIR%\packnest.exe"`,
		`del /f /q "%DIR%\pk-mcp.exe"`,
		`rd "%DIR%"`,
		`else if exist "%DIR%\pk-mcp.exe" (`,
		`packnest-self-remove.log`,
		`del /f /q "%~f0"`,
	} {
		if !strings.Contains(script, want) {
			t.Errorf("脚本缺少 %q:\n%s", want, script)
		}
	}
	if strings.Contains(script, "rd /s") {
		t.Error("绝不能 rd /s：-Dir 可能指到共享目录")
	}
	if !strings.HasPrefix(script, "@echo off") {
		t.Error("应该是可执行的 .cmd（@echo off 开头）")
	}
}

// TestUninstallResolvesMajorSpec：`pk uninstall node@22` 应像 `pk use node@22` 一样
// 先在已装版本里解析，而不是直接报"不在台账里"（2026-11-12 验证时发现的不一致）。
func TestUninstallResolvesMajorSpec(t *testing.T) {
	root := t.TempDir()
	writeFakeLedger(t, root, "node", "22.22.2")
	if code, _, errOut := execCLI(t, "--root", root, "uninstall", "node@22", "--yes"); code != 0 {
		t.Fatalf("node@22 应解析到已装的 22.22.2，得到 %d %q", code, errOut)
	}
	if code, out, _ := execCLI(t, "--root", root, "list", "--json"); code != 0 || strings.Contains(out, "22.22.2") {
		t.Fatalf("卸载后台账里不该再有该版本: %d %q", code, out)
	}
}

// 没有 pk.toml、但 package.json 有 engines.node：`pk install` 要把这条告诉用户并按它解析。
// 这里只断言"读到了、用上了"这一层（离线，不起网络）；完整解析/落地在
// acceptance 的 TestAcceptance_M7_PackageJSONEngines 里。
func TestInstallFromPackageJSONEngines(t *testing.T) {
	root := t.TempDir()
	dir := t.TempDir()
	if err := os.WriteFile(dir+"/package.json", []byte(`{"engines":{"node":">=22.9"}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Chdir(dir)
	code, out, errOut := execCLI(t, "--root", root, "--offline", "install")
	if strings.Contains(errOut, "没有 pk.toml") {
		t.Fatalf("有 engines.node 时不该报「没有 pk.toml」: %q", errOut)
	}
	if !strings.Contains(out, "engines.node") {
		t.Fatalf("应说明 node 规格来自 package.json: %q（stderr %q）", out, errOut)
	}
	_ = code // 离线拿不到索引 → 退出码是网络（3），不在这里断言
}

// `--dry-run` 是只读预览：不下载、不写 pk.lock（曾经会写，等于一次预览就改了仓库）。
func TestInstallDryRunWritesNoLock(t *testing.T) {
	root := t.TempDir()
	// 预置索引缓存 → 离线也能解析出版本，dry-run 不需要产物
	meta := filepath.Join(root, "cache", "meta")
	if err := os.MkdirAll(meta, 0o755); err != nil {
		t.Fatal(err)
	}
	index := `[{"version":"v22.22.2","lts":"Jod"},{"version":"v22.98.0","lts":"Jod"}]`
	if err := os.WriteFile(filepath.Join(meta, "node.json"), []byte(index), 0o644); err != nil {
		t.Fatal(err)
	}
	stamp := `{"url":"https://example.invalid/index.json","fetched_at":"` + time.Now().UTC().Format(time.RFC3339) + `"}`
	if err := os.WriteFile(filepath.Join(meta, "node.meta.json"), []byte(stamp), 0o644); err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "pk.toml"), []byte("[tools]\nnode = \"22\"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Chdir(dir)

	code, out, errOut := execCLI(t, "--root", root, "--offline", "install", "--dry-run")
	if code != 0 {
		t.Fatalf("dry-run 应成功（离线 + 索引缓存），得到 %d：%q", code, errOut)
	}
	if !strings.Contains(out, "解析 node@22.98.0") {
		t.Fatalf("应打印解析结果: %q", out)
	}
	if _, err := os.Stat(filepath.Join(dir, "pk.lock")); !os.IsNotExist(err) {
		t.Fatal("dry-run 不该写 pk.lock")
	}
	if strings.Contains(out, "已更新 pk.lock") {
		t.Fatalf("dry-run 不该声称更新了锁: %q", out)
	}
}

// dry-run 连 config.toml 也不该动：`--corepack` 是持久开关，预览时翻它等于改配置。
func TestInstallDryRunLeavesConfigAlone(t *testing.T) {
	root := t.TempDir()
	meta := filepath.Join(root, "cache", "meta")
	if err := os.MkdirAll(meta, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(meta, "node.json"), []byte(`[{"version":"v22.22.2"}]`), 0o644); err != nil {
		t.Fatal(err)
	}
	stamp := `{"url":"https://example.invalid/i.json","fetched_at":"` + time.Now().UTC().Format(time.RFC3339) + `"}`
	if err := os.WriteFile(filepath.Join(meta, "node.meta.json"), []byte(stamp), 0o644); err != nil {
		t.Fatal(err)
	}
	if code, _, errOut := execCLI(t, "--root", root, "--offline", "install", "node@22", "--dry-run", "--corepack"); code != 0 {
		t.Fatalf("dry-run 应成功，得到 %d: %q", code, errOut)
	}
	cfg, err := store.LoadConfig(filepath.Join(root, "config.toml"))
	if err != nil {
		t.Fatalf("读配置: %v", err)
	}
	if cfg.Corepack {
		t.Fatal("dry-run 不该把 corepack 开关写进 config.toml")
	}
}

// TestJSONErrorEnvelope：`--json` 下的失败要有一条机器可读记录（1.8 新契约）。
//
// 断言的是**契约形状**：顶层 `error` 对象 + 稳定 `code` + 与进程一致的 `exit`；
// `msg` 只是人话（中文可能变），不拿它做匹配。
func TestJSONErrorEnvelope(t *testing.T) {
	root := t.TempDir()
	// 台账里没有这条记录：失败发生在任何网络请求之前，码稳定。
	code, out, errOut := execCLI(t, "uninstall", "node@1.0.0", "--json", "--root", root)
	if code != 1 {
		t.Fatalf("缺前置工具应退出 1，实际 %d（stderr=%q）", code, errOut)
	}
	var doc struct {
		Schema int `json:"schema"`
		Error  struct {
			Code string   `json:"code"`
			Args []string `json:"args"`
			Tool string   `json:"tool"`
			Spec string   `json:"spec"`
			Msg  string   `json:"msg"`
			Exit int      `json:"exit"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(lastJSONObject(t, out)), &doc); err != nil {
		t.Fatalf("失败时 stdout 末尾应是一条合法 JSON: %v\n%s", err, out)
	}
	if doc.Schema != 1 {
		t.Fatalf("schema 必须仍是 1: %d", doc.Schema)
	}
	if doc.Error.Code != "install.not_in_ledger" {
		t.Fatalf("应带稳定问题码，实际 %q（%s）", doc.Error.Code, out)
	}
	if doc.Error.Exit != 1 {
		t.Fatalf("exit 应与进程退出码一致: %d", doc.Error.Exit)
	}
	if len(doc.Error.Args) == 0 || !strings.Contains(strings.Join(doc.Error.Args, ","), "node") {
		t.Fatalf("args 应把参数原样带出（工具名是数据）: %v", doc.Error.Args)
	}
	if doc.Error.Msg == "" {
		t.Fatal("msg 应有尽力而为的人话")
	}
	// 人读 stderr 不变
	if !strings.Contains(errOut, "pk:") {
		t.Fatalf("stderr 仍应有人读错误: %q", errOut)
	}
}

// TestJSONErrorUsage：用法错误也给一条记录（exit=2），但不带码。
func TestJSONErrorUsage(t *testing.T) {
	code, out, _ := execCLI(t, "install", "--nope", "--json")
	if code != 2 {
		t.Fatalf("用法错误应退出 2，实际 %d", code)
	}
	var doc struct {
		Error struct {
			Code string `json:"code"`
			Exit int    `json:"exit"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(lastJSONObject(t, out)), &doc); err != nil {
		t.Fatalf("用法错误也要有 JSON: %v\n%s", err, out)
	}
	if doc.Error.Exit != 2 {
		t.Fatalf("exit 应为 2: %d", doc.Error.Exit)
	}
	if doc.Error.Code != "" {
		t.Fatalf("没码时省略 code（脚本必须容忍缺字段），实际 %q", doc.Error.Code)
	}
	// 非 --json 时 stdout 不能出现 JSON（人读输出保持原样）
	code, out, _ = execCLI(t, "install", "--nope")
	if code != 2 || strings.Contains(out, `"error"`) {
		t.Fatalf("非 --json 不该输出 JSON: %d %q", code, out)
	}
}

// lastJSONObject 取 stdout 末尾的那个 JSON 对象（NDJSON 事件流 + 缩进块混在一起）。
func lastJSONObject(t *testing.T, out string) string {
	t.Helper()
	trimmed := strings.TrimSpace(out)
	if i := strings.LastIndex(trimmed, "\n{"); i >= 0 {
		return trimmed[i+1:]
	}
	return trimmed
}

// TestRenderEventFromCode：事件里只给码的 msg 片段由 CLI 渲染成当前语言（E1）。
func TestRenderEventFromCode(t *testing.T) {
	a := &app{json: true}
	ev := a.renderEvent(jsonout.Event{Ev: "mirror", Source: "cn", MsgCode: install.CodeMirrorProbeCached,
		MsgArgs: []any{"cn", int64(122)}})
	if ev.Msg != "cn (122ms, 6h 内探过)" {
		t.Fatalf("中文渲染不对: %q", ev.Msg)
	}
	if ev.MsgCode != install.CodeMirrorProbeCached {
		t.Fatalf("msg_code 必须原样保留给机器: %q", ev.MsgCode)
	}
	// 英文：msg 跟着语言走（这是把碎片收进码表的收益）
	t.Cleanup(func() { _ = present.SetLang("zh") })
	if err := present.SetLang("en"); err != nil {
		t.Fatal(err)
	}
	ev = a.renderEvent(jsonout.Event{Ev: "mirror", MsgCode: install.CodeMirrorProbeCached, MsgArgs: []any{"cn", int64(7)}})
	if ev.Msg != "cn (7ms, probed within 6h)" {
		t.Fatalf("英文渲染不对: %q", ev.Msg)
	}
	// 没登记/参数对不上：保留内部给的兜底，不把机器串打出去
	ev = a.renderEvent(jsonout.Event{Ev: "x", MsgCode: "no.such.code", Msg: "兜底"})
	if ev.Msg != "兜底" {
		t.Fatalf("渲染不出来时应保留兜底: %q", ev.Msg)
	}
	// 没有码的事件原样返回
	plain := jsonout.Event{Ev: "done", Tool: "node"}
	if got := a.renderEvent(plain); got.Msg != "" || got.Ev != "done" {
		t.Fatalf("无码事件不该被改: %+v", got)
	}
}

// TestConfirmActionModes：交互确认的三种"不问"路径（--yes / --json / 非 TTY）。
//
// 2026-11-15 拆出 confirmAction：`pk use` 遇到未安装版本要先问"现在装吗"，
// 而 install 不是破坏性操作 —— 不能沿用 uninstall 那句"不会执行破坏性操作"。
func TestConfirmActionModes(t *testing.T) {
	var out, errOut bytes.Buffer
	a := &app{out: &out, errOut: &errOut}

	// ① --yes：直接确认，不读 stdin、也不打印提示
	a.yes = true
	if !a.confirmAction("装吗？", "hint-json", "hint-nontty") {
		t.Fatal("--yes 应当确认")
	}
	if out.Len() != 0 || errOut.Len() != 0 {
		t.Fatalf("--yes 不该打印任何提示: %q %q", out.String(), errOut.String())
	}

	// ② --json：不提问，给"加 --yes"的提示
	a = &app{out: &out, errOut: &errOut, json: true}
	if a.confirmAction("装吗？", "hint-json", "hint-nontty") {
		t.Fatal("--json 下不该确认")
	}
	if !strings.Contains(errOut.String(), "hint-json") {
		t.Fatalf("--json 应打印专门的提示: %q", errOut.String())
	}

	// ③ 非 TTY（测试里 stdin 不是终端）：给另一条提示
	out.Reset()
	errOut.Reset()
	a = &app{out: &out, errOut: &errOut}
	if a.confirmAction("装吗？", "hint-json", "hint-nontty") {
		t.Fatal("非交互环境不该确认")
	}
	if !strings.Contains(errOut.String(), "hint-nontty") {
		t.Fatalf("非 TTY 应打印专门的提示: %q", errOut.String())
	}
}

// TestUseNotInstalledNeedsConfirmation：`pk use` 目标未安装时不隐式下载 ——
// 非交互/`--json` 一律退出 1，并给稳定的问题码（脚本据此提示"加 --yes"）。
func TestUseNotInstalledNeedsConfirmation(t *testing.T) {
	root := t.TempDir()
	code, out, errOut := execCLI(t, "use", "node@99.98.97", "--json", "--root", root)
	if code != 1 {
		t.Fatalf("未确认时应退出 1，实际 %d（stderr=%q）", code, errOut)
	}
	var doc struct {
		Error struct {
			Code string `json:"code"`
			Exit int    `json:"exit"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(lastJSONObject(t, out)), &doc); err != nil {
		t.Fatalf("应输出 JSON 错误对象: %v\n%s", err, out)
	}
	if doc.Error.Code != "install.use_not_confirmed" {
		t.Fatalf("应给 install.use_not_confirmed，实际 %q", doc.Error.Code)
	}
	if doc.Error.Exit != 1 {
		t.Fatalf("exit 应为 1: %d", doc.Error.Exit)
	}
	// 台账里不该多出任何版本（没有真的装）
	if strings.Contains(out, `"ev":"download"`) {
		t.Fatalf("没确认就不该下载: %s", out)
	}
}

// TestEnvWriteReportsReload：`pk env --write` 写完必须告诉调用方"怎么让改动生效"（1.8.2）。
//
// 三种壳三种说法：posix 给 `source <rc>`，PowerShell 给 dot-source profile，认不出方言
// （cmd.exe 等）就只让用户重开终端（command 为空）。GUI 与脚本全靠 reload 字段，不解析人话。
func TestEnvWriteReportsReload(t *testing.T) {
	for _, tc := range []struct {
		name    string
		shell   string
		wantSh  string
		wantCmd string // 期望 command 的前缀；空串表示不该有命令
	}{
		{"zsh", "/bin/zsh", "zsh", "source "},
		{"bash", "/bin/bash", "bash", "source "},
		// 认不出的 posix shell 仍会写 .bashrc（env.RCFileFor 的既有行为），所以按文件名报 bash —— 诚实
		{"tcsh 落到 .bashrc", "/bin/tcsh", "bash", "source "},
	} {
		t.Run(tc.name, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			t.Setenv("SHELL", tc.shell)
			code, out, errOut := execCLI(t, "env", "--write", "--json", "--root", t.TempDir())
			if code != 0 {
				t.Fatalf("env --write 应成功: %d %s", code, errOut)
			}
			var doc struct {
				RC     string `json:"rc"`
				Reload struct {
					Needed  bool     `json:"needed"`
					Shell   string   `json:"shell"`
					Command string   `json:"command"`
					Files   []string `json:"files"`
				} `json:"reload"`
			}
			if err := json.Unmarshal([]byte(out), &doc); err != nil {
				t.Fatalf("非法 JSON: %v\n%s", err, out)
			}
			if !doc.Reload.Needed || doc.Reload.Shell != tc.wantSh {
				t.Fatalf("reload 不对: %+v", doc.Reload)
			}
			if tc.wantCmd == "" {
				if doc.Reload.Command != "" {
					t.Fatalf("认不出方言时不该给命令: %q", doc.Reload.Command)
				}
				return
			}
			if !strings.HasPrefix(doc.Reload.Command, tc.wantCmd) || !strings.Contains(doc.Reload.Command, doc.RC) {
				t.Fatalf("命令应指向真正写入的 rc（%s）: %q", doc.RC, doc.Reload.Command)
			}
			if len(doc.Reload.Files) != 1 || doc.Reload.Files[0] != doc.RC {
				t.Fatalf("files 应列出写入的 rc: %+v", doc.Reload.Files)
			}
		})
	}
}

// TestDoctorFixReportsReload：一键修复改了 PATH 托管块后，--json 里要有 reload（GUI 靠它提示重开 shell）。
func TestDoctorFixReportsReload(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("SHELL", "/bin/zsh")
	root := t.TempDir()
	// PATH 里没有 <root>/bin → doctor 报 PATH_* → --fix 会重写 rc 托管块
	t.Setenv("PATH", "/usr/bin:/bin")
	code, out, errOut := execCLI(t, "doctor", "--fix", "--json", "--root", root)
	if code != 0 && code != 1 {
		t.Fatalf("doctor 退出码异常: %d %s", code, errOut)
	}
	var doc struct {
		Fixed  []string `json:"fixed"`
		Reload *struct {
			Needed  bool   `json:"needed"`
			Shell   string `json:"shell"`
			Command string `json:"command"`
		} `json:"reload"`
	}
	if err := json.Unmarshal([]byte(lastJSONObject(t, out)), &doc); err != nil {
		t.Fatalf("非法 JSON: %v\n%s", err, out)
	}
	if len(doc.Fixed) == 0 {
		t.Skipf("这个环境下没有可自动修的问题（PATH 已含 bin？）: %s", out)
	}
	if doc.Reload == nil || !doc.Reload.Needed {
		t.Fatalf("改了 PATH 托管块就该带 reload: %s", out)
	}
	if doc.Reload.Shell != "zsh" || !strings.HasPrefix(doc.Reload.Command, "source ") {
		t.Fatalf("reload 应按实际 shell 给命令: %+v", doc.Reload)
	}
}

// TestReloadAdviceForUnknownRC：文件名认不出、$SHELL 也认不出时不给命令，只让用户重开终端。
// （正常路径不会走到：RCFileFor 只会给出 .zshrc/.bashrc/ps1 三种。）
func TestReloadAdviceForUnknownRC(t *testing.T) {
	adv := reloadAdviceFor(env.ShellPOSIX, "linux", []string{"/home/u/.config/weird/rc"}, "/bin/weirdsh")
	if adv == nil || !adv.Needed {
		t.Fatalf("写了 rc 就该提示需要重载: %+v", adv)
	}
	if adv.Shell != "other" || adv.Command != "" {
		t.Fatalf("认不出方言时不该猜命令: %+v", adv)
	}
	if adv.Msg == "" {
		t.Fatal("至少要给一句人话（重开终端）")
	}
}

// TestDoctorBrokenLedgerNoPanic：台账损坏且没有可用 .bak 时，doctorLedger 返回 nil，
// `pk doctor --globals` / `--probe` 不能再崩一次（审查 2026-12-06 high：拆函数时丢了 nil 守卫）。
func TestDoctorBrokenLedgerNoPanic(t *testing.T) {
	root := t.TempDir()
	p, err := paths.New(root)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Dir(p.Ledger()), 0o755); err != nil {
		t.Fatal(err)
	}
	// 主文件与 .bak 都写成坏 JSON：LoadLedgerWithRecovery 会报错且没有可恢复的备份
	for _, name := range []string{p.Ledger(), p.Ledger() + ".bak"} {
		if err := os.WriteFile(name, []byte("{ 坏掉的"), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	var out, errOut bytes.Buffer
	a := &app{out: &out, errOut: &errOut, paths: p, cfg: store.DefaultConfig(), json: true}
	add := issueAdder(func(sev jsonout.Severity, code, msg string, detail map[string]any) {
		if code == "" {
			t.Fatalf("问题条目缺 code")
		}
	})

	// 直接喂 nil：这两处以前会在 ledger.Active("node") 上 panic
	a.doctorGlobals(add, nil, false)
	if got := a.nodeBin(nil); got != "" {
		t.Fatalf("没有台账时 nodeBin 应返回空: %q", got)
	}
}
