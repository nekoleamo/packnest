package fetch

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/packnest/packnest/internal/coded"
	"github.com/packnest/packnest/internal/paths"
)

func TestHead(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodHead {
			t.Errorf("method = %s，期望 HEAD", r.Method)
		}
		w.Header().Set("Accept-Ranges", "bytes")
		w.Header().Set("ETag", `"abc"`)
		w.Header().Set("Content-Length", "42")
	}))
	defer srv.Close()

	res, err := New().Head(context.Background(), srv.URL+"/node")
	if err != nil {
		t.Fatalf("Head: %v", err)
	}
	if res.Status != 200 || res.AcceptRanges != "bytes" || res.ETag != `"abc"` || res.ContentLength != 42 {
		t.Fatalf("Head 结果异常: %+v", res)
	}
}

func TestHead404Permanent(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	defer srv.Close()

	_, err := New().Head(context.Background(), srv.URL)
	var se *StatusError
	if !errors.As(err, &se) || !se.Permanent() || se.Code != 404 {
		t.Fatalf("期望 404 Permanent 错误，得到 %v", err)
	}
}

func TestGetRetries5xx(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if atomic.AddInt32(&hits, 1) < 3 {
			http.Error(w, "boom", http.StatusBadGateway)
			return
		}
		fmt.Fprint(w, "ok")
	}))
	defer srv.Close()

	body, err := New().Get(context.Background(), srv.URL)
	if err != nil {
		t.Fatalf("Get: %v", err)
	}
	if string(body) != "ok" {
		t.Fatalf("body = %q", body)
	}
	if got := atomic.LoadInt32(&hits); got != 3 {
		t.Fatalf("请求次数 = %d，期望 3（1 次 + 2 次重试）", got)
	}
}

func TestGetNoRetryOn404(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		http.NotFound(w, r)
	}))
	defer srv.Close()

	if _, err := New().Get(context.Background(), srv.URL); err == nil {
		t.Fatal("期望失败")
	}
	if got := atomic.LoadInt32(&hits); got != 1 {
		t.Fatalf("4xx 不该重试，请求次数 = %d", got)
	}
}

func TestOfflineBlocksRequests(t *testing.T) {
	c := New()
	c.Offline = true
	if _, err := c.Get(context.Background(), "http://127.0.0.1:1/x"); !errors.Is(err, ErrOffline) {
		t.Fatalf("期望 ErrOffline，得到 %v", err)
	}
	if _, err := c.Head(context.Background(), "http://127.0.0.1:1/x"); !errors.Is(err, ErrOffline) {
		t.Fatalf("期望 ErrOffline，得到 %v", err)
	}
	if _, err := c.Download(context.Background(), "http://127.0.0.1:1/x", "/tmp/nope"); !errors.Is(err, ErrOffline) {
		t.Fatalf("期望 ErrOffline，得到 %v", err)
	}
}

func TestGetIndexUsesTTL(t *testing.T) {
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.Header().Set("ETag", `"v1"`)
		if r.Header.Get("If-None-Match") == `"v1"` {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		fmt.Fprint(w, `{"versions":["1.0.0"]}`)
	}))
	defer srv.Close()

	dir := t.TempDir()
	bodyPath := filepath.Join(dir, "index.json")
	metaPath := filepath.Join(dir, "index.meta.json")
	now := time.Now()
	c := New()
	c.Now = func() time.Time { return now }

	res, err := c.GetIndex(context.Background(), srv.URL, bodyPath, metaPath, time.Hour)
	if err != nil {
		t.Fatalf("GetIndex: %v", err)
	}
	if res.FromCache || string(res.Body) != `{"versions":["1.0.0"]}` {
		t.Fatalf("首次应回源: %+v", res)
	}

	// TTL 内：不发请求。
	res, err = c.GetIndex(context.Background(), srv.URL, bodyPath, metaPath, time.Hour)
	if err != nil || !res.FromCache {
		t.Fatalf("TTL 内应命中缓存: %+v %v", res, err)
	}
	if got := atomic.LoadInt32(&hits); got != 1 {
		t.Fatalf("TTL 内不应再请求，请求次数 = %d", got)
	}

	// TTL 过期 + 304：仍是缓存，元数据刷新。
	now = now.Add(2 * time.Hour)
	res, err = c.GetIndex(context.Background(), srv.URL, bodyPath, metaPath, time.Hour)
	if err != nil || !res.NotModified {
		t.Fatalf("应走 304: %+v %v", res, err)
	}
	if res.Meta.FetchedAt != now {
		t.Fatalf("304 后应刷新 FetchedAt，得到 %v", res.Meta.FetchedAt)
	}
}

func TestGetIndexFallsBackToStale(t *testing.T) {
	var down int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if atomic.LoadInt32(&down) == 1 {
			http.Error(w, "down", http.StatusServiceUnavailable)
			return
		}
		fmt.Fprint(w, `{"versions":["2.0.0"]}`)
	}))
	defer srv.Close()

	dir := t.TempDir()
	bodyPath := filepath.Join(dir, "index.json")
	metaPath := filepath.Join(dir, "index.meta.json")
	now := time.Now()
	c := New()
	c.Now = func() time.Time { return now }
	if _, err := c.GetIndex(context.Background(), srv.URL, bodyPath, metaPath, time.Hour); err != nil {
		t.Fatalf("首次: %v", err)
	}
	atomic.StoreInt32(&down, 1)
	now = now.Add(3 * time.Hour)
	res, err := c.GetIndex(context.Background(), srv.URL, bodyPath, metaPath, time.Hour)
	if err != nil {
		t.Fatalf("应回退过期缓存而不是报错: %v", err)
	}
	if !res.Stale || string(res.Body) != `{"versions":["2.0.0"]}` {
		t.Fatalf("期望 stale 缓存: %+v", res)
	}
}

func TestGetIndexOfflineWithoutCache(t *testing.T) {
	dir := t.TempDir()
	if _, err := New().GetIndex(context.Background(), "http://127.0.0.1:1/x",
		filepath.Join(dir, "i.json"), filepath.Join(dir, "i.meta.json"), time.Hour); err == nil {
		t.Fatal("离线且无缓存应报错")
	}
	c := New()
	c.Offline = true
	if _, err := c.GetIndex(context.Background(), "http://127.0.0.1:1/x",
		filepath.Join(dir, "i.json"), filepath.Join(dir, "i.meta.json"), time.Hour); !errors.Is(err, ErrOffline) {
		t.Fatalf("期望 ErrOffline，得到 %v", err)
	}
}

func TestDownloadResumes(t *testing.T) {
	payload := []byte("0123456789abcdefghij")
	var ranges []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ranges = append(ranges, r.Header.Get("Range"))
		http.ServeContent(w, r, "node.tar.gz", time.Now(), newSeeker(payload))
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "node.tar.gz")
	// 预置半截 .part + meta，模拟上次中断。
	if err := os.WriteFile(dst+".part", payload[:8], 0o644); err != nil {
		t.Fatal(err)
	}
	if err := writePartMeta(dst+".part.meta", partMeta{URL: srv.URL, Size: int64(len(payload))}); err != nil {
		t.Fatal(err)
	}

	n, err := New().Download(context.Background(), srv.URL, dst)
	if err != nil {
		t.Fatalf("Download: %v", err)
	}
	if n != int64(len(payload)) {
		t.Fatalf("下载字节 = %d，期望 %d", n, len(payload))
	}
	got, err := os.ReadFile(dst)
	if err != nil || string(got) != string(payload) {
		t.Fatalf("产物内容不符: %q %v", got, err)
	}
	if len(ranges) == 0 || ranges[0] != "bytes=8-" {
		t.Fatalf("应带 Range 续传，实际 %v", ranges)
	}
	if _, err := os.Stat(dst + ".part"); !os.IsNotExist(err) {
		t.Fatal("完成后 .part 应被清理")
	}
}

func TestDownloadNoRangeFallback(t *testing.T) {
	payload := []byte("abcdefghij")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// 忽略 Range，永远全量返回 200。
		w.Header().Set("Content-Length", fmt.Sprint(len(payload)))
		w.Write(payload)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.zip")
	if err := os.WriteFile(dst+".part", []byte("junkjunk"), 0o644); err != nil {
		t.Fatal(err)
	}
	n, err := New().Download(context.Background(), srv.URL, dst)
	if err != nil {
		t.Fatalf("Download: %v", err)
	}
	if n != int64(len(payload)) {
		t.Fatalf("字节 = %d", n)
	}
	got, _ := os.ReadFile(dst)
	if string(got) != string(payload) {
		t.Fatalf("不支持 Range 时应全量重下，得到 %q", got)
	}
}

func TestDownloadTruncatedFails(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "100")
		w.Write([]byte("short"))
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tgz")
	if _, err := New().Download(context.Background(), srv.URL, dst); err == nil {
		t.Fatal("截断的产物应报错")
	}
	if _, err := os.Stat(dst); !os.IsNotExist(err) {
		t.Fatal("失败后不应留下成品文件")
	}
}

func TestDownload416DiscardsPart(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tgz")
	if err := os.WriteFile(dst+".part", []byte("xyz"), 0o644); err != nil {
		t.Fatalf("夹具写 .part 失败: %v", err)
	}
	if _, err := os.Stat(dst + ".part"); err != nil {
		t.Fatalf(".part 夹具不存在: %v", err)
	}
	if _, err := New().Download(context.Background(), srv.URL, dst); err == nil {
		t.Fatal("416 应报错")
	}
	if _, err := os.Stat(dst + ".part"); !os.IsNotExist(err) {
		t.Fatal("416 后 .part 应作废")
	}
}

func TestParseContentRangeTotal(t *testing.T) {
	cases := map[string]struct {
		total int64
		ok    bool
	}{
		"bytes 8-19/20": {20, true},
		"bytes 0-0/1":   {1, true},
		"":              {0, false},
		"garbage":       {0, false},
		"bytes 1-2/*":   {0, false},
	}
	for in, want := range cases {
		got, ok := parseContentRangeTotal(in)
		if ok != want.ok || got != want.total {
			t.Errorf("parseContentRangeTotal(%q) = %d/%v，期望 %d/%v", in, got, ok, want.total, want.ok)
		}
	}
}

type seeker struct {
	data []byte
	pos  int64
}

func newSeeker(b []byte) *seeker { return &seeker{data: b} }

func (s *seeker) Read(p []byte) (int, error) {
	if s.pos >= int64(len(s.data)) {
		return 0, io.EOF
	}
	n := copy(p, s.data[s.pos:])
	s.pos += int64(n)
	return n, nil
}

func (s *seeker) Seek(offset int64, whence int) (int64, error) {
	switch whence {
	case 0:
		s.pos = offset
	case 1:
		s.pos += offset
	case 2:
		s.pos = int64(len(s.data)) + offset
	}
	return s.pos, nil
}

func TestStatusErrorMessage(t *testing.T) {
	e := &StatusError{URL: "https://x/y", Code: 404}
	if !strings.Contains(e.Error(), "404") || strings.Contains(e.Error(), "(") {
		t.Fatalf("无 reason 时消息异常: %q", e.Error())
	}
	e.Reason = "Not Found"
	if !strings.Contains(e.Error(), "Not Found") {
		t.Fatalf("有 reason 时应带上: %q", e.Error())
	}
	if (&StatusError{Code: 429}).Permanent() {
		t.Fatal("429 应可重试")
	}
	if (&StatusError{Code: 500}).Permanent() {
		t.Fatal("5xx 应可重试")
	}
	if !(&StatusError{Code: 400}).Permanent() {
		t.Fatal("400 不该重试")
	}
}

func TestClientDefaults(t *testing.T) {
	c := &Client{Retries: -1}
	if c.retries() != 0 {
		t.Fatal("负重试次数应为 0")
	}
	if c.now().IsZero() {
		t.Fatal("now 应有默认实现")
	}
	if DefaultRetries != 2 {
		t.Fatal("默认单源最多重试 2 次（方案 §6.3）")
	}
}

// 原子落盘只有一份实现（internal/paths）：自动建父目录，失败不留 .tmp。
func TestWriteFileAtomic(t *testing.T) {
	target := filepath.Join(t.TempDir(), "no-such-dir", "x.json")
	if err := paths.WriteAtomic(target, []byte("{}")); err != nil {
		t.Fatalf("应自动建父目录: %v", err)
	}
	if data, err := os.ReadFile(target); err != nil || string(data) != "{}" {
		t.Fatalf("写入内容不符: %q %v", data, err)
	}
	// 目标是个目录 → rename 失败，且不留临时文件
	dir := t.TempDir()
	if err := paths.WriteAtomic(dir, []byte("{}")); err == nil {
		t.Fatal("目标是目录应报错")
	}
	if _, err := os.Stat(dir + ".tmp"); !os.IsNotExist(err) {
		t.Fatal("失败应清掉 .tmp")
	}
}

func TestDownloadContentRangeMismatch(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Range", "bytes 8-19/999")
		w.WriteHeader(http.StatusPartialContent)
		_, _ = w.Write([]byte("xyz"))
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tar.gz")
	if err := os.WriteFile(dst+".part", []byte("12345678"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := writePartMeta(dst+".part.meta", partMeta{URL: srv.URL, Size: 20}); err != nil {
		t.Fatal(err)
	}
	if _, err := New().Download(context.Background(), srv.URL, dst); err == nil {
		t.Fatal("Content-Range 不一致应作废重下并报错")
	}
}

func TestDownloadIgnoresForeignPartMeta(t *testing.T) {
	payload := bytes.Repeat([]byte("z"), 32)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "" {
			t.Errorf("meta 属于别的 URL，不该续传，得到 Range=%q", r.Header.Get("Range"))
		}
		http.ServeContent(w, r, "x", time.Now(), bytes.NewReader(payload))
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tar.gz")
	if err := os.WriteFile(dst+".part", bytes.Repeat([]byte("y"), 16), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := writePartMeta(dst+".part.meta", partMeta{URL: "http://other/x", Size: 32}); err != nil {
		t.Fatal(err)
	}
	n, err := New().Download(context.Background(), srv.URL, dst)
	if err != nil || n != int64(len(payload)) {
		t.Fatalf("应全量重下: %d/%v", n, err)
	}
	got, _ := os.ReadFile(dst)
	if !bytes.Equal(got, payload) {
		t.Fatal("内容不符")
	}
}

func TestDownloadServerError(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tgz")
	if _, err := New().Download(context.Background(), srv.URL, dst); err == nil {
		t.Fatal("5xx 重试耗尽后应报错")
	}
}

func TestGetIndexBodyWriteError(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{}`)
	}))
	defer srv.Close()

	dir := t.TempDir()
	blocker := filepath.Join(dir, "blocker")
	if err := os.WriteFile(blocker, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	_, err := New().GetIndex(context.Background(), srv.URL,
		filepath.Join(blocker, "i.json"), filepath.Join(blocker, "i.meta.json"), 0)
	if err == nil {
		t.Fatal("缓存目录无法创建时应报错")
	}
}

func TestDownloadProgressCallback(t *testing.T) {
	payload := []byte("0123456789abcdef")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "x", time.Now(), bytes.NewReader(payload))
	}))
	defer srv.Close()

	var calls int
	var lastDone int64
	c := New()
	c.Progress = func(done, total int64) {
		calls++
		lastDone = done
	}
	dir := t.TempDir()
	if _, err := c.Download(context.Background(), srv.URL, filepath.Join(dir, "x.bin")); err != nil {
		t.Fatalf("Download: %v", err)
	}
	if calls == 0 {
		t.Fatal("应回调进度")
	}
	if lastDone != int64(len(payload)) {
		t.Fatalf("最后一次进度应是总字节 %d，得到 %d", len(payload), lastDone)
	}
}

func TestDownloadProgressNilSafe(t *testing.T) {
	// 没设 Progress 时不该 panic（progressReader 只在设置了才启用）
	payload := []byte("abc")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write(payload)
	}))
	defer srv.Close()
	if _, err := New().Download(context.Background(), srv.URL, filepath.Join(t.TempDir(), "x")); err != nil {
		t.Fatalf("Download: %v", err)
	}
}

// 半成品被清掉、只剩 meta 时，旧的大小记录不能让新下载假报"大小不符"。
func TestDownloadIgnoresStalePartMeta(t *testing.T) {
	payload := []byte("0123456789")
	// 故意不给 Content-Length（chunked）：这样"未知长度"分支才是被考的那条路径。
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(payload[:4])
		w.(http.Flusher).Flush()
		_, _ = w.Write(payload[4:])
	}))
	defer srv.Close()

	dir := t.TempDir()
	dst := filepath.Join(dir, "x.tar.gz")
	// meta 说上次下到 500 字节（半截文件已经被清扫掉了）。
	if err := writePartMeta(dst+".part.meta", partMeta{URL: srv.URL, Size: 500}); err != nil {
		t.Fatal(err)
	}
	n, err := New().Download(context.Background(), srv.URL, dst)
	if err != nil {
		t.Fatalf("残留 meta 不该导致失败: %v", err)
	}
	if n != int64(len(payload)) {
		t.Fatalf("字节 = %d，期望 %d", n, len(payload))
	}
	if got, _ := os.ReadFile(dst); string(got) != string(payload) {
		t.Fatalf("产物内容不符: %q", got)
	}
}

// 索引拉取必须有总超时：慢源（npm registry 元数据可能有几十 MB）不能把命令挂死。
func TestGetIndexTimeout(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "100")
		w.WriteHeader(200)
		if f, ok := w.(http.Flusher); ok {
			_, _ = w.Write([]byte("{"))
			f.Flush()
		}
		time.Sleep(2 * time.Second) // 卡住不返回
	}))
	defer srv.Close()

	c := New()
	c.IndexTimeout = 150 * time.Millisecond
	dir := t.TempDir()
	start := time.Now()
	_, err := c.GetIndex(context.Background(), srv.URL+"/idx", filepath.Join(dir, "b.json"), filepath.Join(dir, "m.json"), time.Hour)
	if err == nil {
		t.Fatal("慢源应超时报错，而不是挂住")
	}
	// E1：内部包只给码 + 参数；"超时"这句人话由 cmd/pk/present 渲染
	if ce, ok := coded.Of(err); !ok || ce.Code != CodeIndexTimeout {
		t.Fatalf("应是 fetch.index_timeout: %v", err)
	}
	if elapsed := time.Since(start); elapsed > 3*time.Second {
		t.Fatalf("超时没有生效，耗时 %s", elapsed)
	}
}

// registry 索引要带 abbreviated Accept 头（25MB 完整元数据 → 2MB）。
func TestGetIndexAcceptHeader(t *testing.T) {
	var got string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r.Header.Get("Accept")
		_, _ = w.Write([]byte(`{"versions":{}}`))
	}))
	defer srv.Close()

	c := New()
	dir := t.TempDir()
	if _, err := c.GetIndexAccept(context.Background(), srv.URL+"/npm", filepath.Join(dir, "b.json"), filepath.Join(dir, "m.json"), time.Hour, "application/vnd.npm.install-v1+json"); err != nil {
		t.Fatal(err)
	}
	if got != "application/vnd.npm.install-v1+json" {
		t.Fatalf("Accept = %q", got)
	}
}

// TestCheckRedirect：https → http 的降级重定向必须拒绝（中间人可以整段替换产物），同时限重定向上限。
func TestCheckRedirect(t *testing.T) {
	mk := func(raw string) *http.Request {
		req, err := http.NewRequest(http.MethodGet, raw, nil)
		if err != nil {
			t.Fatal(err)
		}
		return req
	}
	httpsReq := func() []*http.Request { return []*http.Request{mk("https://a.example/x")} }

	if err := checkRedirect(mk("https://b.example/x"), httpsReq()); err != nil {
		t.Fatalf("https → https 应放行: %v", err)
	}
	if err := checkRedirect(mk("http://b.example/x"), httpsReq()); err == nil {
		t.Fatal("https → http 的降级重定向应被拒绝")
	}
	// 本来就是 http（内网 PK_ALLOW_HTTP 场景）：不进行降级判定
	if err := checkRedirect(mk("http://b.example/x"), []*http.Request{mk("http://a.example/x")}); err != nil {
		t.Fatalf("http → http 不该拦: %v", err)
	}
	hop := make([]*http.Request, 10)
	for i := range hop {
		hop[i] = mk("https://hop.example/x")
	}
	if err := checkRedirect(mk("https://b.example/x"), hop); err == nil {
		t.Fatal("超过 10 次重定向应报错")
	}
}

// TestMetaWriteFailures：索引 meta / 分片 meta 写不进时要把错误抛出来（否则"缓存以为写好了"）。
// 手法：把目标路径做成目录 → rename 到目录上必失败。
func TestMetaWriteFailures(t *testing.T) {
	dir := t.TempDir()
	p1 := filepath.Join(dir, "index.meta.json")
	if err := os.MkdirAll(p1, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := writeIndexMeta(p1, IndexMeta{URL: "https://x", FetchedAt: time.Now()}); err == nil {
		t.Fatal("索引 meta 写进目录应报错")
	}
	p2 := filepath.Join(dir, "part.meta.json")
	if err := os.MkdirAll(p2, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := writePartMeta(p2, partMeta{ETag: "x"}); err == nil {
		t.Fatal("分片 meta 写进目录应报错")
	}
}

// TestGetIndexOfflineNoCache：离线且没缓存 → 明确报错（不能假装"索引是空的"）。
func TestGetIndexOfflineNoCache(t *testing.T) {
	c := New()
	c.Offline = true
	dir := t.TempDir()
	_, err := c.GetIndex(context.Background(), "https://example.invalid/x", filepath.Join(dir, "b.json"), filepath.Join(dir, "m.json"), time.Hour)
	if err == nil {
		t.Fatal("离线无缓存应报错")
	}
}

// TestGetOnceErrors：URL 非法 → 构造请求失败；4xx/5xx → StatusError（带状态码与原因）。
func TestGetOnceErrors(t *testing.T) {
	c := New()
	if _, err := c.getOnce(context.Background(), "://bad-url"); err == nil {
		t.Fatal("非法 URL 应报错")
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(500)
	}))
	defer srv.Close()
	_, err := c.getOnce(context.Background(), srv.URL)
	var se *StatusError
	if !errors.As(err, &se) || se.Code != 500 {
		t.Fatalf("5xx 应报 StatusError(500): %v", err)
	}
}

// TestFetchShardRejectsNon206：分段请求必须拿到 206（200 = 源不支持 Range，必须当场退回单流）。
func TestFetchShardRejectsNon206(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(200) // 故意不回 206
		_, _ = w.Write([]byte("full body"))
	}))
	defer srv.Close()
	c := New()
	var done int64
	n, err := c.fetchShard(context.Background(), srv.Client(), srv.URL, filepath.Join(t.TempDir(), "p"), 0, 4, &done, 9, nil)
	if err == nil || n != 0 {
		t.Fatalf("非 206 必须失败: n=%d err=%v", n, err)
	}
	var se *StatusError
	if !errors.As(err, &se) || se.Code != 200 {
		t.Fatalf("应报 StatusError(200): %v", err)
	}
}

// TestGetConditionalBranches：非法 URL / 永久 4xx（不重试）/ 304（用缓存）/ 5xx（重试后失败）。
func TestGetConditionalBranches(t *testing.T) {
	c := New()
	c.Retries = 0
	if _, _, _, err := c.getConditional(context.Background(), "://bad", IndexMeta{}, false, ""); err == nil {
		t.Fatal("非法 URL 应报错")
	}
	for _, code := range []int{404, 503} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(code)
		}))
		_, _, _, err := c.getConditional(context.Background(), srv.URL, IndexMeta{}, false, "")
		var se *StatusError
		if !errors.As(err, &se) || se.Code != code {
			t.Fatalf("%d 应报 StatusError: %v", code, err)
		}
		srv.Close()
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("If-None-Match") != `"v1"` {
			t.Errorf("应带上 If-None-Match，实际 %q", r.Header.Get("If-None-Match"))
		}
		w.WriteHeader(http.StatusNotModified)
	}))
	defer srv.Close()
	body, status, _, err := c.getConditional(context.Background(), srv.URL, IndexMeta{ETag: `"v1"`}, true, "application/json")
	if err != nil || status != http.StatusNotModified || body != nil {
		t.Fatalf("304 应返回空 body + 状态码: body=%q status=%d err=%v", body, status, err)
	}
}
