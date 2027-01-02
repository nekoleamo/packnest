package mirror

import (
	"context"
	"fmt"
	"github.com/packnest/packnest/internal/coded"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/packnest/packnest/internal/fetch"
)

func TestProfilesAndNames(t *testing.T) {
	names := Names()
	if names[0] != AutoProfile {
		t.Fatalf("auto 应排首位: %v", names)
	}
	for _, want := range []string{"default", "cn", "tuna", "aliyun", "ustc"} {
		found := false
		for _, n := range names {
			if n == want {
				found = true
			}
		}
		if !found {
			t.Errorf("缺少档位 %q: %v", want, names)
		}
	}
	for _, p := range Profiles() {
		if p.Registry == "" || p.GoProxy == "" || p.PipIndex == "" || p.Display == "" {
			t.Errorf("档位 %q 字段不全: %+v", p.Name, p)
		}
	}
}

func TestGetProfile(t *testing.T) {
	if p, err := Get(""); err != nil || p.Name != AutoProfile {
		t.Fatalf("空名应解析为 auto: %+v %v", p, err)
	}
	if p, err := Get("AUTO"); err != nil || p.Name != AutoProfile {
		t.Fatalf("auto 应大小写不敏感: %+v %v", p, err)
	}
	p, err := Get("cn")
	if err != nil || p.Registry != "https://registry.npmmirror.com" {
		t.Fatalf("cn 档: %+v %v", p, err)
	}
	if _, err := Get("nope"); err == nil {
		t.Fatal("未知档应报错")
	}
}

func TestChainOrder(t *testing.T) {
	chain := Chain("cn")
	if chain[0] != "cn" {
		t.Fatalf("首选档应在最前: %v", chain)
	}
	if chain[len(chain)-1] != "default" {
		t.Fatalf("官方源应最后: %v", chain)
	}
	if len(chain) != len(Profiles()) {
		t.Fatalf("回退链应覆盖全部档位: %v", chain)
	}
	if got := Chain("auto")[0]; got != "cn" {
		t.Fatalf("auto 默认走 cn，得到 %q", got)
	}
	if got := Chain("")[0]; got != "cn" {
		t.Fatalf("空档默认走 cn，得到 %q", got)
	}
}

func TestPickURLs(t *testing.T) {
	templates := map[string]string{
		"default": "https://nodejs.org/dist/index.json",
		"cn":      "https://registry.npmmirror.com/-/binary/node/index.json",
		"tuna":    "https://mirrors.tuna.tsinghua.edu.cn/nodejs-release/index.json",
		"aliyun":  "https://mirrors.aliyun.com/nodejs-release/index.json",
		"ustc":    "",
	}
	urls := PickURLs(templates, Chain("cn"))
	if urls[0] != templates["cn"] {
		t.Fatalf("首选应是 cn: %v", urls)
	}
	if urls[len(urls)-1] != templates["default"] {
		t.Fatalf("官方源应在最后: %v", urls)
	}
	for _, u := range urls {
		if u == "" {
			t.Fatalf("空模板不该进入候选: %v", urls)
		}
	}
	// 自定义内网档不在回退链里，也必须兜底追加（PK_MIRROR 场景）。
	templates["intranet"] = "http://nexus.local/node/index.json"
	urls = PickURLs(templates, Chain("cn"))
	if got := urls[len(urls)-1]; got != templates["intranet"] {
		t.Fatalf("自定义内网档必须排最后（default 之后）: %v", urls)
	}
	found := false
	for _, u := range urls {
		if u == templates["intranet"] {
			found = true
		}
	}
	if !found {
		t.Fatalf("自定义档应出现在候选里: %v", urls)
	}
}

func TestPickURLsDedup(t *testing.T) {
	same := "https://registry.npmmirror.com/x"
	urls := PickURLs(map[string]string{"cn": same, "tuna": same}, Chain("cn"))
	if len(urls) != 1 {
		t.Fatalf("相同 URL 应去重: %v", urls)
	}
}

func TestProbeOneOKAndFail(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/bad" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Length", "1")
	}))
	defer srv.Close()

	p := &Prober{Client: fetch.New()}
	ok := p.ProbeOne(context.Background(), srv.URL+"/index.json")
	if !ok.OK || ok.Status != 200 {
		t.Fatalf("应探测成功: %+v", ok)
	}
	bad := p.ProbeOne(context.Background(), srv.URL+"/bad")
	if bad.OK || bad.Status != 404 || bad.Err == "" {
		t.Fatalf("404 应判定失败: %+v", bad)
	}
}

func TestProbeTimeout(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(300 * time.Millisecond)
	}))
	defer srv.Close()

	p := &Prober{Client: fetch.New(), Timeout: 30 * time.Millisecond}
	r := p.ProbeOne(context.Background(), srv.URL)
	if r.OK {
		t.Fatalf("超时应失败: %+v", r)
	}
}

func TestProbeCacheTTL(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
	}))
	defer srv.Close()

	now := time.Now()
	p := &Prober{
		Client: fetch.New(),
		Path:   filepath.Join(t.TempDir(), "probe.json"),
		TTL:    DefaultTTL,
		Now:    func() time.Time { return now },
	}
	urls := []string{srv.URL + "/a", srv.URL + "/b"}
	if _, err := p.Select(context.Background(), urls); err != nil {
		t.Fatalf("Select: %v", err)
	}
	first := atomic.LoadInt32(&hits)
	// 6h 内再选：不发请求。
	if _, err := p.Select(context.Background(), urls); err != nil {
		t.Fatalf("Select 第二次: %v", err)
	}
	if got := atomic.LoadInt32(&hits); got != first {
		t.Fatalf("TTL 内不应再探测：%d → %d", first, got)
	}
	// 过期后重新探测（首选项失败则回退）。
	now = now.Add(DefaultTTL + time.Minute)
	if _, err := p.Select(context.Background(), []string{srv.URL + "/gone", srv.URL + "/a"}); err != nil {
		t.Fatalf("过期后应重新探测并回退: %v", err)
	}
}

func TestSelectFallsBack(t *testing.T) {
	var good int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/good" {
			atomic.AddInt32(&good, 1)
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()

	p := &Prober{Client: fetch.New(), Path: filepath.Join(t.TempDir(), "probe.json")}
	res, err := p.Select(context.Background(), []string{srv.URL + "/dead", srv.URL + "/good"})
	if err != nil {
		t.Fatalf("应回退到可用源: %v", err)
	}
	if res.URL != srv.URL+"/good" || atomic.LoadInt32(&good) != 1 {
		t.Fatalf("回退结果异常: %+v", res)
	}
}

func TestSelectAllFail(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	defer srv.Close()

	p := &Prober{Client: fetch.New()}
	_, err := p.Select(context.Background(), []string{srv.URL + "/a", srv.URL + "/b"})
	if err == nil {
		t.Fatal("全部失败应报错")
	}
	if ce, ok := coded.Of(err); !ok || ce.Code != CodeAllSourcesFailed {
		t.Fatalf("全部失败应是 mirror.all_sources_failed: %v", err)
	}
	if _, err := p.Select(context.Background(), nil); err == nil {
		t.Fatal("空候选应报错")
	}
}

func TestProbeAllParallelPersists(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer srv.Close()
	path := filepath.Join(t.TempDir(), "probe.json")
	p := &Prober{Client: fetch.New(), Path: path}
	results := p.Probe(context.Background(), []string{srv.URL + "/a", srv.URL + "/b", srv.URL + "/c"})
	if len(results) != 3 {
		t.Fatalf("应探测 3 个源: %v", results)
	}
	cache := p.Load()
	if len(cache.Results) != 3 {
		t.Fatalf("探测结果应落盘: %+v", cache)
	}
}

// Probe 并发上限：候选数远大于 probeWorkers 时并发封顶（不按 URL 数无界起 goroutine）。
func TestProbeBoundedConcurrency(t *testing.T) {
	var cur, peak int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&cur, 1)
		for {
			p := atomic.LoadInt32(&peak)
			if n <= p || atomic.CompareAndSwapInt32(&peak, p, n) {
				break
			}
		}
		time.Sleep(40 * time.Millisecond)
		atomic.AddInt32(&cur, -1)
	}))
	defer srv.Close()
	urls := make([]string, 0, 4*probeWorkers)
	for i := 0; i < 4*probeWorkers; i++ {
		urls = append(urls, fmt.Sprintf("%s/%d", srv.URL, i))
	}
	p := &Prober{Client: fetch.New(), Path: filepath.Join(t.TempDir(), "probe.json")}
	if got := p.Probe(context.Background(), urls); len(got) != len(urls) {
		t.Fatalf("应探测全部 %d 个源，得到 %d", len(urls), len(got))
	}
	if n := atomic.LoadInt32(&peak); n < 2 || n > probeWorkers {
		t.Fatalf("Probe 并发应在 [2,%d]，实际 %d", probeWorkers, n)
	}
}

func TestLoadCorruptCache(t *testing.T) {
	path := filepath.Join(t.TempDir(), "probe.json")
	if err := os.WriteFile(path, []byte("not json"), 0o644); err != nil {
		t.Fatal(err)
	}
	p := &Prober{Path: path}
	if cache := p.Load(); cache.Results == nil || len(cache.Results) != 0 {
		t.Fatalf("损坏缓存应视为空: %+v", cache)
	}
}

// probe.json 在用户目录里（Windows 编辑器可能加 UTF-8 BOM），带 BOM 也要能读回缓存。
func TestLoadCacheTrimUTF8BOM(t *testing.T) {
	path := filepath.Join(t.TempDir(), "probe.json")
	body := append([]byte("\xef\xbb\xbf"), []byte(`{"schema":1,"results":{"http://a/":{"url":"http://a/","ok":true}}}`)...)
	if err := os.WriteFile(path, body, 0o644); err != nil {
		t.Fatal(err)
	}
	cache := (&Prober{Path: path}).Load()
	if len(cache.Results) != 1 || !cache.Results["http://a/"].OK {
		t.Fatalf("带 BOM 的探测缓存应能读回: %+v", cache)
	}
}

// Localized 挑语言：英文列缺了就退回中文（--json 的 display/note 永远是中文）。
func TestProfileLocalized(t *testing.T) {
	p, err := Get("cn")
	if err != nil {
		t.Fatal(err)
	}
	if zh, note := p.Localized(false); zh != p.Display || note != p.Note {
		t.Fatalf("中文档应原样返回: %q / %q", zh, note)
	}
	en, noteEN := p.Localized(true)
	if en != p.DisplayEN || noteEN != p.NoteEN {
		t.Fatalf("英文档应用 DisplayEN/NoteEN: %q / %q", en, noteEN)
	}
	// 没有英文列的档位（用户自定义档）退回中文，不留空
	bare := Profile{Display: "自定义", Note: "说明"}
	if en, note := bare.Localized(true); en != "自定义" || note != "说明" {
		t.Fatalf("缺英文列应退回中文: %q / %q", en, note)
	}
}

// 只判"要不要给建议"，句子在 cmd/pk（internal 不写界面文案）。
func TestDescribeFailureHint(t *testing.T) {
	if !needsProxyAdvice(errString("dial tcp: lookup x: no such host")) {
		t.Fatal("DNS 失败应给换档/查代理建议")
	}
	if needsProxyAdvice(errString("boom")) {
		t.Fatal("普通错误不该给建议")
	}
}

type errString string

func (e errString) Error() string { return string(e) }

func TestDetectAbroadPrefersOfficial(t *testing.T) {
	official := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer official.Close()
	var cnHits int32
	cn := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&cnHits, 1)
	}))
	defer cn.Close()

	p := &Prober{Client: fetch.New()}
	profile, _, err := Detect(context.Background(), p, official.URL, cn.URL)
	if err != nil || profile != "default" {
		t.Fatalf("官方源可用时应选 default: %q %v", profile, err)
	}
	if atomic.LoadInt32(&cnHits) != 0 {
		t.Fatalf("官方源可用时不该再探国内源（多花一次请求）: %d", cnHits)
	}
}

func TestDetectChinaFallsBackToCN(t *testing.T) {
	dead := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "blocked", http.StatusServiceUnavailable)
	}))
	defer dead.Close()
	cn := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer cn.Close()

	profile, res, err := Detect(context.Background(), &Prober{Client: fetch.New()}, dead.URL, cn.URL)
	if err != nil || profile != "cn" || !res.OK {
		t.Fatalf("官方源挂了应回落到 cn: %q %+v %v", profile, res, err)
	}
}

func TestDetectBothDown(t *testing.T) {
	dead := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "x", http.StatusServiceUnavailable)
	}))
	defer dead.Close()
	_, _, err := Detect(context.Background(), &Prober{Client: fetch.New()}, dead.URL, dead.URL)
	// E1：内部包只给码 + 参数；"用 PK_MIRROR 指向内网源"这句建议由 cmd/pk/present 渲染
	if ce, ok := coded.Of(err); !ok || ce.Code != CodeBothUnreachable {
		t.Fatalf("全挂应是 mirror.both_unreachable: %v", err)
	}
	if _, _, err := Detect(context.Background(), &Prober{Client: fetch.New()}, "", ""); err == nil {
		t.Fatal("没有候选应报错")
	}
}

func TestCachedProfile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "probe.json")
	now := time.Now()
	p := &Prober{Client: fetch.New(), Path: path, Now: func() time.Time { return now }}
	ok := p.ProbeOne(context.Background(), "http://127.0.0.1:1/cn")
	cache := p.Load()
	cache.Results["http://127.0.0.1:1/cn"] = Result{URL: "http://127.0.0.1:1/cn", OK: true, CheckedAt: now}
	cache.Results["x"] = ok
	_ = p.Save(cache)

	if got := CachedProfile(&Prober{Path: path, Now: func() time.Time { return now }}, "http://official", "http://127.0.0.1:1/cn", now, time.Hour); got != "cn" {
		t.Fatalf("缓存里 cn 可用时应返回 cn，得到 %q", got)
	}
	// 过期就不认
	later := now.Add(48 * time.Hour)
	if got := CachedProfile(&Prober{Path: path, Now: func() time.Time { return later }}, "http://official", "http://127.0.0.1:1/cn", later, time.Hour); got != "" {
		t.Fatalf("过期缓存不该被采用，得到 %q", got)
	}
	if ProfileOf(AutoProfile) != "" || ProfileOf("") != "" || ProfileOf("cn") != "cn" {
		t.Fatal("ProfileOf 归一化错误")
	}
}
