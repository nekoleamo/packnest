// Package fetch 是可注入的 HTTP 下载层（方案 §6.3）。
//
// 三条硬规则：
//  1. 客户端不是包级变量，必须经 Client 注入 —— 假镜像/故障注入的入口；
//  2. 断点续传用 .part + .part.meta（url/etag/size），Content-Range 不符即作废重下；
//  3. 不做长退避：单源最多重试 2 次（用户宁可切源，不可等 60s）。
package fetch

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/packnest/packnest/internal/coded"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/packnest/packnest/internal/paths"
	"github.com/packnest/packnest/internal/store"
)

// ErrOffline 表示 --offline 下试图访问网络。
var ErrOffline = coded.New(CodeOffline)

// 默认超时（方案 §6.3 第 3 条）。
const (
	DefaultConnectTimeout = 5 * time.Second
	DefaultHeaderTimeout  = 8 * time.Second
	DefaultRetries        = 2
	// DefaultIndexTimeout 是单次索引拉取的总超时（含读完 body）。
	// registry 元数据可能几十 MB，没有这个上限时遇到慢源会一直挂着（Windows 上实测过）。
	DefaultIndexTimeout = 45 * time.Second
)

// StatusError 表示 HTTP 状态非 2xx（可据此判定网络类失败，退出码 3）。
type StatusError struct {
	URL    string
	Code   int
	Reason string
}

// Error 是机器/日志形式（`url: HTTP 404 (Not Found)`），**不是**用户可见文案：
// 用户看到的是 `fetch.http_status` 的模板。创建点一律用 coded.Wrap 包上码，
// 这样 `errors.As(*StatusError)` 判退出码与码表渲染同时成立。
func (e *StatusError) Error() string {
	if e.Reason != "" {
		return fmt.Sprintf("%s: HTTP %d (%s)", e.URL, e.Code, e.Reason)
	}
	return fmt.Sprintf("%s: HTTP %d", e.URL, e.Code)
}

// Permanent 判断是否属于"重试也没用"的 4xx。
func (e *StatusError) Permanent() bool {
	return e.Code >= 400 && e.Code < 500 && e.Code != http.StatusTooManyRequests &&
		e.Code != http.StatusRequestTimeout
}

// Client 是可注入的下载客户端。
type Client struct {
	HTTP      *http.Client
	Retries   int
	UserAgent string
	// Offline 为 true 时任何请求立即返回 ErrOffline。
	Offline bool
	// Progress 在下载过程中被调用（done 已下载字节，total 总字节；未知时 total=0）。
	// 传 nil 就不回调（默认）。
	Progress func(done, total int64)
	// Now 可注入，用于 TTL 判断（测试不 sleep）。
	Now func() time.Time
	// IndexTimeout 是单次索引拉取的总超时；<=0 用 DefaultIndexTimeout。
	IndexTimeout time.Duration
	// Jobs 是多连接下载的并发段数（`pk install --jobs N` / PK_JOBS）：
	// 0 = 自适应（按产物大小取 2~8 段，默认）、1 = 强制单流、>1 = 固定段数。
	// 只在冷启动（没有 .part 续传现场）、服务器支持 Range、产物 ≥8MB 时生效。
	Jobs int
}

// New 返回带默认超时的客户端。
// checkRedirect 拒绝 https → http 的降级重定向：产物摘要是从校验源算出来的，
// 但链路被降级后，中间人可以整段替换（尤其是单校验源、本来就 weak 的产物）。
func checkRedirect(req *http.Request, via []*http.Request) error {
	if len(via) >= 10 {
		return coded.New(CodeTooManyRedirects)
	}
	for _, v := range via {
		if v.URL.Scheme == "https" && req.URL.Scheme != "https" {
			return coded.New(CodeDowngradeRedirect, req.URL.Scheme, req.URL.Host)
		}
	}
	return nil
}

func New() *Client {
	transport := &http.Transport{
		Proxy: http.ProxyFromEnvironment,
		DialContext: (&net.Dialer{
			Timeout:   DefaultConnectTimeout,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		TLSHandshakeTimeout:   DefaultConnectTimeout,
		ResponseHeaderTimeout: DefaultHeaderTimeout,
		ExpectContinueTimeout: time.Second,
		MaxIdleConnsPerHost:   4,
		IdleConnTimeout:       90 * time.Second,
		ForceAttemptHTTP2:     true,
	}
	return &Client{
		HTTP:      &http.Client{Transport: transport, CheckRedirect: checkRedirect},
		Retries:   DefaultRetries,
		UserAgent: "packnest/1 (cli)",
		Now:       time.Now,
	}
}

// HeadResult 是 HEAD 探测结果。
type HeadResult struct {
	URL           string
	Status        int
	ContentLength int64
	AcceptRanges  string
	ETag          string
	LastModified  string
	Elapsed       time.Duration
}

// Head 发 HEAD 请求（镜像探测用；不带 body，不计入下载量）。
func (c *Client) Head(ctx context.Context, url string) (HeadResult, error) {
	start := time.Now()
	if c.Offline {
		return HeadResult{}, offlineErr()
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, url, nil)
	if err != nil {
		return HeadResult{}, coded.Wrap(err, CodeRequest)
	}
	c.setHeaders(req)
	resp, err := c.do(req)
	if err != nil {
		return HeadResult{}, err
	}
	defer resp.Body.Close()
	res := HeadResult{
		URL:           url,
		Status:        resp.StatusCode,
		ContentLength: resp.ContentLength,
		AcceptRanges:  resp.Header.Get("Accept-Ranges"),
		ETag:          resp.Header.Get("ETag"),
		LastModified:  resp.Header.Get("Last-Modified"),
		Elapsed:       time.Since(start),
	}
	if resp.StatusCode >= 400 {
		stErr := &StatusError{URL: url, Code: resp.StatusCode, Reason: http.StatusText(resp.StatusCode)}
		return res, coded.Wrap(stErr, CodeHTTPStatus, url, resp.StatusCode)
	}
	return res, nil
}

// Get 取整个响应体（小文件：索引、校验和）。
func (c *Client) Get(ctx context.Context, url string) ([]byte, error) {
	if c.Offline {
		return nil, offlineErr()
	}
	var lastErr error
	for attempt := 0; attempt <= c.retries(); attempt++ {
		body, err := c.getOnce(ctx, url)
		if err == nil {
			return body, nil
		}
		lastErr = err
		var se *StatusError
		if errors.As(err, &se) && se.Permanent() {
			break
		}
	}
	return nil, lastErr
}

func (c *Client) getOnce(ctx context.Context, url string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, coded.Wrap(err, CodeRequest)
	}
	c.setHeaders(req)
	resp, err := c.do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 400 {
		return nil, &StatusError{URL: url, Code: resp.StatusCode, Reason: http.StatusText(resp.StatusCode)}
	}
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, coded.Wrap(err, CodeBodyRead)
	}
	return data, nil
}

// IndexMeta 是索引缓存元数据。
type IndexMeta struct {
	URL          string    `json:"url"`
	ETag         string    `json:"etag,omitempty"`
	LastModified string    `json:"last_modified,omitempty"`
	FetchedAt    time.Time `json:"fetched_at"`
}

// IndexResult 是带缓存与 ETag 协商的索引获取结果。
type IndexResult struct {
	Body        []byte
	NotModified bool
	FromCache   bool
	Stale       bool // 网络失败但返回了过期缓存
	Meta        IndexMeta
}

// GetIndex 取版本索引：先看本地缓存 TTL，过期则发条件请求（304 时 0 字节），
// 网络失败时回退过期缓存并标记 Stale（方案 §6.2：索引永远不是阻塞项）。
func (c *Client) GetIndex(ctx context.Context, url, bodyPath, metaPath string, ttl time.Duration) (IndexResult, error) {
	return c.GetIndexAccept(ctx, url, bodyPath, metaPath, ttl, "")
}

// GetIndexAccept 与 GetIndex 相同，但带上自定义 Accept 头：npm registry 支持
// application/vnd.npm.install-v1+json（abbreviated 元数据），体积比完整元数据小一个数量级。
func (c *Client) GetIndexAccept(ctx context.Context, url, bodyPath, metaPath string, ttl time.Duration, accept string) (IndexResult, error) {
	ctx, cancel := context.WithTimeout(ctx, c.indexTimeout())
	defer cancel()

	meta, body, hasCache := readIndexCache(bodyPath, metaPath)
	res := IndexResult{Meta: meta, Body: body, FromCache: hasCache}
	if hasCache && ttl > 0 && c.now().Sub(meta.FetchedAt) < ttl {
		return res, nil
	}
	if c.Offline {
		if hasCache {
			res.Stale = true
			return res, nil
		}
		return res, offlineErr()
	}

	fresh, status, hdr, err := c.getConditional(ctx, url, meta, hasCache, accept)
	if err != nil {
		if hasCache {
			res.Stale = true
			return res, nil
		}
		return res, err
	}
	if status == http.StatusNotModified && hasCache {
		meta.FetchedAt = c.now()
		_ = writeIndexMeta(metaPath, meta)
		res.Meta = meta
		res.NotModified = true
		return res, nil
	}
	meta = IndexMeta{URL: url, ETag: hdr.Get("ETag"), LastModified: hdr.Get("Last-Modified"), FetchedAt: c.now()}
	if err := paths.WriteAtomic(bodyPath, fresh); err != nil {
		return res, err
	}
	_ = writeIndexMeta(metaPath, meta)
	res.Body, res.Meta, res.FromCache = fresh, meta, false
	return res, nil
}

// getConditional 发条件请求；返回 body（304 时为 nil）、状态码与响应头。
func (c *Client) getConditional(ctx context.Context, url string, meta IndexMeta, hasCache bool, accept string) ([]byte, int, http.Header, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, 0, nil, coded.Wrap(err, CodeRequest)
	}
	c.setAgent(req) // 索引可压缩：交给 Transport 协商 gzip
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	if hasCache && meta.ETag != "" {
		req.Header.Set("If-None-Match", meta.ETag)
	}
	if hasCache && meta.LastModified != "" {
		req.Header.Set("If-Modified-Since", meta.LastModified)
	}
	var lastErr error
	for attempt := 0; attempt <= c.retries(); attempt++ {
		resp, err := c.do(req.Clone(ctx))
		if err != nil {
			lastErr = err
			continue
		}
		body, readErr := io.ReadAll(resp.Body)
		resp.Body.Close()
		if readErr != nil {
			if errors.Is(readErr, context.Canceled) || errors.Is(readErr, context.DeadlineExceeded) {
				return nil, 0, nil, coded.Wrap(readErr, CodeIndexTimeout, url, c.indexTimeout())
			}
			lastErr = coded.Wrap(readErr, CodeBodyRead)
			continue
		}
		if resp.StatusCode == http.StatusNotModified {
			return nil, resp.StatusCode, resp.Header, nil
		}
		if resp.StatusCode >= 400 {
			lastErr = &StatusError{URL: url, Code: resp.StatusCode, Reason: http.StatusText(resp.StatusCode)}
			if se, ok := lastErr.(*StatusError); ok && se.Permanent() {
				return nil, resp.StatusCode, resp.Header, lastErr
			}
			continue
		}
		return body, resp.StatusCode, resp.Header, nil
	}
	return nil, 0, nil, lastErr
}

// Download 下载产物到 dst，支持断点续传与不支持 Range 时的退化。
func (c *Client) Download(ctx context.Context, url, dst string) (int64, error) {
	if c.Offline {
		return 0, ErrOffline
	}
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return 0, coded.Wrap(err, CodeMkdir)
	}
	partPath := dst + ".part"
	metaPath := partPath + ".meta"

	// 冷启动（没有续传现场）才试多连接：并行拿不到就静默回落到下面的单流路径。
	if c.Jobs != 1 {
		if _, err := os.Stat(partPath); os.IsNotExist(err) {
			if n, ok, _ := c.parallelDownload(ctx, url, dst); ok {
				return n, nil
			}
		}
	}

	var lastErr error
	for attempt := 0; attempt <= c.retries(); attempt++ {
		n, err := c.downloadOnce(ctx, url, partPath, metaPath)
		if err == nil {
			if err := os.Rename(partPath, dst); err != nil {
				return 0, coded.Wrap(err, CodePersist, dst)
			}
			_ = os.Remove(metaPath)
			return n, nil
		}
		lastErr = err
		var se *StatusError
		if errors.As(err, &se) && se.Permanent() {
			break
		}
	}
	_ = os.Remove(partPath)
	_ = os.Remove(metaPath)
	return 0, lastErr
}

type partMeta struct {
	URL  string `json:"url"`
	ETag string `json:"etag,omitempty"`
	Size int64  `json:"size"`
}

func (c *Client) downloadOnce(ctx context.Context, url, partPath, metaPath string) (int64, error) {
	var offset int64
	var pm partMeta
	if data, err := os.ReadFile(metaPath); err == nil && json.Unmarshal(store.TrimBOM(data), &pm) == nil && pm.URL == url {
		if st, err := os.Stat(partPath); err == nil {
			offset = st.Size()
		} else {
			// 半成品被清掉了：旧的大小/ETag 不能再拿来比，否则会假报"大小不符"。
			pm = partMeta{URL: url}
		}
	} else {
		pm = partMeta{URL: url}
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return 0, coded.Wrap(err, CodeRequest)
	}
	c.setHeaders(req)
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		if pm.ETag != "" {
			req.Header.Set("If-Range", pm.ETag)
		}
	}
	resp, err := c.do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()

	switch resp.StatusCode {
	case http.StatusOK:
		// 服务器不支持 Range：全量重下（丢掉的只是续传进度，不是错误）。
		offset = 0
		pm.ETag = resp.Header.Get("ETag")
		pm.Size = resp.ContentLength // 未知长度（-1）时不比大小
		if pm.Size < 0 {
			pm.Size = 0
		}
	case http.StatusPartialContent:
		total, ok := parseContentRangeTotal(resp.Header.Get("Content-Range"))
		if !ok || (pm.Size > 0 && total > 0 && pm.Size != total) {
			_ = os.Remove(partPath)
			return 0, coded.New(CodeResumeRange, resp.Header.Get("Content-Range"))
		}
		if total > 0 {
			pm.Size = total
		}
	case http.StatusRequestedRangeNotSatisfiable:
		_ = os.Remove(partPath)
		return 0, coded.New(CodeResumeInvalid)
	default:
		if resp.StatusCode >= 400 {
			return 0, &StatusError{URL: url, Code: resp.StatusCode, Reason: http.StatusText(resp.StatusCode)}
		}
		return 0, coded.New(CodeHTTPStatus, url, resp.StatusCode)
	}

	flags := os.O_CREATE | os.O_WRONLY
	if offset == 0 {
		flags |= os.O_TRUNC
	} else {
		flags |= os.O_APPEND
	}
	f, err := os.OpenFile(partPath, flags, 0o644)
	if err != nil {
		return 0, coded.Wrap(err, CodePartOpen)
	}
	var reader io.Reader = resp.Body
	if c.Progress != nil {
		reader = &progressReader{r: resp.Body, total: pm.Size, base: offset, fn: c.Progress}
	}
	n, copyErr := io.Copy(f, reader)
	closeErr := f.Close()
	if err := writePartMeta(metaPath, pm); err != nil {
		return 0, err
	}
	if copyErr != nil {
		return offset + n, coded.Wrap(copyErr, CodeInterrupted, offset+n)
	}
	if closeErr != nil {
		return offset + n, coded.Wrap(closeErr, CodeWrite, partPath)
	}
	total := offset + n
	if pm.Size > 0 && total != pm.Size {
		return total, coded.New(CodeSizeMismatch, pm.Size, total)
	}
	return total, nil
}

// progressReader 边读边回调（节流由调用方决定，这里每次 Read 都报）。
type progressReader struct {
	r     io.Reader
	total int64
	base  int64
	done  int64
	fn    func(done, total int64)
}

func (p *progressReader) Read(b []byte) (int, error) {
	n, err := p.r.Read(b)
	if n > 0 {
		p.done += int64(n)
		p.fn(p.base+p.done, p.total)
	}
	return n, err
}

func parseContentRangeTotal(v string) (int64, bool) {
	// bytes 100-199/200
	slash := strings.LastIndex(v, "/")
	if slash < 0 {
		return 0, false
	}
	total, err := strconv.ParseInt(strings.TrimSpace(v[slash+1:]), 10, 64)
	if err != nil || total < 0 {
		return 0, false
	}
	return total, true
}

// setHeaders 用于下载/探测：**必须 identity** —— Range 分片与续传按原始字节算偏移，
// 传输层自动 gzip 会让 Content-Length 与 Range 语义对不上。
func (c *Client) setHeaders(req *http.Request) {
	req.Header.Set("Accept-Encoding", "identity")
	c.setAgent(req)
}

// setAgent 只设 UA：索引请求走这条路径，不写 Accept-Encoding，
// 让 http.Transport 自己协商 gzip 并透明解压（go 的 include=all 索引 2.28MB → 557KB）。
func (c *Client) setAgent(req *http.Request) {
	if c.UserAgent != "" {
		req.Header.Set("User-Agent", c.UserAgent)
	}
}

func (c *Client) do(req *http.Request) (*http.Response, error) {
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return nil, coded.Wrap(err, CodeNetwork)
	}
	return resp, nil
}

func (c *Client) retries() int {
	if c.Retries < 0 {
		return 0
	}
	return c.Retries
}

func (c *Client) indexTimeout() time.Duration {
	if c.IndexTimeout > 0 {
		return c.IndexTimeout
	}
	return DefaultIndexTimeout
}

func (c *Client) now() time.Time {
	if c.Now != nil {
		return c.Now()
	}
	return time.Now()
}

func readIndexCache(bodyPath, metaPath string) (IndexMeta, []byte, bool) {
	var meta IndexMeta
	metaData, err := os.ReadFile(metaPath)
	if err != nil || json.Unmarshal(store.TrimBOM(metaData), &meta) != nil {
		return IndexMeta{}, nil, false
	}
	body, err := os.ReadFile(bodyPath)
	if err != nil || len(body) == 0 {
		return IndexMeta{}, nil, false
	}
	return meta, body, true
}

func writeIndexMeta(path string, meta IndexMeta) error {
	data, err := json.MarshalIndent(meta, "", "  ")
	if err != nil {
		return err
	}
	return paths.WriteAtomic(path, data)
}

func writePartMeta(path string, pm partMeta) error {
	data, err := json.Marshal(pm)
	if err != nil {
		return err
	}
	return paths.WriteAtomic(path, data)
}
