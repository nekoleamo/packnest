package install

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/packnest/packnest/internal/provider"
	"github.com/packnest/packnest/internal/testkit"
)

// 多工具索引预取：`pk install a b c` / `pk upgrade` 之前先把索引并发拉回来，
// 别让 N 次索引延迟串成加法（慢速网络上这就是主要耗时）。
func TestPrefetchIndexesParallel(t *testing.T) {
	var inflight, peak int32
	slow := func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&inflight, 1)
		for {
			p := atomic.LoadInt32(&peak)
			if n <= p || atomic.CompareAndSwapInt32(&peak, p, n) {
				break
			}
		}
		time.Sleep(120 * time.Millisecond) // 每个索引都慢（模拟国内到官方源）
		atomic.AddInt32(&inflight, -1)
		_, _ = io.WriteString(w, `[{"version":"1.0.0"}]`)
	}
	srvA := httptest.NewServer(http.HandlerFunc(slow))
	defer srvA.Close()
	srvB := httptest.NewServer(http.HandlerFunc(slow))
	defer srvB.Close()

	pa := &provider.Provider{ID: "aaa", Index: provider.IndexBlock{Kind: provider.IndexJSON, URLs: map[string]string{"cn": srvA.URL}}}
	pb := &provider.Provider{ID: "bbb", Index: provider.IndexBlock{Kind: provider.IndexJSON, URLs: map[string]string{"cn": srvB.URL}}}
	inst := newInstaller(t, nil, func(o *Options) {
		o.Profile = "cn"
		o.LookupProvider = func(id string) (*provider.Provider, error) {
			if id == "bbb" {
				return pb, nil
			}
			return pa, nil
		}
	})
	ctx := context.Background()

	start := time.Now()
	inst.PrefetchIndexes(ctx, []string{"aaa", "bbb"})
	for _, p := range []*provider.Provider{pa, pb} {
		if _, err := inst.loadOrTakeIndex(ctx, p); err != nil {
			t.Fatalf("%s: %v", p.ID, err)
		}
	}
	elapsed := time.Since(start)
	// 串行要 240ms；并行应该贴着单个的 120ms（放宽到 200ms 容忍调度抖动）
	if elapsed > 200*time.Millisecond {
		t.Fatalf("两个索引应并行拉取，实际耗时 %s", elapsed)
	}
	if got := atomic.LoadInt32(&peak); got < 1 || got > prefetchWorkers {
		t.Fatalf("最大并发应在 [1,%d]，实际 %d", prefetchWorkers, got)
	}
}

// 索引预取上限：工具数远大于 worker 数时并发必须封顶在 prefetchWorkers（不能按工具数无界起 goroutine）。
func TestPrefetchIndexesBoundedConcurrency(t *testing.T) {
	var inflight, peak int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&inflight, 1)
		for {
			p := atomic.LoadInt32(&peak)
			if n <= p || atomic.CompareAndSwapInt32(&peak, p, n) {
				break
			}
		}
		time.Sleep(60 * time.Millisecond)
		atomic.AddInt32(&inflight, -1)
		_, _ = io.WriteString(w, `[{"version":"1.0.0"}]`)
	}))
	defer srv.Close()

	const n = 10
	provs := map[string]*provider.Provider{}
	names := make([]string, 0, n)
	for k := 0; k < n; k++ {
		id := fmt.Sprintf("tool%02d", k)
		names = append(names, id)
		provs[id] = &provider.Provider{ID: id, Index: provider.IndexBlock{Kind: provider.IndexJSON, URLs: map[string]string{"cn": srv.URL}}}
	}
	inst := newInstaller(t, nil, func(o *Options) {
		o.Profile = "cn"
		o.LookupProvider = func(id string) (*provider.Provider, error) { return provs[id], nil }
	})
	ctx := context.Background()
	inst.PrefetchIndexes(ctx, names)
	for _, id := range names {
		if _, err := inst.loadOrTakeIndex(ctx, provs[id]); err != nil {
			t.Fatalf("%s: %v", id, err)
		}
	}
	// 10 个工具、上限 3：真实预取必然出现 ≥2 并发；peak=1 说明完全串行退化（预取没起作用）
	if got := atomic.LoadInt32(&peak); got < 2 || got > prefetchWorkers {
		t.Fatalf("预取并发应在 [2,%d]（peak=1 说明串行退化），实际 %d", prefetchWorkers, got)
	}
}

// countingMirror 起一个假镜像：用同一份文件表，对 match 命中的请求统计并发峰值并加延迟
// （自己起 NewServer 而不是事后改 Handler，避免与已启动服务器竞争）。
func countingMirror(t *testing.T, files map[string][]byte, match func(string) bool, delay time.Duration) (*httptest.Server, *int32) {
	t.Helper()
	var cur, peak int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if match(r.URL.Path) {
			n := atomic.AddInt32(&cur, 1)
			for {
				old := atomic.LoadInt32(&peak)
				if n <= old || atomic.CompareAndSwapInt32(&peak, old, n) {
					break
				}
			}
			time.Sleep(delay)
			defer atomic.AddInt32(&cur, -1)
		}
		body, ok := files[r.URL.Path]
		if !ok {
			body, ok = files[strings.TrimPrefix(r.URL.Path, "/")]
		}
		if !ok {
			http.NotFound(w, r)
			return
		}
		http.ServeContent(w, r, r.URL.Path, time.Unix(1700000000, 0), bytes.NewReader(body))
	}))
	t.Cleanup(srv.Close)
	return srv, &peak
}

// 产物预取上限：PrefetchArtifacts 固定 3 个 worker，目标数再多也不超过 3 路并发下载。
func TestPrefetchArtifactsBoundedConcurrency(t *testing.T) {
	specs := make([]testkit.NodeSpec, 0, 8)
	targets := make([]Target, 0, 8)
	for k := 0; k < 8; k++ {
		v := fmt.Sprintf("22.9%d.0", k)
		specs = append(specs, testkit.NodeSpec{Version: v, NPMVersion: "11.20.0"})
		targets = append(targets, Target{Tool: "node", Spec: v})
	}
	fm := testkit.NewFakeNode(t, testkit.FakeNodeOptions{Versions: specs, NPM: npmMatrix()})
	srv, peak := countingMirror(t, fm.Files, func(p string) bool { return strings.HasSuffix(p, ".tar.gz") }, 120*time.Millisecond)
	p, err := provider.Parse([]byte(testkit.NodeProviderTOML(srv.URL)))
	if err != nil {
		t.Fatal(err)
	}
	inst := newInstaller(t, fm, func(o *Options) {
		o.LookupProvider = func(id string) (*provider.Provider, error) { return p, nil }
	})
	start := time.Now()
	inst.PrefetchArtifacts(context.Background(), targets)
	elapsed := time.Since(start)
	if got := atomic.LoadInt32(peak); got < 1 || got > 3 {
		t.Fatalf("产物预取并发应在 [1,3]，实际 %d", got)
	}
	// 时序判别「确实并发」：镜像每请求延迟 120ms × 8 目标；3 worker 并行 ~0.8s，串行 ~1.9s 以上
	//（阈值 1300ms 介于两者之间，peak 断言仍保留 [1,3] 防串行/无界退化）
	if elapsed > 1300*time.Millisecond {
		t.Fatalf("产物预取应并行（3 路），8×120ms 实际耗时 %s（串行应 >1.9s）", elapsed)
	}
	if left := tmpLeftovers(t, inst); len(left) != 0 {
		t.Fatalf("不该残留 .tmp 目录: %v", left)
	}
}

// 并行安装（InstallMany / --atomic）的 worker 池上限：8 个同层目标时并发下载不超过 3 路。
func TestInstallParallelWorkerPoolBounded(t *testing.T) {
	for _, atomicMode := range []bool{false, true} {
		t.Run(fmt.Sprintf("atomic=%v", atomicMode), func(t *testing.T) {
			const n = 8
			files := map[string][]byte{}
			ids := make([]string, 0, n)
			for k := 0; k < n; k++ {
				id := fmt.Sprintf("tool%d", k)
				ids = append(ids, id)
				files["/"+id+"/index.json"] = []byte(`[{"version":"v1.0.0","lts":false,"date":"2026-10-01"}]`)
				name := id + "-darwin-arm64.tar.gz"
				ark := testkit.MakeTarGz(map[string]string{"v1.0.0/bin/" + id: "#!/bin/sh\necho 1.0.0\n"})
				files["/"+id+"/v1.0.0/"+name] = ark
				files["/"+id+"/v1.0.0/SHASUMS256.txt"] = testkit.SumsFile(map[string][]byte{name: ark})
			}
			srv, peak := countingMirror(t, files, func(p string) bool { return strings.HasSuffix(p, ".tar.gz") }, 150*time.Millisecond)
			provs := map[string]*provider.Provider{}
			targets := make([]Target, 0, n)
			for _, id := range ids {
				provs[id] = parseSyntheticProvider(t, srv.URL, id)
				targets = append(targets, Target{Tool: id, Spec: "1.0.0"})
			}
			inst := newInstaller(t, nil, func(o *Options) {
				o.Atomic = atomicMode
				o.LookupProvider = func(id string) (*provider.Provider, error) {
					p, ok := provs[id]
					if !ok {
						return nil, fmt.Errorf("未知工具 %s", id)
					}
					return p, nil
				}
			})
			start := time.Now()
			out := inst.InstallMany(context.Background(), targets)
			elapsed := time.Since(start)
			if err := inst.Finalize(); err != nil {
				t.Fatal(err)
			}
			for _, oc := range out {
				if oc.Err != nil {
					t.Fatalf("%s 失败: %v", oc.Tool, oc.Err)
				}
			}
			if got := atomic.LoadInt32(peak); got < 1 || got > 3 {
				t.Fatalf("并行安装并发应在 [1,3]，实际 %d", got)
			}
			// 时序判别「确实并发」：镜像延迟 150ms × 8 目标；3 worker 并行约 1.4s，串行波次应 >3.5s
			//（阈值 2200ms 介于两者之间；peak 断言保留 [1,3] 上限，防串行/无界退化）
			if elapsed > 2200*time.Millisecond {
				t.Fatalf("并行安装应 3 路并发下载，8×150ms 实际耗时 %s（串行应 >3.5s）", elapsed)
			}
		})
	}
}

// parseSyntheticProvider 造一个 JSON 索引 + tar.gz 产物 + gnu-sums 校验和的合成工具清单（每工具唯一 id/bin）。
func parseSyntheticProvider(t *testing.T, base, id string) *provider.Provider {
	t.Helper()
	toml := fmt.Sprintf(`id = %[1]q
display = "Synthetic"
kind = "binary"

[index]
kind = "json"
[index.urls]
default = "%[2]s/%[1]s/index.json"
cn = "%[2]s/%[1]s/index.json"

[artifact]
[artifact.urls]
default = "%[2]s/%[1]s/v{version}/%[1]s-{platform}.{ext}"
cn = "%[2]s/%[1]s/v{version}/%[1]s-{platform}.{ext}"
[artifact.ext]
darwin = "tar.gz"
linux = "tar.gz"
windows = "zip"
[artifact.platform]
darwin-arm64 = "darwin-arm64"
darwin-amd64 = "darwin-x64"
linux-amd64 = "linux-x64"
linux-arm64 = "linux-arm64"
windows-amd64 = "win-x64"

[checksum]
format = "gnu-sums"
mode = "tofu-then-verify"
[checksum.urls]
default = "%[2]s/%[1]s/v{version}/SHASUMS256.txt"
cn = "%[2]s/%[1]s/v{version}/SHASUMS256.txt"

[layout]
strip = 1
bins = ["%[1]s"]
`, id, base)
	p, err := provider.Parse([]byte(toml))
	if err != nil {
		t.Fatalf("合成清单非法: %v", err)
	}
	return p
}
