//go:build ignore

// langcheck 扫描 Go 源码里没被翻译函数包起来的含汉字字符串字面量。
//
//	go run tools/langcheck.go                    # 默认扫 cmd/pk + cmd/pk-desktop + internal（与基线口径一致）
//	go run tools/langcheck.go ./cmd/pk ./cmd/pk-desktop ./internal
//	go run tools/langcheck.go -v ./internal/env        # 逐条打印//	go run tools/langcheck.go -update ./cmd/pk ./cmd/pk-desktop ./internal   # 重写基线
//
// 判定口径：“中文即源串、英文内联”的两种写法都算“已包”：
//   - 翻译函数：`tr(zh, en)`、`g.t(zh, en)`、`present.T(zh, en)`（实参全部算已包）
//   - 中英成对：任何一次调用/一个结构体字面量里，相邻两个字符串前一个含汉字、
//     后一个不含（`g.head(c, "体检", "Doctor", …)`、`{"installed", "已装工具", "Installed", …}`）
//   - `{zh: "…", en: "…"}` 键值式双语表项（present/codes.go 的问题码表）
//
// 确实不该翻的（日志、启动参数说明、冻结的旧页面）用带理由的注释显式声明：
//
//	// langcheck:ignore 理由        —— 忽略同一行 / 下一行的字面量
//	// langcheck:ignore-file 理由   —— 写在 package 前，整文件跳过
//
// 目录参数递归、可给多个；`_test.go` 与 `testdata/` 不扫（测试断中文不是待翻文案）。
//
// 存量基线：`tools/lang-baseline.txt` 记当前未包条数，只许降不许升 —— 一上来就红几百条
// 会把所有提交卡死，所以先落基线；新增一条未包文案立刻超基线 → 红。
package main

import (
	"flag"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"unicode"
)

func hasHan(s string) bool {
	for _, r := range s {
		if unicode.Is(unicode.Han, r) {
			return true
		}
	}
	return false
}

// transFn 判是不是翻译函数：`tr(...)` / `T(...)` 或 `x.t(...)` / `x.T(...)`（GUI 的 g.t、present.T）。
func transFn(call *ast.CallExpr) bool {
	switch f := call.Fun.(type) {
	case *ast.Ident:
		return f.Name == "tr" || f.Name == "T"
	case *ast.SelectorExpr:
		return f.Sel.Name == "t" || f.Sel.Name == "T"
	}
	return false
}

// markPairs 认“中文即源串、英文内联”的成对写法：一次调用/一个字面量里相邻两个字符串
// 前一个含汉字、后一个不含，就是一对 zh/en（
// `g.head(c, "体检", "Doctor", …)`、`g.note(c, "装好 CLI…", "Install the CLI…")`、
// 以及位置式结构体字面量 `{"installed", "已装工具", "Installed", …}`）。
// 这是本项目的主约定；没包对的单条汉字仍然会被抓住。
func strLit(arg ast.Expr) (*ast.BasicLit, bool) {
	lit, ok := arg.(*ast.BasicLit)
	if !ok || lit.Kind != token.STRING {
		return nil, false
	}
	return lit, true
}

func markPairs(args []ast.Expr, inside map[token.Pos]bool) {
	// 键值式元素只在"同名字段 + EN 后缀"时才算一对（`Hint` / `HintEN`）：
	// 否则 `{Name: "官方源", Registry: "https://…"}` 这种也会被误判成已翻译。
	keyOf := func(arg ast.Expr) (string, *ast.BasicLit, bool) {
		kv, ok := arg.(*ast.KeyValueExpr)
		if !ok {
			return "", nil, false
		}
		lit, ok := kv.Value.(*ast.BasicLit)
		if !ok || lit.Kind != token.STRING {
			return "", nil, false
		}
		id, ok := kv.Key.(*ast.Ident)
		if !ok {
			return "", nil, false
		}
		return id.Name, lit, true
	}
	for i := 0; i+1 < len(args); i++ {
		if k1, a, ok := keyOf(args[i]); ok {
			k2, b, ok2 := keyOf(args[i+1])
			if ok2 && k2 == k1+"EN" && hasHan(a.Value) && !hasHan(b.Value) {
				inside[a.Pos()] = true
				inside[b.Pos()] = true
				i++
			}
			continue
		}
		a, ok1 := strLit(args[i])
		b, ok2 := strLit(args[i+1])
		if ok1 && ok2 && hasHan(a.Value) && !hasHan(b.Value) {
			inside[a.Pos()] = true
			inside[b.Pos()] = true
			i++
		}
	}
}

// bilingual 判 `{zh: "…", en: "…"}` 这种双语表项：它本身就是两种语言的文案，不算漏翻。
// 典型是 `present/codes.go` 的问题码表（两百多条）。
func bilingual(lit *ast.CompositeLit) bool {
	zh, en := false, false
	for _, el := range lit.Elts {
		kv, ok := el.(*ast.KeyValueExpr)
		if !ok {
			continue
		}
		if key, ok := kv.Key.(*ast.Ident); ok {
			switch key.Name {
			case "zh":
				zh = true
			case "en":
				en = true
			}
		}
	}
	return zh && en
}

func main() {
	verbose := flag.Bool("v", false, "逐条打印所有未包文案")
	baselinePath := flag.String("baseline", "tools/lang-baseline.txt", "基线文件（第一行非注释整数 = 允许的未包条数）")
	update := flag.Bool("update", false, "把当前条数写回基线文件（只应在条数下降后跑）")
	flag.Parse()

	dirs := flag.Args()
	if len(dirs) == 0 {
		// 默认必须与基线口径一致（Makefile 的 make lang 扫这三个）：
		// 否则 `-update` 不带参数会把基线悄悄重写成 cmd/pk 的局部条数，其余目录从此漏检。
		dirs = []string{"./cmd/pk", "./cmd/pk-desktop", "./internal"}
	}

	var bad []string
	fset := token.NewFileSet()
	for _, root := range dirs {
		err := filepath.Walk(root, func(path string, info os.FileInfo, err error) error {
			if err != nil {
				return err
			}
			if info.IsDir() {
				name := info.Name()
				if path != root && (name == "testdata" || name == "node_modules" || strings.HasPrefix(name, ".")) {
					return filepath.SkipDir
				}
				return nil
			}
			if !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
				return nil
			}
			f, err := parser.ParseFile(fset, path, nil, parser.ParseComments) // 要注释：`//langcheck:ignore` 靠它
			if err != nil {
				fmt.Fprintf(os.Stderr, "langcheck: 解析 %s: %v\n", path, err)
				os.Exit(2)
			}
			// 文件级忽略：`//langcheck:ignore-file 理由` 必须写在 `package` 声明**之前**
			// （典型：冻结的旧页面）。位置判据用 Pos 比，而不是"第一组注释"——
			// 否则 package 之后再出现标记、或文件头多一段 build tag 注释都会让结论变味。
			for _, cg := range f.Comments {
				if cg.Pos() >= f.Package {
					break
				}
				for _, c := range cg.List {
					if strings.Contains(c.Text, "langcheck:ignore-file") {
						return nil
					}
				}
			}
			// 显式忽略：`//langcheck:ignore 理由` 写在同一行或上一行。
			// 只用于"确实不该翻"的字面量（日志、启动参数说明、冻结的旧页面），
			// 每条都要写理由，评审时一眼能看出这是判断而不是遗漏。
			ignored := map[int]bool{}
			for _, cg := range f.Comments {
				for _, c := range cg.List {
					// `ignore-file` 不是行级标记：它的字符串里含 "langcheck:ignore"，
					// 不排除的话会把紧跟其后的第一行字面量也顺手忽略掉。
					if !strings.Contains(c.Text, "langcheck:ignore") || strings.Contains(c.Text, "langcheck:ignore-file") {
						continue
					}
					line := fset.Position(c.Pos()).Line
					ignored[line] = true
					ignored[line+1] = true
				}
			}
			// 第一遍：标出翻译函数实参里的字面量位置。
			inside := map[token.Pos]bool{}
			mark := func(n ast.Node) {
				ast.Inspect(n, func(m ast.Node) bool {
					if lit, ok := m.(*ast.BasicLit); ok {
						inside[lit.Pos()] = true
					}
					return true
				})
			}
			ast.Inspect(f, func(n ast.Node) bool {
				switch x := n.(type) {
				case *ast.CallExpr:
					if transFn(x) {
						for _, arg := range x.Args {
							mark(arg)
						}
					}
					markPairs(x.Args, inside)
				case *ast.CompositeLit:
					if bilingual(x) {
						mark(x)
					}
					markPairs(x.Elts, inside)
				}
				return true
			})
			// 第二遍：剩下的含汉字字面量就是漏翻。
			ast.Inspect(f, func(n ast.Node) bool {
				lit, ok := n.(*ast.BasicLit)
				if !ok || lit.Kind != token.STRING || inside[lit.Pos()] {
					return true
				}
				if ignored[fset.Position(lit.Pos()).Line] {
					return true
				}
				if hasHan(lit.Value) {
					bad = append(bad, fmt.Sprintf("%s:%d: %s", path, fset.Position(lit.Pos()).Line, lit.Value))
				}
				return true
			})
			return nil
		})
		if err != nil {
			fmt.Fprintf(os.Stderr, "langcheck: %v\n", err)
			os.Exit(2)
		}
	}
	sort.Strings(bad)

	// 第二类（无基线，必须为零）：shell 脚本里 `$var` 直接贴上非 ASCII 字符。
	// macOS 的 /bin/sh（bash 3.2 POSIX）会把多字节字体的首字节算进变量名，
	// `set -u` 下直接 "unbound variable" 退出 —— 2026-11-14 实测：
	// install.sh 的「缺 .sig 提示后继续」分支就这样坏过（真机里只能看到 exit 1）。
	glue := scanShellVarGlue("scripts")
	glue = append(glue, scanShellVarGlue("tools")...)
	sort.Strings(glue)
	for _, g := range glue {
		fmt.Println(g)
	}

	if *update {
		if err := writeBaseline(*baselinePath, len(bad)); err != nil {
			fmt.Fprintf(os.Stderr, "langcheck: 写基线失败: %v\n", err)
			os.Exit(2)
		}
		fmt.Printf("langcheck: 基线已更新为 %d 条（%s）\n", len(bad), *baselinePath)
	} else {
		base, err := readBaseline(*baselinePath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "langcheck: 读基线 %s: %v（先跑 -update 生成）\n", *baselinePath, err)
			os.Exit(2)
		}
		switch {
		case len(bad) > base:
			show(bad, 20)
			fmt.Fprintf(os.Stderr, "langcheck: 未包汉字 %d 处 > 基线 %d：新加的文案要用 tr(zh, en) 或 g.t(zh, en) 包起来\n", len(bad), base)
			os.Exit(1)
		case len(bad) < base:
			if *verbose {
				show(bad, 0)
			}
			fmt.Printf("langcheck: 未包汉字 %d 处，比基线 %d 少 %d —— 跑 -update 把基线降下来\n", len(bad), base, base-len(bad))
		default:
			if *verbose {
				show(bad, 0)
			}
			fmt.Printf("langcheck: 未包汉字 %d 处（基线 %d，只许降不许升）\n", len(bad), base)
		}
	}

	if len(glue) > 0 {
		fmt.Fprintf(os.Stderr, "langcheck: %d 处 shell 变量紧贴中文（改成 ${var}）\n", len(glue))
		os.Exit(1)
	}
}

// show 打印未包条目；limit > 0 时只打前 limit 条（超基线时避免刷屏）。
func show(bad []string, limit int) {
	n := len(bad)
	if limit > 0 && n > limit {
		n = limit
	}
	for _, b := range bad[:n] {
		fmt.Println(b)
	}
	if limit > 0 && len(bad) > n {
		fmt.Printf("  … 另有 %d 条（-v 看全部）\n", len(bad)-n)
	}
}

func readBaseline(path string) (int, error) {
	src, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	for _, line := range strings.Split(string(src), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		n, err := strconv.Atoi(line)
		if err != nil {
			return 0, fmt.Errorf("第一行非注释内容不是整数（%q）", line)
		}
		return n, nil
	}
	return 0, fmt.Errorf("文件里没有数字")
}

func writeBaseline(path string, n int) error {
	body := "# 未翻译汉字字面量的存量基线：只许降不许升（`make lang` 用它判红）。\n" +
		"# 条数下降后跑：go run tools/langcheck.go -update ./cmd/pk ./cmd/pk-desktop ./internal\n" +
		strconv.Itoa(n) + "\n"
	return os.WriteFile(path, []byte(body), 0o644)
}

func isAllDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return s != ""
}

// scanShellVarGlue 扫目录下所有 .sh：`$var` 后面紧跟非 ASCII 字节就报（应写 `${var}`）。
// 只看非注释行；`${var}` 与 `$1` 这类不会命中。
func scanShellVarGlue(dir string) []string {
	paths, err := filepath.Glob(filepath.Join(dir, "*.sh"))
	if err != nil {
		return nil
	}
	var bad []string
	for _, path := range paths {
		src, err := os.ReadFile(path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "langcheck: 读 %s: %v\n", path, err)
			continue
		}
		for i, line := range strings.Split(string(src), "\n") {
			if strings.HasPrefix(strings.TrimSpace(line), "#") {
				continue
			}
			for j := 0; j < len(line); j++ {
				if line[j] != '$' {
					continue
				}
				k := j + 1
				for k < len(line) && (line[k] == '_' || line[k] >= '0' && line[k] <= '9' ||
					line[k] >= 'a' && line[k] <= 'z' || line[k] >= 'A' && line[k] <= 'Z') {
					k++
				}
				if k == j+1 || k >= len(line) || line[k] < 0x80 {
					continue
				}
				// $1..$9 是位置参数，单个数字后面跟中文没事（变量名不能以数字开头）
				if name := line[j+1 : k]; isAllDigits(name) {
					continue
				}
				bad = append(bad, fmt.Sprintf("%s:%d: $%s 后面直接跟非 ASCII 字符（shell 会把它算进变量名，改成 ${%s}）",
					path, i+1, line[j+1:k], line[j+1:k]))
			}
		}
	}
	return bad
}
