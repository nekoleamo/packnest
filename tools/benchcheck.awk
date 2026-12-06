# 性能门禁（方案 §9.5 第 6 项）：每个基准同时卡 ns/op、B/op、allocs/op 三个上限。
#
# 取 count 次里的**最优值**比较（best-of）：门禁要抓的是"真的变慢了"，
# 不是同机其他进程抢 CPU 带来的抖动。
#
# 上限口径：≈ 实测最优值的 3~5 倍（能容忍 CI/老机器抖动，又不会像 15ms 那样形同虚设）。
# 改上限必须写清理由：它只在"有意放宽"时改（见 docs/progress.md 的性能段）。
BEGIN {
  names = "BenchmarkShimResolve BenchmarkSpecParse BenchmarkProviderIndexParse BenchmarkLedgerLoad BenchmarkArchiveExtract";
  n = split(names, order, " ");

  ns_max["BenchmarkShimResolve"]        = 50000;    # 实测 ~4µs
  ns_max["BenchmarkSpecParse"]          = 25000;    # 实测 ~5µs
  ns_max["BenchmarkProviderIndexParse"] = 150000;   # 实测 ~42µs（60 条版本）
  ns_max["BenchmarkLedgerLoad"]         = 300000;   # 实测 ~61µs（30 条安装）
  ns_max["BenchmarkArchiveExtract"]     = 3000000;  # 实测 ~0.65ms（node tar.gz）

  b_max["BenchmarkShimResolve"]        = 8192;       # 一次路径解析不该分配 MB 级内存
  b_max["BenchmarkSpecParse"]          = 4096;
  b_max["BenchmarkProviderIndexParse"] = 65536;
  b_max["BenchmarkLedgerLoad"]         = 49152;
  b_max["BenchmarkArchiveExtract"]     = 262144;

  a_max["BenchmarkShimResolve"]        = 64;
  a_max["BenchmarkSpecParse"]          = 32;
  a_max["BenchmarkProviderIndexParse"] = 512;
  a_max["BenchmarkLedgerLoad"]         = 128;
  a_max["BenchmarkArchiveExtract"]     = 512;

  for (i = 1; i <= n; i++) need[order[i]] = 1;
  bad = 0;
}
/^Benchmark/ {
  name = $1;
  sub(/-[0-9]+$/, "", name);
  if (!(name in need)) next;
  ns = -1; b = -1; a = -1;
  for (i = 2; i <= NF; i++) {
    if ($i == "ns/op")     ns = $(i - 1) + 0;
    if ($i == "B/op")      b  = $(i - 1) + 0;
    if ($i == "allocs/op") a  = $(i - 1) + 0;
  }
  if (ns < 0) next;
  if (!(name in best_ns) || ns < best_ns[name]) best_ns[name] = ns;
  if (b >= 0 && (!(name in best_b) || b < best_b[name])) best_b[name] = b;
  if (a >= 0 && (!(name in best_a) || a < best_a[name])) best_a[name] = a;
  runs[name]++;
}
END {
  for (i = 1; i <= n; i++) {
    name = order[i];
    if (!(name in runs)) {
      printf "FAIL %-30s 没跑出基准数据（被改名或删掉了？）\n", name;
      bad = 1;
      continue;
    }
    fail = 0;
    if (best_ns[name] > ns_max[name]) fail = 1;
    # 缺列不许当 n/a 放行：没有 B/op 或 allocs/op 说明 -benchmem 没生效（Go 1.24 起默认开），
    # 那样这两条门禁等于不存在。
    if (!(name in best_b) || best_b[name] > b_max[name]) fail = 1;
    if (!(name in best_a) || best_a[name] > a_max[name]) fail = 1;
    printf "%s %-30s %10.0f ns/op (≤%d)  %8s B/op (≤%d)  %5s allocs/op (≤%d)  best-of %d\n",
      fail ? "FAIL" : "ok  ", name, best_ns[name], ns_max[name],
      (name in best_b) ? sprintf("%.0f", best_b[name]) : "n/a", b_max[name],
      (name in best_a) ? sprintf("%.0f", best_a[name]) : "n/a", a_max[name], runs[name];
    if (fail) bad = 1;
  }
  if (bad) { print "\n性能预算被突破"; exit 1 }
  print "\n性能达标";
}
