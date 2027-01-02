package verify

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"github.com/packnest/packnest/internal/coded"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/packnest/packnest/internal/testkit"
)

func TestParseGNUSums(t *testing.T) {
	data := []byte(`# comment
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  node-v22.22.2-darwin-arm64.tar.gz
BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD *node-v22.22.2-win-x64.zip
not-a-hash  junk
short  x
`)
	sums := ParseGNUSums(data)
	if len(sums) != 2 {
		t.Fatalf("应解析出 2 条: %v", sums)
	}
	got := sums["node-v22.22.2-darwin-arm64.tar.gz"]
	if got != "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" {
		t.Fatalf("哈希应小写归一: %q", got)
	}
	if sums["node-v22.22.2-win-x64.zip"] == "" {
		t.Fatal("`*文件名` 形式应支持")
	}
}

func TestParsePerArtifact(t *testing.T) {
	sum := "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	if got, ok := ParsePerArtifact([]byte(sum + "  artifact.zip\n")); !ok || got != sum {
		t.Fatalf("ParsePerArtifact = %q/%v", got, ok)
	}
	if _, ok := ParsePerArtifact([]byte("nonsense")); ok {
		t.Fatal("非法内容应返回 false")
	}
}

func TestParseRegistryShasum(t *testing.T) {
	if got := NormalizeRegistryShasum(" BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD "); got != strings.ToLower(got) {
		t.Fatalf("应小写归一: %q", got)
	}
}

func TestSHA256File(t *testing.T) {
	path := filepath.Join(t.TempDir(), "f")
	if err := os.WriteFile(path, []byte("abc"), 0o644); err != nil {
		t.Fatal(err)
	}
	got, err := SHA256File(path)
	if err != nil {
		t.Fatal(err)
	}
	if got != "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" {
		t.Fatalf("SHA256File = %q", got)
	}
	if _, err := SHA256File(filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Fatal("不存在应报错")
	}
}

func TestKnownRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "known.json")
	k, err := LoadKnown(path)
	if err != nil || k.Schema != KnownSchema || len(k.Entries) != 0 {
		t.Fatalf("缺失表应返回空表: %+v %v", k, err)
	}
	if err := k.Save(path); err != nil {
		t.Fatal(err)
	}
	back, err := LoadKnown(path)
	if err != nil || back.Schema != KnownSchema {
		t.Fatalf("往返失败: %v", err)
	}
	if err := os.WriteFile(path, []byte("{oops"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadKnown(path); err == nil {
		t.Fatal("损坏表应报错")
	}
}

// TestKnownTrimUTF8BOM：known.json 是盘上文件（Windows 编辑器可能写 UTF-8 BOM），读前要剥掉。
func TestKnownTrimUTF8BOM(t *testing.T) {
	path := filepath.Join(t.TempDir(), "known.json")
	body := "\xef\xbb\xbf" + `{"schema":1,"entries":{"node@22.22.2/darwin-arm64":{"sha256":"abc"}}}`
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	k, err := LoadKnown(path)
	if err != nil {
		t.Fatalf("带 BOM 的 known.json 应解析成功: %v", err)
	}
	if _, ok := k.Entries["node@22.22.2/darwin-arm64"]; !ok {
		t.Fatalf("带 BOM 的 known.json 丢了条目: %+v", k.Entries)
	}
}

// fakeFetcher 按 URL 返回内容（不存在的 URL 报错），并记录调用次数。
type fakeFetcher struct {
	files map[string][]byte
	calls int
}

func (f *fakeFetcher) fetch(_ context.Context, url string) ([]byte, error) {
	f.calls++
	if data, ok := f.files[url]; ok {
		return data, nil
	}
	return nil, fmt.Errorf("404: %s", url)
}

func TestVerifyFirstInstallStrong(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(sum + "  node.tar.gz\n"),
		"https://b/SHASUMS256.txt": []byte(sum + "  node.tar.gz\n"),
	}}
	v := New(nil)
	v.Fetch = ff.fetch

	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "22.22.2", Platform: "darwin-arm64",
		Artifact: "node.tar.gz", Digest: sum, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt", "https://b/SHASUMS256.txt"},
	})
	if err != nil {
		t.Fatalf("Verify: %v", err)
	}
	if res.Verified != VerifiedStrong || res.Mode != "network" || res.Sources != 2 {
		t.Fatalf("应 strong/network/2: %+v", res)
	}
	if entry, ok := v.Known.Get("node@22.22.2/darwin-arm64"); !ok || entry.Digest != sum {
		t.Fatalf("应写入 TOFU 表: %+v", entry)
	}
}

func TestVerifySingleSourceWeak(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(sum + "  node.tar.gz\n"),
		"https://dead/x":           nil,
	}}
	v := New(nil)
	v.Fetch = ff.fetch
	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: sum, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt", "https://dead/x"},
	})
	if err != nil {
		t.Fatalf("Verify: %v", err)
	}
	if res.Verified != VerifiedWeak || res.Sources != 1 {
		t.Fatalf("单源应 weak: %+v", res)
	}
}

func TestVerifyMismatchFails(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(testkit.Sha256Hex([]byte("evil")) + "  node.tar.gz\n"),
	}}
	v := New(nil)
	v.Fetch = ff.fetch
	_, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: sum, Format: "gnu-sums", SumsURLs: []string{"https://a/SHASUMS256.txt"},
	})
	if !errors.Is(err, ErrChecksum) {
		t.Fatalf("哈希不符应返回 ErrChecksum，得到 %v", err)
	}
}

func TestVerifySourcesDisagree(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	other := testkit.Sha256Hex([]byte("other"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(sum + "  node.tar.gz\n"),
		"https://b/SHASUMS256.txt": []byte(other + "  node.tar.gz\n"),
	}}
	v := New(nil)
	v.Fetch = ff.fetch
	_, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: sum, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt", "https://b/SHASUMS256.txt"},
	})
	if !errors.Is(err, ErrChecksum) || !strings.Contains(err.Error(), "sum.") {
		t.Fatalf("源之间不一致应硬失败并给出处置: %v", err)
	}
	// --insecure 可以放行，但必须标记 unverified
	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "2.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: sum, Algo: AlgoSHA256, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt", "https://b/SHASUMS256.txt"},
		Insecure: true,
	})
	if err != nil || res.Verified != VerifiedUnverified || res.Mode != "insecure" {
		t.Fatalf("--insecure 应放行并标记 unverified: %+v %v", res, err)
	}
}

func TestVerifyTOFUOffline(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	known := &Known{Schema: KnownSchema, Entries: map[string]Entry{
		"node@1.0.0/linux-amd64": {Digest: sum, Verified: VerifiedStrong, Sources: 2},
	}}
	ff := &fakeFetcher{}
	v := New(known)
	v.Fetch = ff.fetch
	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Digest: sum,
	})
	if err != nil {
		t.Fatalf("已知版本应离线通过: %v", err)
	}
	if res.Mode != "tofu" || res.Verified != VerifiedStrong {
		t.Fatalf("应走 tofu: %+v", res)
	}
	if ff.calls != 0 {
		t.Fatalf("TOFU 命中不该发请求，实际 %d 次", ff.calls)
	}
}

func TestVerifyTOFUMismatch(t *testing.T) {
	known := &Known{Schema: KnownSchema, Entries: map[string]Entry{
		"node@1.0.0/linux-amd64": {Digest: strings.Repeat("a", 64), Verified: VerifiedStrong},
	}}
	v := New(known)
	_, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Digest: strings.Repeat("b", 64),
	})
	if code(err) != CodeSumAlgoChanged && code(err) != CodeSumTOFUMismatch {
		t.Fatalf("TOFU 不符应硬失败并给出处置: %v", err)
	}
}

func TestVerifyNoSourcesInsecure(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("artifact"))
	v := New(nil)
	v.Fetch = (&fakeFetcher{}).fetch
	_, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Digest: sum,
		Artifact: "node.tar.gz", Format: "gnu-sums", SumsURLs: []string{"https://dead/x"},
	})
	if !errors.Is(err, ErrChecksum) || !strings.Contains(err.Error(), "sum.") {
		t.Fatalf("全部源不可用应拒绝并提示 --insecure: %v", err)
	}

	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Digest: sum,
		Artifact: "node.tar.gz", Format: "gnu-sums", SumsURLs: []string{"https://dead/x"},
		Insecure: true,
	})
	if err != nil {
		t.Fatalf("--insecure 应放行: %v", err)
	}
	if res.Verified != VerifiedUnverified || res.Mode != "insecure" {
		t.Fatalf("应标记 unverified: %+v", res)
	}
}

func TestVerifyRegistryIntegrity(t *testing.T) {
	sum := testkit.Sha256Hex([]byte("tarball"))
	v := New(nil)
	res, err := v.Verify(context.Background(), Request{
		Tool: "npm", Version: "12.2.2", Platform: "any", Digest: sum,
		Format: "registry-integrity", InlineShasum: sum, Algo: AlgoSHA256,
	})
	if err != nil {
		t.Fatalf("registry 自带 shasum 应可直接校验: %v", err)
	}
	if res.Verified != VerifiedWeak || res.Sources != 1 {
		t.Fatalf("单源应 weak: %+v", res)
	}

	_, err = v.Verify(context.Background(), Request{
		Tool: "npm", Version: "9.0.0", Platform: "any", Digest: sum,
		Format: "registry-integrity", InlineShasum: testkit.Sha256Hex([]byte("other")), Algo: AlgoSHA256,
	})
	if !errors.Is(err, ErrChecksum) {
		t.Fatalf("registry shasum 不符应失败: %v", err)
	}
}

func TestVerifyMissingSHA(t *testing.T) {
	if _, err := New(nil).Verify(context.Background(), Request{Tool: "x", Version: "1"}); !errors.Is(err, ErrChecksum) {
		t.Fatalf("缺少产物哈希应报错: %v", err)
	}
}

func TestVerifierDefaults(t *testing.T) {
	v := &Verifier{}
	if v.minSources() != DefaultMinSources {
		t.Fatalf("默认最小源数 = %d", v.minSources())
	}
	if v.now().IsZero() {
		t.Fatal("now 应有默认实现")
	}
	now := time.Now()
	v2 := &Verifier{Now: func() time.Time { return now }}
	if !v2.now().Equal(now.UTC()) {
		t.Fatal("应使用注入时钟")
	}
}

func TestKey(t *testing.T) {
	if got := Key("node", "22.22.2", "darwin-arm64"); got != "node@22.22.2/darwin-arm64" {
		t.Fatalf("Key = %q", got)
	}
}

func FuzzSHASUMS(f *testing.F) {
	f.Add([]byte("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  node.tar.gz\n"))
	f.Add([]byte("garbage\n\n  \t"))
	f.Add([]byte(""))
	f.Fuzz(func(t *testing.T, data []byte) {
		sums := ParseGNUSums(data)
		for name, sum := range sums {
			if len(sum) != 64 || !isHex(sum) {
				t.Fatalf("解析出非法哈希: %q → %q", name, sum)
			}
		}
		if sum, ok := ParsePerArtifact(data); ok && (len(sum) != 64 || !isHex(sum)) {
			t.Fatalf("per-artifact 解析出非法哈希: %q", sum)
		}
	})
}

func TestDigestFileAlgos(t *testing.T) {
	path := filepath.Join(t.TempDir(), "f")
	if err := os.WriteFile(path, []byte("abc"), 0o644); err != nil {
		t.Fatal(err)
	}
	// sha1("abc")
	if got, err := DigestFile(path, AlgoSHA1); err != nil || got != "a9993e364706816aba3e25717850c26c9cd0d89d" {
		t.Fatalf("sha1 = %q/%v", got, err)
	}
	sri, err := DigestFile(path, AlgoSHA512)
	if err != nil || !strings.HasPrefix(sri, "sha512-") || len(sri) < 90 {
		t.Fatalf("sha512 SRI = %q/%v", sri, err)
	}
	// 未知算法默认 sha256
	if got, err := DigestFile(path, "md5"); err != nil || got != testkit.Sha256Hex([]byte("abc")) {
		t.Fatalf("未知算法应回落 sha256: %q/%v", got, err)
	}
	if _, err := DigestFile(filepath.Join(t.TempDir(), "missing"), AlgoSHA256); err == nil {
		t.Fatal("文件不存在应报错")
	}
}

func TestKnownSaveError(t *testing.T) {
	blocker := filepath.Join(t.TempDir(), "file")
	if err := os.WriteFile(blocker, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	k := &Known{Schema: KnownSchema, Entries: map[string]Entry{}}
	if err := k.Save(filepath.Join(blocker, "known.json")); err == nil {
		t.Fatal("写不进去时应报错")
	}
}

func TestVerifyRegistrySHA1(t *testing.T) {
	digest := testkit.Sha1Hex([]byte("tarball"))
	res, err := New(nil).Verify(context.Background(), Request{
		Tool: "npm", Version: "1.0.0", Platform: "any",
		Digest: digest, Algo: AlgoSHA1,
		Format: "registry-integrity", InlineShasum: digest,
	})
	if err != nil || res.Sources != 1 {
		t.Fatalf("sha1 shasum 应可用: %+v %v", res, err)
	}
	// 算法不匹配时不该误用
	if _, err := New(nil).Verify(context.Background(), Request{
		Tool: "npm", Version: "2.0.0", Platform: "any",
		Digest: digest, Algo: AlgoSHA1,
		Format: "registry-integrity", InlineShasum: strings.Repeat("a", 64),
	}); !errors.Is(err, ErrChecksum) {
		t.Fatalf("sha256 值配 sha1 算法应报缺校验和: %v", err)
	}
}

func TestVerifyRegistrySHA512(t *testing.T) {
	digest := testkit.Sha512SRI([]byte("tarball"))
	res, err := New(nil).Verify(context.Background(), Request{
		Tool: "npm", Version: "3.0.0", Platform: "any",
		Digest: digest, Algo: AlgoSHA512,
		Format: "registry-integrity", InlineShasum: digest,
	})
	if err != nil || res.Sources != 1 {
		t.Fatalf("sha512 integrity 应可用: %+v %v", res, err)
	}
	if _, err := New(nil).Verify(context.Background(), Request{
		Tool: "npm", Version: "4.0.0", Platform: "any",
		Digest: digest, Algo: AlgoSHA512,
		Format: "registry-integrity", InlineShasum: "sha512-not-a-real-digest!!!",
	}); !errors.Is(err, ErrChecksum) {
		t.Fatalf("非法 integrity 应报错: %v", err)
	}
}

func TestVerifyAlgorithmChanged(t *testing.T) {
	known := &Known{Schema: KnownSchema, Entries: map[string]Entry{
		"npm@1.0.0/any": {Digest: "abc", Algo: AlgoSHA1, Verified: VerifiedWeak},
	}}
	_, err := New(known).Verify(context.Background(), Request{
		Tool: "npm", Version: "1.0.0", Platform: "any", Digest: "abc", Algo: AlgoSHA256,
	})
	if code(err) != CodeSumAlgoChanged && code(err) != CodeSumTOFUMismatch {
		t.Fatalf("算法变了应硬失败: %v", err)
	}
}

func TestRecordNilKnown(t *testing.T) {
	v := &Verifier{}
	v.record("k", Entry{Digest: "d", Algo: AlgoSHA256})
	if v.Known == nil || v.Known.Entries["k"].Digest != "d" {
		t.Fatalf("record 应自建表: %+v", v.Known)
	}
}

// --force-rehash：本地表写脏（例如上游重新发布过同一版本）时不比旧记录，
// 重新向校验源求值并用新值覆盖 TOFU 条目。
func TestVerifyRehashOverwritesTOFU(t *testing.T) {
	newSum := testkit.Sha256Hex([]byte("artifact-v2"))
	known := &Known{Schema: KnownSchema, Entries: map[string]Entry{
		"node@1.0.0/linux-amd64": {Digest: strings.Repeat("a", 64), Verified: VerifiedWeak, Sources: 1},
	}}
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(newSum + "  node.tar.gz\n"),
		"https://b/SHASUMS256.txt": []byte(newSum + "  node.tar.gz\n"),
	}}
	v := New(known)
	v.Fetch = ff.fetch
	res, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: newSum, Algo: AlgoSHA256, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt", "https://b/SHASUMS256.txt"},
		Rehash:   true,
	})
	if err != nil {
		t.Fatalf("--force-rehash 应放行并重新校验: %v", err)
	}
	if res.Mode != "network" || res.Verified != VerifiedStrong {
		t.Fatalf("应走 network/strong: %+v", res)
	}
	entry, ok := known.Get(Key("node", "1.0.0", "linux-amd64"))
	if !ok || entry.Digest != newSum || entry.Verified != VerifiedStrong {
		t.Fatalf("TOFU 表应被覆盖: %+v", entry)
	}
}

// --force-rehash 也要守住产物真伪：源说 A、产物是 B 时照样失败。
func TestVerifyRehashStillRejectsMismatch(t *testing.T) {
	ff := &fakeFetcher{files: map[string][]byte{
		"https://a/SHASUMS256.txt": []byte(strings.Repeat("c", 64) + "  node.tar.gz\n"),
	}}
	v := New(nil)
	v.Fetch = ff.fetch
	_, err := v.Verify(context.Background(), Request{
		Tool: "node", Version: "1.0.0", Platform: "linux-amd64", Artifact: "node.tar.gz",
		Digest: strings.Repeat("d", 64), Algo: AlgoSHA256, Format: "gnu-sums",
		SumsURLs: []string{"https://a/SHASUMS256.txt"}, Rehash: true,
	})
	if !errors.Is(err, ErrChecksum) {
		t.Fatalf("产物与源不符必须失败: %v", err)
	}
}

// TestVerifySameOriginRepublish：上游重新发布了同一版本（产物与同源校验和一起变），
// 同源配对应当接受并标 weak，同时改写 TOFU 表（而不是硬失败要求 --force-rehash）。
func TestVerifySameOriginRepublish(t *testing.T) {
	old, cur := testkit.Sha256Hex([]byte("v1")), testkit.Sha256Hex([]byte("v2"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://mirror.example/x.sha256":   []byte(old + "  x.tar.gz\n"),
		"https://upstream.example/x.sha256": []byte(cur + "  x.tar.gz\n"),
	}}
	v := New(&Known{Schema: KnownSchema, Entries: map[string]Entry{
		"x@1.0.0/linux-amd64": {Digest: old, Algo: AlgoSHA256, Verified: VerifiedStrong, Sources: 2},
	}})
	v.Fetch = ff.fetch
	res, err := v.Verify(context.Background(), Request{
		Tool: "x", Version: "1.0.0", Platform: "linux-amd64", Artifact: "x.tar.gz",
		ArtifactURL: "https://upstream.example/download/x.tar.gz",
		Digest:      cur, Format: "gnu-sums",
		SumsURLs: []string{"https://mirror.example/x.sha256", "https://upstream.example/x.sha256"},
	})
	if err != nil {
		t.Fatalf("同源配对应放行: %v", err)
	}
	if res.Verified != VerifiedWeak || res.Mode != "network" || res.NoteCode != CodeSumRepublishNote {
		t.Fatalf("应 weak/network 并带说明: %+v", res)
	}
	if entry, ok := v.Known.Get("x@1.0.0/linux-amd64"); !ok || entry.Digest != cur || entry.Verified != VerifiedWeak {
		t.Fatalf("TOFU 应改写成新摘要且标 weak: %+v", entry)
	}
}

// TestVerifySameOriginRepublishFirstInstall：首次安装（TOFU 无记录）时源之间不一致，
// 同样只有「同 host 校验源认可新摘要 + 另一 host 给出不同摘要」两个条件同时成立才按 weak 放行并写入 TOFU；
// 不成立（分歧源也在同 host）仍硬失败。
func TestVerifySameOriginRepublishFirstInstall(t *testing.T) {
	other, cur := testkit.Sha256Hex([]byte("old")), testkit.Sha256Hex([]byte("new"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://mirror.example/x.sha256":   []byte(other + "  x.tar.gz\n"),
		"https://upstream.example/x.sha256": []byte(cur + "  x.tar.gz\n"),
	}}
	v := New(nil)
	v.Fetch = ff.fetch
	req := Request{
		Tool: "x", Version: "1.0.0", Platform: "linux-amd64", Artifact: "x.tar.gz",
		ArtifactURL: "https://upstream.example/download/x.tar.gz",
		Digest:      cur, Format: "gnu-sums",
		SumsURLs: []string{"https://mirror.example/x.sha256", "https://upstream.example/x.sha256"},
	}
	res, err := v.Verify(context.Background(), req)
	if err != nil {
		t.Fatalf("首次安装跨源分裂应放行: %v", err)
	}
	if res.Verified != VerifiedWeak || res.Mode != "network" || res.NoteCode != CodeSumRepublishNote {
		t.Fatalf("应 weak/network 并带说明: %+v", res)
	}
	if entry, ok := v.Known.Get("x@1.0.0/linux-amd64"); !ok || entry.Digest != cur || entry.Verified != VerifiedWeak {
		t.Fatalf("首次安装应写入 TOFU 新摘要且标 weak: %+v ok=%v", entry, ok)
	}

	// 负向：分歧源与产物同 host（没有另一 host 给出不同摘要）→ 仍硬失败，且不写 TOFU。
	ff2 := &fakeFetcher{files: map[string][]byte{
		"https://upstream.example/a.sha256": []byte(cur + "  x.tar.gz\n"),
		"https://upstream.example/b.sha256": []byte(other + "  x.tar.gz\n"),
	}}
	v2 := New(nil)
	v2.Fetch = ff2.fetch
	req.SumsURLs = []string{"https://upstream.example/a.sha256", "https://upstream.example/b.sha256"}
	_, err = v2.Verify(context.Background(), req)
	if err == nil || (code(err) != CodeSumSourcesConflictMatch && code(err) != CodeSumSourcesConflictNone) {
		t.Fatalf("没有另一 host 不同摘要时应硬失败: %v", err)
	}
	if _, ok := v2.Known.Get("x@1.0.0/linux-amd64"); ok {
		t.Fatal("硬失败分支不该写 TOFU")
	}
}

// TestVerifyNoSameOriginStillFails：只有异构镜像源时，摘要和本地记录不符依旧硬失败。
func TestVerifyNoSameOriginStillFails(t *testing.T) {
	old, cur := testkit.Sha256Hex([]byte("v1")), testkit.Sha256Hex([]byte("v2"))
	ff := &fakeFetcher{files: map[string][]byte{
		"https://mirror.example/x.sha256": []byte(cur + "  x.tar.gz\n"),
	}}
	v := New(&Known{Schema: KnownSchema, Entries: map[string]Entry{
		"x@1.0.0/linux-amd64": {Digest: old, Algo: AlgoSHA256, Verified: VerifiedStrong, Sources: 2},
	}})
	v.Fetch = ff.fetch
	_, err := v.Verify(context.Background(), Request{
		Tool: "x", Version: "1.0.0", Platform: "linux-amd64", Artifact: "x.tar.gz",
		ArtifactURL: "https://upstream.example/download/x.tar.gz",
		Digest:      cur, Format: "gnu-sums",
		SumsURLs: []string{"https://mirror.example/x.sha256"},
	})
	if !errors.Is(err, ErrChecksum) || code(err) != CodeSumTOFUMismatch {
		t.Fatalf("没有同源校验源时应保持原报错: %v", err)
	}
}

// code 取编码错误的问题码（E1 之后，内部包只保证码稳定，文案由 cmd/pk/present 渲染）。
func code(err error) string {
	if ce, ok := coded.Of(err); ok {
		return ce.Code
	}
	return ""
}

// TestAliasKey：缓存别名键必须是文件名安全的十六进制，坏输入返回空（R-CACHE-1 的钥匙）。
func TestAliasKey(t *testing.T) {
	if got := AliasKey(AlgoSHA256, strings.Repeat("A", 64)); got != "sha256-"+strings.Repeat("a", 64) {
		t.Fatalf("sha256 应小写十六进制: %q", got)
	}
	if got := AliasKey(AlgoSHA1, strings.Repeat("b", 40)); got != "sha1-"+strings.Repeat("b", 40) {
		t.Fatalf("sha1 应原样: %q", got)
	}
	// sha512 SRI → 128 位十六进制（base64 的 +/= 不能进文件名）
	payload := []byte(strings.Repeat("x", 64))
	sri := "sha512-" + base64.StdEncoding.EncodeToString(payload)
	got := AliasKey(AlgoSHA512, sri)
	if len(got) != len("sha512-")+128 || !strings.HasPrefix(got, "sha512-") {
		t.Fatalf("sha512 应折成十六进制: %q", got)
	}
	// 有的 registry 不带 padding：也要能归一化，且与带 padding 的结果一致
	raw := strings.TrimRight(base64.StdEncoding.EncodeToString(payload), "=")
	if AliasKey(AlgoSHA512, "sha512-"+raw) != got {
		t.Fatal("无 padding 的 SRI 归一化应一致")
	}
	for _, tc := range []struct{ algo, digest string }{
		{AlgoSHA256, "not-hex"},
		{AlgoSHA256, strings.Repeat("a", 63)},
		{AlgoSHA512, "sha512-!!!"},
		{AlgoSHA512, "sha512-" + base64.StdEncoding.EncodeToString([]byte("short"))},
		{"md5", strings.Repeat("a", 64)},
	} {
		if got := AliasKey(tc.algo, tc.digest); got != "" {
			t.Fatalf("%s/%q 应返回空: %q", tc.algo, tc.digest, got)
		}
	}
}

// TestPublishedSum：gnu-sums / per-artifact 的解析入口（install 下载前查缓存用）。
func TestPublishedSum(t *testing.T) {
	sum := strings.Repeat("c", 64)
	if got, ok := PublishedSum("gnu-sums", []byte(sum+"  node.tar.gz\n"), "node.tar.gz"); !ok || got != sum {
		t.Fatalf("gnu-sums: %q %v", got, ok)
	}
	if _, ok := PublishedSum("gnu-sums", []byte(sum+"  other.tar.gz\n"), "node.tar.gz"); ok {
		t.Fatal("文件名对不上不该给摘要")
	}
	if got, ok := PublishedSum("per-artifact", []byte(sum+"\n"), "x.zip"); !ok || got != sum {
		t.Fatalf("per-artifact: %q %v", got, ok)
	}
	if _, ok := PublishedSum("registry-integrity", []byte(sum), "x.zip"); ok {
		t.Fatal("registry 格式不归这个入口管")
	}
}
