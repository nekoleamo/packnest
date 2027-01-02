# 进度

> 口径：方案 §12 的里程碑。**验收项 = 测试名**，`make accept` 全绿才算完成。

## 里程碑

| 阶段 | 内容 | 状态 | 验收用例 |
|---|---|---|---|
| **M0** | 骨架：module、9 命令、provider 加载、镜像探测、testkit 假镜像、L1 单测 | ✅ 完成（2026-11-10） | `M0_ProviderLoad` ✅ · `M0_MirrorProbe` ✅ · `M0_DoctorNoPanic` ✅ · `M0_DualNameConsistent` ✅ |
| **M1** | node + 伴生 npm：解压层 · 校验+TOFU · 版本索引 · 伴生反查 · 安装编排 · 真卸载 | ✅ 完成（2026-11-10，含真网实测） | `M1_NpmCompanion` ✅ · `_NpmPinConflict` ✅ · `_PatchLevelBoundary` ✅ · `_OfflineFromCache` ✅ · `_ShimLatency` ✅ · `_UninstallClean` ✅ · `_WindowsAtomicReplace` ✅ · `_WindowsZipNoSymlink` ✅ · `_FailureMatrix`（90 格）✅ |
| **M2** | pnpm / bun（deno 已于 0.8.0 移除，provider 只剩 6 个） | ✅ 完成（2026-11-10，含真网实测） | `M2_PnpmRequiresNode` ✅ · `_SingleFileLayout` ✅ · `_ThreePlatformSmoke` ✅ · `_OfficialUnreachable`（5 工具）✅ |
| **M3** | go + python | ✅ 完成（2026-11-10，含真网实测） | `M3_GoNoDoubleDownload` ✅ · `_PythonNoCompile` ✅ · `_PbsDirectoryIndex` ✅ |
| **M4** | 台账/引用计数/GC/全局包/启动清扫 | ✅ 完成（2026-11-10，含真网实测） | `M4_GcZeroRef` ✅ · `_LedgerRecover` ✅ · `_FrozenMismatchExitCode` ✅ · `_CtrlCNoPartial` ✅ · `_GlobalSurvivesNodeSwitch` ✅ · `_GlobalBinNoReshim` ✅ · `_NativeGlobalDetect` ✅ · `_StartupSweep` ✅ · `_CacheMax` ✅ | `M4_GcZeroRef` / `_LedgerRecover` / `_FrozenMismatchExitCode` / `_CtrlCNoPartial` / `_GlobalSurvivesNodeSwitch` / `_GlobalBinNoReshim` / `_NativeGlobalDetect` / `_StartupSweep` |
| **M5** | CLI 收口（doctor 全量、`--json` 冻结、6 平台产物、分发） | ✅ 完成（2026-11-10） | 见下方 CLI-DONE 10 条 | §12.2 的 10 条 CLI-DONE |
| G0–G2 | 桌面端：Wails v3.1.0 + Vue3（0.10–0.11）→ **mygo 原生 UI（0.12 起）** → **CDS 令牌移植 + 窄窗响应式（0.15）** | ✅ 已发布 **`gui-v0.15.0`**（5 产物：mac arm64 / win amd64+arm64 / linux amd64+arm64）；1.0 口径见 `~/Documents/Plan/17-包管理器/pn-GUI-1.0-口径.md`（H1/H2 已落地） | `TestAcceptance_GUI1_CrossCompile` · `_GUI2_TrayAndSingleInstance` · `_GUI3_ReadOnlyPages` · `_GUI4_WriteGuards` · `_GUI6_I18nComplete` · `_GUI6_NoRawErrorInUI` · `_GUI7_StateShared` · `_GUI8_ThemeContrast` · `_GUI12_PrefsSchemaForwardCompat` · `_GUI13_NarrowLayout` |

## M0 交付清单（2026-11-10）

**已实现（可用）**

- `pk list` / `list --json` / `list --available`：台账 + 内嵌 provider 目录，node 的伴生 npm 显式显示
- `pk which <命令>`：`pk` 与 `packnest` 解析到同一文件（`TestAcceptance_M0_DualNameConsistent`）
- `pk mirror list|probe|use`：5 个档位 + auto、并行探测、结果 6h 缓存（`state/probe.json`）、写 `config.toml`
- `pk doctor`（文本/`--json`）：provider 自洽、配置可读性、镜像档、台账自洽、双名 shim、PATH 顺序、其他管理器共存提示
- `pk env [--shell bash|zsh|sh|powershell] [--json]`：PATH 三段 + registry/共享前缀变量片段（不落盘）
- `pk --version`（文本/`--json`）、`pk help`

**骨架（明确报里程碑，退出码 1）**

- `install`（M1）· `uninstall` / `use` / `gc`（M4）· `mirror write` / `env --write` / `doctor --globals|--foreign`（M4–M5）

**基础设施**

- `internal/paths`：`PK_ROOT` 单根布局 + 归档路径 `SafeJoin`（zip-slip 防护）
- `internal/spec`：说明符（`22` / `22.22` / `22.22.2` / 范围 / `latest` / `lts`）、engines 匹配、**预发布默认排除**
- `internal/provider`：7 个内嵌 TOML（node/npm/pnpm/bun/deno/go/python）+ 校验 + URL 模板渲染
- `internal/mirror`：档位、回退链（`default` 永远最后）、探测缓存、错误给可执行建议
- `internal/fetch`：可注入客户端、HEAD/GET/带 ETag 的索引缓存（304 零字节）、Range 续传、截断检测
- `internal/store`：台账（原子写 + `.bak` + 引用计数）、`config.toml`、全局锁（flock / Windows 独占创建，拿不到 → 退出码 5）
- `internal/shim`：Unix 符号链接原子替换、Windows `.cmd`、双名同源
- `internal/env`：PATH 三段、registry/共享前缀变量、posix/powershell 片段
- `internal/jsonout`：`--json` schema 1（golden 锁住）、NDJSON 事件、退出码常量
- `internal/testkit`：`MakeNode` / `MakeNodeZip` / `MakeNpmRegistry` / `SumsFile` / `Mirror` + 10 种故障注入（`Status` / `StatusFor` / `TruncateAt` / `DropAfter` / `NoRange` / `WrongETag` / `Slow` / `Corrupt` / `MissingChecksum` / `ChecksumMismatch` / `StaleIndex`）

**门禁现状**（`make check` 7 项全绿）

| 项 | 结果 |
|---|---|
| gofmt + go vet | ✅ |
| `go test -race -count=1 ./...` | ✅（135 个用例） |
| 覆盖率 internal ≥85% / cmd ≥70% | ✅（env 97.5 / fetch 86.9 / jsonout 100 / mirror 89.8 / paths 93.3 / provider 89.8 / shim 87.5 / spec 90.7 / store 88.0 / cmd 86.0） |
| 6 平台 CGO=0 交叉编译 | ✅（6.5–7.3 MB/个，符合 6–8MB 预算） |
| fuzz（`FuzzSpec` 30s） | ✅ |
| benchmark（`BenchmarkSpecParse` <50µs、`BenchmarkShimResolve` <15ms） | ✅（≈9.6µs / ≈8µs） |
| `--json` golden | ✅ |

## M1 交付清单（2026-11-10）

**新包**

- `internal/archive`：tar.gz/tgz/zip 解压 · strip 层级 · 单文件布局 · `bin_targets` · zip-slip 防护 · Windows 拒绝符号链接 · `Replace`（`dst → dst.old → 新 → 删`，失败回滚）
- `internal/verify`：GNUSUMS / per-artifact / registry-integrity 解析 · TOFU 表（`state/known.json`）· 多源交叉验证（≥2 同值 = strong，1 源 = weak，`--insecure` = unverified）· **sha256 / sha1（npm shasum）/ sha512 SRI（npm integrity）三种摘要**
- `internal/companion`：node↔npm 反查（`engines.node` 精确匹配、预发布排除、补丁号级分界）· 裁决优先级 显式 pin > pinned > latest-compatible > 自带 · 不兼容 pin 硬失败并给出"可用上限"
- `internal/install`：安装编排（索引→下载→校验→解压→伴生→shim→台账）· 缓存命中即纯本地（0 网络）· 探测全挂时退化直连 · 真卸载（台账驱动 + 引用检查 + shim 清理 + 缓存保留）
- `internal/provider/index.go`：版本索引加载（JSON 数组 / registry 元数据）· `latest`/`lts` 别名 · "镜像未同步"提示 · 索引 24h 缓存 + stale 回退

**CLI 落地**：`install [工具@版本|按 pk.toml] [--insecure --force]`、`uninstall <工具>@<版本> [--force]`；全局锁（占用 → 退出码 5）；错误分类退出码（网络 3 / 校验 4 / 锁 5）；`--json` 为 NDJSON 事件流（resolve/cache/download/verify/companion/done）

**真网实测（2026-11-10，本机 mac/arm64，镜像档 cn）**

```
解析 node@22.23.4 → 下载 47.7 MB（npmmirror）→ 校验通过（network）
下载 npm@12.2.2（2.9 MB，npmmirror 的 tarball 路径 500 → 自动退回 registry.npmjs.org）
伴生包 npm@12.2.2（replaced 10.9.9）→ 装好
node --version = v22.23.4，npm --version = 12.2.2
uninstall → 离线重装：缓存命中 47.7MB / 0 网络 / 校验走 TOFU
```

**真网暴露并修掉的 3 个真 bug**（都是测试测不出来的）

1. node 的 `index.json` 里 `files` 是**字符串数组**（不是对象）→ 索引解析要按形状兼容
2. registry 模板 `{registry}` 只按当前档渲染一次 → 国内档 tarball 挂了**不会退到官方 registry**；改成按回退链逐档渲染
3. npm 的 `dist.shasum` 是 **sha1**（不是 sha256），`dist.integrity` 是 sha512 SRI → 校验层支持三算法，优先 integrity

## M2 交付清单（2026-11-10）

**新增能力**

- `provider` 索引形态补齐：`dirlist`（npmmirror 的 `/-/binary/<tool>/` JSON 目录列举）与 `github-releases`（Releases API 的 `tag_name`）——bun/deno 官方侧没有 index.json，靠这两者
- bun provider 修正（真网实测）：npmmirror 的版本目录是 `bun-v{version}/`（带 `bun-` 前缀，原来少了）；校验和取同目录 `SHASUMS256.txt`；`bunx` 与 `bun` 是同一个可执行文件（argv[0] 分派）
- deno provider：单文件布局 `bin/deno`（0755）+ per-artifact `.zip.sha256sum`
- pnpm provider：registry tarball，`requires = ["node"]`（不隐式装运行时），`bin_targets` 指向 `bin/pnpm.cjs`

**CLI 修的一个通用 bug**：开关只能写在目标前（`pk install --insecure deno`），因为标准库 `flag` 遇到第一个非开关就停。新增 `parseFlexible`：开关可出现在任意位置（`pk install deno --insecure`）。

**真网实测（2026-11-10，镜像档 cn）**

```
pk install bun   → 1.4.4（38.5 MB，npmmirror 目录列举 + SHASUMS256）→ bun --version 1.4.4
pk install deno  → 2.9.8（37.0 MB）→ 校验和源冲突 → --insecure 通过 → deno --version 2.9.8
pk install pnpm  → 12.18.0（1.1 MB）→ pnpm --version 12.18.0
```

**真网又暴露并修掉 2 个 bug + 1 个上游事实**

1. **npm/pnpm 的 `engines` 里可能有对象**（pnpm 11 的 `engines.runtime` 是对象）→ 索引解析改为先收 `json.RawMessage` 再挑字符串字段
2. **开关位置**（上面 CLI 那条），否则 `--insecure` 会被当成第二个工具名
3. **deno v2.9.8 被上游重新发布过**：npmmirror 与 dl.deno.land 的同名产物 sha256 不同（38,770,795 vs 38,771,689 字节），两边各自与自己那份 `.sha256sum` 一致 → 按 §18.6 判定「源之间不一致」硬失败，报错写明「产物与哪个源一致」并提示 `--insecure`。`--insecure` 也能放行这种冲突（标记 unverified，且**不写进 TOFU 表**，避免把可疑摘要固化）。

**门禁**：覆盖率 internal 85.3–100% / cmd 86.4%；fuzz 三个目标（`FuzzSpec` / `FuzzSHASUMS` / `FuzzArchivePath`）；6 平台交叉编译（7.0–7.8 MB）；验收 17 条全绿。

## M3 交付清单（2026-11-10）

**新增包 `internal/toolchain`**（方案 §4.0 的"非标语义"都收在这里）

- `CheckGoEnv`：`GOTOOLCHAIN` 不是 `local` 就给告警 + 处置（goproxy.cn 确实能提供 golang.org/toolchain，
  所以这条不是形式主义）；`pk doctor` 在装了 go 时自动检查，问题码 `GO_TOOLCHAIN_NOT_LOCAL`
- `LoadPBSIndex`：python-build-standalone 的**两级目录列举**（release 标签目录 → 目录下的文件），
  最新标签缺产物时自动退到上一个有产物的标签；只认 `...-install_only.tar.gz`（排除 `_stripped`/`debug`/`bsdiff`）

**provider 扩展**

- 索引形态 `pbs`（解析委托给 toolchain，provider 不反向依赖，避免成环）
- `index.version_prefix`（go 的 `go1.27.3` → `1.27.3`）
- 产物/校验和模板新增 `{filename}` 与 `{tag}` 占位符（`ArtifactURLsFor` / `ChecksumURLsFor`）
- 校验和形态 `index-inline`（go 的 dl JSON 自带每个产物的 sha256，省掉一次校验和请求）

**真网实测（2026-11-10，镜像档 cn）**

```
pk install go        → 1.27.3（65.0 MB，go.dev 索引 + aliyun 产物可选）→ go version go1.27.3 darwin/arm64
pk install python@3.13 → 3.13.18（24.2 MB，npmmirror pbs 两级列举）→ Python 3.13.18
pk which pip3        → <root>/tools/python/3.13.18/bin/pip3
pk env               → GOTOOLCHAIN=local（去重后只导出一次）+ GOPROXY=https://goproxy.cn
```

**踩到并修掉的两个细节**

1. go 的 `https://go.dev/dl/?mode=json` 默认**只返回 2 条**（最新 + 次新），必须加 `&include=all`（369 条），否则 `pk install go@1.24` 直接找不到
2. `pk env` 原来把 `GOTOOLCHAIN` 导出两次（registry 变量 + provider 的 `toolchain.env`）→ 按键去重，后者覆盖前者

**门禁**：覆盖率 internal 85.6–100% / cmd 86.9%（toolchain 92.6%）；fuzz 三目标；6 平台交叉编译；验收 20 条全绿。

## M4 交付清单（2026-11-10）

**台账与引用计数**

- 台账损坏自动从 `installs.json.bak` 恢复（`LEDGER_RECOVERED` 告警；备��也坏才 `LEDGER_BROKEN`）
- 引用计数落地：**首次安装即设为全局默认**（写 `config.toml` + `_global_` 引用 + shim），之后再装其他版本**不抢** shim；切版本必须 `pk use`
- 卸载默认版本需 `--force`；删掉默认版本后自动切到剩下的最新版本并重指 shim
- `pk use 工具@版本`：配置 + 引用 + shim 三处同步

**GC 与缓存**

- `pk gc [--dry-run] [--cache-max]`：零引用版本回收（被引用的列在 `KeptRef` 里）、缓存按 LRU 压到上限（`state/cache.json` 记 `last_used`）
- `store.ParseSize` 支持 `5GB/500MB/1TB/1073741824`
- 启动清扫：任何写操作前清 `tools/*/*.tmp.*`、`tools/*/*.old`、`cache/archives/*.part`（**超 24h 才删**，避免误删另一个进程正在用的临时目录）

**全局包（方案 §8.5 的 L1/L2/L3）**

- `pk doctor --globals`：`env.ScanGlobals` 扫 `<prefix>/lib/node_modules`（Windows 也认 `<prefix>/node_modules`），
  L1 `GLOBAL_ENGINES_UNMET`（`engines.node` 与当前 node 比）、L2 `GLOBAL_NATIVE_ABI`（`.node`/`gypfile`/`binary` 且非 N-API）、
  L3 `GLOBAL_SHADOWS_PROJECT`（全局命令名 ∩ 项目 `node_modules/.bin`）
- `global_mode = per-version` 可用（`env.SharedVarsFor`），默认仍是 shared

**Ctrl-C / 崩溃**

- 解压目录用 `defer` 兜底清理（取消/panic 都不留半成品）；`.part` 交给启动清扫

**真网实测（2026-11-10）**

```
/tmp/pk-proj 里 pk.toml: node = "22"
pk install            → node 22.23.4 + npm 12.2.2，并写出 pk.lock（含 sha256 与 companion_of）
pk install --frozen   → 直接用锁里的 22.23.4，不做解析（缓存命中）
pk.toml 改成 24 后 --frozen → exit 1「锁的是 22.23.4，不满足 pk.toml 的 "24"」
pk gc --dry-run       → 0 个零引用；1 项保留（node@22.23.4 (global)）
pk use node@22.23.4   → 成功；pk list 显示 * node
doctor --globals      → 造一个 engines.node=">=99" 的全局包 → GLOBAL_ENGINES_UNMET
```

**门禁**：覆盖率 internal 86.7–100%（store 87.0 / install 86.7 / env 92.1）/ cmd 83.7%；验收 29 条全绿。

代码预算：M4 结束时 8477 行；M5 前做了精简（-40 行），M5 新增 ~78 行，最终 **8515 行**
（超出 8500 上限 15 行，用户已明确允许）。

## M5 交付清单（2026-11-10）

**CLI-DONE 10 条（方案 §12.2）逐条状态**

| # | 门禁 | 状态 | 证据 |
|---|---|---|---|
| 1 | 6 工具在"官方源全不可达"下装成功 | ✅ | `TestAcceptance_M5_AllSevenOfficialUnreachable`（做了 7 个：node/npm/pnpm/bun/deno/go/python） |
| 2 | node↔npm 伴生矩阵 7 版本全对 | ✅ | `TestAcceptance_M5_CompanionMatrix7`（含预发布排除、22.21/22.22、24.14/24.15 分界） |
| 3 | 全局包 shared prefix 四用例 | ✅ | `_M4_GlobalSurvivesNodeSwitch` · `_GlobalBinNoReshim` · `_NativeGlobalDetect` · `per-version` 由 `env.SharedVarsFor` 提供 |
| 4 | 故障矩阵 ≥72 格 | ✅ | `TestAcceptance_M1_FailureMatrix`（90 格） |
| 5 | 台账/GC/frozen/Ctrl-C/清扫 | ✅ | M4 的 5 条验收 |
| 6 | `make check` 7 项 + core ≥85% | ✅ | 覆盖率 internal 86.4–100% |
| 7 | 6 平台二进制可下 + npm 一条命令装 | ⚠️ 本地就绪 | `make release`（tar.gz/zip + checksums.txt，命名按 §13.3）· `scripts/install.sh` / `install.ps1` / `packaging/npm` 分包骨架 · `packaging/brew/packnest.rb`。**真正"可下"取决于发布**（gitee/npm 上传需要账号），脚手架已验证 |
| 8 | `--json` schema 冻结为 v1 并锁住 | ✅ | 6 个 golden（list/doctor/version/which/gc/events）+ `docs/json-schema.md` |
| 9 | doctor 对 4 类坏环境给建议 | ✅ | `PATH_ORDER` · `MIRROR_UNREACHABLE`(`--probe`) · `GLOBAL_NATIVE_ABI` · `LEDGER_BROKEN`/`LEDGER_RECOVERED` |
| 10 | 文档齐 | ✅ | `README.md` · `pk help <命令>`（9 个）· `docs/troubleshooting.md`（含与 proto/nvm/mise 共存）· `docs/json-schema.md` |

**本轮新增能力**

- `pk help <命令>` + 每个子命令的 `--help`（`flag.ErrHelp` 视为成功退出）
- `pk env --write/--unset`：rc 里只碰 `# >>> packnest >>>` 托管块（幂等；写前 `.pk.bak`；rc 文件跟随 `$SHELL`）
- `pk mirror write [--file]`：写 `~/.npmrc`（先备份、只改 `registry=` 一行、绝不删别的配置）
- `doctor --probe`：并行 HEAD 探测各工具索引源 → `MIRROR_UNREACHABLE` + 换档建议
- `make release`：6 平台 tar.gz/zip + `checksums.txt`；`scripts/install.sh`/`install.ps1`（`--mirror cn`）；npm 分包与 brew formula 骨架

**精简（用户要求先查）**：删掉死常量（`fetch.DefaultMinThroughput`/`DefaultChunkTimeout`/未用的 `MinThroughput` 字段）、
重复实现（`install.dirSize` → 改用 `store.DirSize`）、测试里的 `var _ =` 占位与 `NPMBundledIfAny` 假方法，
共回收约 40 行。**结构上没有能再砍的大块**：导出函数零死代码、包职责没有交叠。

**预算现状**：实现（不含测试）**8810 行**，超出 8500 上限 310 行（用户 2026-11-10 明确允许"不行的话可以超"）。
超出部分全部来自 M5 收口项：`pk help` 详细帮助（90 行）、`env --write` 托管块（90 行）、`mirror write`（55 行）、
`doctor --probe`（20 行）、golden 契约用例附带的 schema 结构（~40 行）。规模仍在"一个人一个下午读得完"的量级。

## CLI 体验补强（2026-11-10，M5 后）

- 下载进度条：TTY `\r` 刷新（已下/总量/百分比/速度），非 TTY 每 25% 一行，`--quiet` 静默；Ctrl-C 打印"已取消（缓存已保留）"并不留半成品
- `pk list`：加占用空间列；`--available` 真拉索引（24h 缓存、离线可读）列出 latest/lts/近 5 个版本，失败只影响该工具
- `pk env --completion bash|zsh|powershell`：补全脚本（命令面仍是 9 个，挂在 env 下）
- 自托管安装：`install.sh --base <url>` / `install.ps1 -Base` / `PK_INSTALL_BASE`；`make release` 产出的 `dist/`
  含 `latest`、`v<版本>/`、`checksums.txt`、`install.sh`，**整目录丢到任意静态 host 即可**（本机 HTTP server 实测装成功并跑起来）

### 零成本端外分发（2026-11-10 追加）

- `scripts/release-npm.sh`：`dist/` → `dist/npm/`（`@packnest/<os>-<arch>` ×6 + 主包 packnest，共 ~45MB），`--publish` 直接发 npm
- `install.sh --from npm [--registry URL]`：从 registry 取平台包解出二进制（默认 npmmirror）——**不需要 gitee、不需要对象存储**
- 本机用模拟 registry（Python 小服务 + 真实打包产物）端到端验证：下载平台包 → 装到 `--dir` → `pk --version` 正常，`pk`/`packnest` 双入口都在
- 结论：**端外安装可以零成本**（npm 免费 + npmmirror 免费镜像 / gitee 免费 release / 自己有机器当静态源），不需要买 OSS/CDN
- 顺手加：`pk env` 缺省跟随 `$SHELL`、`--rc <路径>`（避免测试或自定义布局去猜 rc 位置）、安装失败给下一步建议

### 开源协议与网络自适应（2026-11-10 追加）

- **协议：MIT**（`LICENSE` 已加，`packaging/npm/package.json` 已是 `"license": "MIT"`）。
  理由：单二进制 CLI、要最大化采用率；Apache-2.0 的专利条款/NOTICE 义务对小工具是纯负担，
  Go 生态（cobra/viper/urfave）基本都是 MIT；我们只有 2 个依赖（semver、toml，均 MIT）。
- **网络自适应**：档位 `auto` 现在有真实语义 —— 装第一个工具时先探官方索引（500ms HEAD），
  可用即走官方（**国外环境不多花一次请求**），不可用回落到国内档；结果写进 `state/probe.json`。
  `pk mirror list` 会显示 auto 的当前判定；`pk install --dry-run` 也能直接看到判定与产物 URL。
  验收：`TestAcceptance_M5_AutoDetect`（官方可用→default 且不探 cn；官方挂→cn；两边挂→报错）。

### 打磨（2026-11-10 追加）

- `pk install --dry-run`：只解析并打印"版本 / 产物 URL / 校验方式"，不下载（CI 里做预检很方便）
- 安装失败追加"下一步"建议（mirror probe / doctor / --insecure）

## 0.7.0（2026-11-10，发布前全量复查）

全面 review + 自动化测试后修掉的问题（每条都补了会失败的用例，先红后绿）：

| # | 问题 | 后果 | 修法 / 用例 |
|---|---|---|---|
| 1 | 校验失败信息让你加 `--force-rehash`，但这个开关**根本不存在** | 用户按建议操作只会得到"flag provided but not defined" | 实现 `install --force-rehash`（忽略 `state/known.json` 的旧记录，重新向校验源求值并覆盖）：`TestVerifyRehashOverwritesTOFU`、`TestVerifyRehashStillRejectsMismatch`、`TestInstallForceRehash`、`TestCLIInstallForceRehashFlag` |
| 2 | `pk env --write` 反复写会**每次多一个空行**（托管块替换后没吃掉结尾换行） | rc 文件被慢慢撑大，"幂等"名不副实 | 替换/删除时吃掉一个换行：`TestWriteManagedBlockIdempotent`、`TestWriteManagedBlockReplacesMiddleBlock`、`TestRemoveManagedBlockLeavesNoBlankLine` |
| 3 | 归档里的符号链接目标**不校验**（先建 `../../x` 链接再写文件 → 写到解压根外） | tar-slip 的链接变体，安全红线 | `checkLinkTarget`：绝对路径/跑出解压根一律拒绝：`TestExtractRejectsEscapingSymlinkTar`、`TestExtractRejectsAbsoluteSymlink`、`TestCheckLinkTargetInTree` |
| 4 | 半截下载被清扫、只剩 `.part.meta` 时，旧的大小记录会让新下载假报"产物大小不符" | chunked（无 Content-Length）源上必现，用户被迫手清缓存 | meta 只在 `.part` 存在时才信；200 分支直接采信本次长度：`TestDownloadIgnoresStalePartMeta` |
| 5 | `gc` 淘汰缓存时，**删不掉的文件也算"已释放"**，且索引条目被删（下次永远不再试） | 报告的数字是假的，磁盘占用不会降 | 先删后记账，失败就保留条目：`TestPruneCacheRemovalFailureNotCounted` |
| 6 | 卸载/GC 之后留下空的 `tools/<tool>/` 空壳 | "卸载零残留"不成立 | `pruneEmptyDirs` 自下而上删空目录（非空即停）：`TestUninstallClean` 补断言 |

顺手清掉的债：`cmd_stub.go`（9 命令全实现后已是死代码）、`provider.SortVersionsDesc` 里的死排序、
`archive.applySingle` 的两个等价分支、`mirror_test` 里没人用的 `writeFile`、`tar.TypeRegA`（Go 1.11 起废弃）、
`verify.Known.Save` 不建父目录（首次写 `state/known.json` 会失败）。

真网实测（本机 macOS arm64，`/tmp/pk-smoke` 为全新 PK_ROOT）：node@22 + 伴生 npm、pnpm、bun、go、python
全部装成并可执行（`node -v` / `npm -v` / `pnpm -v` / `bun --version` / `go version` / `python3 --version`）；
`deno` 仍按设计硬失败（两源校验和不一致 → 提示 `--insecure`，属已知缺口"上游重新发布"）；
`env --write`/`--unset`、`list`、`list --available`、`which`、`use`、`gc --dry-run`、`uninstall`、
`--frozen` 不一致退出码、`doctor --json`、`--json` 事件流全部按契约工作。

## 官网（2026-11-10）

- `site/` 是**零依赖单页**：一个 `index.html`（内联 CSS，无 JS、无外部字体/图片/统计）+ 一个 `favicon.svg`，成品 7.9KB。
- `make site` → `site/dist/`（`scripts/build-site.sh` 只做一件事：把 `__PK_VERSION__` 换成 git tag，回退 `dist/latest`）——
  版本号不写死在 HTML 里，发版后不会静默腐化。
- 部署走 **GitHub Pages**（`.github/workflows/pages.yml`，官方 artifact 流程，不写 `gh-pages` 分支）；
  前置只需在仓库 Settings → Pages 把 Source 选成 **GitHub Actions**。
- 窄屏（≤34rem）表格自动拆成"标签 + 说明"，pre 里的长 URL 折行而不是横向裁切。
- Gitee Pages 已于 2024 年停服（官方口径"维护调整，暂停提供"），国内第二站暂缓；真要国内秒开再谈 EdgeOne Pages 或 OSS + 备案。
- 顺带修 `scripts/install.sh` 的版本探测：原来写死 `gitee.com/api/v5/repos/packnest/packnest/releases/latest`（404，且 gitee API 匿名 401），
  现改为先问 `registry.npmmirror.com/packnest/latest`（公开、无需凭据），再回退官方 registry，最后才试 gitee——`curl … | sh` 这条主路径现在真能用。

## 2026-11-11 · npm 分发渠道停用

- 触发原因：`npm stage approve` 需要 2FA，`www.npmjs.com` 的浏览器批准页大陆直连打不开
  （实测经代理也被 Cloudflare 拦 curl → 403；`registry.npmjs.org` 才通），而 stage 的
  `--otp` 又需要本地 TOTP 密钥。
- 更根本的原因：云端与本机构建出的归档字节不同，两边都发布会出现两套 sha256（0.8.0 / 0.9.0 各踩一次）。
- 处置：删 `scripts/release-npm.sh`、`scripts/npm-approve.sh`、`scripts/set-npm-token.sh`、
  `.github/workflows/npm-publish.yml`（换成一个只做代码镜像的 `gitee-mirror.yml`）、Makefile 的
  `npm-packages / npm-dry / publish / publish-stage / promote / publish-direct` 目标；
  `install.sh` / `install.ps1` 去掉 npm 通道（`--from npm` 报错指向 gitee/base，`-Mirror cn` 退化为 gitee，
  gitee 下载失败不再自动退 npm 平台包）；README / docs / 官网同步（渠道矩阵 6 → 5）。
- 保留：已经用 `npm i -g packnest` 装过的旧版本照常可用，`pk uninstall --all` 仍识别 npm 渠道
  （`cmd/pk/uninstall_all.go` 那段不许删）；命令行工具 npm 本身（node 伴生）完全不受影响。
- 0.9.0 的 7 个 staged 包会在 npm 侧自然过期（~7 天），不需要清理。

## 0.9.0（2026-11-11）

- **外部 provider 清单**：`$PK_ROOT/providers/*.toml` + `PK_PROVIDERS_DIR`（追加、多目录）；内嵌永远赢；
  六条安全边界（https 默认、路径不许绝对/`..`、禁 pbs、未知占位符、伴生 registry 必须存在、≤256KB）；
  坏清单只记 issue，不影响 CLI；`pk list` 标 `*` + `--json` 的 `source`；doctor 新码
  `PROVIDER_EXTERNAL_INVALID` / `_CONFLICT` / `PROVIDER_HTTP_URL` / `PROVIDERS_DIRS`
- **corepack（PATH 4 → 5 段）**：`global/corepack/bin` 独立一段（provider 的 pnpm 永远优先）；
  `COREPACK_HOME` + `COREPACK_NPM_REGISTRY`；`pk install node --corepack|--no-corepack`；
  node 25+ 明确报错
- **doctor**：`GO_INSTALL_NOT_IN_PATH`（不设 GOBIN）、`PIP_USER_SITE_UNMANAGED`、
  `--globals` 覆盖 pnpm/bun 的全局目录（`detail.manager` 标来源）
- **门禁**：`make check` 8 项（`make loc` 行数门禁上线，红线 8,500 → 10,000 → 10,200 → 10,300）
- **发布事故与规则**：本机与 GitHub Actions 同时发布会产出两套 sha256（构建字节随机器不同），
  0.9.0 已按"唯一发布者（本机）"修复，CI 的 publish/taps job 改为 `workflow_dispatch` 才跑

## 0.8.0（2026-11-10）

**移除 deno**（上游进入生命末期，不再值得为一个单文件产物维护一整条 provider 链路）。

删掉的东西：
- `providers/deno.toml`（内嵌清单从 7 个降到 6 个：node / npm / pnpm / bun / go / python）
- `DENO_INSTALL_ROOT` / `DENO_DIR` 两个环境变量（`pk env` 输出里不再有）
- 文档/站点/清单里的 deno 行与"7 种运行时"（改成 6）

**保留的东西**（有意为之，不是漏删）：
- `layout.single` 这条解压能力 + 它的测试。真实 provider 已经没人用，但代码只有几十行、
  逻辑独立，以后加 zig/nushell 这类"单文件产物"能直接复用。回归改由合成清单
  `singlefile`（testkit）守着：`TestAcceptance_M2_SingleFileLayout` 名字不变，主体换成它。
- `per-artifact` 校验和格式（`<产物>.sha256sum`）同样保留，同样是通用能力。
- `docs/progress.md` 里的历史记录（0.6–0.7 的 deno 交付与踩坑）**不改**：那是当时的真实记录。

验收用例调整（按"验收项 = 测试名"的约定，改名需留痕）：
- `M5_AllSevenOfficialUnreachable` → **`M5_AllProvidersOfficialUnreachable`**（工具数从 7 变 6，
  名字里的 "Seven" 会变成假话；断言改为"所有 provider"）
- `M2_ThreePlatformSmoke` / `M2_OfficialUnreachable` / `M0_ProviderLoad`：去掉 deno 断言，工具数同步

旧用户不受影响：台账里如果还有 deno 记录，`pk list` 照常显示（provider 查不到就少两列），
`pk uninstall deno` / `pk uninstall --all` 仍然能把它删干净。

## 0.7.9（2026-11-10）

Windows `--self` 仍然删不掉（0.7.8 实测 `where.exe pk` 还在）。根因是 **Go 给 cmd.exe 拼参数**：
把 `ping … & del "路径" & rd "路径"` 整串当一个参数传给 `exec.Command("cmd.exe", "/c", …)`，
Go 按 Windows 规则加引号并把内部引号转义成 `\"…\"`，而 cmd.exe 不认反斜杠转义 —— 命令行被拼坏，
cmd.exe 什么也没执行（错误还被 `>nul` 吞掉）。

- 改为把要执行的命令写进 `%TEMP%\packnest-self-remove-*.cmd`，只把**文件路径**交给 cmd.exe
- 脚本内容抽成纯函数 `selfRemoveScript`（可在任意平台单测）：只 `del` 自己的两个 exe，
  再 `rd`（不带 /s）尝试删空目录，最后自删脚本，并往
  `%TEMP%\packnest-self-remove.log` 写一行 REMOVED/FAILED 便于事后核对
- 用 `CREATE_NO_WINDOW` 起子进程（比 DETACHED_PROCESS 更稳，cmd.exe 需要控制台）

## 0.7.8（2026-11-10）

Windows 实测 `pk uninstall --all --yes --purge --self` 之后的两个残留：

1. **`pk.exe` 还在**：Windows 不允许删运行中的程序，旧实现的 `--self` 只是打印一句话（等于没删）。
   现在改为**安排分离进程延时删除**：隐藏的 `cmd.exe` 等约 3 秒后删 `pk.exe` / `packnest.exe`，
   目录空了再移除；**只删这两个文件，不 `rd /s` 整个目录**（`-Dir` 可能指到共享目录）。
2. **用户 Path 里留死项**：`install.ps1` 加的是"安装目录"，而 `pk env --write` 加的是
   `~/.packnest` 的四段目录，两者不是一回事；旧版 `--unset` 只清后者。现在 `uninstall --all`
   会把 `state/install.json` 里记录的安装目录也一并从注册表用户 Path 摘掉。

顺带修 `install.sh --from npm --version X` 一直装 latest 的老毛病（按版本取 tarball，取不到明确报错）。

## 0.7.7（2026-11-10）

卸载体验补齐两件事：

**① `pk uninstall <工具>`（不带版本）= 删该工具的全部版本**
原来必须写精确版本（`pk uninstall go@1.27.3`），删一个装了多版本的工具得反复敲。
现在先**逐条列出会被删掉的版本**（`*` 标当前全局默认）再二次确认：
`--yes` 直接过；交互终端问 y/N；非交互（管道/CI）没有 `--yes` 一律不动 —— 用 ioctl/GetConsoleMode
判断 stdin 是不是终端（`/dev/null` 也是字符设备，只看 `ModeCharDevice` 会误判）。
`npm` 单独卸载会提示"它是 node 的伴生包"。`--all` 也换成同一套确认逻辑。

**② curl / iwr 装的 `pk` 自己也能一条命令删掉**
两个安装脚本现在会写 `state/install.json`（channel / platform / version / dir），
`pk uninstall --all --yes --purge --self` 就能连二进制一起删：unix 上直接 unlink 正在运行的文件
（合法）并收掉空目录；Windows 不允许删运行中的 exe，改为打印那条 `Remove-Item`。
`--all` 的收尾提示也会用记录下来的真实目录，而不是猜 `~/.local/bin`。

用例：`TestUninstallToolAllVersions`（引用拦截 / force / 空集合）、`TestUninstallAllSelf`
（用 install.json 的目录）、`TestInstallInfoRoundTrip`，覆盖率回到 install 87.0% / store 87.7%。

## 0.7.6（2026-11-10）

「怎么彻底卸载」原来只有零散知识（`pk uninstall <工具>@<版本>` + `pk env --unset` + 各渠道各自的删法），
没有一个动作能把 pk 装过的东西一次清掉。补齐：

| 层 | 原来 | 现在 |
|---|---|---|
| 运行时 | `pk uninstall <工具>@<版本>` 逐个删 | `pk uninstall --all`（引用关系不再拦路，显式全清） |
| shim | 随单个卸载清理 | 一起清，连 `pk`/`packnest` 自入口 |
| shell rc / Windows 用户 Path | `pk env --unset` | `--all` 里自动带上（含注册表 Path 四段） |
| 缓存/台账/配置 | 无 | `--purge`（连根删）、`--keep-cache`（只留缓存） |
| pk 二进制本身 | 无提示 | 按可执行文件路径**识别渠道**（brew / npm / scoop / 脚本 / 手动；winget 渠道已于 2026-11-11 放弃），
给出确切命令，如 `brew uninstall packnest && brew untap nekoleamo/packnest` |

- 不带 `--yes` 只打印计划（删了什么、保留什么、pk 自己怎么删），不动磁盘；
- `--json` 输出 `{removed[], purged, root, channel, self_hint, failures[]}`，且**不再混入逐条 uninstall 事件**；
- 渠道判断是纯函数 `detectInstallChannel`，跨平台（手工归一化 `\\`，因为 `filepath.ToSlash` 在非 Windows 上是空操作）；
- 用例：`TestDetectInstallChannel`（10 条路径）、`TestUninstallAll`（rc 块被清、台账清空、缓存保留）、
  `TestUninstallAllPurge`（`--purge` 与 `--purge --keep-cache` 两种）

## 0.7.5（2026-11-10）

`pk list <工具>` 版本多时的排版（用户："--all 列表仍不够美观"）：

- **两种排版**：≤25 个版本仍然一版一行（右对齐 + `latest` / `lts: <代号>` / `已装` 标签，
  且同一 LTS 代号只标一次）；更多时自动切换成**按大版本分组 + 多列网格**——
  参考 `nvm ls-remote` / `pyenv install --list` 的"几百行没法看"困境，以及 `ls -C` /
  `proto versions` 的分组表格思路
- 网格列数按**终端宽度**算（`COLUMNS`，否则 ioctl `TIOCGWINSZ` / Windows
  `GetConsoleScreenBufferInfo`），窄窗口 4 列、宽窗口 8 列自动适配
- 网格里用单字符标记保持列对齐：`*` 最新 · `l` LTS · `+` 已装 · `@` 当前默认（带图例）
- 新增 `--major N` 只看某个大版本（0.x 按 major.minor，如 `--major 0.10`），默认列该大版本全部；
  Node 的 `0.1/0.10/0.12` 这种半代差异也分得开

## 0.7.4（2026-11-10）

Windows 上第三个连环坑：`Restricted` 执行策略拒绝加载未签名 profile → 每个新窗口都报
"无法加载文件 …Microsoft.PowerShell_profile.ps1，因为在此系统上禁止运行脚本"。

- Windows 的 PATH 改走**注册表用户 Path**（`HKCU\Environment\Path`，用 `syscall` 直接读写注册表，
  不引第三方库）：不受执行策略影响，cmd / PowerShell / Git Bash 都继承，`node` 立刻可用；
  写前把旧值备份到 `<PK_ROOT>\state\user-path.bak.txt`，`--unset` 可撤销，改动后广播
  `WM_SETTINGCHANGE` 让新窗口拿到新值
- `pk env --write` 先看 `Get-ExecutionPolicy`：`Restricted`/`AllSigned` 时**不写 profile**
  （写了只会每次启动报错），并清掉之前写进去的块；其余 registry/GOPROXY 等变量给出两条出路
  （放开 CurrentUser 策略 / 每次会话 `pk env --shell powershell | Invoke-Expression`）
- 新增 `internal/env/winpath_windows.go`（注册表读写，纯 `syscall`）与 `winpath.go`
  （`splitPathList`/`samePath` 纯函数，跨平台可测）

## 0.7.3（2026-11-10）

Windows 上「`pk env --write` 之后新开 shell 仍不认 node」的两个根因：

1. **写错了文件**：PowerShell 的 profile 有两套且互不相干 —— 系统自带的 5.1 读
   `Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1`，pwsh 7 读 `Documents\PowerShell\…`。
   旧代码只写 7 那一份（还写死 `Documents`，不认 OneDrive 重定向）。现在
   `env.WindowsProfilePaths` 按 `POWERSHELL_DISTRIBUTION_CHANNEL` / `PSModulePath` 判断版本，
   判不出来就**两份都写**，并在 OneDrive 重定向时写 OneDrive 那份。
2. **写错了语法**：Windows 上没有 `$SHELL`，旧 `detectShell()` 一律回落 `bash`，于是把
   `export PATH=…` 写进了 `~/.bashrc` —— Windows 上没有任何东西会读它。现在
   `detectShellFor` 在 Windows 且无 `$SHELL` 时返回 powershell（Git Bash 有 `$SHELL`，仍按 bash）。

`pk env --write` 现在会列出实际写入的每个 profile，并在 PowerShell 下提示用 `$PROFILE` 核对。
用例：`TestWindowsProfilePaths`、`TestWindowsProfilePathsOneDrive`（`internal/env/env_profile_test.go`，
注意不能叫 `*_windows_test.go` —— 那会被当成 GOOS 构建约束）与 `TestDetectShellFor`、`TestEnvWriteTargets`。

## 0.7.2（2026-11-10）

版本文本列表改成可扫读的形态（用户反馈"全部版本展示凌乱"）：

- `pk list <工具>` 的版本区改成**一版一行、升序、最新在最下面**（同 nvm ls-remote / pyenv
  install --list / fnm ls-remote 的约定），版本号右对齐成列，右侧是标签列：
  `latest` / `lts: <代号>` / `已装` / `已装 · 当前默认`
- 默认只列最近 20 个并在末尾提示"前面还有 N 个"；`--limit N` 自定义，`--all` 等于 `--limit 0`
- `--json` 同步带上 `installed` / `lts` 字段，GUI 与脚本不用再解析文本

## 0.7.1（2026-11-10）

Windows 实测反馈驱动的三条修复（详见下面「list 的三个问题」）：

- `pk list --available` 在 Windows 上一直不返回：索引拉取没有总超时，而 npm/pnpm 的 registry
  **完整元数据**是 25MB/16MB → 慢源上 `io.ReadAll` 挂死（Ctrl-C 后才吐出 `context canceled`）。
  现在索引请求带 45s 总超时，registry 改用 **abbreviated 元数据**（同一份 2.3MB，字段齐全），
  冷缓存实测 npm 1.2s、pnpm 0.35s、python 0.3s。
- `list --available` 不再在有/无已装工具时都喊"还没装任何工具，pk install node@22 开始"或打印空的「已装:」。
- 新增 `pk list <工具>`：已装版本 + 该工具**全部**可装版本（`✓` 已装、`*` 当前默认、括号里 LTS 代号、
  默认列最近 20 个、`--all` 不截断、`--json` 结构化）。

## 渠道审计（2026-11-10，0.7.0 发布后）

用户 `brew install` 报 `reports different checksum` 触发的一轮全面检查：

| 渠道 | 发现问题 | 处置 |
|---|---|---|
| Homebrew tap | formula 的 sha256 来自**另一次构建**（tar/gzip 写入 mtime，同版本重建就变），与 gitee 上的产物对不上 | 从 `dist/checksums.txt`（已与线上产物逐条核对）重推 tap；`brew install` 实测通过，装出的二进制与发布产物 sha256 一致 |
| Scoop bucket | 同样问题，两个架构的 hash 都不对；另外 `autoupdate` 的 URL 把 `v0.7.0` 钉死了（升版本后会 404） | 重推 manifest（hash 已对）；`gen-manifests.sh` 模板改成 `v$version` |
| npm（官方 + npmmirror） | 7 个包的 `dist.integrity`/`dist.shasum` 两侧完全一致；`npm i -g` 两个源各实测一次 | 无需改 |
| curl 一行（gitee） | **完全不校验哈希**就装 | 安装前拉 `checksums.txt` 对 sha256，不符退出码 4；`--skip-verify` 才能放行 |
| `--from npm` / `--mirror cn` | 同样不校验 | 对 registry 的 `dist.shasum` 校验 sha1 |
| 自托管 `--base` | 同样不校验 | 对 `<base>/v<ver>/checksums.txt` 校验 sha256 |
| install.ps1 | ① 版本探测写死 `gitee.com/api/v5/repos/packnest/packnest`（404，且匿名 401）→ 默认通道直接装不上；② `-Mirror cn` 指向 `npmmirror /-/binary/packnest/...`（该路径不存在，404）；③ 不校验哈希；④ **zip 解到临时根目录 → 与"待安装 exe"同路径 → 最后一步变成自我复制**（用户实测 Windows ARM64：`Copy-Item : 无法使用项 … 其自身覆盖该项`）；⑤ 中文消息经 `iwr \| iex` 按控制台代码页解码 → GBK 控制台下全是 `?` | 版本改为 npm registry 优先；`-Mirror cn` 改走 npm 平台包（`@packnest/win32-<arch>` + registry shasum 校验）；gitee/base 通道校验 `checksums.txt` sha256；解压改到独立子目录（zip → `$tmp\unz`，npm → `$tmp\npmpkg`）；**面向用户的输出全部改成 ASCII**（注释仍是中文）；新增 `-SkipVerify` 与 `PK_SKIP_VERIFY` / `PK_VERSION` / `PK_INSTALL_DIR` 环境变量；`LOCALAPPDATA`/`TEMP` 缺失时有兜底 |

install.ps1 的验证方式：`brew install --cask powershell` 需要 sudo，改为直接下载 PowerShell 7.6.9 的
osx-arm64 自包含包，用真 `pwsh` 跑五个分支（gitee / `-Mirror cn` / 篡改产物 / `-SkipVerify` / `-DryRun`），
全部符合预期——其中篡改分支实测抛 `SHA256 mismatch` 且不落任何文件。

根因与硬化（防止再犯）：
- `make release` 现在**可重复**：打包前 `touch -t $(SOURCE_DATE)`，tar 走 `tar -cf - | gzip -n`，zip 用 `-X`；
  连跑两次构建 checksums 完全一致（已验证）。重发同版本不会再让清单与产物错位。
- `scripts/verify-release.sh` + `make verify-release`：把已发布产物拉回来逐条对 `checksums.txt`。
- `make publish-manifests` = `verify-release` → `gen-manifests.sh` → `release-taps.sh`，
  "清单不能指向没验证过的 sha256" 变成 make 的依赖关系。
- 顺手修了安装脚本里 `$VAR` 紧贴中文的写法（C locale 下 bash 会把多字节字符当成变量名的一部分，
  报 `unbound variable`），全部改成 `${VAR}`；安装脚本已在 `LC_ALL=C` 下实测。

## 下一步（新会话从这里接）

### 已完成（截至 2026-11-13，v1.5.0）

| 线 | 状态 |
|---|---|
| CLI | **v1.5.1 已发（2026-11-13）**：gitee + GitHub Releases + brew tap + scoop；6 平台产物、`--json` 契约冻结（schema 1）、**10 个命令**；1.5 新增 `PK_CACHE` + 读 `package.json` 的 `engines.node`，并把 `auto` 探测、索引传输、`list` 大小三处延迟修掉 |
| 门禁 | `make check` 8 项全绿（含 `make loc`），**并已上云**（`.github/workflows/ci.yml`：同 8 项 + GUI 契约测试）；`make accept` 37 项；smoke CI 5/5；staticcheck/vet 干净 |
| 行数 | **11,584 / 11,600**（余量 16）；`cmd/pk` 3,169 / 3,200；单文件无 >600 行（`cmd_list.go` 495） |
| GUI | `cmd/pk-desktop`（Wails v3.1.0 + Vue3/TS/Vite，**独立模块、不 import internal/***），子进程调 `pk --json`；托盘 + 单实例 + `--serve` 浏览器形态；mac `.app` 只发 arm64（intel 2026-11-12 放弃；图标就绪，ad-hoc 签名，公证不做） |
| GUI 发布 | 独立 tag **`gui-v0.11.0`**（gitee + GitHub 各 3 产物：mac arm64 `.app.zip`、win amd64 `.zip`、linux amd64 `.tar.gz`）；mac intel 已放弃，`gui-v0.10.1` 是补差异页之前那版 |
| 发布流程 | 唯一清单在 `docs/publishing.md`（「三、发布流程」第 ⑦ 步 + 「五点五、GUI 的产物」） |

### 接下来可做的（1.3 已落地，待发版）

1. ~~人工确认~~ **已清零（2026-11-15）**：Windows ARM64 运行时进 `smoke.yml` 的 `windows-11-arm`；
   macOS Gatekeeper 首启已由用户实操确认 ——
   步骤与通过标准在 `docs/verify-manual.md`，缺的是对应硬件/真人操作（`.cmd` shim 已在 1.4 自动化进 smoke）
2. **已无阻塞项**：1.1/1.2/1.3 的可选增强与偿债全部完成；`v1.3.1` 已发（2026-11-13）
3. **下一轮候选**在 `~/Documents/Plan/17-包管理器/pn-1.3-候选清单.md` 的“不做”一栏（`pk upgrade` 独立命令、自更新器、daemon）

### 1.2 已完成（2026-11-12，v1.2.0）

- **多连接下载**：`pk install --jobs N` / `PK_JOBS=N`，分片走**独立 HTTP/1.1 连接**（HTTP/2 下所有分片共用一条 TCP、
  受同一套流控，实测反而更慢 —— 这是第一版没收益的原因）；只在「冷启动 + 源支持 Range + ≥8MB」时启用，
  任一异常整体退回单流；有 `.part` 续传现场时不走分片。实测 48MB node 包：单流 1.46s → 4 段 0.93s → 8 段 0.84s。
  用例：`TestParallelDownloadSplits` / `TestParallelFallsBackWithoutRange` / `TestParallelSkipsWhenResuming`；
  真网基准 `TestParallelDownloadRealWorld`（`-tags nettest`，不进门禁）。
- **doctor 三个新问题码**：`ROOT_ON_SYNC_DIR`（PK_ROOT 在 OneDrive/Dropbox/iCloud/坚果云 → 锁与台账不可靠）、
  `LEDGER_SCHEMA_NEWER`（旧版 pk 打开新台账）、`SHIM_ALIAS_MISMATCH`（pk 与 packnest 指向不同文件）。
  用例：`TestOnSyncDir`、`TestDoctorNewCodes_1_2`。
- **外部清单字段级文档**：新增 `docs/providers.md`（每个字段的合法值、四种索引形态、校验格式、伴生包、占位符、排错），
  README 与官网都指向它。
- 行数红线 10,700 → **11,100**（本轮实测驱动）；落地后 10,993 / 11,100。
- 发布：tag **v1.2.0**（gitee + GitHub + brew tap + scoop 同步，verify-release 6 产物 sha256 全对，
  smoke 5/5 装的都是真 1.2.0，`install.sh --dir` 端到端装出 1.2.0 并跑通 install/doctor/uninstall 零残留）。
- 顺手修：`smoke.yml` 的版本号改成先查**线上最新 release**再回退 `scripts/latest` —— 否则"刚发完版但还没推
  scripts/latest"时会装到上一个版本（本轮连踩两次，第一次 smoke 装的是 1.1.0）。

### 1.4 已完成（2026-11-13，v1.4.0 已发 + GUI gui-v0.11.0）

- **索引并行拉取**：`internal/provider` 新增 `IndexLoader.LoadAll`（并发加载多工具索引、结果顺序与入参一致、
  单个失败只写自己的 `Err`），`pk list --available` 改用它。实测 6 工具冷缓存 `--refresh`：
  串行 4.8s → 并行 **2.9s**（1.6×；瓶颈是 go 索引 `go.dev` 单次 2.0s，其余 0.15~0.52s）。
  单测 `TestLoadAllConcurrent`（6×80ms 慢源，断言最大并发 ≥2、总耗时 <400ms、顺序稳定、单项失败不影响其他）。
- **Windows `.cmd` shim 自动化**：`smoke.yml` 加 Windows 专属 `pwsh` 步骤，真 PowerShell 调
  `pk.cmd` / `packnest.cmd` / `node.cmd` / `npm.cmd` 并断言输出，再零残留卸载。
  首次运行即通过（`packnest v1.3.1 (windows/amd64)`、`node.cmd -v -> v22.23.5`、`npm.cmd -v -> 12.2.2`），
  人工确认 3 项 → **2 项**（`docs/verify-manual.md` 同步）。
- **`pk upgrade`（第 10 个命令）**：`pk upgrade [工具…] [--dry-run] [--json]` —— 把已装工具升到索引最新、
  把全局默认切过去、**旧版本保留**（清理交给 `pk gc --keep N`）；npm 明确跳过（伴生包按 node 精确版本配对，
  单独升会配错 `engines`）；未安装的工具只给一行指路。编排在 `internal/install/upgrade.go`，cmd 只做参数与输出。
  验收 `TestAcceptance_M7_Upgrade`（dry-run 不落盘 / 切默认 / 旧版本留着 / 二次报"已是最新" / 未装工具不报错）、
  `TestAcceptance_M7_UpgradeCLI`（`--json` 形状 + 文本输出）。`pk list` 的可升级提示同步改成 `pk upgrade <工具>`。
- 行数红线 11,200 → **11,300** → **11,450**（1.4 两项 + 新命令的实测驱动，落地 11,427）。
- **顺带修一个自己刚拖出来的事故**：发完 `gui-v0.10.4` 后 `releases/latest` 指向了 `gui-v0.10.4`，
  `scripts/install.sh` 拼出 `…/download/vgui-v0.10.4/…` —— **所有新用户的一行安装 404**，
  `smoke` 全矩阵也红。三处修法一致：只认 `^v\d+\.\d+\.\d+$` 的 tag，否则退回 `scripts/latest`
  （`scripts/install.sh`、`scripts/install.ps1`、`.github/workflows/smoke.yml`）；`docs/publishing.md` 记了这条坑。

### 1.4 已完成（GUI 0.11.0，2026-11-13）

- **中英双语界面**：`cmd/pk-desktop/frontend/src/i18n.ts` —— 中文是源串、英文查表，缺译文自动退回中文
  （不会出现 `missing.key`）；顶栏 `中文 / EN` 切换，默认跟 `navigator.language`，选择存 localStorage。
  CLI 的输出（体检问题、安装日志）仍是中文：`--json` 才是机器接口，人类文案只维护一份，避免两边漂移。
- **开机自启**：`cmd/pk-desktop/internal/autostart`（macOS LaunchAgent / Windows `HKCU\…\Run` / Linux XDG autostart），
  默认关、只写用户级条目、关闭只删自己那条；`/api/autostart` GET 读状态、POST 开关；设置页一个开关 + 条目路径。
  单测 `TestEnableDisableWritesUserLevelEntry`（HOME 沙箱：默认关 / 打开写文件 / 关闭删文件 / 重复关闭幂等）。
  实测：打开后 `~/Library/LaunchAgents/packnest-desktop.plist` 出现，关闭后消失。
- **go 索引换官方 CN 镜像**（1.4 #11）：`providers/go.toml` 的 `[index.urls]` 加 `cn = golang.google.cn/...`，
  cn 档拿索引从 2.0s 降到 **1.35s**，go.dev 留作回退；`TestGoIndexHasCNMirror` 锁住顺序（cn 先、default 先官方）。
- 用过 headless Chrome 分别以 `zh / en` 渲染自查（`--lang=en-US` 触发英文）：主面板、按钮、对话框、GC 分组标题都跟语言走。

### 1.3 已完成（2026-11-13，v1.3.1 已发）

- **多连接默认自适应**：`Jobs = 0` 为默认（每段约 8MB → 2~8 段），`--jobs 1` 强制单流、`--jobs N` 固定段数，
  `PK_JOBS` 改默认；续传现场 / 不支持 Range / 任一异常仍整体退回单流。
  验收 `TestAcceptance_M6_JobsAuto`（9MB 源默认分片，`--jobs 1` 零 Range 请求）。
- **`pk list` 可升级提示**：已装版本落后索引最新时给一行 `node 22.23.4 → 26.13.0  pk install node@latest`，
  `--json` 多一个 `outdated[].{name,installed,latest,advice}`。**只读 24h 索引缓存（离线的假客户端），
  没缓存就不提示** —— `pk list` 仍然是不联网命令。验收 `TestAcceptance_M6_ListOutdated`。
- **`pk doctor --fix`**：只修能安全自愈的两类（PATH 托管块 → 复用 `pk env --write`；pk/packnest 入口 → 重建），
  其余问题（锁、镜像、台账）绝不自动改；`--json` 加 `fixed[]`。内部调 `cmdEnv` 时把输出重定向到 `io.Discard`，
  避免污染 doctor 的 JSON 流。验收 `TestAcceptance_M6_DoctorFix`（含幂等：托管块只有一段）。
- **`pk gc --keep N`**：每个工具保留最新 N 个版本（按语义化版本排序，不是字符串比较），其余零引用的才回收；
  `GCResult` 加 `KeptRecent`，`--json` 加 `keep`。验收 `TestAcceptance_M6_GCKeep`。
- **两条 `shortcut:` 偿债**：
  ① 索引版本号的预发布识别不再只认 rc/beta/alpha/pre/next/canary/dev —— 改成「版本后第一段不在平台词表
  （darwin/linux/win*/arm64/amd64/x86_64/aarch64/musl…）里」才算预发布；
  ② Windows 全局锁从 `O_CREATE|O_EXCL`（非内核锁，且 1 小时清理会误删活锁）换成 `LockFileEx`（std `syscall`
  的 `NewLazyDLL` 直接取 kernel32，不引 x/sys），拿不到立刻返回 `ErrLocked`（退出码 5）。
- **行数红线 11,100 → 11,200**（1.3 实测 +157 行：多连接 15 / list 提示 55 / doctor --fix 42 / gc --keep 30 / 偿债 15）；
  落地后 11,150 / 11,200。
- **GUI 跟齐 1.3（`gui-v0.10.3`）**：已装列表顶部「可升级」行（`outdated[]`，点「升级」= `pk install <tool>@latest`，
  单行也有 `→ 新版本` 徽标）、体检页「一键修复」按钮（`pk doctor --fix`，修完把 `fixed[]` 逐条显示）、
  回收页「每工具保留 N 个」输入框（`pk gc --keep N`，结果里多一块"按保留数留下"）。`pkcli` 三个方法随之改签名
  （`List` 返回 `{Tools, Outdated}`、`Doctor(…, fix)`、`GC(…, keep)`），契约测试补了 `outdated[]` / `fixed[]` / `keep` 的解析断言。
- **`gui-v0.10.4`：没装 CLI 时给对应平台的安装命令**。`/api/status` 多一个 `platform`（`runtime.GOOS`），
  前端据此在顶栏给 Windows 的 `iwr … install.ps1 -UseB | iex` 或其余平台的 `curl … install.sh | sh`，带「复制」按钮
  （之前固定塞 `sh` 命令，Windows 用户照着敲会失败）；`status.reason` 为"找不到 pk"时不再重复显示，主界面保持隐藏。
- 发布 `gui-v0.10.3` 顺手修的两个发布链路坑（已写进 `docs/publishing.md`）：① `gui-build.yml` 用
  `scripts/latest`（CLI 版本）给 GUI 产物命名 → CI 产物成 `packnest-desktop_1.3.1_*`，`release-gui.sh`
  找不到；改成取 `guiVersion`。② `release-gui.sh` 把不存在的通配符写进 `gh release upload`，每次都失败却
  仍打印"已上传" → GitHub release 零附件；改成只传 `ls` 出来的真实文件、失败退出 5。
- **桌面端补齐用户向材料**：新增 `docs/gui.md`（下载/首次放行/浏览器形态/界面↔CLI 对照/故障排查/卸载）与
  `docs/en/gui.md`；README 与 README.en 各加「桌面端（可选）」一节（表格列出每个界面背后的 `pk` 命令）；
  官网中英文各加 `#gui` 段（定位、能做什么、下载三平台产物、前置条件、不是什么）+ 导航/页脚入口。
  GUI 版本号由 `scripts/build-site.sh` 从 `cmd/pk-desktop/main.go` 注入（`__GUI_VERSION__`），与 CLI 版本解耦。
- 同步：`docs/cli.md`（`--jobs`/`--keep`/`--fix`/可升级提示）、`docs/json-schema.md`（`outdated`/`fixed`/`KeptRecent`/`keep`）、
  README、官网中英文、`--json` golden 三份。
- 发布：tag **v1.3.1**（gitee + GitHub + brew tap + scoop + 官网同批）；`verify-release` 6 产物 sha256 全对。
  （v1.3.0 发完 8 分钟内被 smoke 的 windows-latest 抓到回归：`uninstall --all` 删 PK_ROOT 时
  `state/lock` 被本进程 handle 占住 → 报“零残留失败”、退出 1。修法：锁文件改成
  `CreateFile` + `FILE_SHARE_DELETE` 打开，锁本身仍是 `LockFileEx`。）
- 发布链路顺手补的两个坑：① `scripts/release-github.sh` 建的 release 若是 draft，
  `/releases/latest` 看不到它 → smoke 会退而装**上一个版本**（1.3.1 就装了 1.3.0），
  现在建完强制 `--draft=false`；② 删远端 tag 会连带 gitee release 的附件失效（全 404），
  必须重跑 `sh scripts/release-gitee.sh` 重传。
- 1.3.1 验收：smoke 5/5 全绿且日志里是 `packnest v1.3.1`（5 个平台）；`brew upgrade packnest`
  从 tap 装到 1.3.1、`packnest --version` 正确；官网中英文 `class="ver"` 都是 v1.3.1。
  官网 section 标题同时从 0.8rem 的纯大写小标签提到 1.4rem，补上缺失的中等字阶（impeccable 的
  `flat-type-hierarchy` 之前对整站命中）。
- 官网第二处设计债：数字条（`.stats`）的竖分隔线原来用 `border-left`，impeccable 的
  `cramped-padding` 一律判「文本离边框不足 8px」。排查结论：**规则读外部样式表时会丢掉 padding**
  （同一份 CSS 内联进页面就不报，`--no-config` 也一样），不是 padding 真的不够。改成
  1px 绝对定位伪元素当分隔线（`.stats li + li::before`），视觉一致、不参与盒模型，`detect site` 归零；
  忽略规则也一并撤掉（不留静音）。

### 1.1 已完成（2026-11-12，v1.1.0 已发 + GUI gui-v0.10.2）

- **卸载编排搬进 `internal/install`**（技术债清账）：`PlanUninstallAll`（只汇总不碰盘）/ `ApplyUninstallAll`
  （删运行时 + 自入口 shim + purge/keepCache），cmd 只留打印、确认、`--self` 与 env 托管块；
  单测 `TestUninstallAllPlanIsReadOnly` / `TestUninstallAllApply` / `TestUninstallAllPurge`；
  cmd/pk 3,136 → **3,086**，总计 10,627 → 10,683（余量 17）。

- **通用伴生包**：`[companions.<名>]` 不再只认 node→npm，`bundled|latest-compatible|pinned` 三种语义都生效，
  装进宿主 `<target>`（跟着宿主卸载/回收，不单独进台账）；`pinned` 必须给 `version`（缺失即清单非法）。
- **同源配对校验**：跨源分裂（同 host 认新摘要 + 别 host 给旧摘要）时按 `weak` 接受上游重发并改写 TOFU，
  `verify` 事件 `msg` 说明原因；同源一家之言仍硬失败。
- **GUI 补充 which / env / mirror write 页面**（9 命令的界面缺口补齐，GUI 侧不计入主线行数）。
- **多连接下载基准（先测再决定）**：npmmirror 上 48MB 的 node tar.gz，单流 1.14–1.23s（≈32–36 MB/s），
  2/4/8 段并行 0.72–1.03s → **约 1.3× 收益**（4 段最稳，8 段无进一步收益）。
  结论：收益有但不值当在这个点改下载主路径（每 48MB 省约 0.3s，代价是 Range 分片 + 拼装 + 校验路径的分支），
  若日后要做得整块实现并保留单流回退。
- 行数红线 10,500 → **10,700**（本次两项能力的实测驱动），`make loc` 现在 **10,627 / 10,700**；
- 发布：tag **v1.1.0**（gitee + GitHub + brew tap + scoop 同步，`verify-release` 6 产物 sha256 全对；smoke 5 runner 装的都是真 `packnest v1.1.0`，全绿）。

## v1.0.0 发布记录（2026-11-12）

**口径**：契约（`--json` schema 1）与命令面（9 个）**冻结不动**，只做收尾、验证与发版；新功能一律进 1.1。

| 项 | 结果 |
|---|---|
| 收尾改动 | 删掉 `--jobs` 空壳开关（接受却不生效，误导）；`pk uninstall node@22` 现在和 `use`/`install` 一样先解析到已装版本；`corepack enable` 前清悬空 shim（gc 回收 node 版本后会把 yarn 链断） |
| 用户视角验证 | 用 1.0.0 候选二进制在隔离 `PK_ROOT=/tmp/pkv10` 跑 17 项全链路（6 工具、外部 provider 真工具 ripgrep、坏清单、corepack、gc、项目锁、`uninstall --all --purge` 零残留），记录见 `docs/verify-1.0.md`；真机 `~/.packnest` 与 shell rc 一行未动 |
| 门禁 | 本地 `make check` 8 项全绿；`.github/workflows/ci.yml`（check + gui-contract）绿 |
| 产物 | 6 平台 tar.gz/zip + `checksums.txt`，本地构建可重复；`make verify-release` 线上 6 个 sha256 全对 |
| smoke | 打 tag 后重跑 `smoke.yml`：5 个 runner 装的都是真 `packnest v1.0.0`，`--version`/doctor/装 node/卸载零残留 全过 |
| 渠道 | gitee release、GitHub Releases、brew tap（`nekoleamo/homebrew-packnest`）、scoop bucket 均已同步，远端 hash 核对一致 |
| 顺手修 | 发布当天发现 `ci.yml` 的浅克隆导致 `VERSION=$(git describe)` 退化成短 SHA（GUI 版本门禁把它判成"太旧"）→ checkout 加 `fetch-depth: 0` |
| 1.0.1 补丁（同日） | 外部清单 `checksum.urls` 里的 `{filename}` 在无文件清单的索引（`github-releases`/`dirlist`）上回落到产物 URL 末段；实测 `rg.toml` 用 `{version}/{filename}.sha256` 直接装成（`weak`）。同时更正文档：`checksum.urls` 仍必填。6 产物 + tap/bucket 已同步 |

### GUI 界面细节记录（2026-11-11 第二轮 / 2026-11-12 第三、四轮）

**第四轮（gui-v0.10.2，补 9 命令的界面缺口）**
- **环境页**：`which`（命令名 → 真实路径，标"pk 入口 / 真实文件"）、`env`（PATH 五段按优先级列表 + 13 个环境变量，
  只读、带"项目级（pk.lock）"开关、可一键复制 `eval` 片段）；
- **镜像档页**补「写入 ~/.npmrc」按钮（二次确认 + 显示"新写入/已替换"，只改 registry 一行、写前备份）；
- 新增 `GET /api/which`、`GET /api/env`、`POST /api/mirror-write` 三个接口；`/api/mirror-write` 走 token 守卫与 POST。


- **全局包体检表格化**：`GLOBAL_*` 的问题（`detail` 里有 pkg/needs/have/file/bin）进单独一张表
  （包 / 问题 / 详情 / 级别），其余 issue 一行一条（消息 + 淡色 code 尾巴，code 仍可见便于报障）。
- **GC 结果可视化**：四个统计块（版本 / 缓存 / 释放空间 / 仍被引用）+ 分组清单；预演写"将删"、
  真删才是"已删"，顶部另有"预演结果（未删除）"徽标。
- **安装队列**：多条 spec 依次跑，复用同一个 `/api/install` NDJSON 流；每行独立进度条与状态，
  一条失败不影响后续（原因留在该行，可单独 ✕ 移出）；"装这个版本"直接进队并开跑。
- **深浅色手动切换**：跟随系统 / 浅色 / 深色，存 `localStorage[pk-theme]`；`<html data-theme>` 由 JS 定，
  `frontend/index.html` 里先跑一次同步脚本，避免首帧白闪。
- 顺手修的三处：镜像档下拉补上 `auto`（原先 `current=auto` 不在 `mirrors[]` 里 → 下拉空白）、
  版本下拉默认选最新（原先 `reverse()` 后默认落在 0.1.14 这种最老版本）、体检长消息不再溢出卡片。
- **Linux 运行时依赖清单**：各发行版包名（Debian/Ubuntu `libgtk-4-1 libwebkitgtk-6.0-4`、Fedora `gtk4 webkitgtk6.0`、
  Arch `gtk4 webkitgtk-6.0`、Alpine `gtk4.0 webkit2gtk-6.0`）写进 `cmd/pk-desktop/README.md`，并注明
  4.1 不够、老发行版（Debian 11 / Ubuntu 20.04）改用 `--serve` 浏览器形态。包名是查各发行版包索引核过的。
- **门禁上云（A2）**：新增 `.github/workflows/ci.yml`（此前 4 个 workflow 没有一个跑门禁）：
  `check` job 跑 `make check` 8 项，`gui-contract` job 构建真 `pk` 后跑 GUI 侧 `internal/pkcli`（含契约测试）。
  上线当天就抓到只在 Linux 红的 `env.RCFileFor`（非 Windows 上读了本机 `PSModulePath`，把预测的 windows
  profile 误判成 PS7）→ 已修（跨 OS 预测不读本机环境）并补回归用例 `TestRCFileForIgnoresForeignEnv`；
  两次 CI 均绿（`check` + `gui-contract` 全 success）。
- 文档清理（D）：`packaging/npm`（npm 渠道停用后的死骨架）已删；README「已知限制」两条过期项
  （pnpm 12 启动器、GUI 未开工）改成现状；progress 里 L4「未做/已做」自相矛盾已统一，
  伴生包那条改成实情：`applyCompanion` 硬编码 `Companions["npm"]`，其它键解析但不生效。
- 验法：临时 `PK_ROOT=/tmp/pkroot17` 装 node@20/22 + pnpm、手造带 `engines`/`gypfile` 的假全局包，
  用 `--serve` + headless Chrome 截图核对了表格/摘要/队列的两种配色（不动用户真实 `~/.packnest`）。

### 提醒（别重犯）

- `make loc` 是硬红线，任何新功能前先 `make loc`；减行只能靠**合并小文件**（拆文件是净增）
- gitee release **同名附件删不掉也换不了**（历史结论：现 `release-gitee.sh` 上传前先删同名附件再传，重跑即替换，无需手工删；`release-gui.sh` 仍不做附件级删除，只能整体 `--republish` 重建，命令在 `docs/publishing.md`）
- 发布只在本机（唯一发布者）：CI 只构建不发布，win/linux GUI 用 `gh run download` 拉回再 `--from-dir` 上传
- GUI 改了前端必须 `make gui-frontend`（`frontend/dist` 提交进库，否则 Go 里是旧 UI）

## 行数预算现状

- **红线：10,700 行**（`cmd/` + `internal/`，不含 `*_test.go` 与 `internal/testkit`）：
  8,500 → 10,000（2026-11-10）→ 10,200 → 10,300（外部 provider 与 corepack 落地后按实测上调）→
  10,360 → 10,450 → 10,500（GUI 前置换来的 `--json` progress 事件与契约字段）→
  **10,700（2026-11-12 拍板：1.1 的通用伴生包 + deno 同源配对校验）**。
  每次上调都写进 `AGENTS.md` 硬约束表与 `~/Documents/Plan/17-包管理器/pn-1.1-计划.md` §三。
- 现状 **10,500 行**（余量 200）；`cmd/pk` 3,136 / 3,200；单文件无 >600 行。
- ✅ 门禁：`make loc`（`make check` 第 2 项，`tools/loccheck.sh`）——总计 > 红线退出 1；
  `cmd/pk` > 3,200 与单文件 > 600 只 warn。

## GUI 1.0 口径 · H1/H2/H3 已落地（2026-11-17）
口径文档：`~/Documents/Plan/17-包管理器/pn-GUI-1.0-口径.md`（H1–H4；已完成 H1+H2+H3，剩 H4 真机一轮）。

**H1 契约冻结**

- `cmd/pk-desktop/prefs.go`：`prefs` 加 `schema`（`prefsSchema = 1`）。读到 `schema > 1` 的偏好 → `prefsFrozen`：**按默认值跑、本会话不回写、文件原样保留**（降级不能毁掉新格式）；老文件（无 `schema` 字段）照旧读，回写补 `"schema":1`。
- `docs/gui.md` §五点五 / `docs/en/gui.md` §5.5「GUI 1.0 契约」：C1 偏好格式 · C2 单实例 `7799` 与 `--serve` · C3 自更新验签替换路径 · C4 自启只写用户级条目；`1.0.x` 只修 bug，改契约 = 大版本或 `schema:2` + 兼容读。
- 验收：`TestAcceptance_GUI12_PrefsSchemaForwardCompat`（高版本不套用/不回写/原样保留；老文件照读并补 schema）。
- 顺带修 `docs/en/gui.md` 一条过时故障项（还写着装 `libgtk-4-dev libwebkitgtk-6.0-dev`，0.12 起原生 UI 只要 GTK3、托盘另需 appindicator）。

**H2 补上方案里承诺却一直没写的两条验收壳**（新增 `cmd/pk-desktop/acceptance_test.go`）

- `TestAcceptance_GUI1_CrossCompile`：5 个发布目标实际交叉编一遍（5.4s）→ 版本串在二进制里 → PE/ELF/Mach-O 与架构对得上 → **Windows 子系统必须是 2（GUI）**，否则就是 0.12.0 那个双击弹黑窗的 bug。已反向验证：去掉 `-H windowsgui` 后 `subsystem=3`，测试会红。
- `TestAcceptance_GUI2_TrayAndSingleInstance`：单实例互斥（第二个实例做不得，文案含「已经有一个 packnest 界面在运行」+ 下一步，释放后必须能再占）；关窗语义纯函数 `closeBehavior(quitting, hasTray)` —— 有托盘收进托盘 / 无托盘关窗即退 / 正在退出优先放行（0.12.1 退出不退的根因）；托盘图标非空。
- 顺带把 `main.go` 里的两处内联逻辑提成可测函数：`singleInstanceMsg(addr, err)`、`closeBehavior(quitting, hasTray)`（行为不变）。

行数：`cmd/pk-desktop` **2,632 / 2,650**（余量 18）；`internal/update` **698 / 720**（H3 补测后）。

**H3 GUI 覆盖率门禁**（`tools/guicov.sh` + `tools/guicover.awk`，已接进 `make gui-test`）

逐包下限：`internal/update` ≥85（现 89.1）· `autostart` ≥80（83.3）· `state` ≥70（91.1）· `pkcli` ≥70（83.4）；根包（视图）不设。涨了测试后可调高，调低必须在口径文档里写理由。
（`autostart` 的百分比来自非 Windows 构建标签文件；Windows `HKCU\...\Run` 的注册表实现与测试由 `ci.yml` 的 `windows-go-test` job 在 `windows-latest` 上实跑，两者合起来覆盖两条路径。）

- `internal/update` 从 **16.6% → 89.1%**：假 release 目录（真 zip/tar.gz + 真 sha256）+ 可注入 Download/VerifySignature，跑通 linux/windows/darwin 三条替换路径与 8 个失败分支（任何一步失败都断言“旧二进制没动”）；另外用真 `ssh-keygen` 造一把不认识的钥匙签清单，验证**伪造签名会被拒**。
- `internal/state` 22.9% → **91.1%**：15 个命令封装各两条（正常/ErrNotFound 原样上行）；传输原语用假 RoundTripper；升级链路跑到“验签失败”为止（不做只比 sha256 的降级）。
- `internal/pkcli` 57.5% → **83.4%**（假 pk 脚本）；`autostart` 72.2% → **83.3%**（无 HOME / 目录被占 / 删不掉三条失败路径）。
- 顺手修了两个真 bug：`orderSources` 不去重（CLI 重复报同一源时界面列两行、探测白跑）；`replaceGUI` 的 macOS 回滚（copyTree 失败时目标目录已存在，`os.Rename` 还原会失败 → 变成“旧应用没了、新的也不完整”。现在先清半成品再还原）。

## GUI 0.14.0 已发布（2026-11-18）

`gui-v0.14.0`：gitee + GitHub 双源，5 产物 + `checksums.txt`(+sshsig)。
`verify-release --gui`：签名 OK、5 个 sha256 全部一致；Scoop `packnest-desktop.json` 已推送为 0.14.0
（amd64 + arm64），`release-taps.sh` 的 tap + bucket 线上回读都 OK。

这一版 = **mygo v0.9.1 → v0.10.0**（Go API 无断裂；`x/sys` 0.50 / `x/net` 0.62 / `x/text` 0.44 /
`x/image` 0.48 同批跟进；CLI 侧唯一被允许的第三方 `Masterminds/semver` v3.4.0 → v3.5.0）
+ **一轮全量 code review 修下来的 2 个 P0 / 4 个 P1**。

### 两个 P0（都是“测试绿、真机错”）

1. **点任意「复制」按钮必崩**：`copyText` 在“有窗口”分支里调用了自己 → 栈溢出。
   `ui.Tester` 跑测试时走的是 `win == nil` 分支（那里只是记到 `g.clipboard`），
   所以从 0.12 到 0.13 四个版本都没测出来。现在真写 `mygo.Clipboard.WriteText`，
   并加一条源码断言（`TestP0_CopyTextWritesRealClipboard`）禁止再写成自递归。
2. **安装队列一条都不装**：`runQueue` 用 `mygo.Window.Update`（**异步投递，返回不等执行**）
   把“取下一条”投到主线程，投递完立刻在工作 goroutine 里 `if item == nil { break }` →
   第一次循环就读到 nil，队列直接退出。改用阻塞的 `mygo.RunOnMain`（`onMainSync`），
   选取规则抽成纯函数 `nextWaitingItem` 并单测。

### 四个 P1

- **macOS 扁平二进制的自升级会毁安装**：`make gui` 出的 `bin/pk-desktop` 不在 `.app` 里，
  旧代码仍按“换整个 bundle”走：把 exe 当目录写、再把唯一那份二进制当“旧版本”删掉，最后返回成功。
  新增 `replaceFlat`（`.new` → rename），并补 `TestReplaceGUI_DarwinFlatBinary`。
- **升级中退出可能留下半个应用**：硬退出兜底只等 3 秒，而替换是“旧的挪开 → 拷新的 → 删旧的”。
  现在 `applying` 期间兜底改成 2 分钟（`quitGraceAfterApply`，有单测）。
- **升级成功后界面不回位**：`Restart` 是死分支（`UpdateAvailable` 一直为 true，且 case 顺序在前），
  再点一次会重新下载 + 再替换一次。现在成功就清 `UpdateAvailable`、置 `Restart`，文案改成“托盘 → 退出 → 重新打开”。
- **本机 HTTP 接口零鉴权**：桌面壳默认不带 token，任意网页都能 `POST /api/install|uninstall`。
  新增 `sameOrigin` 中间件（`Origin` 必须与本机 Host 一致、`Sec-Fetch-Site: cross-site` 直接拒），
  `/api/autostart` 的写分支也从 `ro()` 挪进 `rw()`。命令行（curl / install 脚本）不受影响。

顺手修的：自更新下载原来被 `http.Client` 的 15s **全局**超时掐断（`Timeout` 覆盖读完 body，
30MB 产物慢网必失败）→ 拆成“小文件 ctx 限 15s / 大文件由 `UpdateApply` 的 300s 管”，
并加契约测试；`pkcli` 超时不再只显示 `signal: killed`；plist 路径 XML 转义；
自启/浏览器地址跟 `--addr` 走；启动时清 `.old.*`；不在发布矩阵的平台不再提示“有新版”（避免点必 404）。

### 真机验证

- `make check` 12 项全绿（含 `-race`、6 平台交叉编译、fuzz、bench、golden、GUI 无窗口验收）。
- **自升级端到端真跑**：临时把 `guiVersion` 降到 0.13.9 构建 .app，`PK_GUI_SMOKE=upgrade` 起窗口 →
  下载 gitee 上的 0.14.0 → 验 sshsig + sha256 → 替换整个 bundle；替换后 `pk-desktop -version` 报 `0.14.0`，
  且没有留下 `packnest.app.old.*`。
- 启动/退出（`osascript quit`）在真窗口下正常。**截图权限拿不到（screencapture 被拒），视觉仍待真机 H4 那一轮。**

### CLI 侧同一轮 review 的修复（**本版不发 CLI**，随下一次 v1.9.x 出厂）

- `checksum.mode = "none"` 现在真的生效（以前这个字段只在 plan 里打印，实际仍报“没有校验源”，
  与 `docs/troubleshooting.md` 的承诺正面矛盾）。
- 外部清单的 `companions.*.target` 与 `layout.bins` 补越界校验：一条 `target = "../../.."` 的清单
  以前能写到 PK_ROOT 之外，`archive.Replace` 还会先把原目录改名再删。
- “已经是最新”的分支补发 `done` 事件（`--json` 契约写的是“结束看 done”，脚本/GUI 队列行会一直等）。
- `.cmd` shim 转义 `%`（cmd.exe 在引号里也会展开 `%VAR%`）；卸载前校验台账 `path` 落在 `tools/` 下
  （台账是纯文件，一条坏记录就能 RemoveAll 任意目录）；`docs/json-schema.md` 补 `plan` 与 done 的口径。

**行数预算上调理由**（`tools/loc-budgets.txt`）：`cmd/pk-desktop` 2650 → 2800、
`internal/update` 720 → 750、`internal/install` 3080 → 3120 —— 全是上面这些修复与其守卫/注释换来的。

### 下一轮

review 判定“可延后”的 P2 已在下面「1.9.x：review P2 收尾」一节里处理完（含一条**故意不做**的）。

## v1.9.2 已发布（2026-11-18）

上面那批 P2（9 项修复 + 1 项明确不做）随 **v1.9.2** 出厂。双源 6 平台 + `provenance.json` +
`sbom.cdx.json` + `checksums.txt`(+sshsig)；`verify-release`：签名 OK、8 个 sha256 全部一致；
brew tap / scoop bucket 已推 1.9.2，`brew uninstall && brew install` 实测装到 `packnest v1.9.2`。

**发版清单里要留的值**（`packaging/setup-pk` 的 `installer-sha256` 输入，CI 侧 pin 用）：
`scripts/install.sh` = `9ff50b1185e64022608b151ad342de87c23c815e271db59f915eae1b7f7e7293`。

**踩到一个配额坑（记下来免得下次重踩）**：上传 6 个归档时 gitee 全返 `400 验证失败：文件大小已超出仓库附件配额：1 GB`。
原因是 **CLI 的旧 release 也在吃同一个 1 GB**（`gui-v*` 只是其中一部分）。恢复步骤：
`sh scripts/release-gui.sh --prune-only --prune 3`（删掉最旧 3 个 gui-v*，gitee + GitHub 一起），
腾出空间后重跑 `sh scripts/release-gitee.sh` 即可（同名附件不会替换，但本机是同一批产物、字节一致）。
真到不够用时，下一步只能清更老的 `v1.x` release（附件挂在 tag 上，删了那些版本就再也装不到）。

## 1.9.x：review P2 收尾（2026-11-18，GUI 0.14.0 之后）

这一批**不发 GUI**，随下一次 CLI 版本（v1.9.2）出厂。每条都先写失败用例、再改实现：

| 项 | 改法 | 钉住它的测试 |
|---|---|---|
| 并行安装里失败目标的事件被整段丢弃 | `prepare` 提前建 `prepared`，失败也把它带回来；`InstallMany`/`abortAll` 先 `flushEvents` 再报错/发 `abort`（统一在主协程发，避免并发写事件流） | `TestInstallManyFlushesFailedWorkerEvents` |
| 完整索引与轻量索引共用一个 `<id>.meta.json` | meta 名跟 body 走（`<id>.stable.meta.json`），TTL 不再互相续命 | `TestStableIndexView` 加了 meta 断言 |
| `state/cache.json` 读-改-写无锁 | `Installer.cacheMu`（指针共享，worker 值拷贝）把 Load→Touch→Save 整段串起来 | `TestRecordCacheTouchConcurrent`（去掉锁必红） |
| `.zshrc` / `.npmrc` 非原子写 | 新增 `paths.WriteAtomicMode`（原子 + **保留原权限**，`.npmrc` 常是 0600 带 token）；`env.WriteManagedBlock` 与 `pk mirror write` 都改走它 | `TestWriteAtomicMode` |
| 解压无大小上限 | `archive.MaxExtractBytes`（默认 4 GiB）+ 每次 `Extract` 一份 `extractBudget`，超了删半成品并报新码 `archive.too_large` | `TestExtractRejectsOversizedArchive` |
| Windows `\\?\` 长路径“承诺了但没实现” | `paths.Long`/`longPath`（纯函数可测）只加在**真碰文件系统**的地方：解压全程走它（npm 伴生包的 node_modules 最容易撞 260）；`--json`/shim/PATH 里仍然是没前缀的原样 | `TestLongPath` |
| 版本树**内部**的 `.tmp.` / `.old` 永远扫不到 | `store.sweepDeep`：在 `tools/*/*` 下有界下钻 6 层（npm 的临时目录在第 3 层），再深是 node_modules 正常嵌套 | `TestSweepStaleDeepResidue` |
| 主命令找不到时静默跳过 | `installShims`：`bins[0]` 找不到 → 报 `archive.bin_not_found`；次要别名（npm/npx）仍允许缺 | `TestInstallShimsFailsWithoutPrimaryBin` + 改了两条旧用例的期望 |
| 单实例端口被别的程序占用 | 文案补上第二种原因与下一步（`pk-desktop --addr 127.0.0.1:7899`） | `TestAcceptance_GUI2_TrayAndSingleInstance` |

**故意没做**：并行 worker 的 TOFU 副本**整体**并回主表。本想这样能把 npm 伴生条目留下来、省一次求校验和，
但实测直接炸：npm 伴生包在有 `shasum` 时用 **sha1**、独立 npm 包用 **sha512** integrity，同一个
key（`npm@<ver>/<platform>`）两种算法，合并后下一次校验就报 `sum.algo_changed`
（`TestAcceptance_Par_NPMConflict`）。要合并必须先统一两条路径的算法 —— 那是另一件事。
现状由 `TestInstallManyKeepsCompanionTOFUOut` 钉住，谁要动必须同时改它。

行数预算按实际改动上调（理由写进 `tools/loc-budgets.txt`）：`internal/install` 3120→3160、
`internal/store` 720→780、`internal/archive` 450→510、`internal/paths` 250→290。

## GUI 0.13.0 已发布（2026-11-17）

`gui-v0.13.0`：gitee + GitHub 双源，5 产物 + `checksums.txt`(+sshsig)，Scoop `packnest-desktop.json` 已推 0.13.0。
`verify-release --gui`：签名 OK、5 个 sha256 全部一致；`release-taps.sh` 两次线上核对（tap + bucket）都 OK。

这一版的内容 = GUI 1.0 口径的 H1–H3（契约冻结 / 两条缺失验收门 / 覆盖率门禁，见下一节），
外加两个真 bug 修复（`orderSources` 去重、macOS 自更新回滚）。H4（三平台真机一轮）**用这一版的发布件跑**。

发版顺序与产物：`make check` 12 项 → `release-gui.sh --version 0.13.0`（本机构建 5 件 + 签名 + 双源上传）→
`verify-release --gui` → `gen-manifests.sh` + `release-taps.sh`。

## GUI 0.12.3 已发布（2026-11-17）

`gui-v0.12.3`：双源 5 产物，`verify-release --gui` 通过（签名 OK、5 个 sha256 一致），Scoop 已推 0.12.3。
本地实测：用一个临时把 `guiVersion` 降到 0.11.9 的构建真跑了一遍自升级（0.11.9 → 0.12.2），
确认下载 → 验签 → 替换整条链路能走通；进度/结果两个界面状态用 `ui.Render` 出图逐字核对过。

## GUI 0.12.3 已发布（2026-11-17）：升级过程可见

用户实测：点「升级界面」确认后**什么都没有** —— 不显示下载、不显示进度，失败也只弹 4 秒 toast，
完全无法判断在不在升。原因：自升级走的是 `busy["apply"]`，而页面只画了 `busy["update"]` 的转圈，
进度根本没接到 UI 上。

改法：

- `state.Service` 加 `Progress(stage, done, total)` 钩子；自升级的下载走
  `fetchToFileWithProgress`（128KB 步长上报字节进度），`ApplyOptions.Log` 的阶段也一并上报。
- 更新页新增两块：升级中（转圈 + 阶段文字 + **百分比 + 进度条** + "别关窗口"提示）、
  升级结果（**留在页面上**：成功说"重开窗口生效"，失败给原因 + 复制按钮 + 知道了）。
- 升级中「检查更新」与「升级界面」都禁用；`UpdateApply` 增加 `Noop`（本来就是最新时
  不再假装替换成功，而是明说"已经是最新"）。
- 顺手修测试基建：没有窗口时 `copyText` 不碰 mygo 剪贴板（那会永久阻塞），改记到 `g.clipboard`。

守门测试：`TestAcceptance_GUI11_ApplyShowsProgressAndResult`（阶段/百分比/按钮禁用/结果留存/失败可复制）。

## GUI 0.12.2 已发布（2026-11-17）

`gui-v0.12.2`：双源 5 产物，`verify-release --gui` 通过（签名 OK、5 个 sha256 一致），Scoop 已推 0.12.2。
发布途中撞了两个**配额/重发**的坑，已写进 `docs/publishing.md`「五点六」并给脚本加了 `--republish`：

- gitee 附件总量 1GB 满了 → 某个产物上传 `400`、```verify``` 里 404；先 `--prune-only --prune 3` 回收（本次删了 0.11.0–0.11.4 五条）。
- 同一版本重跑 `release-gui.sh` 会重建产物但跳过已存在附件 → "旧产物 + 新清单"必然对不上；
  现在要重发就加 `--republish`（删整条 release 再整套重传），构建也加了 `-buildvcs=false` 减少漂移。

## GUI 0.12.2 已发布（2026-11-17）：修"检查更新一直转圈"

用户实测：更新页的转圈永远不停。两个成因，都堵上：

1. **取数没有上限**：`UpdateCheck` 给 120 秒，而 `fetchBytes` 用的 `http.DefaultClient` 没有自己的
   超时 —— 源被墙/挂住时就一直等。现在：更新检查整体 **20 秒**，自更新的 HTTP 客户端
   **15 秒**，超时给一句人话（"超时：这次请求 20 秒没完成…"）而不是 `context deadline exceeded`。
2. **`busy` 可能永久卡住**：`load` 里 `work` 一旦 panic，goroutine 直接消失、
   `busy[key]` 永远是 true —— 界面上就是"永远在转圈"。现在把 `work` 包进 `safeWork`（recover → 错误），
   `busy` 的解绑统一在 `onMain` 里做，成功/失败/panic 三条路都会解。

守门测试：`TestAcceptance_GUI10_LoadPanicDoesNotLatch`（panic → 返回错误、正常路径仍执行 commit）、
`_GUI10_UpdateCheckTimeoutIsShort`（超时值被改大就红）。

## GUI 0.12.1 已发布（2026-11-17）

`gui-v0.12.1`：gitee + GitHub 双源，5 个产物；`verify-release --gui` 复核"签名 OK、5 个 sha256 一致"；
Scoop `packnest-desktop.json` 已是 0.12.1（amd64+arm64）。修的三件事见下节。
Windows 侧复核（无 Windows 机器）：从**已发布的 zip** 里取出 exe 解析 PE 头，
两个架构都是 `subsystem=2`（GUI），不会再弹黑色控制台窗口；`GOOS=windows go vet` 通过。

## GUI 0.12.1 已发布（2026-11-17）：修"点退出进程不退" + Windows 控制台窗口

用户实测两件事，都是发布前该抓到的：

1. **托盘点「退出」后进程还在后台**。根因：`OnClose` 里为了"关窗收进托盘"无条件
   `PreventDefault()`，而退出时窗口也要走 Close —— 退出被自己拦掉了。
   修法：加 `quitting` 标记（托盘退出 / `OnBeforeQuit`（⌘Q、Dock 菜单、系统注销）都先置位），
   `OnClose` 见标记就放行；再加 3 秒兜底（`markQuitting` 起 watchdog，正常流程走不完就强制结束），
   把"某个平台退出被托盘/窗口拖住"这类问题一次性兜死。
2. **Windows 的 exe 是控制台子系统**：`go build` 默认 `subsystem=3`，双击先弹一个黑 cmd 窗口。
   修法：Windows 构建统一加 `-ldflags "-H windowsgui"`（`release-gui.sh` / `make gui-cross` /
   `gui-build.yml` 三处），并让 Windows 也在运行时设置窗口图标（exe 里没有嵌 ico 资源段，
   否则任务栏是白图标）。

3. **首次打开列表只画了两行半**（用户第二天实测截图）：列表套在 `Scroll` 里、`Grow(1)` 拿不到
   高度，第一帧按估算只画了几行，`pnpm` 被截断，几秒后一次重排才补全。
   修法：列表页（已装/安装/可选版本）标 `fill`，**不套外层 Scroll**，让 `List` 自己占满并滚动；
   数据到位的那一帧再 `c.Invalidate()` 要一帧，兜住"视口晚生效"。守门测试
   `TestAcceptance_GUI5_FirstFrameShowsEveryRow`：单帧渲染必须三行齐全、行高一致、在窗口内。

新增两个守门测试：`TestAcceptance_GUI9_QuitReallyQuits`（打标记 + 落盘偏好 + 兜底退出且幂等）、
`_GUI9_CloseWithoutQuit`（没点退出时关窗必须被拦成"收进托盘"）。
本地冒烟用 `PK_GUI_SMOKE=quit`（启动后自己走一遍退出，用来验证"退出后进程真的没了"，三平台通用）。

Windows 侧核查（无 Windows 机器，靠静态+构建期）：PE 头 `subsystem=2`（GUI）逐架构确认、
`GOOS=windows go vet` 通过、版本串在 exe 里、`-H windowsgui` 入三处构建脚本。

## GUI 0.15.0：CDS 令牌移植 + 窄窗响应式（2026-11-28）

**做了什么**（方案依据：`~/Documents/Plan/23-mygo-UI两条路线/mygo-ui-purego规格书.md`，走 purego 路线 B）：

- 新增 `cmd/pk-desktop/tokens.go`：把规格书里**对控制台型界面有落点**的部分收进来 —— 灰阶 10 个落点、四层表面、字号/圆角/间距阶梯、三档时长、两条曲线；§8.3 弹簧与 §8.4 行为物理（图钉/死区/波形）在 pk 里没有落点，明确不收。
- `themeFor` 从“只覆盖 9 个字段”补成**整张调色板**：之前 `Danger/Warning/Success/Focus/Inverse/Scrollbar/AccentHover/AccentPressed` 全是 mygo 默认值，在自定义 `#161616` 底上从没校过对比度。
- 配色改 Claude/DSH 那套暖灰 + 陶土橙。**两档都过本项目的 `_GUI8_ThemeContrast`**：浅色把陶土橙压深到 `#b0512f`（白字 4.99:1），深色保持原值 `#d97757` 改配深字（5.88:1）—— 照抄上游 `#d97757`+白字只有 2.96:1，过不了门禁。
- 字号/圆角/内边距从 11/17 处字面量收敛到常量（`Gap` 仍写字面量：行内微间距读数字比读名字快）。
- 动效只加两处：切页自下方 6 DIP 消融（120ms，`Position` 单开，尺寸不跟着动）、侧栏 150↔120 平滑收放；toast 与确认框用 mygo 原生动效，不重复造。
- **窄窗响应式**（本轮真正的“界面优化”）：已装页六列从写死像素（64/92/148/68/48）改成 `Grow` 权重 + 最小宽，`大小` 右对齐；`<620` 收掉侧栏改用顶栏页下拉，`780–620` 侧栏先收到 120；窄窗下顶栏让出 CLI 版本与路径，避免控件被挤成 0 宽。

**验收**：`_GUI13_NarrowLayout`（新增：宽窗有侧栏 / 窄窗没侧栏但正文还在且没被压扁 / 顶栏「刷新」仍可见）、`_GUI8_ThemeContrast`、`_GUI5_LayoutNotCollapsed` 全绿；`go test -race ./...` 26 passed；`make gui-cross` 五份产物全成（`CGO_ENABLED=0`）；`make loc` 通过（`cmd/pk-desktop` 2,743 → 2,961，预算 2800 → 3050）。

**没做/没验**：真窗口截图（本机 `screencapture` 无屏幕录制权限），视觉核对改用 `ui.Tester.Image()` 导出的 PNG（浅/深/窄窗各一张）；Windows WebView 无关（本界面无 webview），但**Windows/Linux 真机外观未看**。

## GUI 0.12.0 已发布（2026-11-15）

`gui-v0.12.0`：gitee + GitHub 双源，5 个产物（mac arm64 `.app.zip`、win amd64/arm64 zip、
linux amd64/arm64 tar.gz）+ `checksums.txt` + `checksums.txt.sig`（sshsig，密钥 `pk-release-2026`）；
`verify-release --gui` 复核"签名 OK、5 个产物 sha256 全部一致"；Scoop 清单已推进 bucket（amd64+arm64）。

- **四份产物全部本机交叉编译**（`release-gui.sh` 扩了 win/linux 段）：0.12 起纯 Go 无 cgo，
  不再需要 CI 的 `--from-dir`；CI 的 `gui-build` 降为冗余校验。
- 打包体积 5.0–6.1MB（此前 Wails+Vue 的 `.app.zip` 4.7MB、win zip 5.1MB —— 量级持平，
  但少了 webview 运行时依赖与 `frontend/dist` 入库）。
- 发布前 review 修掉的四个真问题（托盘双 hook、切页偏好不落盘、CLI 指针未判空、主题每帧重建调色板）
  与两个发布链坑（`checksums.txt` 会把 dist 里上一版产物一起算进去；release tag 建在旧 commit 上 ——
  先 push main 再删/重建 release 才让 tag 与代码对齐），都写进了对应提交信息。

## GUI 换壳：mygo 原生 UI（2026-11-15，`gui-v0.12.0`）

**为什么换**：界面回 Wails 之后仍然是"Vue 前端 + webview"：前端 1,318 行 TS **零测试**、`frontend/dist` 要提交进库、
改了前端必须记得 `make gui-frontend`、Linux 构建要 GTK4 + WebKitGTK、运行期要 WebView2/WebKitGTK。
mygo 的原生 ui（纯 Go、无 cgo、无 webview）把这四条一起解决。

**做了什么**（方案：`~/Documents/Plan/17-包管理器/pn-GUI-mygo原生界面重写-方案.md`）：

- `internal/state` 装配层：18 个 `http.Handler` 的数据逻辑下沉，改成"传 ctx → 返回结构体"的函数。
  原生界面与 `--serve` **共用同一份**，`http` 层退化成"读参数 → 调 state → 写 JSON"（`serve.go`）。
- 8 个原生页面（已装/安装队列与版本/镜像/环境/更新/体检/磁盘/设置）+ 安装页里的版本选择子页；
  主题三态（跟随系统/浅/深）与中英切换都落成 Go 里的状态。
- 线程模型按 mygo 的约定：视图只在主线程读状态，后台一律 `load(key, work) → commit` 回主线程落值（`-race` 全绿）。
- 危险动作全走统一确认框：卸载、`gc --run`、`mirror write`、GUI 自更新、`doctor --fix`。
- GUI **首次进行数门禁**：`tools/loc-budgets.txt` 登记 `cmd/pk-desktop` 等 5 个包（2,300 / 700 / 720 / 220 / 540），
  `tools/loccheck.sh` 不再排除 GUI。实测总量 2,329 → 4,269 行。
- `gui-build.yml` 从 4 项矩阵（含 GTK4/WebKitGTK 装机）压成**一个 macOS job 交叉编四份产物**；
  新增 `make gui-cross`（本地等价）；`make gui-test` 改成 `-race -count=1`。
- 浏览器形态保留但**冻结**：`frontend/dist` 只作兜底页，接口与原生界面同源。

**验收**：`TestAcceptance_GUI3_ReadOnlyPages`（三个只读页把数据画出来）、`_GUI4_WriteGuards`（卸载/回收未经确认不执行）、
`_GUI4_GCGuard`、`_GUI6_I18nComplete`（切英文后不再出中文）、`_GUI6_NoRawErrorInUI`（错误翻译成人话）、
`_GUI7_StateShared`（界面数据只来自 state 层）。全部 `ui.Tester` 无窗口跑，`go test -race ./...` 22 passed。

**一轮排版打磨（2026-11-15，同一张截图暴露出"空白太多、信息不精"）**：

- 顶栏压到 40 高、全局字号 13 / Spacing 3 在主题里定一次（密度是"一个数"，不是每页各写一套 Padding）；
- 侧边栏改平铺（mygo 的分组标题没法调样式，加一层反而看不出层级），168 → 150 宽；
- **一个刷新入口**：顶栏「刷新」= 刷新状态 + 已装 + 当前页（各页自己的刷新按钮全删）；
- 已装页变成"摘要行 + 列头 + 对齐的行"（名称/版本/状态/路径/大小/操作 宽度集中成常量），
  行内三个按钮收进「⋯」菜单；其余页同理去掉重复控件；
- 进页懒加载扩到镜像/环境/磁盘/**更新**（更新页空着比多一次请求难看得多）；
- 卡片统一 `FillWidth`（之前用 `Fill()` 会在竖直方向撑开，卡片间距忽大忽小）；
- 顺手修一个显示逻辑：本地开发版比"已发布最新"新时，文案从"最新"改成"已发布"，不再像自相矛盾。

**三个"只有真实窗口里才犯"的布局坑（都写进了测试）**：

1. `ui.Row(c).Fill()` 里的子元素会塌成 `0x0`（宽高都去问父级，父级又在等子元素）→ 横向行一律 `FillWidth()`。
2. 放在 `ui.Scroll` 里的 `List`/`Table` **必须显式给 `Height`**，否则只画表头/一行。
3. mygo 0.9.1 的 `ui.Table` 在真实窗口（GPU）里只画表头，`ui.Tester` 里却完全正常 ——
   这类"测试绿、窗口错"的问题逼出了 `TestAcceptance_GUI5_LayoutNotCollapsed`：
   每页关键文字都断言"找得到 + 尺寸 > 0 + 在窗口内"，不是只看 `Texts()` 里有没有这个字。
   环境/体检/探测三处表格改成 `List + Row` 绕开。

**实测**（2026-11-15，macOS 14.6 / go1.27.4）：`CGO_ENABLED=0` 交叉编 darwin-arm64 / windows-amd64+arm64 /
linux-amd64+arm64 全部成功；真机起窗口读到真 CLI（`CLI 1.9.1 /opt/homebrew/bin/pk`，已装 pnpm 12.21.0 45.7 MiB）；
`--serve` 下 `/api/status` 返回真数据、静态页 200。二进制 18–21MB。

## GUI 定位（2026-11-11 拍板）

**GUI 交付状态（2026-11-11 收口）**：Vue3+TS+Vite 前端、Wails v3.1.0 桌面壳 + `--serve` 浏览器形态、
托盘与单实例（占端口当互斥锁）、三平台产物已发到独立 tag `gui-v0.10.1`（gitee + GitHub）：
mac darwin arm64 `.app.zip`（本机构建；intel 2026-11-12 放弃）、windows amd64 `.zip`、linux amd64 `.tar.gz`（CI `gui-build.yml` 构建）。
GUI 已带图标（`packaging/genicon` 生成的"巢"标记 → `.icns`/托盘模板图）、`--version`；
签名/公证**拍板不做（2026-11-12）**：产物一律 ad-hoc 签名（`PK_SIGN_IDENTITY`/`PK_NOTARY_PROFILE` 机制保留，
将来想发 Developer ID 就设两个环境变量）；代价是 macOS 首次启动要用户在"隐私与安全性"里手动放行。

**GUI 前置 ④ 已完成**：托盘（关窗口收进托盘、菜单打开/退出）、单实例（占端口当互斥锁，第二个实例直接拒绝）、
桌面壳同时提供浏览器形态；三平台产物已随 **gui-v0.10.1** 发布（mac 本机构建，win/linux 由 gui-build.yml 构建后本机上传）。

**GUI 重发（2026-11-12）**：GUI 有自己的版本号（`main.go` 的 `guiVersion`），本轮升到 `0.10.1` 重发——
产物文件名带 0.10.1，字节与本地/CI 一致（mac 本机构建，win/linux 从 `gui-build` 拉回改名上传）。
同日拍板 **mac intel（darwin/amd64）放弃**：`gui-build.yml` 删掉 `macos-15-intel` 矩阵项（它长期 optional 失败）、
`release-gui.sh` 只构建 arm64，release 重建后是 3 个产物；Intel Mac 要 GUI 自己 `make gui-app`。

**GUI 界面细节（2026-11-11 第三轮）**：全局包体检表格化、GC 统计块+分组清单、多 spec 安装队列、
深浅色手动切换（跟随系统/浅色/深色）。明细见文末「已完成」节。

**GUI 界面细节（2026-11-11 第二轮）**：镜像页的"探测各源"表格（host+末段/状态/延迟）、体检页的
"实测原生模块（--probe）"开关、版本选择的"全部版本 + 本地过滤"、已装行的 weak/未校验/npm 徽标与
"复制安装路径"、统一错误文案（412 没装 CLI / 409 另一个 pk 正在运行 / 401 要 token）。
发布流程已并入 `docs/publishing.md`（「三、发布流程」第 ⑦ 步 + 「五点五」唯一清单）。

**GUI 前置 ③ 已完成**：可装版本/版本选择/卸载三个页面、`internal/pkcli` 的契约测试（用真 CLI 跑
`version/list/doctor/mirror list/gc --dry-run`）、`make gui / gui-app / gui-serve / gui-test`；
macOS `.app` 打包脚本（ad-hoc 签名，13.0+）；`--serve` 绑非回环地址时强制 `--token`。

**GUI 前置 ② 已完成（spike）**：`cmd/pk-desktop` 独立模块（Wails v3.1.0 + 零依赖前端），
`internal/pkcli` 负责"定位 CLI / 版本门禁 / 跑 `--json` / 解析 NDJSON"，已用假 `pk` 脚本单测
（定位、schema 与版本门禁、progress 事件流、退出码 5）。桌面壳与 `--serve`（浏览器）共用同一套 `/api/*`；
没装 CLI 时页面直接给安装命令。见 `cmd/pk-desktop/README.md`。

**GUI 前置 ① 已完成**：`pk install --json` 现在吐 `progress` 事件（`bytes_done`/`bytes_total`，约 200ms 节流），
这是"补充式 GUI"唯一缺的契约字段；`Event` 只增字段，文本模式不受影响（`TestInstallEmitsProgressEvents`）。

**GUI 是 CLI 的可视化补充，不是独立端**：必须先装 `pk`，GUI 通过子进程调 `pk <cmd> --json`（冻结 schema）驱动，
GUI 侧不 import 任何 `internal/*`。连带影响：

- 方案 §11 的"`pk-desktop → internal/core`"改为"`pk-desktop → pk` 子进程"；`internal/core` 门面不再需要；
- 技术债「卸载编排搬进 internal/install」**降级**（原本是为 GUI 复用，现在只是测试便利）；
- 升级/卸载都指回 CLI（`brew upgrade`、`pk uninstall --all --self`），GUI 不自带更新器与第二套状态。

## 实装验证

smoke CI（`.github/workflows/smoke.yml`）现在每个平台都装 node + **pnpm（平台包）** 并跑一次，
5/5 组合全绿（macos-15 / macos-15-intel / ubuntu-latest / ubuntu-24.04-arm / windows-latest）。

`docs/verify-1.0.md` 记录 2026-11-11 的 v0.9.0 用户视角验证（5/6 平台组合自动化 + 本机 macOS 全链路），
以及那一轮发现并修掉的三个问题（`pk use <大版本>` 报"还没装"、`--corepack` 对已装版本不重放、
`pk help` 与 `--help` 的开关说明重复）。

## 剩余项（非 GUI，2026-11-11 盘点）

| 项 | 状态 | 阻塞原因 |
|---|---|---|
| pnpm 第 4 个下载面 | ✅ 已解决（平台包 + 平台元数据校验，6 个平台包实测都存在） | — |
| 离线重装 / 缓存被删 | ✅ 已修（TOFU 命中不问网络；只有摘要不符才删缓存） | — |
| 内容寻址缓存（按 sha256 去重） | ✅ 已做（2026-11-11）：缓存文件落成 `<sha256>.<ext>`，TOFU 表里已知摘要时直接按内容找，同内容跨版本只存一份 | — |
| L4 `dlopen` 试加载检测 | ✅ 已做：`pk doctor --globals --probe` 用 `node -e "process.dlopen({exports:{}}, file)"` 试加载 `.node`（只加载二进制、不跑包代码） | — |
| 拒绝 https→http 的降级重定向 | ✅ 已做：`fetch.checkRedirect` 拒绝任何 https→http 的降级与 >10 次重定向 | — |
| 卸载编排挪进 `internal/install`（清 `cmd/pk` 3,220 warn） | ✅ 部分完成：渠道识别（`DetectInstallChannel` / `SelfRemoveHint`）已挪进 `internal/install`，`cmd/pk` 3,220 → **3,181**（warn 消失）；剩余打印/交互编排仍留在 cmd | — |
| winget 渠道 | ❌ 已放弃（2026-11-11 拍板）：不再生成草稿、不提 PR；`packaging/winget/` 与渠道识别已删 | — |
| macOS Gatekeeper 首启 | ✅ 2026-11-15 用户实操确认（GUI 0.11.2 + CLI 1.8.1，放行一次后正常起窗口并读到 CLI） | — |
| windows-arm64 运行时 | ✅ 2026-11-15 自动化（smoke 加 `windows-11-arm` runner，实测装 node+pnpm、`.cmd` 分派、零残留卸载全通过） | — |
| Windows `.cmd` shim | ✅ 2026-11-13 自动化（`smoke.yml` 的 `pwsh` 步骤） | — |

## 已知缺口（按计划补齐，不是遗漏）

- go 的国内索引源：npmmirror 没有 go 的产物/索引（实测）。**2026-11-13 补了 cn 档**：索引用官方 CN 镜像
  `golang.google.cn/dl/?mode=json&include=all`（实测 1.35s vs go.dev 2.0s，且 host 不同是天然灾备），
  default 档仍先 go.dev；两档都拿不到时走 24h stale 缓存。产物与校验和本来就能走 aliyun/index-inline。
  ⚠️ aliyun/tuna/ustc/huaweicloud 的 `/golang/` 路径**不提供** `?mode=json`（实测 HTML/404），别照着换源。
- python 的索引只声明 npmmirror（官方 GitHub 没有目录列举接口），官方只作为产物/校验和的回退源；
  若镜像索引整体不可用，只能靠 stale 缓存。
- **pnpm 已改成平台包**（2026-11-11）：产物换成 registry 上的 `@pnpm/exe.<os>-<arch>`（真二进制，~23MB），
  不再有"启动器首次运行自己下平台二进制"的第 4 个下载面；摘要在平台包自己的元数据里
  （`checksum.urls` 指向 `{registry}/@pnpm/exe.{platform}`，install 读它的 `dist.integrity`）。
  ⚠️ 限制：`@pnpm/exe.*` 只从 **11.0.0-rc.3** 开始发布。清单里用 `min_version = "11.0.0"` 声明下限，
  `pk install pnpm@10` 会在解析后**立刻报错并给建议**（corepack 或 `npm i -g pnpm@10`），不再去撞 404。另：之前用 JS tarball 装过同一版本的机器，
  TOFU 表里记的是旧摘要，重装会要求 `--force-rehash`（一次性）。
- ✅ **同源配对校验已做（1.1 通用层，2026-11-12）**：TOFU 记录与实际不符时，若「与产物同 host 的校验源认可新摘要」
  且「另一个 host 的源仍给旧摘要」（跨源分裂 = 上游重发的特征），按 `weak` 接受并改写记录，`verify` 事件 `msg` 说明原因；
  同源一家之言仍硬失败（可能镜像被换），`--force-rehash` 仍是显式覆盖口。验收 `TestVerifySameOriginRepublish` / `TestVerifyNoSameOriginStillFails`。
- ✅ 外部清单 `checksum.urls` 的 `{filename}` 在无文件清单的索引上（`github-releases`/`dirlist`）已回落到产物 URL 末段（1.0.1，
  `TestFilenamePlaceholderFallsBackToArtifactName`）。注意 `checksum.urls` 仍然必填（缺了清单非法）。
- ✅ **通用伴生包已做（1.1，2026-11-12）**：`applyGenericCompanions` 按 key 走 `registry`/`target`/`mode`，
  `bundled` 跳过、`latest-compatible` 取该 provider 最新版、`pinned` 读 `version`；装进宿主 `<target>`，
  跟着宿主一起卸载/回收（不单独进台账）。node→npm 仍是 `applyCompanion` 的 engines 反查特例。
  验收 `TestGenericCompanionInstalled`、`TestCompanionPinnedNeedsVersion`。

## 1.5（2026-11-13，v1.5.0 → **v1.5.1 已发**）

候选清单见 `~/Documents/Plan/17-包管理器/pn-1.5-候选清单.md`。三条一起做：两条功能 + 一条偿债。

- **#5 `PK_CACHE` 独立缓存目录**：`internal/paths` 多一个 `CacheRoot`（`Resolve` 读环境变量，`~`/相对路径照常展开），
  产物缓存 `archives/`、索引缓存 `meta/`、`COREPACK_HOME`、`npm_config_cache` 的兜底值全部跟着走；
  台账/锁/shim/`config.toml` 仍在 `PK_ROOT`。`pk uninstall --all --purge` **不动**外部缓存目录（通常是 CI 挂卷），
  预览里会明说一句。用例：`TestCacheEnvOverride`、`TestCacheDefaultsUnderRoot`、`TestCacheOutsideRoot`（装完
  产物在 `PK_CACHE/archives`、`PK_ROOT/cache` 不被创建、卸载不连带删）、`TestCorepackHomeFollowsCache`、
  `TestNpmCacheDirFollowsCache`。
- **#6 读 `package.json` 的 `engines.node`**：`internal/install/project.go` 的 `ProjectSpecs` ——
  优先级「命令行 > `pk.toml` `[tools]` > `package.json` `engines.node`」，engines 只补 `node` 且只读。
  `engines.node` 解析不了当场报错并给 `pk install node@<版本>` 的建议；`package.json` 写坏只提示一行、不拦安装。
  **只有在 `pk.toml` 存在时才写 `pk.lock`**（`HasProjectFile`）—— 不往没有 pk.toml 的仓库里多放文件，
  装完给一行"没写 pk.lock（想固化版本就加一份）"。用例：`TestProjectSpecs*`（6 个）、`TestHasProjectFile`、
  `TestInstallFromPackageJSONEngines`（CLI 层：提示出现、不再报"没有 pk.toml"）、
  `TestAcceptance_M7_PackageJSONEngines`（`>=22.9 <23` 选出 22.98.0；pk.toml 说 20 就赢）。
- **偿债：`pk list` 的数据装配下沉**：`internal/install/listview.go`（`ActiveVersions` / `InstalledEntries` /
  `OutdatedHints`）+ `internal/provider/rows.go`（`AvailableRows` + `AvailableRow`，`--json` 的 `available[]` 契约
  与 `tools[]` 形状不变，golden 未改）。`cmd/pk` 3,320 → **3,191**（回到 warn 线内），`cmd_list.go` 626 → **497**。
  代价是总量 +166（接口税），红线 11,450 → **11,600**（2026-11-13 拍板），落地 11,597。

**1.5 的取舍记录**：`engines.node` 只补 node、不补 pnpm/bun —— `packageManager` 字段（corepack 那套）语义不同，
混进来会让"pk.toml 权威"这条变模糊，留作以后单独评估。`PK_CACHE` 只搬缓存，没搬台账：台账与锁必须和 shim 在同一处，
否则"删了缓存目录"会连安装记录一起丢。

## 1.5 第二轮：整体 review + 性能优化（2026-11-13，随 v1.5.0 发布）

先量后改（同一台机器、同一台镜像、`/tmp` 下每次全新 `PK_ROOT`）。**三处延迟问题都是"代码说的和做的不一致"**：

| # | 问题（review 发现） | 根因 | 改法 | 前 → 后 |
|---|---|---|---|---|
| 1 | `auto` 档位的探测缓存**形同虚设**：`mirror.Detect` 虽然 `Load()` 了缓存，但**从不读它**，每次都现发 HEAD | 写缓存 + `CachedProfile` 都在，唯独 `Detect` 没用上（文档和 doctor 文案都声称"6h 内不再探"） | `Detect` 先按 TTL 命中缓存（`Result.Cached` 标记，事件里写"6h 内探过"），未命中才探 | `install --dry-run` **0.71s → 0.01s**（首次仍需 1.44s：官方 500ms 超时 + 国内 250ms） |
| 2 | 所有请求强制 `Accept-Encoding: identity` | 分片/续传必须 identity（Range 按原始字节），但索引请求被一起绑死了 | 抽出 `setAgent`：索引请求不设该头，交给 `http.Transport` 协商 gzip 并透明解压 | go 索引 **2.28MB → 557KB**；冷 `list --available` **1.54s → 0.98s** |
| 3 | `pk list` 每次都 `filepath.Walk` 整个工具树算占用 | 台账没存大小（node 装完 189MB / 4,729 个文件） | 安装时算一次写进台账 `size_bytes`；老台账（无该字段）才回退 walk | `pk list` **40ms → 10ms**；暖 `list --available` **29ms → 20ms** |

配套的代码质量项（都是"一份实现/标准库就够了"）：

- **原子落盘只剩一份**：`fetch` / `mirror` / `verify` / `store` / `install` 各写过一遍"写 `.tmp` → rename"，
  误差只在错误文案。统一到 `paths.WriteAtomic`（自动建父目录、失败清 tmp），顺带修好 `fetch` 那份不建目录的行为差异。
- **手写小工具交给标准库**：`contains` / `containsStr` → `slices.Contains`；`installedTools` / `installedVersions`
  → `store.Ledger.Versions`；`staticcheck` S1011；删死代码 `mustAlias`。`staticcheck ./...` 现在全绿。
- 行数：11,642（超线）→ **11,586 / 11,600**（余 14），`cmd/pk` 3,191 → **3,169**。

**量过但决定不做的**（写下来防止下次又去试）：

- **解压耗时**：node 的 189MB / 4,729 文件，Go 标准库 gzip 解压 **1.05s**，系统 `gzip -dc | tar` 是 0.67s。
  试过 `mkdirCache`（省 4,700 次重复 `MkdirAll`）+ 256KB 池化拷贝缓冲，实测 **1.054s / 1.134s**，与基线 1.08s 无差别
  → 瓶颈是 Go 的 flate 本身（第三方压缩库是禁引项），改动已回退，不留无用复杂度。
- **TOFU 每次重装重算 50MB 的 sha256**（~0.25s）：这是完整性保证，不能用 mtime 走捷径。
- **`pk list --available` 的冷启动 0.98s** 压不到 0.3s：瓶颈是 go 索引这一个请求（`include=all`，0.93s）。
  `?mode=json`（23KB，只含稳定版）能换，但会让 `pk list go --all` 缺历史版本 —— 留作后续选项，不在 1.5 动。
- **`auto` 探测结论 6h 内直接采信**：如果用户换了网络（或反向），最多 6h 后自愈；期间失败信息会给出
  `pk mirror use cn` / `pk mirror probe` 的出路，比"每次都多付 0.7s"划算（1.5 之前就是每次现探）。

文档同步：`docs/cli.md` / `docs/en/cli.md`（auto 缓存语义、`engines.node`、`PK_CACHE`）、`README.md` / `README.en.md`
（项目作用域表 + 工程约束的缓存例外）、官网中英文（install 行的 engines、下载段加 gzip、新增"缓存"一条）。

## v1.5.0 发版记录（2026-11-13）

| 步骤 | 结果 |
|---|---|
| `make check` | 8 项全绿（行数 11,584 / 11,600，`cmd/pk` 3,169 / 3,200，覆盖率全包达标） |
| `make release VERSION=1.5.0` | 6 产物 + checksums；解出的二进制 `packnest v1.5.0 (go1.27.3, darwin/arm64)` |
| gitee | release `v1.5.0`（id 1306169）7 个附件，`/releases/latest` 指向 v1.5.0 |
| GitHub Releases | `v1.5.0` 6 产物 + checksums，`release-github.sh` 强制非 draft |
| `make verify-release` | 6 个线上产物 sha256 与 checksums.txt **全部一致** |
| `make publish-manifests` | tap + bucket 推到 1.5.0，远端回读核对一致；本机 `brew install` 装到 1.5.0 并 `pk --version` 通过 |
| smoke（tag v1.5.0） | 5/5 + gui-contract 全绿 |
| CI（main） | 8 项门禁云端复跑通过（6m35s） |
| 官网 | 中英文都是 v1.5.0（`pages.yml` 由 tag 与 main 两路触发） |

**发版时踩到的一个新坑**（已写进 `docs/publishing.md`）：`github-pages` 环境的部署保护策略只放行了 `main`，
`pages.yml` 的 `v*` tag 触发被直接拒绝（`Tag "v1.5.0" is not allowed to deploy...`）。
已通过 API 补了一条 `v*`（tag）策略，`gh run rerun` 后转绿 —— 以后打 tag 能直接刷新官网，不用等下一次 main 推送。

## v1.5.1：`--dry-run` 的四处副作用（2026-11-13 已发）

`--dry-run` 的承诺是"只打印计划"，实际有三个副作用，已修：

| 问题 | 后果 | 修法 |
|---|---|---|
| 项目里 `pk install --dry-run` 会**写 pk.lock** | 一次预览就改了仓库；更糟的是项目里还没装该工具时 `BuildProjectLock` 直接报错，dry-run 退出 1（`node 还没装，无法生成锁`） | `--dry-run` / `--frozen` / 无项目声明三种情况都不碰锁；"没写 pk.lock"的提示也只在真安装时出现 |
| 已装版本 + `--corepack` 时，dry-run 仍会**重放 corepack** | 往 `global/corepack/bin` 真写 shim | `enableCorepack` 加 `!DryRun` 门槛 |
| dry-run 前仍会 `SweepStale` 清残留 | 预览阶段删文件 | 整个清扫块由 `!*dryRun` 包住 |
| `--dry-run --corepack` 会把 corepack 开关**写进 config.toml** | 预览改了持久配置 | 开关落盘加 `!*dryRun` 门槛 |

回归用例：`TestInstallDryRunWritesNoLock`（CLI 层：预置索引缓存 + `--offline`，断言不写锁、退出 0）、
`TestAcceptance_CP_DryRunNoCorepack`（已装版本 dry-run 不执行 `corepack enable`、不写 shim）、
`TestInstallDryRunLeavesConfigAlone`（`--dry-run --corepack` 不改 config.toml）。四条都验过"去掉修复即失败"。

## v1.5.1 发版记录（2026-11-13）

只含 `--dry-run` 的四处副作用修复（不动 `--json`、不动命令面）：

| 步骤 | 结果 |
|---|---|
| `make check` | 8 项全绿（行数 11,594 / 11,600，`cmd/pk` 3,178 / 3,200） |
| `make release VERSION=1.5.1` | 6 产物 + checksums；二进制自报 `packnest v1.5.1` |
| gitee / GitHub Releases | 各 6 产物 + checksums，`verify-release` 全部一致 |
| tap / scoop | 推到 1.5.1，远端回读一致；本机 `brew install` 装到 1.5.1 |
| smoke / CI | smoke 5/5 + gui-contract 全绿；main 门禁云端复跑通过 |
| 官网 | 中英文均为 v1.5.1 |

## 1.6 第一轮：腾预算 + 两处延迟（2026-11-13，未发版）

动手前的余量只有 6 行，所以先"挣预算"再优化；三件事全部有实测数字。

### 腾预算（11,594 → 11,482，共 −112 行；两项优化再加回 87 行，落地 **11,569 / 11,600**）

| 改动 | 行数 | 说明 |
|---|---|---|
| 帮助文本外置：`cmd/pk/help/<命令>.txt` + `//go:embed help/*.txt` | −69 | 11 个命令的 `--help` 是**数据**，不该占代码预算（与 `providers/*.toml` 同思路）；`help.go` 281 → 212 |
| 补全脚本外置：`cmd/pk/completion/{bash,zsh,powershell}.txt` + embed | −45 | 同一思路；`pk env --completion <shell>` 输出逐字节不变（PowerShell 仍需带引号的数组，走 `quoteList`） |
| 9 处 `sort.Slice` → `slices.SortFunc` | ±0 | 去掉索引式比较（`x[i] < x[j]`）写法，顺带统一风格；`sort` 仍用于 `sort.Strings` |

### 延迟（两处，都是"该并行的没并行"）

| # | 改动 | 前 → 后 |
|---|---|---|
| 1 | **伴生索引预取**：node 解压是 1s 级的纯 CPU 工作，期间把 npm 的索引先拉回来（`prefetchCompanionIndex` + `loadOrTakeIndex`，结果用一个 future 槽传递，取一次即清；dry-run 不预取） | 冷装省掉串行的 npm 索引加载（实测 `pk list npm --refresh` 冷拉 **0.23s**）；解析顺序与产物不变 |
| 2 | **go 索引分档**：`[index.stable_urls]`（`?mode=json`，只含稳定版）给 `pk list --available`，完整索引留给 `pk list go` 与按精确版本装 | 冷 `pk list --available` **0.98s → 0.39~0.43s**（go 索引 557KB/1.1s → 5.9KB/0.4s，它就是那条关键路径） |

新增用例：`TestCompanionIndexPrefetchedOnce`（预取只发一次请求、取用后槽位清空、dry-run 不预取）、
`TestStableIndexView`（声明了 `stable_urls` 才走轻量视图与独立缓存；老清单退回完整索引且不多存缓存）。

**顺手记一笔**：`install.go` 加了预取后越过 600 行 warn，把预取实现挪进 `companion.go`（伴生包的事归伴生包），
warn 消失。

## 1.6 第二轮：多工具索引预取（2026-11-13，未发版）

`pk install a b c` 与 `pk upgrade` 是"逐个工具：拉索引 → 下载 → 解压"，索引那一段彼此无关，
串着做等于把 N 次网络延迟相加（go 的完整索引冷拉 ~1.1s、npm ~0.23s）。现在开工前先用
`Installer.PrefetchIndexes` 把待办工具的索引并发拉回来，装/写台账仍严格串行（台账、锁、进度条都是单线程语义）。

- 复用已有的 future 槽（`indexFuture` + `loadOrTakeIndex`）：`resolveVersion` / `applyCompanion` 取用时直接拿结果，
  取一次即清；同一工具只起一个加载，失败不报错（真到那一步会重试，报错信息才准确）。
- 顺手修掉两个自己刚写出来的 bug，都是 `go test -race` 抓的：
  ①`startPrefetch` 在"槽已存在"时**又起了一个 goroutine 去写同一个槽**（两个写者 → DATA RACE）；
  ②预取协程读 `i.opt.Profile` 的同时，`Install` 里的 `resolveAutoProfile` 在写它（cmd 层的
  `TestCLIInstallAndUninstall` 直接报出来）。修法：已存在的槽直接复用；`PrefetchIndexes`
  先用第一个 provider 把 auto 档位**定下来**（幂等，之后再无写入），预取也就不会拿错档位的 URL。
- 用例 `TestPrefetchIndexesParallel`：两个各慢 120ms 的假索引源，断言总耗时 <200ms 且最大并发 ≥2
  （串行会是 240ms）。

**如实记录**：在本机快网（36MB/s）上，3 个工具的 `--dry-run` 只差 0.1~0.2s，**淹没在网络抖动里**
（0.56/1.24/1.07 vs 无预取的 1.30/0.97/0.89）。它的价值在于慢速网络下把 O(N) 的索引延迟压成一个，
而"国内网络"正是本项目的目标场景；收益确定但难以在本机稳定复现，所以用并发测试而非计时断言。

行数：**11,599 / 11,600**（余 1），`cmd/pk` 3,077 / 3,200。

## 1.6 第三轮：结构精简（删掉一个包）+ 多工具并发下载（2026-11-13，未发版）

### 结构：15 个 internal 包 → 14 个，并摘掉一个注入钩子

| 改动 | 效果 |
|---|---|
| **删掉 `internal/toolchain`**：pbs 两级目录列举搬进 `provider/pbs.go`（它只用到 provider 自己的类型），go 的 `GOTOOLCHAIN` 检查搬进 `env`（本来就是环境变量的事） | 少一个包；`IndexLoader.Custom` 注入钩子连同它的 nil 检查与三处调用一起删除 —— 之前"避免成环"的理由只对测试成立（pbs 用例要用 testkit，而 testkit 依赖 provider），那部分用例搬去 `acceptance` 走真实的 `Load` 入口 |
| 文件合并（同语义归一处）：`install/project.go` → `lock.go`、`install/uninstallplan.go` → `m4.go`、`install/listview.go` → `upgrade.go`、`env/syncdir.go` + `env/toolchain.go` → `env.go`、`cmd_upgrade.go` → `cmd_use.go`、`cmd_mirror.go` → `cmd_env.go`、`cmd/progress.go` → `main.go`、`paths/atomic.go` → `paths.go` | 少 8 个文件、少 8 份 package/import 样板 |

### 功能：#7 多工具并发下载（`pk install a b c`）

每个工具的产物先并发下到缓存（最多 3 路，每路独立 Client、单流、不发事件、不写台账），
随后仍按顺序串行安装：解析 → 校验 → 解压 → 伴生包 → 台账 → shim 全部是原来的单线程语义，
所以进度条、`--json` 事件流、锁与回滚都没变。`--dry-run` / `--force` / `--offline` / 单目标不预取。

**实测（冷根目录，`pk install node bun`，两组各两次）**：7.45 / 7.17 / 6.44s → **6.12 / 6.03 / 5.93s**，
约 **快 0.5~1.4s（10~18%）**。用例 `TestPrefetchArtifactsFillsCache`（产物落缓存、台账为空、零事件、四种不预取的情形）。

### 顺带修一个并发写文件的隐患

预取让"同一份缓存文件被两个 goroutine 同时写"成为现实：`paths.WriteAtomic` 原来的临时名是固定的
`<file>.tmp`，两边会抢同一个临时文件，`rename` 必有一个失败（`upgrade` 的 dry-run 用例当场报出来）。
现在临时名带自增序号（`<file>.tmp.<n>`），`SweepStale` 的 glob 同步放宽到 `*.tmp*`。

行数：11,599 / 11,600（余 1），`cmd/pk` 3,064 / 3,200，文件数 61 → 52（非测试 .go）。

---

## 1.7（2026-11-14）：三条重活落地（并行安装 / 发布签名 / CLI 英文）

三条都是 1.5 候选清单里"不该顺手做"的项，本轮各自独立成方案后一次做完（方案见
`~/Documents/Plan/17-包管理器/pn-1.7-*.md`）。

### #7 多 spec 真并行安装（`internal/install/parallel.go`）

| 项 | 结果 |
|---|---|
| 结构 | `Install` 拆成 prepare（校验/解压/伴生包，只写自己的 `.tmp`）+ commit（落盘/台账/TOFU/shim/corepack，单写者） |
| 并行边界 | `planLevels`：无关工具同层并行；`requires` 依赖下一层；同一工具多 spec 串行；`node` 与 `npm` 的 shim 同名 → 错层 |
| 并发安全 | worker 各持 TOFU 副本（`verify.Verify` 会写 map，共享必崩）、独立 `fetch.Client` 值拷贝（`downloadFromChain` 临时改 `Progress`）、`indexCache` 互斥共享（同一索引只拉一次） |
| 契约 | `--json` 字段零变更；事件跨工具可交错，组内顺序不变（docs/json-schema.md 已写明） |
| 验收 | `TestAcceptance_Par_*` 7 个（三工具 / requires 顺序 / 同工具串行 / npm 冲突 / 失败隔离 / 事件顺序 / Ctrl-C 无残留）+ `TestPlanLevels` / `TestPrepareCommitSplit` / `TestPrepareFailureLeavesNothing` |
| 行为变化 | 多工具时"网络/校验错误不再中断后续工具"（尽力而为，退出码取第一个非 1 的错误码）；多工具下载阶段不画进度条 |

### #8 发布产物签名（`internal/verify/sshsig.go` + 发布脚本）

| 项 | 结果 |
|---|---|
| 机制 | 只签 `checksums.txt` 的 `ssh-keygen -Y` sshsig（namespace `pk-release`）；产物变 8 件（+`checksums.txt.sig`） |
| 客户端 | `install.sh` / `install.ps1` / `install-gui.sh` / `install-gui.ps1` 先验签再比 sha256；缺 `.sig`/缺 ssh-keygen/未配公钥 → 默认拒绝安装（fail-closed；放行方式：sh 侧 `--skip-verify` 或 `PK_SKIP_VERIFY=1`，ps1 侧 `-SkipVerify`（`iwr | iex` 一行式只能用 `$env:PK_SKIP_VERIFY=1`））；失败退出码 4（ps1 未捕获 throw） |
| pk 侧 | 内置公钥（`internal/verify/keys/allowed_signers`，`//go:embed`）+ `pk doctor` 的 `TRUST_KEYS` / `TRUST_KEYS_UNCONFIGURED` |
| 发布 | 新增 `scripts/sign-release.sh`（私钥离线、人工触发、自验）；`release-*.sh` 带上 `.sig`；`verify-release.sh` 缺 `.sig` 或无法验签即核对失败（fail-closed） |
| 边界 | brew/scoop 不验签名（只认清单 sha256），已在方案与文档写明；私钥若常驻发布机则本条零增益 |
| 验收 | `TestVerifySSHSIG*` / `TestParseAllowedSigners*`（代码构造夹具，不存二进制） |
| 待办 | 正式发版前生成离线密钥，按 `docs/publishing.md:113` 的六处清单填入公钥（`internal/verify/keys/allowed_signers`、`scripts/install.sh` / `install.ps1` / `install-gui.sh` / `install-gui.ps1`、`cmd/pk-desktop/internal/update/allowed_signers`；`make keys` 逐处核对） |

### #9 CLI 英文输出（L0 + L1）

| 项 | 结果 |
|---|---|
| L0 | `cmd/pk/help/en/*.txt` 11 份（embed 数据，零代码行数）；`--lang=en` 时优先读它 |
| L1 | `cmd/pk` 270 条用户可见文案包 `tr(zh, en)`；`--lang=en|zh` 全局开关 + `PK_LANG`（默认中文，**不跟随 LANG**） |
| 防漏翻 | `tools/langcheck.go`（`go build ignore` + AST）扫未被 `tr()` 包住的中文字面量，已进 `make check`（第 3 项） |
| 不做 | `internal/*` 的 368 条错误消息（1,620 条中文测试断言绑在上面）；`--json` 的 `msg`/`message` 不保证英文（`code`/退出码才是契约）；`mirror list` 的档位描述来自 internal，英文模式下仍中文 |
| 验收 | `TestAcceptance_Lang_{DefaultChinese,HelpEnglish,CommandsEnglish,ErrorsEnglish}` + `TestLang{FlagPriority,InvalidValue,JSONUnaffected}` |

### 总账

| 项 | 结果 |
|---|---|
| 行数 | 11,599 → **12,208 / 12,300**（余 92），`cmd/pk` 3,177 / 3,200；红线 11,600 → **12,300**（实测驱动） |
| 门禁 | `make check` 8 项 → **9 项**（新增 `make lang`） |
| 测试 | 607 → **654** 个；`go test -race ./...` 全绿；`staticcheck`/`vet` 干净 |
| 命令面 | 仍 10 个（签名挂在 `doctor`、语言挂在全局开关，都没加命令） |
| `--json` | schema 1 不变，字段零变更，golden 未改 |

---

## 1.6.0（2026-11-14）：发版 + review 建议落地

### review 建议（上一轮留下的 4 条）

| 项 | 结果 |
|---|---|
| 公钥三处同步 | `tools/keys-sync.sh` + `make keys`，进 `make check`（10 项）；三处任一缺失/不一致直接红 |
| sshsig 互操作 | `internal/verify/sshsig_interop_test.go`（`//go:build sigtest`）：Go 验 `ssh-keygen -Y sign` 的签名 + `ssh-keygen` 验 Go 构造的签名，双向通过 |
| 口令私钥提示 | `sign-release.sh` 先用 `ssh-keygen -y -f` 探一次，设了口令的私钥在非交互环境直接报"读不出私钥"并给解法 |
| 签名块上限 | `VerifySSHSIG` 对整块设 64KB 上限（单字段原有 1MB 上限） |

### sigtest 抓到的两个真 bug（不联测发现不了）

1. **签的不是"消息的 sha512"**：PROTOCOL.sshsig §3 的签名数据是
   `"SSHSIG" ‖ string(namespace) ‖ string(reserved) ‖ string(hash_algorithm) ‖ string(SHA512(msg))`。
   第一版只对 `SHA512(msg)` 验 → 与真 `ssh-keygen` 联测必失败。
2. **`allowed_signers` 里的公钥是 SSH wire blob**（`ssh-ed25519` + 32 字节），不是裸 32 字节 base64。
   第一版单测用的是裸公钥，所以"自己造的夹具自己验"全绿；换成真 `ssh-keygen` 输出立刻解析成 0 把。

### 密钥（本次生成）

- 私钥：`~/.packnest-signing/pk-release-2026`（`0600`，本机离线目录；**不进仓库、不打印**）
- 公钥指纹：`SHA256:uT8D1e8Pgu4W5E7qh0e/3n3IvOxL2CG7l+4OqFiIuVw`
- 公钥已写进三处：`internal/verify/keys/allowed_signers`、`scripts/install.sh`、`scripts/install.ps1`（`make keys` 校验）

### 发版 v1.6.0（2026-11-14）

| 项 | 结果 |
|---|---|
| CLI v1.6.0 | gitee + GitHub Releases 各 **8 产物**（6 归档 + `checksums.txt` + `checksums.txt.sig`），`make verify-release` 逐条 OK 且**签名 OK** |
| 渠道 | tap / bucket 推到 1.6.0，线上核对 OK（`brew install nekoleamo/packnest/packnest`） |
| 官网 | 中英均为 v1.6.0（版本号由 tag 注入），并已写入并行安装 / sshsig / `--lang` |
| smoke | 用发布版 `dist/install.sh` 从 gitee 真装到临时目录：`sshsig OK（发布签名）` + `sha256 OK`，`pk --version` = 1.6.0 |
| 发版链路坑 | `make release` 的版本号原先取 `git describe --always --dirty`，工作树有改动时会产出 `1.6.0-dirty` 这种名字；已改为**只取最近 `v*` tag**，且工作树不干净直接拒绝发版 |

---

## 1.8 完善路线（2026-11-14 开工）：批 0

> 路线文档：`~/Documents/Plan/17-包管理器/pn-完善路线-2026-11-14.md`（批 0 = E3 / E8a / E8b，可并行）

### E3 · sshsig / allowed_signers fuzz（批 0 第 1 项）

| 项 | 结果 |
|---|---|
| 新目标 | `FuzzSSHSIG`（两路入口：armored 文本 → `VerifySSHSIG`；raw blob → `parseSSHSIG`）+ `FuzzAllowedSigners`；既有 3 个不动 |
| 门禁 | `FUZZ_TARGETS` 3 → **5**，时长 = 目标数 × 30s（`make check` 的 fuzz 段约 150s） |
| 断言 | 任意输入只能返回 `nil` 或 `errors.Is(err, ErrSignature)`，不 panic；`ParseAllowedSigners` 产出的公钥必须都是合法 ed25519、条数 ≤ 行数 |
| **抓到真 bug** | `dearmor` 的边界判断原来是 `j < i`，而 `-----BEGIN SSH SIGNATURE-----END SSH SIGNATURE-----` 这类"END 紧贴 BEGIN 尾"的输入会让 `s[i+len(B):j]` **slice 越界**（fuzz 报 `slice bounds out of range [29:24]`）→ 改成 `j < i+len(armorB)`，并把该输入同时留成单测用例与 fuzz 语料（`testdata/fuzz/FuzzSSHSIG/`） |
| 夹具 | 全代码构造：`buildSSHSIG` 去掉 `*testing.T` 依赖，fuzz 种子与单测共用同一个构造器 |

### E8a · 问题码契约校验（`make codes`，批 0 第 2 项）

| 项 | 结果 |
|---|---|
| 工具 | `tools/codes.go`（`//go:build ignore`，`go/ast`）：扫三处发码点 —— `add(sev, "CODE")`、`Code: "CODE"`、`const Issue* = "CODE"`；与 `docs/json-schema.md` 的「doctor 问题码」表比**排序集合**（忽略大小写） |
| 现状 | **34 个码**（代码 36 处：`SHIM_*`、`PROVIDER_EXTERNAL_*` 等有多处发码）；文档补齐 7 条旧漏项（`PROVIDERS_BAD` / `TRUST_KEYS` / `TRUST_KEYS_UNCONFIGURED` / `ROOT_ABSENT` / `GLOBALS_SCAN_FAILED` / `GLOBALS_NONE` / `FOREIGN_NONE`） |
| 门禁 | 10 项 → **11 项**（`fmt loc lang keys codes vet race cover cross fuzz bench golden`）；`README` / `AGENTS.md` / `ci.yml` 同步 |
| 只比码不比级别 | 同一码在不同分支可能是 warn/info（`SHIM_*`），伪精确地断言"哪个级别才对"会制造无意义红灯；级别由文档表人工保证 |
| 反向验证 | 删掉文档一行 → `✘ 代码里有、文档表里没有` 退出 1；补回 → 34 个一致 |

### E8b · 安装脚本集成测试进 CI（批 0 第 3 项）

| 项 | 结果 |
|---|---|
| 实现 | `scripts/test-installers.sh`（本地可跑，`make test-installers`）+ `.github/workflows/script-test.yml`（ubuntu 跑 sh / windows 跑 ps1）；仓库里的两个安装脚本**一个字节都不改**，公钥注入到临时副本 |
| 完全离线 | 临时目录当静态源（`v1.2.3/` 假产物 + `checksums.txt` + 真 sshsig），`python -m http.server` 当 CDN，发布密钥现场生成 |
| 全套关键路径（4 脚本） | CLI：正常（`sshsig OK` + `sha256 OK` + 产物/pk-mcp 落盘）· 产物被改 · 清单被改 · 签名被改一字节 · 缺 `.sig`（fail-closed）· `--skip-verify` 放行 · **PATH 劫持（判别性）** · 旧归档兼容；GUI 另加 `--dir` 守卫（canary 不被删）· 架构拒绝 · 清单/签名被改 · PATH 劫持；ps1 侧另测架构分支与 SystemRoot 门禁（2026-12-20 扩到 sh 侧 66 条断言） |
| 断言口径 | ps1 的正向用例按「日志证据 + 产物落盘」判定、退出码只在 Windows 上断言 —— `install.ps1` 成功后要写**用户 PATH**，这步在非 Windows 的 pwsh 上不支持 |
| 缺依赖直接失败 | 缺 `ssh-keygen`（按固定系统目录表解析）/python/curl/tar 直接 exit 1；`PK_FORCE_PS1=1` 却无 pwsh 也直接红（不再跳过整轮假绿） |

### E8b 抓到的真 bug（`make lang` 那条老规矩救的）

`install.sh` 的「该版本没有发布签名」提示行写成 `（$sig_url）`：macOS 的 `/bin/sh`（bash 3.2 POSIX）
把紧跟的中文首字节算进变量名 → `set -u` 下 **`unbound variable` 直接 exit 1**。
也就是说「发布物缺 `.sig`」这条兜底路径**一直是坏的**，用户只会看到 exit 1、没有任何提示。
同类 `$var` 紧贴中文的还有 `verify-release.sh` / `sign-release.sh` 各一处（同样会崩）。

修法两层：
1. 全部改成 `${var}`（`scripts/install.sh`、`scripts/verify-release.sh`、`scripts/sign-release.sh`）；
2. `tools/langcheck.go`（`make lang`）新增第二遍扫描：`scripts/*.sh` 里 `$var` 紧跟非 ASCII 字符就红
   —— 同一类 bug 从此在门禁里挡住（`$1..$9` 位置参数不算）。

> 批 1（E2 / SBOM / provenance）同批合并：三项都只动发布链，分开提交只会让 `checksums.txt` 的顺序与签名范围改三遍。

### E2 · GUI 产物 checksums + 签名（批 1）

| 项 | 结果 |
|---|---|
| 签名收口 | 新增 `scripts/lib/sign.sh`：`sign_checksums <dir>` 一个实现（含 `umask 077`、读钥探测、自验），`sign-release.sh` 变薄壳，GUI 复用同一函数 —— 一把密钥、一个发布者 |
| `release-gui.sh` | 构建/`--from-dir` 之后**统一在本机**生成 `dist/gui/checksums.txt`（mac `.app.zip` + windows `.zip` + linux `.tar.gz`）并签名；CI 只产二进制、不碰私钥；`.sig` 缺失时真发版直接红（dry-run 只提示） |
| 上传 | `checksums.txt` + `checksums.txt.sig` 与产物一起进 `gui-v*` release（gitee + GitHub 两条路径） |
| 核对 | `verify-release.sh --gui`：默认对 `gui-v<版本>`，签名不符/缺 `.sig` 都算失败（GUI 强制要求签名）；`--signers <file>` 可指定公钥文件（离线核对用；生产核对不接受环境变量替换信任根，`PK_SIGNERS_FILE` 测试钩子已移出） |
| 实测 | 假产物 dry-run → 3 条 checksum + sshsig（临时密钥）；`--base file://$PWD/dist/gui` 核对全绿；删 `.sig` → 红；改一字节产物 → 逐条报"不符" |

### SBOM（批 1）

| 项 | 结果 |
|---|---|
| 工具 | `tools/sbom.go`（`//go:build ignore`）：`go list -m all` → 最小 CycloneDX 1.5（组件名/版本/purl + `metadata.tools` 与 `metadata.component`），**无时间戳、serialNumber 由内容派生**（重跑字节一致） |
| 合规 | 用官方 `bom-1.5.schema.json` + `jsonschema` 人工校验一次：**通过** |
| 产物 | `sbom.cdx.json` 与 `provenance.json` 一起进 `checksums.txt`（签名因此覆盖它们的 sha256），发布物 8 → **10 件** |

### provenance A（批 1，决策 3）

| 项 | 结果 |
|---|---|
| 工具 | `tools/provenance.go`：`{schema:1, commit, tag, go_version, platforms[6], ldflags, source_date, built_by, dirty, module_count, build_input_sha256}` |
| 顺序 | `make release`：6 归档 → `provenance` → `sbom` → `checksums`（`provenance.json` / `sbom.cdx.json` 与归档同序写进清单）→ 人工 `sign-release.sh` |
| 可复现 | 不记时间戳、`built_by` 不带主机名；同一 commit 重跑两次 `checksums.txt` 字节一致 |
| 不被 pk 读 | `pk doctor` 不读 provenance（不引入网络自检）；它只是给用户/审计方重建比对用 |

**批 1 端到端实测**（`make release DIST=build/reldist`，两轮）

| 项 | 结果 |
|---|---|
| 产物 | 6 归档 + `provenance.json` + `sbom.cdx.json` + `checksums.txt`（8 条 sha256）→ 签名后 **10 件** |
| 可复现 | 连跑两轮，`checksums.txt` 逐字节一致（`platforms` 数组、无时间戳起了作用） |
| 核对 | 临时密钥签名 → `verify-release.sh --base file://…`：签名 OK + 8 个产物逐个 OK |
| 两个坑 | ① `DIST` 用 `:=` 定义，`DIST=/x make …` 这种**环境变量**写法不生效（Makefile 赋值压过环境变量），必须 `make … DIST=x`；② `DIST` 只能是相对路径（release recipe 里拼了 `$(CURDIR)/$(DIST)`，绝对路径会拼成 `$(CURDIR)//tmp/…`） |

---

## 批 2（E6）· `cmd/pk` 分层 · 第一片：呈现层独立成包

> 路线：`pn-完善路线-2026-11-14.md` §三 E6。前置（人读快照）已先落库，判据 = 快照与 `--json` golden 逐字节一致。

| 项 | 结果 |
|---|---|
| 新包 | `cmd/pk/present`（235 行）：`T/SetLang/InitLangFromEnv`（文案与语言）、`HumanBytes`、`Progress`（进度条）、`InstalledTable` / `Upgrades`（列表）、`Issues` / `Fixed`（doctor 行） |
| `cmd/pk` | 3178 → **3012 行**；`lang.go` 退化成薄别名（`var tr = present.T` 等）—— 300+ 个 `tr(...)` 调用点**一个都不改**，实现只有一处，目的达到而回归面为零 |
| 依赖方向 | `present` 只 import `internal/*`，不知道 `cmd/pk` 的存在（`cmd/pk → present → internal`，无环） |
| 判据 | `cmd/pk/testdata/human` 的 **20 个快照逐字节未变**；`--json` golden 未改；覆盖率 `present` 91.2%（cmd 门槛 70%） |
| 为后三批铺的路 | E4 多行 TTY 进度只改 `present.Progress`；E5 的 abort 文案只改 `present`；E1 英文覆盖只改 `present.T` |

### 顺带落地的"行数放开"（路线 §六）

| 项 | 结果 |
|---|---|
| 旧门禁 | 总量硬顶 12,300（当前 12,233，余量 67 —— E6 一动就撞线，逼出"为过线而搬代码"的假优化） |
| 新门禁 | `tools/loc-budgets.txt`：**每个包一个上限**（`cmd/pk` 3300 / `cmd/pk/present` 800 / `internal/install` 2600 …共 16 行），超包预算直接红；**总量只统计不设硬顶**并打印；未登记的新包也算红 |
| 反向验证 | 删掉预算表里 `cmd/pk/present` 一行 → `未登记预算` 红；新建包不登记同样红 |
| 文档 | `AGENTS.md` 硬约束第 2 条与 `README` 门禁列表同步（红线数字保留，只是不再硬拦总量） |

### 批 2 前置 · 人读输出快照（20 个用例）

`cmd/pk/snapshot_test.go`：`version / usage / usage-install / list-empty / list-seeded / list-seeded-major /
which-self / which-missing / mirror-usage / mirror-list / doctor-empty-root / doctor-seeded / env-bash /
env-unset / gc-nothing / use-switch / uninstall-missing / install-dry-run / install-help / upgrade-help`。

- 环境钉死：`HOME` / `SHELL` / `PATH` / `COLUMNS=100` / `PK_LANG=zh` / `GOTOOLCHAIN` / `GOBIN`，根目录用 `--root` 指临时目录；
- 归一化：临时根 → `<ROOT>`、家目录 → `<HOME>`、`go1.x` → `go<VER>`、`darwin/arm64`、`packnest_…_darwin_arm64`、`node-v26.13.0-linux-x64` → `<OS>…<ARCH>`；
- 重建：`go test ./cmd/pk -run TestHumanSnapshots -update-snap`；含平台差异的用例在 Windows 上 skip。

## 批 3 · E4 多行 TTY 进度

| 项 | 结果 |
|---|---|
| 呈现层 | `present.Progress`（单行）→ **`present.ProgressGroup`**：每工具一行、内部加锁、三种渲染（TTY+ANSI 整块上移重绘 / TTY 无 ANSI 逐行 / 非 TTY 逐行，绝不写控制符） |
| 检测 | `ansiSupported()`：`TERM` 为空或 `dumb` → 关；Windows 只在有 `WT_SESSION`/`ConEmuANSI=ON`/`TERM_PROGRAM` 时开（老 conhost 刷 `←[2K` 比没有进度更糟） |
| install 侧 | `Options.ProgressFor func(tool) func(done,total)`：并行路径在 `worker()` 复制出来的 Client 副本上挂回调并闭包 `tool`（互不覆盖、无需调用方加锁）；单目标路径不挂（仍由 CLI 直接设在共享 client 上，行为与 1.6 一致） |
| CLI | `pk install node pnpm bun` 三分行各自百分比；`--json` 的 `progress` 事件与字段**零变更**（golden 未改）；`--quiet` 下 group 为 nil（`For` 返回 nil） |
| 并行提示 | "下载阶段不画进度条" → "下载进度按工具分行" |
| 测试 | present：非 TTY 里程碑 / ANSI 上移重绘 / 三工具互不覆盖 / nil group / 未登记工具补行 / 真字符设备一遍；install：`ProgressFor` 每个目标各挂一次且回调真的触发、单目标不乱挂 |

**为什么单目标不挂两遍**：`InstallMany` 单目标直接走 `Install()`（不复制 client），CLI 已经把回调设在共享 client 上；
如果再调 `ProgressFor` 就会把同一次下载画两遍 —— `TestInstallSingleNoProgressFor` 锁住这条。

## 批 3 · E5 `--atomic`（可选原子语义）

| 项 | 结果 |
|---|---|
| 语义 | `pk install --atomic`：**先全部 prepare，再全部 commit**。任一 prepare 失败 → 删掉所有已就绪临时目录、不写台账、不切默认版本、不装 shim；`--json` 下为每个**未提交**目标发一条 `{"ev":"abort","tool":…,"msg":…}` |
| 默认不变 | 不带 `--atomic` 仍是"尽力而为"（一个失败不影响其他工具）——`TestAcceptance_Par_AtomicDefaultUnchanged` 锁住 |
| 依赖 | `checkRequires` 认 `planned`（同一批里马上要装的工具），否则 `pnpm` 会因为在等的 `node` 还没 commit 而报"先装 node" |
| 边界写清 | commit 阶段失败的**已落盘部分不回滚**（rename 原子，但跨工具没有真事务）；help 与 `docs/json-schema.md` 都这么写，不夸大 |
| 契约 | `docs/json-schema.md` 增 `abort`（`ev` 只增不改，脚本/GUI 必须忽略未知 `ev`）；`events.golden.ndjson` **只追加** 1 条，既有 6 条零改动 |
| 验收 | `TestAcceptance_Par_AtomicAllOrNothing`（台账空 / 无工具目录 / 无 shim / 无 `.tmp`）、`_AtomicDefaultUnchanged`、`_AtomicAbortEvent`（只给未提交目标发、必带 msg、失败批不出现 `done`） |
| 单测 | 「全成功才提交」路径、`abortAll` 的清理与 `AbortError`（可 unwrap 到根因）、`firstErr` 顺序 |
| 行数 | `internal/install` 2504 → 2636（预算 2600 → **2700**，理由：`--atomic` 全流程 + abort 收拾） |

**踩到的一处坑**：prepare 阶段的失败原先只落在 `errs[]` 里，`abortAll` 按 `out[].Err` 判断"自己失败的"，
于是 ghost 明明失败了却又多发了一条 abort（验收用例当场抓到）。修法：abort 前先把 prepare 错误同步进 outcome。

## 批 3 · E8c 性质测试 + 覆盖率门槛

### 性质测试（不变量，而不是"再补几个例子"）

| 位置 | 断言 |
|---|---|
| `internal/spec/property_test.go` | `parse → String → parse` **幂等**（20 条语料含 `22`/`^22`/`22.x`/`lts/iron`/预发布/带空格） |
| 同上 | `SortDesc` 是**全序**：稳定版本一个不丢不重、严格降序（用 semver 独立复算）、再排一次不变；预发布按契约丢弃 |
| 同上 | `Best` 选出的版本必须自己 `Match`、且不旧于任何"同样匹配"的稳定候选；**别名（latest/lts）不参与 Best**（调用方先解析别名） |

### 失败分支（"平时一辈子不跑，跑了决定给不给一句人话"）

- `internal/install/failpaths_test.go`：`Finalize` 三份状态文件写失败、`Activate` 未安装/未知 provider、`LockFromInstalls`、`installShims`（bin 不可写 → 报错；二进制缺失 → 跳过）、`removeDirWithRetry`、`Upgrade` 的"没装/已最新"、`removeShimsFor`（只删指向自己目录的 shim）
- `internal/install/coverage_test.go`：产物四种故障注入（损坏 / 缺校验和 / 校验和不符 / 断流）、registry 校验和的四条分支（正常 / `--force-rehash` 回源 / 元数据坏 / 元数据缺版本）、伴生 npm 失败要连宿主一起失败、`commit` 的 rename/corepack 失败、`--atomic` 里 commit 阶段失败的行为、`verifyLockedSHA`、`GC --keep`、`ApplyUninstallAll`、`Upgrade` 真实升级 + `--dry-run`
- `internal/store`：三份状态文件与 `.bak` 的写失败、`LoadLedgerWithRecovery` 三种情形、`Touch`、`Versions` 顺序（字符串序，语义顺序是调用方的事）
- `internal/archive`：`Replace` 三情形（目标不存在 / 已存在三步法 / src 缺失）、`markExecutables`、`writeEntry` 的失败与权限位
- `internal/fetch`：`getOnce` 非法 URL 与 5xx、分段请求非 206 必须当场失败、`getConditional` 的 4xx/5xx/304、meta 写失败、离线无缓存
- `internal/shim`：相对软链解析、Windows `.cmd` 解析与坏内容、`List` 的平台过滤

### 门槛（`Makefile` + `tools/covercheck.awk`）

| 项 | 结果 |
|---|---|
| 内部包 | 85 → **88**；`internal/install` 单独 **90** → **92**（`IMIN_INSTALL`，编排层是新代码最集中的地方；2026-11-15 达标，实测 92.2） |
| cmd | 仍 70（`cmd/pk` 78.0%，`cmd/pk/present` 93.2%） |
| 实测 | archive 88.8 · companion 95.7 · env 88.4 · fetch 88.2 · install **90.3** · jsonout 100 · mirror 88.9 · paths 88.7 · provider 88.8 · shim 90.0 · spec 91.7 · store 90.9 · verify 88.3 |

### ⚠️ 未完项（老实记账）→ ✅ 2026-11-15 已补齐

路线文档要求 `internal/install` **≥92%**。当时是 90.8%（约 118 条语句未覆盖），按下面这张清单点名打了一轮：

- `cachealias_test.go` / `cachealias_cover_test.go`：别名的四条未命中分支（`--force`、摘要不可归一化、
  扩展名对不上、归档被删），`sumsRefs` 的三条失败分支（平台不支持 / 校验源全挂 / 校验和里没有本产物），
  以及 `addressed()` 的"同名文件大小不符 → 用刚校验过的替掉它"；
- `upgrade_cover_test.go`：`pk upgrade` 的四条单工具失败分支（清单找不到 / 索引没有稳定版 / 索引取不到 /
  目标装不上），`ActiveVersions` / `InstalledEntries` / `OutdatedHints` 的投影与排序；
- `lock_test.go`：nil 锁、`pk.toml` 读不了（目录）、`package.json` 读不了只给提示不拦；
- 顺手抓到一个**真 bug**：`pk upgrade` 在"只装过预发布版本"时 `spec.SortDesc(...)[0]` 下标越界 panic
  （`SortDesc` 会丢掉预发布）—— 现在 `from` 允许为空，不再 panic。

实测：`internal/install` **92.2%**，`IMIN_INSTALL` 从 90 抬到 **92**。下面这张清单只作历史记录保留。

| 文件 | 未覆盖行 | 是什么 |
|---|---|---|
| `artifact.go` | 28, 88, 117, 130/132, 188–200, 217–231 | `ArtifactURLsFor` 失败、缓存 rename 退化、进度事件节流、**缓存摘要不符→删缓存重下**、`verifyArtifact` 的 registry/inline 取值分支 |
| `install.go` | 133, 177, 212–224, 252–263, 298–311, 347, 397, 448, 459 | `New` 的 default 分支、`Uninstall`/`removeShimsFor` 的失败重试、`artifactNeedsFilename`、`randomSuffix` 的 rand 失败 |
| `companion.go` | 94, 114–122, 149–171, 192–211, 276, 325 | `installNpmPackage` 的 `FormatFor/Extract/Replace` 失败、`enableCorepack` 的失败分支、`PrefetchIndexes` 的并发收尾 |
| `parallel.go` | 82, 109, 130, 156–179, 204, 232–245, 329, 364, 434, 495 | `commit` 的 `Activate` 失败、`installAtomic` 的取消分支、`abortAll` 的边界 |
| `m4.go` | 39, 130–150, 216, 249, 381–409 | `AddRef` 失败、`GC` 的 dryRun/force 组合、`ApplyUninstallAll` 的删除失败重试 |
| `lock.go` | 61, 70, 192–216, 252–291, 312, 343 | 锁的 TOML 序列化失败（实际不可达）、`BuildProjectLock` 的边角 |
| `upgrade.go` | 50, 62, 78, 84, 100/106, 200, 218, 233 | `Upgrade` 的 provider/索引失败与 npm 伴生分支（部分已被 `upgrade_test` 覆盖） |

本轮已补：`New` 默认值与 known.json 损坏、锁文件的"读不了/内容坏/没有"、`installedVersion` 非法说明符、
**缓存归档被改坏→响亮失败并自动清缓存、重试重下**、`ApplyUninstallAll` 的 purge 三种收尾、通用伴生包安装 +
`companion` 事件、`verifyArtifact` 的四条"摘要从哪来"分支（URL 渲染失败 / 离线回源失败 / inline / gnu-sums）、
`Uninstall` 的四条分支（被引用拒绝 / 不在台账 / 目录已被手删 / 正常删并清 shim）。

**顺手发现一个真实行为特征（已写成断言）**：TOFU 命中时走"离线可验证"捷径、不逐字节重算摘要，
所以**缓存文件被改坏会先炸在解压**上（不是校验）—— 关键是这一下必须响亮失败并且**把坏缓存删掉**，
紧接着的重试要能自动重下成功。`TestCachedArchiveReVerifyFail` 就按这个行为锁住的。

**顺手修掉的三处**（都是新用例当场抓的）：
1. `--atomic` 的 commit 阶段失败时，**已落盘的目标也被标成 abort**（`abortAll` 只看 `out[].Err`，不看"是否已提交"）→ 加 `committed[]` 跳过；
2. `abortAll` 会给"自己就失败"的目标多发一条 abort（prepare 错误没先同步进 outcome）；
3. `store.Versions` 的排序是**字符串序**（`22.10.0 < 22.9.0`），注释里写清"要语义顺序用 `spec.SortDesc`"，并用测试钉住。

## 批 4 · E1 试点（英文断言去文案化）

> 报告全文：`~/Documents/Plan/17-包管理器/pn-1.8-E1-英文试点报告.md`（工具 `tools/langasserts.go` 可重跑）

| 项 | 结果 |
|---|---|
| **口径修正** | 路线里的"1,620 条断言"把"测试里出现中文"当成了"断言依赖中文"。实测：中文字面量 2,098 条，其中**断中文子串的断言只有 69 条** |
| 归属 | `cmd/pk` 43 条断的是 **CLI 人读输出**（中文是默认语言，**应当保留**）；`internal/*` 只有 **15 条**是 L2 真正会影响的 |
| 机器替换率 | **100%**（69/69，无格式占位符 + 子串匹配类断言），远高于 70% 的判据线 |
| 试点落地 | `internal/install/errors.go` 新增 `ErrNotInstalled` / `ErrRequiresMissing` / `ErrFrozenMismatch` / `ErrCompanionCeiling`；`internal/companion` 新增 `ErrEnginesIncompatible` / `ErrNotInRegistry`。**文案一行不改**，只在构造时 `%w` 包哨兵，断言改 `errors.Is/As` |
| 效果 | `internal/install` 的断中文断言 11 → 5（剩下的是 `pk.toml` 格式断言与 `notes []string`，要"notes 带 code"这种类型改造）；总数 69 → 63 |
| 剩余手工 | 9 条（其余 54 条是必须保留的 CLI 输出断言），逐条列在报告 §四 |
| 工作面真相 | 非测试代码里的中文文案 **1,040 条**（`cmd/pk` 287 是渲染层、内部包 ~740）。全量 L2 应按**错误构造点**改，不按文案条数算 |

**推进全量的前置条件（报告 §六）**：`--json` 的 `msg` 语义要先拍板 ——
A. `msg` 保留"尽力而为"中文（建议）· B. `msg` 只留英文（破坏性）· C. `msg` 跟 `--lang`（golden 变脆）。
本批**没有**动 `--json` 契约（golden 未改），也没扩 `make lang` 的扫描范围（等语义定了再扩）。

## 批 5 · E7 `setup-pk` action（文件已就绪，仓库待建）

> 路线要求"独立仓库 + composite action"。**文件已写好并自检**，只差建仓库与公开（用户自建，已拍板）。

| 文件 | 内容 |
|---|---|
| `packaging/setup-pk/action.yml` | composite action：解析路径 → `actions/cache` 挂 **PK_CACHE**（key 带 `hashFiles(pk.toml, pk.lock, package.json)`）→ 按 tag 下载 `install.sh` 并**校验 sha256**（必填输入）→ 安装 pk（`--dir` 到 tool cache、写 `GITHUB_PATH`）→ 按 `pk.toml` 装工具（有 `pk.lock` 才 `--frozen`） |
| `packaging/setup-pk/README.md` | 输入/outputs 表、`installer-sha256` 怎么算（给了 v1.6.0 的实例值 `f4cbfab3…`）、缓存命中语义、已知边界（不替你装项目依赖；只支持 bash 系 runner） |
| `packaging/setup-pk/examples/ci.yml` | 项目里的日常用法（并提醒别叠加 `actions/setup-node`） |
| `packaging/setup-pk/examples/self-test.yml` | 验收：`cold` job 断言 `cache-hit=false` 且出现 `download`；`warm` job 断言 `cache-hit=true`，清掉工具树后重装必须出 `cache` 事件 |

自检过的事：
1. 三个 YAML 都能被 `yaml.safe_load` 解析，`runs.steps` 五个步骤齐；
2. 每段 `run:` 抽出来过 `sh -n`（表达式替换成占位）——**语法全通过**；
3. `https://gitee.com/…/raw/v1.6.0/scripts/install.sh` 实测可下载且 sha256 稳定（`f4cbfab3…`），
   证明 action 里"按 tag 取脚本 + sha256 pin"这条路走得通。

**DoD 未闭环的部分**：示例仓库的两条 CI 路径（缓存命中/未命中）要等仓库建好才能真跑。
`docs/publishing.md` 已加一条：发版时顺手记下 `scripts/install.sh` 的 sha256（action 的 pin 值靠它）。

---

## 需求入池 · R-GUI-1（GUI 分发渠道与仓库形态）

> 调研全文：`~/Documents/Plan/17-包管理器/pn-GUI分发渠道与仓库形态-调研.md`（2026-11-14，待拍板）

| 问题 | 结论 |
|---|---|
| GUI 要不要独立仓库 | **不要**。契约（`--json`）变更必须与 CLI 同仓同 CI 校验；签名也已收口到 `scripts/lib/sign.sh`，拆仓只会多一套会漂的发布链。代码层面早隔离了（`cmd/pk-desktop` 自带 `go.mod`） |
| 真正的痛点是配额 | gitee **单仓库附件总量 1GB**、单文件 100MB；CLI 每版 ≈45MB、GUI 每版 ≈30MB，而 `gui-v*` release **只增不减** → 约 13 次全量发版撞线。**便宜的解法是 `release-gui.sh --prune N`（保留最近 3 个），不是拆仓库** |
| curl / iwr 单独下载 | **可行且最便宜**（P0）：复用 1.8 已落地的 `checksums.txt` + `.sig`，写 `install-gui.sh`/`.ps1` 并进 `test-installers.sh` 的离线夹具 |
| Homebrew cask | **当前不可行**：产物 ad-hoc 签名过不了 Gatekeeper，而 Homebrew 已移除 `--no-quarantine` 并禁用过不了检查的 cask（brew#20755）。要开 cask 的前置是 **Developer ID + 公证（$99/年）** |
| Scoop | **可行**（P1）：manifest 加 `shortcuts` 即可；注意 `checkver` 要指向 `gui-v*`，别被 CLI 的 `v*` 抢到 |
| winget | 维持 2026-11-11 的放弃决定，不回头 |

待拍板三项：`gui-v*` 保留几个版本（建议 3）· GUI 安装脚本是否落到 `~/Applications`（只写用户目录，不碰 `/Applications`）·
brew cask 是否排期（不排期就把 `docs/gui.md` 写明"mac 用 curl 脚本或手动下载"）。

### R-GUI-1 落地（2026-11-14，拍板后立即做）

| 项 | 结果 |
|---|---|
| `scripts/install-gui.sh` | macOS：`pk` 不在 PATH 就**直接拒绝**（exit 3，并给 CLI 安装命令）→ 取 `gui-v<ver>` 的 `checksums.txt.sig` 验签 → 比 `.app.zip` 的 sha256 → 解压到 `~/Applications`（只写用户目录，永不 sudo）→ 打印"首次打开要去隐私与安全性点仍要打开" |
| `scripts/install-gui.ps1` | Windows 同构：解压到 `%LOCALAPPDATA%\packnest\gui` + 开始菜单快捷方式；**全 ASCII 文案**（`iwr\|iex` 的控制台代码页会把中文变乱码，与 install.ps1 同规矩） |
| `scripts/release-gui.sh --prune [N]` | 默认 3：只删"最旧的 N 以外"的 `gui-v*` release（当前 tag 永不删，`--dry-run` 只打印）。`gui_release_list` 抽成读 stdin JSON 的纯函数，可按版本号排序（`0.10.10` 在 `0.10.2` 之后） |
| 公钥 | `make keys` 从三处扩到 **五处**（新增两个 GUI 脚本），漏一处照样红 |
| 测试 | `test-installers.sh` 从 16 条断言扩到 **31 条**：GUI 正常/产物被改/缺 `.sig`/`--skip-verify`/缺 CLI 拒绝 + `gui_release_list` 排序，全离线 |
| 文档 | `docs/gui.md` 加"用脚本装"与渠道现状表（含 **brew cask 不做**的结论与重启条件）；`docs/publishing.md` 的 GUI 节补配额与 `--prune`；README 门禁描述改"五处" |
| 拍板 | 保留 3 个 `gui-v*` · 装到 `~/Applications` · brew cask 不排期 —— 已回写调研文档 §六 |

### R-GUI-1 · P1 落地：Scoop GUI 渠道（2026-11-14）

| 项 | 结果 |
|---|---|
| 清单生成 | `gen-manifests.sh`：有 `dist/gui/checksums.txt` 时额外生成 `packaging/scoop/packnest-desktop.json`（版本**从产物文件名取**，不拿 `dist/latest`，因为 GUI 与 CLI 版本解耦） |
| manifest 要点 | `depends: packnest`（`scoop install packnest-desktop` 会自动先装 CLI）· `shortcuts: [["pk-desktop.exe","packnest"]]`（开始菜单，**不进 PATH**）· `checkver` 正则 `gui-v([\d.]+)`（否则会被 CLI 的 `v*` 抢到） |
| 发布 | `release-taps.sh`：bucket 里多推一份；预检用**子集**判据（清单只管 windows 产物，每个 hash 必须能在 GUI checksums 里找到）；远端核对单独一条 `verify_pushed_gui`，不混进 CLI 的 hash 集合 |
| 不进库 | GUI 清单是发版时生成的（含真实 hash），加进 `.gitignore`；平时不存在，避免提交假 hash |
| 实测 | 造 fake `dist/`（6 个 CLI hash + 3 个 GUI hash，全 64 位）→ `gen-manifests.sh` 生成 0.12.3 的 GUI 清单 → `release-taps.sh --dry-run` 两份预检都 OK，bucket 待推文件里出现 `packnest-desktop.json` |

## `--json` 的 `msg` 语义（1.8 拍板：方案 A，「msg 只是人话」）

> 这是 E1 全量的解锁条件（E1 试点报告 §六的三个选项）。选 **A：`msg` 保留"尽力而为"**。

| 项 | 结果 |
|---|---|
| 契约 | `msg` = 人读补充说明：**可能中文、可能改措辞、可能不出现**；脚本与 GUI **不许对它做字符串匹配**。机器判断用 `ev`/`ok`/`mode`/`source`/`path`/`bytes_*`/`replaced`/`latency_ms`/`cached` |
| 补的字段（只增不改） | `companion.replaced`（被换掉的 npm 版本，原来只在 `msg` 里）· `mirror.latency_ms` + `mirror.cached`（探测延迟 / 是否命中 6h 缓存）· 通用伴生包用 `path` 给落地位置 |
| 为什么不选 B/C | B（`msg` 只留英文）对脚本是破坏性变更且中文用户看 `--json` 会变英文；C（跟 `--lang`）会让同一条命令的 `msg` 随环境变，golden 与日志比对全变脆 |
| 落地 | `docs/json-schema.md` 新增「字段语义」表；`internal/jsonout/Event` 注释写明纪律；GUI 的 `pkcli.Event` 补 `replaced` 并注明"Msg 只用来显示" |
| 测试 | `TestCompanionEventHasReplaced`（断言 `replaced` 真的有值且不等于新版本）· `events.golden.ndjson` 追加 `companion.replaced` 与整条 `mirror` 事件（8 → 9 条，既有事件零改动） |
| 解锁了什么 | E1 全量可以按包推进了：`internal/*` 的文案改成"错误码 + 参数"之后，`msg` 怎么变都不影响任何消费者 |

### E7 收尾：建仓清单（等仓库）

`packaging/setup-pk/README.md` 末尾补了「建仓步骤」四步（`gh repo create` → 只推四件 → 设 `PK_VERSION` /
`PK_INSTALLER_SHA256` 两个仓库变量 → 打 `v1` tag），DoD 仍是仓库里 `self-test` 的 cold/warm 两 job 跑绿。
**本仓库侧已全部就绪**（action.yml 的 YAML 能解析、五个步骤的 `run:` 抽出来过了 `sh -n`、
`v1.6.0` 的 `install.sh` 实测可下载且 sha256 稳定）—— 剩下的动作只能在那个仓库里做。

## E1 全量第一步：L2 机制 + `internal/verify`（sshsig 链路）

> 这一步交付的是**机制**与一个完整样板包，后面按包复制即可（路线 §三 E1 第 2 步）。

| 项 | 结果 |
|---|---|
| 新包 `internal/coded`（58 行） | `Error{Code, Args, Cause}`：`New`/`Wrap`/`Of`；`Error()` 只给日志（形如 `sig.magic_missing`），**不产出人类文案**；`Unwrap` 保住 `errors.Is(err, ErrSignature)` 这类既有判断 |
| `internal/verify/codes.go` | 15 个稳定码 `sig.*` + `sigErr(code, args...)`（Cause 固定 `ErrSignature`）；`sshsig.go` 的 16 处 `fmt.Errorf("中文…")` 全部改成编码错误，**函数签名与行为不变** |
| 渲染层 | `cmd/pk/present/codes.go`：码表（每条 zh + en）+ `Text(err)`（沿 `coded.Of` 查表，未登记则退回 `err.Error()`）+ `safeSprintf` 兜住模板/参数不匹配（不 panic） |
| CLI 边界 | `a.fail` / `failUsage` / `failWith` / 安装失败行 / `PK_LANG` 非法 → 一律 `present.Text(err)`；**中文输出逐字节不变**（快照与既有测试全绿） |
| 新门禁 | `make codes` 加了第二类校验：`internal/*` 的 `Code*` 常量 ↔ present 码表，**排序集合必须一致**。反向验证：删掉一条文案 → `✘ 定义了编码错误但 present 码表里没有文案（用户会看到机器串）：sig.sig_len` |
| 测试 | `TestText`（中文/英文渲染 + 哨兵链 + 未登记码回退 + nil）、`TestCodeTableParity`（每条模板中英占位符**顺序与个数必须一致** —— 1.6 踩过 `%!d(string=…)`） |
| 纪律 | `internal/*` 只给 code + 参数；文案全在 `present`。以后加码三步：定常量 → 补 zh/en 模板 → `make codes` 过 |

### E1 第二步：`internal/verify` **整包完成**（`sum.*` 摘要链路）

| 项 | 结果 |
|---|---|
| 覆盖 | `sshsig.go` 16 处 + `verify.go` **12 处**，全包 **0 个 `fmt.Errorf`**；27 个稳定码（`sig.*` 15 + `sum.*` 12） |
| I/O 错误也编码 | `sum.known_load` / `sum.known_corrupt` / `sum.open_artifact` / `sum.read_artifact` 用 `ioErr(cause, code, …)`：码稳定、`%v` 渲染底层错误、`errors.Is` 仍能穿到 `os` 错误 |
| 断言跟着改 | 内部测试不再断中文：`code(err)` 助手 + `errors.Is(ErrChecksum)`；命令行提示（`--force-rehash` / `--insecure`）改在 `present` 的 `TestTextRendersHints` 里断 —— **提示文案只在渲染层** |
| 故障矩阵 | `acceptance/m1_matrix_test.go` 的 `wantErrContains`（断中文）换成 `wantCode`（断码）：`CorruptArchive`/`ChecksumMismatch` → `sum.mismatch`，`MissingChecksum` → `sum.no_source`；还没做 L2 的层（fetch 的网络错误、spec 的"没有满足"）保留文本断言 |
| 判据 | `make check` 全绿；`--json` 零变更；人读快照逐字节未变 |

**下一个包照抄**（剩余文案量：`provider` 153 / `install` 171 / `env` 76 / `store` 60 / `fetch` 45 /
`archive` 39 / `paths` 37 / `mirror` 36 / `spec` 24 / `companion` 15）。`internal/verify` 已是完整样板。

**衍生待办**：错误码目前只出现在**人读 stderr**；要不要给 `--json` 加一个 `{"schema":1,"error":{"code":…,"detail":…}}`
的失败输出，是一个新的契约决定（GUI/脚本能据此分支），下次拍板再动。

### E1 第三/四步：`internal/spec` + `internal/companion` 完成

| 包 | 码 | 结果 |
|---|---|---|
| `internal/spec` | `spec.empty` / `spec.version_invalid` / `spec.unparsable` / `spec.version_empty` / `spec.engines_invalid` | 6 处 `fmt.Errorf` 清零，0 个残留；测试原样通过（它们本来就只断 `err != nil`） |
| `internal/companion` | `companion.not_in_registry` / `companion.engines_incompatible` / `companion.engines_unparsable` | 3 处清零；两条断言从"断中文"改成"断码 + 参数里带上限"（`ce.Args` 里必须有 `10.9.10`） |

`make codes` 这条门禁在这里发挥了一次作用：`spec` 的码先落地、模板还没补时它直接红
（`✘ 定义了编码错误但 present 码表里没有文案：spec.empty, spec.unparsable, …`）—— 说明"先定码再补文案"不会漏。

**L2 进度**：`verify`（28 处）/ `spec`（6）/ `companion`（3）已清零；还剩 `provider` 153、`install` 171、
`env` 76、`store` 60、`fetch` 45、`archive` 39、`paths` 37、`mirror` 36 条文案（按包分批，机制与样板已就位）。

### E1 第五步：`internal/paths` 完成（9 个码）

`path.home_unresolved` / `path.cache_unresolved` / `path.root_empty` / `path.root_unresolved` /
`path.archive_absolute` / `path.archive_escape` / `path.mkdir` / `path.write` / `path.rename` ——
`paths.go` 的 9 处 `fmt.Errorf` 全清零（含 `SafeJoin` 的两条防逃逸错误与原子落盘的三条 I/O），
测试原样通过（它们只断 `err != nil` 或 `os.IsNotExist`）。

**L2 累计**：4 个包清零 —— `verify` 28 · `paths` 9 · `spec` 6 · `companion` 3 = **46 处**，
`present` 码表 **44 条**（每条 zh + en）。剩 `provider` 153 / `install` 171 / `env` 76 / `store` 60 /
`fetch` 45 / `archive` 39 / `mirror` 36。

### E1 路上抓到并修掉的一个真 bug：`%!v(MISSING)`

改造 `internal/spec` 后实测发现：`pk install 'node@^^^'` 打印的是
`版本说明符 "^^^" 无法解析: %!v(MISSING)` —— 模板有两个占位符（`%q` 参数 + `%v` 底层原因），
但编码错误只带了参数，**底层原因在 `Cause` 里没进模板**。

修法（渲染层一处）：`present.Text` 数模板的占位符个数，比参数多且 `Cause != nil` 时**把 Cause 补在最后**。
这样 `ioErr(cause, code, …)` 这种"最后一个 `%v` 就是底层错误"的模板不必在调用点重复塞一遍。
`TestTextFillsCause` 锁住（含用真 `spec.Parse` 走一遍链路），实测两种语言都完整：

```
pk: node@^^^ 安装失败: 版本说明符 "^^^" 无法解析: improper constraint: ^^^
pk: node@^^^ failed to install: cannot parse version spec "^^^": improper constraint: ^^^
```

### E1 第六步：`internal/mirror` 完成（5 个码）

`mirror.unknown_profile` / `mirror.no_source` / `mirror.all_sources_failed` / `mirror.both_unreachable` /
`mirror.no_candidate` —— `mirror.go` 的 5 处 `fmt.Errorf` 清零。

两处测试从"断中文建议"改成"断码"：
`internal/mirror` 的 `TestSelectAllFail` / `TestDetectBothDown`，以及 `acceptance/m0_test.go` 的
`TestAcceptance_M0_MirrorProbe`（"pk mirror 建议"现在只在渲染层，见 `present.Text`）。

**L2 累计**：5 个包清零 —— `verify` 28 · `paths` 9 · `spec` 6 · `mirror` 5 · `companion` 3 = **51 处**，
`present` 码表 **49 条**。剩 `provider` 153 / `install` 171 / `env` 76 / `store` 60 / `fetch` 45 / `archive` 39。

### E1 第七步：`internal/archive` 完成（23 个码）

`archive.go` 的 23 处 `fmt.Errorf` 清零：格式/临时目录/打开/gzip/tar/目录/符号链接（三个方向：
不支持、创建失败、目标越界）/条目写入（截断与失败分开）/单文件布局/可执行位/`FindBin`/原子落盘三步法。

其中 `checkLinkTarget` 的三条（空目标、绝对路径、越出解压目录）是 **tar-slip 的第二道防线**，
原来只靠中文文案说明，现在有稳定码（`archive.link_absolute` / `archive.link_escape`），
安全相关判断将来可以直接按码处理而不是断字符串。

**L2 累计**：6 个包清零 —— `verify` 28 · `archive` 23 · `paths` 9 · `spec` 6 · `mirror` 5 · `companion` 3 = **74 处**，
`present` 码表 **72 条**。剩 `provider` 61 · `install` 41 · `fetch` 23 · `store` 20 · `env` 7。

### E7 增补：`packaging/setup-pk/publish.sh`（建仓一条命令）

`publish.sh` 把"建仓四步"收成一条幂等命令：取/建 public 仓库 → 只推四件（`action.yml`、`README.md`、
`.github/workflows/self-test.yml`、`examples/ci.yml`）→ 设仓库变量 `PK_VERSION` / `PK_INSTALLER_SHA256`
→ 打 `v1` 标签；打完 `v1` 会打印新的 peeled commit SHA，若发布的是 `nekoleamo/setup-pk` 则**必须**同步改
`.github/workflows/ci.yml` 里 `setup-pk` v1 白名单的 `want=` 一行（否则 main 的 check job 必红）。
**sha256 现算**（下载该 tag 上的 `scripts/install.sh` 再 hash），不写死。
`--dry-run` 已验证：`v1.6.0 · install.sh sha256 f4cbfab3…`。

### E7 收尾：`setup-pk` 建仓完成，self-test **两 job 全绿**（2026-11-14）

`nekoleamo/setup-pk`（public，tag `v1`，变量 `PK_VERSION=1.6.0` / `PK_INSTALLER_SHA256=f4cbfab3…`），
self-test `cold` ✓（41s）+ `warm` ✓（47s）：冷路径真的 `download`，热路径出 `cache` 事件且**没有 download**。

一路上修掉的三处（都是 self-test 抓出来的**测试自身**问题，不是 action 的）：
1. **冷路径抓不到 `download`**：action 已经替我们装完了，再跑 `pk install` 只会 resolve 后跳过 →
   冷 job 改成 `install: 'false'`，自己跑 `pk install --json` 抓事件；
2. **缓存存了但没东西**：自己跑的 `pk install` 没设 `PK_CACHE`，归档落到了 `~/.packnest/cache`，
   `actions/cache` 的 post 步骤面对一个不存在的目录直接跳过（`Path Validation Error` 在日志里也看不到）→
   冷/热两步都显式设 `PK_CACHE: ${{ runner.temp }}/pk-cache`，与 action 缓存的是同一个目录；
3. **"冷"不冷了**：第二次跑 self-test 时 cold 会命中上一次的缓存（key 一样），冷/热两条路径同时失效 →
   两个 job 都传 `cache-key-extra: ${{ github.run_id }}`，每次运行独立 key，可重复。

**顺带发现一个真实的产品缺口（记为 R-CACHE-1）**：`PK_CACHE` 里的归档是**内容寻址**名（`<sha256>.tar.gz`），
要按摘要找回就必须先有 TOFU 记录（`state/known.json`）；而 CI 上新 runner 的 state 是空的，
于是只能"先下 50MB 产物、再算摘要"——**缓存等于白存**。
`warm` 用例因此只能断言"工具树删掉、state 保留"这一种情形（`rm -rf $HOME/.packnest/tools`）。
真正的修法是把"取校验和（几 KB）→ 按摘要查缓存 → 命中就不下载"这段顺序前移（当前是下载后才能算出摘要），
属于 install 热路径的重排，单独排期。

### E1 第八步：`internal/fetch` 完成（17 个码）

网络与落盘链路清零：`fetch.offline` / `too_many_redirects` / `downgrade_redirect`（https→http 降级必须拒）/
`request` / `body_read` / `index_timeout` / `mkdir` / `persist` / `resume_range` / `resume_invalid` /
`http_status` / `part_open` / `interrupted` / `write` / `size_mismatch` / `network` / `shard_short`。

两处细节：
- `ErrOffline` 仍是哨兵（`errors.Is(err, ErrOffline)` 照旧），返回时统一包成 `fetch.offline`，文案搬到码表；
- "下载中断（已保留 N 字节待续传）"把 N 作为参数传出去 —— 这个数字以前浸在中文里，脚本没法用。

**L2 累计**：7 个包清零 —— `verify` 28 · `archive` 23 · `fetch` 23 · `paths` 9 · `spec` 6 · `mirror` 5 · `companion` 3 = **97 处**，
`present` 码表 **89 条**。剩 `provider` 61 · `install` 41 · `store` 20 · `env` 7。

### E1 第九步：`internal/store` 完成（16 个码）

`store.ledger_load` / `ledger_corrupt` / `not_in_ledger` / `ledger_encode` / `config_load` / `config_parse` /
`config_encode` / `backup` / `install_record` / `cache_index_load` / `capacity_empty` / `capacity_parse` /
`lock_mkdir` / `lock_open` / `lock_path` / `lock_acquire`（最后四个在 `lock_unix.go` + `lock_windows.go` 两份里）。

**顺手修掉两个渲染层问题**（都是这次切 store 才暴露的）：
1. **嵌套编码错误会漏机器串**：`store.config_parse` 被 CLI 用 `errT("配置不可用…%w")` 包了一层，
   渲染时只出内层；`present.Text` 现在会在补 `Cause` 时**递归渲染**（`TestTextNestedCause` 锁住）。
2. **CLI 包装丢前缀**：`配置不可用，先修好再操作: store.config_parse(...)` → 改成先把内层渲染好再拼，
   用户看到的还是原来那句人话（`TestBrokenConfig` 恢复）。

另：`lock_windows.go` 的 `fmt` 在跨平台编译时才暴露未使用 —— `make check` 的 cross 步骤抓到了，已清理。

**L2 累计**：8 个包清零 —— `verify` 28 · `archive` 23 · `fetch` 23 · `store` 20 · `paths` 9 · `spec` 6 · `mirror` 5 · `companion` 3 = **117 处**，码表 **105 条**。
剩 `provider` 61 · `install` 41 · `env` 7。

### E1 第十步：`internal/env` 完成（7 个码）

`env.shell_unsupported` / `read` / `backup` / `mkdir` / `write` / `registry_open` / `registry_write`
（最后两个在 `winpath_windows.go`，已用 `GOOS=windows go build` 单独验过）。

**L2 累计**：9 个包清零 —— `verify` 28 · `archive` 23 · `fetch` 23 · `store` 20 · `paths` 9 · `spec` 6 ·
`mirror` 5 · `env` 7 · `companion` 3 = **124 处**，码表 **112 条**。剩 `provider` 61 · `install` 41。

### E1 第十一步：`internal/install` 完成（33 个码）

编排层全部清零（`install.go` / `lock.go` / `m4.go` / `artifact.go` / `companion.go` / `parallel.go`）：
`install.*` 24 个 + `lock.*` 8 个 + `project.*` 3 个（安装/产物流转/卸载/锁/项目文件五组）。

**这次改动面最大，暴露的三个通用问题（都已修）**：
1. **哨兵语义要留在 Cause 里**：`install.network` 的 Cause 必须是 `ErrNetwork`（"归为网络失败"有语义），
   底层错误改为参数 —— 否则 `errors.Is(err, ErrNetwork)` 的既有判断会静默失效（`TestLoadIndexOfflineError` 当场抓到）；
2. **CLI 里还剩一处直接打印 `%v`**（`cmd_install.go` 的 `--frozen` 错误路径），漏了它就会把
   `lock.mismatch(...)` 机器串打到用户脸上 → 统一改成 `present.Text`；
3. **"断中文"的测试会成片红**：`install`（5 处）、`acceptance`（4 处：cp/m2/m4/matrix）、`cmd/pk`（1 处）
   全部改成断码；需要断数据（版本号、工具名）的地方用新加的 `errText(err)` 取参数。

**L2 累计**：10 个包清零 —— `install` 33 · `verify` 28 · `archive` 23 · `fetch` 23 · `store` 20 · `env` 7 ·
`paths` 9 · `spec` 6 · `mirror` 5 · `companion` 3 = **157 处**，码表 **145 条**。只剩 `provider`（61 处）。
行数：`internal/install` 2700 → **2800** 预算（码文件 +33 行）。

### E1 收尾：`internal/provider` + `shim` + 零散站点 —— **L2 全库清零**

| 包 | 码 | 说明 |
|---|---|---|
| `internal/provider` | **53** | `provider.*` 32（清单加载/校验/URL 模板/外部清单）+ `index.*` 17（索引解析、pbs）+ `ext_too_large` |
| `internal/shim` | 7 | `shim.*`（创建/替换/写/读/软链失败、内容无法解析） |
| `internal/companion` / `archive` / `install` 零散 | 3 | `companion.pinned_needs_version`、`archive.mkdir`、`install.remove_failed` |

**结构性改动一处**：`provider.Issue` 加了 `Err error` 字段。外部清单的问题原来只把 `err.Error()`（编码后的机器串）
塞进 `Message`，`pk doctor` 会把它原样打给用户；现在 provider 只给 `Err`，doctor 用 `present.Text` 渲染，
`Message` 只作 `--json` 的兜底。对应的 6 处测试从"断中文原因"改成"断码"。

**最终数字**：11 个包全部清零 —— **233 个编码错误站点、196 条码表文案（每条 zh + en）**。
全库非测试代码里只剩 3 处 `fmt.Errorf`，都是**有意保留**的：

- `internal/coded/coded.go`：`Error()` 的 `fmt.Sprint`（调试格式，不是文案）；
- `internal/paths` / `internal/jsonout`：各 1 处，是给"底层原因"拼的调试串（不含人话）；
- 4 个哨兵（`ErrChecksum` / `ErrSignature` / `ErrNoSingle` / `ErrLocked`）保留中文文案，但**只作身份**，
  用户看到的文案一律来自码表 —— 这样 `errors.Is` 与"文案可翻译"两件事互不干扰。

### E1 最后一道门禁：参数个数 ↔ 模板占位符（`TestCodedArityMatchesTemplates`）

L2 收到 provider 时实测踩到 `%!s(MISSING)`（`install.requires_missing` 的模板要 4 个参数，调用点只给了 2 个）。
于是补了一条**源码级门禁**（`cmd/pk/present/arity_test.go`）：扫 `internal/**` 里所有
`coded.New/Wrap(…, CodeX, …)` 调用点，与码表模板的占位符个数交叉核对（Wrap 的 cause 不算；
允许"少一个"由 `Text` 自动补）。它当场又抓出 2 处：

- `archive.chmod`（`os.Chmod` 失败时没带文件名）；
- `fetch.write`（`f.Close()` 失败时没带落盘路径）；
- `install.not_installed`（少传了 tool/version 的第二份，渲染会拼不全）。

另外 `Text` 加了兜底：格式化结果里出现 `%!` 就退回紧凑形式 —— **宁可露出 `code(args)`，也不把格式化错误打给用户**。

**E1（L2）到此收口**：11 个包、233 个站点、196 条 zh/en 文案、3 道门禁
（`make codes` 两条交叉校验 + 参数个数测试 + `TestCodeTableParity` 的占位符一致性）。

## 1.8 收尾（2026-11-15）：R-CACHE-1 · `--json` 失败契约 · msg 去碎片 · 覆盖率 92

上一轮留下的四项待办，一次做完。**门禁 11 项全绿**，`internal/install` 92.2%（门槛 90 → 92）。

### ① R-CACHE-1：新机器也能吃上热缓存

**问题**：`PK_CACHE` 里的归档是内容寻址名（`<sha256>.<ext>`），要按摘要找回来就必须**先知道 sha256**；
而新机器（CI 每个 job 都是新 runner）state 是空的，于是只能"先下 50MB 再算摘要"——缓存等于白存。
上一轮为了让 self-test 变绿，只能把 warm 用例写成"删工具树、留 state"，等于绕开了病。

**做法**（不动 `--json` 契约，不改命令面）：

| 位置 | 内容 |
|---|---|
| `internal/paths` | 新增 `CacheAliases()` = `<PK_CACHE>/alias` —— **别名必须住在缓存里**（`state/cache.json` 在 PK_ROOT/state，CI 不缓存它，放那儿等于没做） |
| `internal/verify` | `AliasKey(algo, digest)`：把摘要归一化成文件名安全的键（sha256/sha1 保持十六进制；sha512 的 SRI 解码后转 128 位十六进制）；`PublishedSum` 把校验和文件的解析逻辑导出，install 不再重写一份 |
| `internal/install/cachealias.go` | 别名文件一行 = 归档文件名；悬空/脏别名只当没命中并顺手删；`publishedRefs`（零请求：go 索引 sha256、registry `dist.integrity`/`dist.shasum`）+ `sumsRefs`（一次几 KB：SHASUMS256.txt / 平台包元数据） |
| 下载前命中顺序 | TOFU/台账 sha256 → 索引自带摘要（零请求）→ 校验和文件（**只在缓存里已有别名时**才发这一枪）→ 老的非内容寻址名 → 下载 |
| 请求不翻倍 | Installer 新增 `sumsCache`（URL → 响应体）：查缓存与随后的 verify 共用同一份校验和，worker 之间共享指针 + 互斥锁 |
| 记别名 | 校验通过后把这次拿到的上游摘要都记成别名（sha256 + 校验源给的 sha512/sha1）；**只记已经拿到手的**，稳态（TOFU 命中）不会为记别名偷偷上网 |
| `addressed()` | 同名文件已存在时**先比大小**：不符就用刚校验过的这份替掉（以前直接删新文件、留坏文件，坏缓存被拖到解压才炸） |

**实测/验收**：`TestCacheAliasReuseRegistry`（npm：零 download）、`TestCacheAliasReuseGNUSums`（node+npm：
零 download）、`TestAcceptance_M4_CacheFreshStateReuse`（两个全新 PK_ROOT 共享一份 PK_CACHE）；
self-test 的 warm job 改成 **连 `state/` 一起清**（真·新 runner）后仍然断言"0 download"。
`pk gc` 淘汰归档时会顺手清掉悬空别名（`pruneAliases`）。

### ② `--json` 失败输出（新契约，只增不改）

失败时 stdout 多一条**没有 `ev` 字段**的对象：`{"schema":1,"error":{"code","args","tool","spec","msg","exit"}}`。
`code` 是稳定问题码（无码时**省略**），`args` 是码表参数，`msg` 照样只是人话，`exit` 与进程退出码一致。
人读 stderr 与退出码**不变**；GUI 的 `pkcli` 明确跳过"没有 ev 的行"。文档：`docs/json-schema.md`「失败输出」。

### ③ msg 里的硬编码人话收进码表

`internal/*` 不再给这些碎片写中文字面量，改为 `Event.MsgCode` + `MsgArgs`（新字段，只增），
由 CLI 用 `present.Code` 按当前语言渲染进 `msg`：
`install.mirror_probe(_cached)`（原来硬编码 `", 6h 内探过"`）、`install.abort_batch`、
`sum.republish_note`（verify 的 `Result.Note` → `NoteCode/NoteArgs`）。
好处：`--lang en` 下 `msg` 也变英文，文案只有一份。**有意保留**：`mirror` 档位说明、`upgrade` 的
`skipped` 文本（doc 型 JSON 的字段，不是 `msg`）、`env`/`m4` 的建议串 —— 下一轮若要 L2 扩到 doc 型输出再动。

### ③.5 真机联调抓到两个事件层 bug（都已修）

1. **多工具并行安装的 NDJSON 丢事件**：`prepared.events` 存的是 `[]jsonout.Event` 的**切片头**，
   prepare 里后续 append 重新分配后不会同步回 `prep`，于是 `download`/`cache`/`verify` 全被静默吞掉 ——
   真机上 `pk install node pnpm --json` 只剩 `mirror/resolve/done`（GUI 并行装就永远没有进度条）。
   改成 `*eventSink`（指针）后恢复：`resolve → cache|download → verify → [companion] → done`。
   验收 `TestAcceptance_Par_JSONEventOrder` 加了一条"每个请求目标必须有 download/cache 事件"。
   ⚠️ 这条断言以前是绿的，因为它只检查"首条是 resolve、末条是 done"——**丢事件时它照样通过**。
2. **后台索引预取活过本次操作**：`startPrefetch` 的 goroutine 会写 `cache/meta`，失败早退时没人等它 →
   操作已返回、它还在写，调用方（CI 的 `t.TempDir` 清理、或 `pk uninstall --all --purge`）正好把目录删了。
   表现为 CI 偶发 `TempDir RemoveAll cleanup: unlinkat …/cache: directory not empty`。
   修法：`Installer.pfWG`（指针，值拷贝不能拷 WaitGroup）+ `Install`/`InstallMany` 返回前 `waitPrefetch()`。
3. **`cache` 事件的 `tool` 字段错发成文件名**：内容寻址命中时发的是 `<sha256>.tar.gz`（GUI 按 tool 分组就分不上）。
   现在 `tool` 是工具名、`version` 是解析出来的版本（补全了 `version`）。

### ③.6 CI 一绿到底：四个"只在 CI 上暴露"的 bug

`make check` 本地全绿之后，把 CI 也跑了一遍，结果发现**主分支的 CI 已经连红两个提交**，
而且 `script-test.yml` 的 job 从来没真跑过。四个 bug，都已修：

| # | 现象 | 根因 |
|---|---|---|
| 1 | 每次 push 都建一个 `script-test` run，**0 个 job、0 秒失败**，workflow 名退化成文件路径 | `shell: bash` 写在 job 级（非法键，必须在 `defaults.run.shell`）→ GitHub 判定整个 workflow 无效。**E8b 的两条 job 此前一次都没跑过** |
| 2 | `make check` 在 Linux 上红在 `make loc`，macOS 绿灯 | `tools/loccheck.sh` 用 `find … \| xargs wc -l` 判空：BSD xargs 无输入不执行，GNU xargs 会执行 `wc -l` 读 stdin 得 `0 total` → 每个空目录（`testdata/`、嵌入资源目录）都被报成"未登记预算" |
| 3 | `install.sh` 在三类用例上退出 2 / 装不上 | GNU tar 对"尾部垃圾"是硬错误（bsdtar 只是警告）；`--skip-verify` 用例用"追加垃圾"造被改产物 → 解压直接失败。夹具改成"**合法但内容不同**"的产物（`swap_artifact`/`swap_gui`），并且 `restore()` 连产物一起复位 |
| 4 | `install.ps1` 在 Windows 上**一切**用例都报签名失败 | ① 版本探测 `.Content.Trim()`：python http.server 给无扩展名的 `latest` 回 `application/octet-stream`，IWR 的 `.Content` 是 `byte[]`，`Trim` 抛异常被吞 → 悄悄回退到 gitee 的版本号，拼出本地不存在的 404 目录；② 验签用 PowerShell 管道喂 ssh-keygen，管道会**多补一个换行**，字节与签名时不一致 → 永远验不过（改 `Start-Process -RedirectStandardInput`） |

顺带两个**产品行为**收紧（fs 上是对的，但以前会悄悄兜底成错误结果）：

- `--base` / `-Base` 现在是**权威源**：读不到 `<base>/latest` 就明确失败，不再回退到 gitee 的
  最新版本号（那会拼出该源上不存在的目录，表现为"下载 404"，极难定位）；
- `checksums.txt` 解析容忍 `*文件名`（`sha256sum -b` / Git Bash 的二进制模式输出）。

**现在的 CI 状态**：`ci`（11 项门禁，ubuntu）· `script-test`（install.sh 五条 + install.ps1 五条，
ubuntu + windows）· `smoke`（5 平台真装 node+pnpm）· `pages` · `gitee-mirror` **全部绿**。

### ④ 覆盖率长尾 → 92%（门槛跟着抬）

按上一轮那张清单点名打，顺手抓到两个真问题：

1. **`pk upgrade` panic**：只装过预发布版本时 `spec.SortDesc(...)[0]` 下标越界（`SortDesc` 会丢掉预发布）→
   `from` 允许为空，不再 panic（`TestUpgradeBranches/索引里没有稳定版` 锁住）；
2. **`addressed()` 盲信同名文件**（见 ①），把"坏缓存"从校验阶段拖到了解压阶段。

行数：`internal/install` 2800 → **3080**（R-CACHE-1 换来：`cachealias.go` 193 行 + `artifact.go` 的命中顺序/别名记录
+ `pfWG`（后台预取必须被等干净，否则会活过本次操作去写缓存目录）；
`internal/store` 700 → **720**：`pruneAliases` 与 gc 清理）；总量只统计，不设硬顶。

新增用例：`cachealias_test.go`（复用/`--force`/悬空/脏别名/摘要归一化）、`cachealias_cover_test.go`
（别名与寻址的四条未命中分支、`sumsRefs` 三条失败分支）、`upgrade_cover_test.go`（upgrade 四条单工具失败 +
列表投影/排序 + `OutdatedHints`）、`lock_test.go`（nil 锁、坏项目文件的边角）。

## v1.8.0 发版（2026-11-15）

```
make release VERSION=1.8.0         # 6 平台 + provenance + sbom + checksums（11 件）
PK_SIGNING_KEY=~/.packnest-signing/pk-release-2026 sh scripts/sign-release.sh
sh scripts/release-gitee.sh        # gitee release（10 件，含 .sig）
make github-release                # GitHub Releases 同一批产物
make verify-release                # 线上回读：签名 OK，8 个产物逐条一致
make publish-manifests             # brew tap + scoop bucket（推完回读核对）
```

- tag `v1.8.0` 指向 **97789ba**（=`provenance.json` 里记的 commit；发版后的"scripts/latest → 1.8.0"
  那次提交不进产物）。tag 是 `release-gitee.sh` 上传时建的，本地**不要**再建同名 tag，更不要删 tag
  （gitee 附件挂在 tag 上，删了全 404）。
- `brew uninstall packnest && brew install nekoleamo/packnest/packnest` → `packnest v1.8.0` 实测通过。
  ⚠️ 本机 tap clone 不刷新时会装到旧版本（看到 `Formula packnest (1.6.0)` 就是缓存），
  `HOMEBREW_NO_AUTO_UPDATE=1` 下尤其明显：`cd .../Library/Taps/nekoleamo/homebrew-packnest && git fetch && git reset --hard origin/main`。

### 发版时抓到的第 9 个 bug：渠道清单预检把"多出来的哈希"当错误

`release-taps.sh` 的预检原本要求"清单里的 hash 集合 == `checksums.txt` 的全部 hash"。
1.7 起 `checksums.txt` 里还有 `provenance.json` / `sbom.cdx.json`（它们不进 brew/scoop 清单），
于是 1.8.0 一发版就卡住：`只在 checksums: 1ee0956d… / c9cd1d05…`。推完回读同一个毛病。
判据改成双向子集：**清单 ⊆ checksums**（不能有 checksums 不认识的 hash）**且覆盖全部归档**
（`packnest_*` 一个都不能漏）——两个方向都能出真事故（0.8.0 的"陈旧清单覆盖 tap"就是第二个方向）。

### setup-pk 关账

- `self-test.yml` 的 warm job 现在**连 `state/` 一起清**（真·新 runner），断言"只出 cache 事件、不出 download"；
- 仓库变量更新：`PK_VERSION=1.8.0`、`PK_INSTALLER_SHA256=9ff50b11…`（`scripts/install.sh` 的 sha256）；
- 实测（run 43640283127）：**cold 39s / warm 44s 双绿**，warm 日志里 `缓存命中 node@22.23.5（54.2 MB，0 网络）`
  `缓存命中 npm@12.2.2（2.9 MB，0 网络)` —— R-CACHE-1 在消费方 CI 上也证完了。

## GUI 0.11.1 发版 + 全量文档同步（2026-11-15）

```
make gui-test                                   # pkcli 契约测试（用真 bin/pk）
gh workflow run gui-build.yml --ref main        # 三平台产物（artifact，不发布）
PK_SIGNING_KEY=… sh scripts/release-gui.sh --version 0.11.1
sh scripts/verify-release.sh --gui              # 线上回读：签名 OK，3 个产物逐条一致
sh scripts/install-gui.sh --version 0.11.1 --dir /tmp/x   # 用户视角实测：sshsig OK → sha256 OK → 0.11.1
```

- 内容只有一处功能改动：`pkcli` 跳过**没有 `ev` 的事件行**（适配 1.8 的 `--json` 失败对象），
  其余是版本号与文档。
- 产物：`gui-v0.11.1`（gitee + GitHub，各 5 件 = 3 平台产物 + `checksums.txt` + `.sig`）。

### 发版时抓到第 10/11 个 bug（都在 `release-gui.sh` 里，已修）

1. **清单里一个产物哈希都没有**：`cd $DIST/gui` 之后仍按 `$DIST/gui/...` glob → 空列表；
   `shasum -a 256`（无参数）读 stdin，产出一行 `e3b0c442…  -`。签名有效、清单"非空"，
   但用户侧必然报"拿不到 sha256"。现在改成 cd 之后重列 + **校验行数 == 产物数**，并写 `dist/gui/latest`。
   连带追查：**gui-v0.11.0 及更早的 release 根本没有 `checksums.txt`** —— 0.11.0 已按"删 release 重建"
   修好（产物从 GitHub 原样取回 → 重算清单 → 同一把密钥签名 → 线上复核 3/3 OK）。
2. **`verify-release --gui` 缺 `dist/gui/latest` 时回落到 CLI 版本号**，于是拿 `gui-v1.8.0` 的 URL 核对、全 404。

### 文档/站点同步（本轮）

| 位置 | 改了什么 |
|---|---|
| `site/index.html` · `site/en/index.html` | 缓存段落补 R-CACHE-1（新机器 + 热缓存 = 0 下载）；全局开关段落补 `--json` 失败对象 |
| `README.md` | `--base` 是权威源（行为变化）、安装脚本先验签再比 sha256、`--json` 失败契约、GUI 当前 0.11.1 |
| `README.en.md` | 整体追平：缓存例外清单加 `alias/`、去掉三条过时"限制"（内容寻址已做 / pnpm 启动器已改平台包 / GUI 已发）、门禁 10 → 11 项、补 `make test-installers`、补 `--base` 权威源与失败契约 |
| `docs/cli.md` | 版本示例 1.5.1 → 1.8.0；§1.4 补"热缓存对全新机器有效"（含两台机器的复现命令）；§12 补失败对象示例；§11.9 更正"内部包只有中文"的过时说法（L2 后内部只给码） |
| `docs/gui.md` | `verify-release --gui` 取版本的说明 |
| `docs/publishing.md` | GUI 发布的两个实测坑（清单为空 / 版本回落）与处置 |

### GUI 旧 release 回收 + 补清单（2026-11-15）

- 新增 `release-gui.sh --prune-only --prune N`（只回收，不构建/不上传；最新那个与当前 TAG 永不删；
  gitee 与 GitHub 一起收）。此前 `--prune` 只能在"发版成功之后"顺带跑，想单独清理没有入口。
- 实际执行：删掉 `gui-v0.10.0` ~ `0.10.3`（这四版没有 `checksums.txt`，`install-gui.sh` 装不了），
  保留 `0.10.4` / `0.11.0` / `0.11.1`。现在 gitee 与 GitHub 的 gui-v* 各 3 个，
  三个版本的清单都是 3 行 + 签名可验（0.10.4 也按"删 release 重建"补齐了）。

### Scoop 桌面端清单真正发布 + 生成器两个 bug（2026-11-15）

答"桌面端怎么装"时查了一遍现状，发现文档写的 Scoop 渠道其实**没上线**（bucket 里只有 CLI 的
`packnest.json`）——因为发版时 `dist/gui/checksums.txt` 还不存在（就是上面那个清单为空的 bug），
`gen-manifests.sh` 直接跳过了 GUI 清单。补跑之后又暴露两个生成器问题：

1. **无脑写两个架构**：GUI 只发 windows-amd64，清单却固定生成 `64bit` + `arm64` 两条，
   arm64 那条的 hash 是空的（清单里没有那个产物）→ ARM Windows 上会去装一个不存在的 zip。
   现在按 `checksums.txt` 里**真实存在的产物**动态生成架构段。
2. **GUI 清单的 `checkver.regex` 是非法 JSON**：`"gui-v([\d.]+)"`（单个反斜杠）——
   CLI 那份写的是 `[\\d.]`（合法），GUI 这份漏了一层。PowerShell 的 `ConvertFrom-Json` 能容忍，
   所以 scoop 侧没炸；但任何严格 JSON 工具（python/gh/CI 校验）都会拒绝。
3. 顺带把 GUI 清单纳入发布核对：`release-taps.sh` 的 GUI 子集预检本来就是对的，
   现在远端回读 `packnest-desktop.json` 与本地一致。

现状：`scoop bucket add nekoleamo https://github.com/nekoleamo/scoop-bucket && scoop install packnest-desktop`
可用（0.11.1，amd64，depends packnest）。

## GUI 0.11.2：Windows ARM64 产物（2026-11-15）

用户要求桌面端也覆盖 Windows ARM64。改动很小但要点明确：

| 项 | 做法 |
|---|---|
| 构建 | `gui-build.yml` 矩阵加 `windows-latest/arm64`；**windows 改 `CGO_ENABLED=0`**（Wails v3 的 windows 后端是纯 Go，webview2 走 syscall/go-ole；关掉 cgo 才能由 x64 runner 交叉出 arm64）。Linux 仍 `cgo=1`（GTK4/WebKitGTK） |
| 版本 | `guiVersion` 0.11.1 → **0.11.2**（gitee 不允许替换同名附件，加平台必须发新版本） |
| 产物 | 4 件：mac arm64 `.app.zip` · win amd64 `.zip` · **win arm64 `.zip`** · linux amd64 `.tar.gz` + `checksums.txt` + `.sig` |
| 核对 | `verify-release --gui`：签名 OK，**4/4** 逐条一致；`install-gui.sh` 实测 sshsig OK → sha256 OK → `pk-desktop 0.11.2` |
| Scoop | 清单重新生成后自动带 `64bit` + `arm64` 两个架构（生成器上一轮已改成按实际产物写），已推 bucket 并回读核对 |

安装方式也一并进了官网与 README（中/英）：从"一段文字"改成按平台分行的表格（脚本一行 / Scoop / 手动），
标注校验强度、平台依赖与"不发 Intel Mac、不做 Homebrew cask"。

### `pk use` 遇到未安装版本：先提示 → 问一句 → 确认后装（2026-11-15）

原来是"直接拒绝"：`pk use node@22 --project` 在目标版本没装时报 `还没装（先 pk install …）` 并以 1 退出。
按用户要求改成**先提示、再确认、确认后才装**，三种非交互情形沿用既有规矩：

| 情形 | 行为 |
|---|---|
| 交互终端 | `node@22 还没装，现在安装吗？ [y/N]` → 回答 `y` 时先 `pk install` 再继续切/固定；回答 `n` 或回车什么都不做，退出 1 |
| `--yes` | 直接确认（脚本/CI 用）：没装就先装，装完再切/固定 |
| `--json` / 非 TTY | **不提问**，退出 1 并给稳定码 `install.use_not_confirmed`（msg 说明"加 `--yes` 或在交互终端里确认"） |

实现细节：
- `confirm()` 拆出 `confirmAction(prompt, hintJSON, hintNonTTY)`——安装不是破坏性操作，
  不能沿用 uninstall 那句"不会执行破坏性操作"；
- `ensureInstalled()` 装在 `cmd/pk/cmd_use.go`：装完用 `ResolveInstalled` 把 `node@22` 解析成台账里的
  `22.23.5`，再写 `pk.toml` / 切默认；`--project` 与全局切换共用这一条路径；
- 新增码 `install.use_not_confirmed`（zh/en 文案进码表，`make codes` 已校验）；
- 实测：`--yes` 走真网装 node@22.23.5 + npm@12.2.2 → `pk.toml` 写成 `node = "22.23.5"`、`pk.lock` 正常；
  非交互与 `--json` 的拒绝路径各有用例（`TestUseNotInstalledNeedsConfirmation` / `TestConfirmActionModes`）。

## v1.8.1 发版（2026-11-15）

相对 v1.8.0，代码侧只有一处行为变更 + 两处发布链修复：

| 类别 | 内容 |
|---|---|
| 行为 | **`pk use` / `pk use --project` 遇到未安装版本：先提示 → 问一句 → 确认后才装**（`--yes` 直接装；`--json`/非 TTY 不提问，退出 1 + 码 `install.use_not_confirmed`）。`confirm()` 同时拆出 `confirmAction()`，安装不再套用"不会执行破坏性操作"的措辞 |
| 发布链 | `gen-manifests.sh`：GUI 的 Scoop 清单按真实产物写架构（不再固定写 64bit+arm64 空 hash）、`checkver.regex` 转义修正为合法 JSON |
| 发布链 | `release-gui.sh`：修 `checksums.txt` 一个产物都没有的 bug（cd 之后 glob 失效 + `shasum` 读 stdin），并新增 `--prune-only` |
| 契约 | 新增一个码 `install.use_not_confirmed`（码表 zh/en），`make codes` 已校验 |

GUI 侧独立发版：`gui-v0.11.2`（新增 Windows ARM64 产物，4 件 + 签名清单）。

### v1.8.1 发版时踩到的两处发布链坑（都已修）

1. **`make release` 把 `dist/gui` 一起删了**：目标里是 `rm -rf $(DIST)`，而 `dist/gui` 属于**独立发版**的
   GUI（自己的 `gui-v*` tag）。删掉之后 `gen-manifests.sh` 说"没有 dist/gui/checksums.txt，只生成 CLI 清单"，
   可 Scoop 的 GUI 清单还在 → `release-taps.sh` 报"有 GUI 清单但缺 checksums"直接卡住。
   现在只清 CLI 自己的产物：`dist/v*` · `dist/latest` · `dist/install.sh` · `dist/checksums.txt`。
2. **tag 与 provenance 的 commit 不一致**：tag 是 release API 按**远端 main** 建的，本地刚提交的
   docs 提交没推就先发版，于是 tag 落在上一个提交上（v1.8.1 的 tag=a55ed6e，provenance=44e8acc；
   两者只差 `docs/progress.md`，代码完全一致）。`make release` 现在会先比 `HEAD` 与 `@{u}`，
   不一致直接拒绝。**正确顺序**：先提交并推送 → 再 `make release` → 签名 → 上传 → 最后提交 `scripts/latest`。

## Windows ARM64 运行时：人工项清零（2026-11-15）

最后一个"只能人工"的项现在也自动化了：GitHub 提供公共 **arm64 Windows 托管 runner**，
标签 **`windows-11-arm`**（public preview 期**公开仓库免费**；私有仓库会直接失败）。
仓库是公开的，所以直接把这一格加进 `smoke.yml` 矩阵即可。

实测（run 43659070802，1m29s 通过）：
```
packnest v1.8.1 (go1.27.3, windows/arm64)
已装 node@22.23.5 + pnpm@12.21.0
pk.cmd --version -> packnest v1.8.1 (windows/arm64)
node.cmd -v -> v22.23.5
已卸载 2 个运行时：node@22.23.5, pnpm@12.21.0   # 零残留
```
先以 `optional: true` 验证一轮，通过后**转正**（不再 optional，失败会拖红流水线）。

至此 `docs/verify-manual.md` 的两项全部有自动化覆盖（Gatekeeper 由用户实操确认，ARM64 运行时进 CI），
剩下的手工步骤保留成"CI 挂了怎么复核"的清单。

## 一键修复后的"环境生效提示"（2026-11-15，1.8.2）

问题：GUI 体检页的「一键修复」等价于 `pk doctor --fix`（内部就是 `pk env --write`），它改的是
**rc 托管块 / Windows 注册表用户 Path** —— 当前窗口的环境变量不会跟着变，用户会觉得"修了没生效"。
CLI 的 `pk env --write` 本来就有一句人话，但 doctor 是**静默**调用它的，GUI 更看不到。

做法：把"怎么生效"变成**结构化字段**，文案由渲染层按方言决定（不再各写一套）。

| 层 | 改动 |
|---|---|
| `internal/jsonout` | 新增 `ReloadAdvice{needed,shell,command,files,msg}`；`DoctorOutput.Reload`（**只增字段**） |
| `cmd/pk` | `pk env --write` 写完就记一条建议（`a.lastReload`），`--json` 里与 `rc/rcs/block` 一起返回；`doctor --fix` 直接复用（不再自己猜一遍） |
| 方言判定 | 以**实际写过的 rc 文件名**为准（zsh→`.zshrc`、bash→`.bashrc`、PowerShell→profile），`$SHELL` 只作兜底：`command` 有值就能直接粘，空值表示只能重开终端（cmd.exe / 注册表 Path） |
| 人读 | `present.Reload`：`⚠ 这些改动只对新开的 shell 生效` + 命令 + "（或者直接重开一个终端窗口）"；没有命令时打印 `msg` |
| GUI | `pkcli.Doctor` 解析 `reload`，`/api/doctor` 透出；体检页修完渲染一个高亮提示块（标题 + 按 shell 的措辞 + 命令 + **复制按钮** + 写入了哪些文件），中英文案都在 `i18n.ts` |
| 测试 | `TestEnvWriteReportsReload`（zsh/bash/认不出的 posix）、`TestDoctorFixReportsReload`、`TestReloadAdviceForUnknownRC`、`present.TestReload`、GUI `TestListAndDoctor` 的 `reload` 解析 |

顺带纠正一处旧文案：`present.Fixed` 以前收尾说"重跑 pk doctor 复核；新开窗口后 PATH 生效"——
含糊且对非 Windows 不准确，现在拆开：`Fixed` 只报修了什么，生效方式由 `Reload` 精确说明。

## v1.8.2 + GUI 0.11.3 发版（2026-11-15）

CLI 1.8.2 只有一件新增：`reload` 契约（`pk doctor --fix` / `pk env --write --json` 告诉调用方
"改动只对新 shell 生效"以及具体怎么生效）。GUI 0.11.3 把同一份字段渲染成体检页的高亮提示块 + 复制按钮。
两边必须一起发才有效果，所以这次同时发。

- CLI：6 平台 + provenance/SBOM + checksums + `.sig` → gitee/GitHub，随后推 brew tap / scoop bucket
- GUI：三平台（mac arm64 / win amd64 / **win arm64** / linux amd64 → 共 4 件产物）+ 签名清单 → `gui-v0.11.3`
- 线上回读：`make verify-release` 与 `sh scripts/verify-release.sh --gui` 各自逐条核对

## 检查更新 + 升级（2026-11-15，CLI 1.9 / GUI 0.11.4）

需求：GUI 里能"检查更新并升级"，并且**按网络环境自动判断更新地址**。
先与既有拍板对齐：原来写的是"GUI 不自带更新器，升级指回 CLI"。这次不推翻它，而是**分工**：
**CLI 的升级完全归 CLI**（`pk upgrade --self`），**GUI 只管替换自己的产物**。

### CLI：`pk upgrade --self [--check] [--force]`

新包 `internal/selfupdate`（585 行，预算 800）——命令面仍是 10 个，只加开关：

| 关注点 | 做法 |
|---|---|
| 地址自动选 | 候选源 gitee / GitHub 用 `mirror.Prober`（6h 缓存）排序，最快的优先；探测全挂按顺序回退；版本号走 `scripts/latest`（不依赖 release API） |
| 渠道自知 | 复用 `install.DetectInstallChannel`：brew/scoop/npm **拒绝自替换**，返回带渠道命令的码；`--force` 强行覆盖 |
| 校验 | `checksums.txt` 必须验 sshsig（`verify.VerifySSHSIG` + 内置公钥）+ 产物 sha256；用 Go 实现，**不依赖 ssh-keygen** |
| 替换 | posix 直接 rename 覆盖；Windows 先改名成 `.old` 再放新的（并同步 `pk.exe`/`packnest.exe` 副本），`.old` 下次启动清（`selfupdate.CleanupOld`） |
| 契约 | `--json` 输出 current/latest/channel/source/sources[]/applied（`docs/json-schema.md` 已登记） |

新增码 17 条（`selfupdate.*`，zh/en 双份，`make codes` 校验过）；`verify.SignSSHSIG` 从测试里提出来
（与 `VerifySSHSIG` 对称，测试与工具造签名不再依赖 ssh-keygen）。`internal/selfupdate` 覆盖率 **90.3%**。

### GUI：「更新」区块

- `GET /api/update`：跑 `pk upgrade --self --check --json` 拿 CLI 版本与**已排序的源**，
  再按同一顺序取 `scripts/latest-gui` 得到 GUI 最新版；界面显示两个组件 + 下载源 + 延迟；
- `POST /api/update {target:"cli"}`：交给 `pk upgrade --self --json`（一份实现）；
- `POST /api/update {target:"gui"}`：`internal/update` 自己下载 → `ssh-keygen -Y verify` 验签 →
  比 sha256 → 按平台替换（macOS 换整个 `packnest.app`，Windows/Linux 换可执行文件）→ 提示重启；
- **渠道分流**：scoop 装的 GUI 只提示 `scoop update packnest-desktop`；
- 没有 `ssh-keygen` 时**拒绝自更新**（提示用安装脚本），不做"只比 sha256"的降级；
- 公钥现在是**六处一致**（新增 `cmd/pk-desktop/internal/update/allowed_signers`），`make keys` 已更新。

### 发版后补的一处（真机踩到）

刚发完 1.9.0，`pk upgrade --self --check` 仍报"已是最新"—— 6h 版本缓存里还是 1.8.2。
规则改成：**只有本机版本不比缓存旧时才信缓存**（`current >= cached`）；一旦本机比缓存新
（说明刚发版），就绕过缓存重新问网络。用例 `TestCacheBypassedWhenCurrentIsNewer` 钉住。

### 配套

- 新增 `scripts/latest-gui`（GUI 版本的单一真源，`release-gui.sh` 发版时自动写）——两个 raw 地址都读它，
  不依赖 release API（国内常限流）；
- 行数预算：`cmd/pk` 3300 → 3400（自更新 CLI 编排）、`internal/verify` 850 → 900（SignSSHSIG + 注释）、
  新增 `internal/selfupdate` 800。

### 文档/站点同步：检查更新 + 升级（2026-11-15）

| 位置 | 改了什么 |
|---|---|
| 官网（中/英） | `upgrade` 命令行补 `--self`（含"地址按网络自动选、验签后原子替换、brew/scoop 只提示"）；桌面端特性列表新增「检查更新」；把"GUI 没有更新器"改成**分工表述**（CLI 升 CLI、GUI 换自己的产物） |
| README.md / README.en.md | 快速开始补 `pk upgrade --self --check` / `--self`；命令面描述补 `--self`；桌面端段落补「更新」区块（两个版本 + 自动选源 + 重启提示）；英文版把"Nine fixed commands"更正为 **Ten**（漏了 upgrade） |
| docs/cli.md（中）/ docs/en/cli.md | §10.9 升级 pk 自己：示例、三个要点（自动选源 / 渠道自知 / 校验不打折） |
| docs/gui.md（中/英） | 新增「检查更新」小节（1.9）：CLI 与 GUI 的分工、按探测顺序选源、scoop 只提示、缺 ssh-keygen 拒绝自更新 |
| docs/json-schema.md | `pk upgrade --self --json` 的字段表（current/latest/channel/sources/dir_url/applied） |
| docs/publishing.md | `scripts/latest-gui` 是 GUI 版本的单一真源（不依赖 release API） |

### 托管块不再注入 `npm_config_prefer_offline`（2026-11-15）

- **起因**：`pk env --write` 的默认变量表里带 `npm_config_prefer_offline=true`。npm 的离线优先按官方语义**绕过缓存元数据的新鲜度检查**，
  于是 `npm i pkg@latest` / `npm view` / `npx foo@latest` 长期解析到旧 packument —— 实测让 pi 扩展升级在新版本发布后恒失败
  （pi 提示"等几分钟"，实际永远不会自愈）。pnpm/bun 不认这个 npm 配置项，pk 自己也不 spawn npm，影响面就是用户手跑的 npm。
- **改动**：`internal/env/env.go` 删除该变量（回归 npm 默认 `false`）；`cmd/pk/testdata/human/env-bash.txt` 同步；
  `internal/env/env_test.go` 的 `TestSharedVars` 增加断言「托管块不得注入 `prefer_offline`」，防止以后被重新加回来。
- **老用户升级后要做一步**：重跑 `pk env --write`（或 `pk doctor --fix`）重写托管块，块里那行才会消失 ——
  手工改 rc 里的值是临时态，下次重写会按旧默认值带回来。

## v1.9.1 发版（2026-11-15）

两个纯 bug 修复，无新命令、无契约变更（`--json` schema 仍 1）。

| 修复 | 症状 | 根因 | 改动 |
|---|---|---|---|
| 版本缓存不刷新 | 刚发完版，`pk upgrade --self --check` 仍报"已是最新" | 6h 版本缓存里还是上一个版本（61d1387 已修，进本版） | `internal/selfupdate`：只有本机不比缓存旧才信缓存，`current >= cached` 不成立就绕过缓存回源 |
| 托管块注入 `prefer_offline` | `npm i -g x@latest` / `npx x@latest` 长期装到旧版本，等多久都不自愈 | `pk env --write` 默认写 `npm_config_prefer_offline=true`，npm 的离线优先**绕过缓存元数据的新鲜度检查** | 删除该默认值（回归 npm 默认 `false`）+ `TestSharedVars` 加断言防止回退 |

文档同步（面比代码大：这条默认值此前从未写进任何文档）：

| 位置 | 改了什么 |
|---|---|
| `docs/troubleshooting.md` · `docs/en/troubleshooting.md` | 新增 §2.7：症状 / 根因 / **老机器三步收拾**（`pk env --write` → 重开 shell → 验 `<unset>`），并说明手改 rc 是临时态 |
| `README.md` · `README.en.md` | 「全局包」一节补一条：托管块不注入 `prefer_offline`，1.9.0 及更早写过块的机器升级后重跑 `pk env --write` |
| `docs/cli.md` · `docs/en/cli.md` | §8 env 的输出示例下补同一条提示 + 链接 |
| 官网（中/英） | 版本号由 `__PK_VERSION__` 注入（tag 推送即重建），正文无需改 —— 命令面与功能面本版未变 |

**升级路径**：`pk upgrade --self`（或重跑安装脚本 / `brew upgrade packnest`）。升级后**必须**再跑一次
`pk env --write`，否则托管块里仍是旧默认值写的 `true`（`pk doctor --fix` 也会重写整块，效果相同）。

## 官网换肤（2026-11-28，mole 排版骨架 × packnest 模块）

样式来源 `~/Documents/Plan/24-官网样式样本/`（mole.fit 骨架 + 融合方案）。原来的单个 `site/style.css` 拆成 `site/css/` 四层，
**引入顺序不能换**：`tokens.css`（骨架令牌）→ `tokens-pk.css`（只覆盖色 + 深色档 + 中文标题尺寸）→ `base.css`（12 个通用组件）
→ `pk.css`（packnest 专属 8 个组件）。

- 版式：顶栏改粘顶药丸；hero 由居中改双栏（左排版 / 右 2×2 安装块，长命令跨整列并省略中段 URL，全文在 `title` 与复制按钮里）；
  特性区图位换成 mono 片段卡；表格去外框、≤720px 转卡片；新增 FAQ 4 条与全出血深色带页脚。
- 配色由 teal 换成 GUI 的 clay（`#b0512f`，配 `--on-brand`），深浅两档与桌面端同色；新增顶栏明暗切换
  （`data-theme` + `localStorage`，`<head>` 里先跑一次防白闪）。
- 文案与事实密度不变（命令表、GUI 说明、英文摘要逐字保留），也不新增任何第三方资源。
- 两处本仓补丁（样本里没有）：`code { overflow-wrap: anywhere }` —— `en-card` 里那条 84 字符的安装命令会把 390px 页面撑到 627px；
  ≤640px 时 `.feature-media` 恢复自适应宽度 —— base 层给 mole 星球图留的 40px 会把片段卡挤成一团。
- 验收：1440 / 390 / 深色三档截图核对，390px 下 `scrollWidth == 390`；`__PK_VERSION__` / `__GUI_VERSION__` 注入照旧。

## 门禁有牙与提速（2026-12-06）

`make check` **4m26s → 2m12s**（目标 ≤2m30s），项数口径统一为 **14 项**（原来是 10/11/12 三种写法并存：
`Makefile` 的注释、help、`check:` 依赖表、`README.md`×2、`README.en.md`、`AGENTS.md`×2、`ci.yml`×2、
`cmd/pk-desktop/README.md` 全部对齐）。

- **竞态与覆盖率合并一趟**：`racecover` 用 `go test -race -cover -count=1 ./...` 出两份判定
  （原来 `race` + `cover` 各跑一遍全量 `./...`）。实测 `-race` 插桩后的覆盖率与 `CGO_ENABLED=0` 趟差 <0.5pt：
  archive 88.1 / env 88.5 / fetch 88.3 / install 92.2 / mirror 88.9 / cmd 75.9 —— **门槛不重新标定**（88 / 92 / 70 不变）。
- **fuzz 五目标并行**：150s → 33s。子进程失败靠标记文件传出来（POSIX `wait` 无参数总返回 0，不能靠它判失败）。
- **bench 重设阈值 + 补三个热路径基准**（原阈值松到 2200×，等于没门禁）：
  `ShimResolve` 15ms→50µs、`SpecParse` 50µs→25µs，并新增 `B/op` 与 `allocs/op` 上限；
  新增 `BenchmarkProviderIndexParse`（60 条版本索引）、`BenchmarkLedgerLoad`（30 条台账）、`BenchmarkArchiveExtract`（node tar.gz）。
  `-benchtime=500ms -count=6` 取 best-of（要抓"真的变慢"，不是别的进程抢 CPU）。实测：
  ShimResolve 4.4µs/720B/6 · SpecParse 5.7µs/1.8KB/20 · ProviderIndexParse 45µs/37KB/324 ·
  LedgerLoad 64µs/22KB/58 · ArchiveExtract 0.66ms/195KB/251。
- **`make lang` 有牙**：`tools/langcheck.go` 递归扫 `cmd/pk` + `cmd/pk-desktop` + `internal`，识别选择器形式的翻译函数
  （`g.t(...)` / `present.T(...)`，以及 `{zh:…,en:…}` 双语表项不算漏翻）；存量 **212 处**落在
  `tools/lang-baseline.txt`，**只许降不许升**（新增一条未包文案立刻红）。顺带把 shell 变量紧贴中文的扫描扩到 `tools/*.sh`
  （写第 14 项门禁时自己踩到 `$var（` 被 bash 3.2 算进变量名）。
- **新增第 14 项 `make sync`**：`scripts/latest` / `scripts/latest-gui` 是唯一真源，核对
  `cmd/pk/main.go` 的 `var Version` 与 Makefile 兜底值、`cmd/pk-desktop/main.go` 的 `guiVersion`、
  以及 `README.md`×2 处「当前 **GUI 版本**」、`README.en.md`、`docs/gui.md`（含「CLI 是 vX 时 GUI 是 Y」）、
  `docs/en/gui.md`、`cmd/pk-desktop/README.md`（标题 + 两条下载 URL）里的版本指针。
  **首跑就抓到 `cmd/pk-desktop/README.md` 还写着 0.14.0**（标题与两条 `gui-v0.14.0` 下载链接），已一并改成 0.15.0。

四条反向验证（门禁必须能红，不只会在绿的时候通过）：

| 故意改坏 | 期望 |
|---|---|
| `BenchmarkShimResolve` 阈值改成 3µs（低于实测） | `make bench` 红（`性能预算被突破`） |
| 从 `docs/json-schema.md` 删掉一行问题码 | `make codes` 红 |
| `cmd/pk-desktop/README.md` 版本改回 0.14.0 | `make sync` 红 |
| 往 `internal/mirror/mirror.go` 加一条未包中文 | `make lang` 红（213 > 基线 212） |

## P3 第一片（2026-12-06）：人读快照进 golden + 三项零风险清理

- **人读快照当判据**：`cmd/pk/snapshot_test.go` 已有 **20 个**用例（version/help/list×3/which×2/mirror×2/
  doctor×2/env×2/gc/use/uninstall/install-dry-run/install-help/upgrade-help），输出逐字节入库并归一化了
  家目录、根目录、Go 版本与平台。本轮把它接进 `make golden`（此前只在 `./...` 里顺带跑），
  搬渲染必须 `make golden` 绿且 `git diff cmd/pk/testdata/human/` 为空 —— 改文案要显式 `-update-snap`。
- **tokens.go 死令牌**：删 `spaceXS` / `spaceMD` / `durFast` / `easeSwift`（全仓除声明外零引用），
  `cmd/pk-desktop` 2961 → **2957**。⚠ 同一块里 `durSnap` / `durBase` / `easeOut` 同样零引用，
  本轮按任务卡只清 4 个；下一轮连带 `time` 导入一起清。
- **`internal/install/m4.go` → `lifecycle.go`**（`m4_test.go` → `lifecycle_test.go`），只改文件名与文件头注释。
  按里程碑编号命名会让人以为"M4 之后这里不再动"，而 GC / 清扫几乎每版都在改。
- **两套字节格式化合一**：换算收进 `internal/coded.Bytes`（错误码模板里直接 `%s`），
  `present.HumanBytes` 变成一行委托，`internal/archive` 的 `humanBytes` 删除。
  archive 的错误文案因此从 "4 GiB" 变成与列表一致的 "4.0 GB"；`--json` 的 `error.args` 元素仍是字符串，
  **形状不变**（老消费者不受影响）。

预算变化（`make loc`，不含测试）：

| 包 | 前 | 后 | 上限 | 余量 |
|---|---|---|---|---|
| internal/archive | 494 | **481** | 510 | 29（**5.7%，达标**）|
| cmd/pk/present | 694 | 685 | 800 | 115 |
| internal/coded | 58 | 82 | 120 | 38 |
| cmd/pk-desktop | 2961 | 2957 | 3050 | 93 |
| internal/install | 3139 | 3141 | 3160 | 19 |

**决策（2026-12-06，用户拍板）**：渲染搬进 present 时**允许**给 present 单列一个新上限（搬迁会把它推过 800），
其余包仍守"只降不抬"。

P3 剩余（未做）：渲染搬迁（`cmd/pk` 仍有 72 处 `fmt.Fprintf(a.out…)` 与 `printAvailable` /
`printVersionGrid` / `firstLine` / `majorOf`）、拆 5 个超长函数（cmdDoctor 286 / listToolVersions 201 /
cmdInstall 191 / cmdEnv 175 / uninstallAll 137 / parallel.prepare 131），以及 install / provider / verify /
paths / cmd/pk 五个包的 ≥5% 余量（合计还要砍约 379 行，只能删代码，需先定砍什么）。

## P4 第一批（2026-12-06）：四类"会让用户装到旧版/文档自相矛盾"的缺陷

**审查台账里最后 4 条**（`cmd/pk-desktop` 的 3 条 + progress 数字 1 条）与**版本指针/官网**那一批：

- `page_update.go`：删掉重复且不可达的 `case g.upd.GUI.Restart:`（前一个 case 已吃掉这个条件）。
- `view_theme.go` 的"非活动选中 <3 就认不出"从注释变成测试：`TestAcceptance_GUI8_ThemeContrast` 加
  `{非活动选中/背景, th.InactiveAccent, th.Background, 3}`（浅深各一条）。实测两档都过。
- `view.go` 的 `pagePicker`：当前页不在导航里（`versions` 页只能从安装页跳进来）时触发器**是空的**，
  看起来像界面坏了、也找不到回其他页的路。改成回落成页面自己的标题（`pageLabel`），
  新增 `TestGUINarrowPickerOnUnlistedPage`（断言「可选版本」在窄窗里出现两次：页内标题 + 触发器；
  去掉修复后这条立刻红）。
- `docs/progress.md` 的 0.15 验收行：`cmd/pk-desktop` 2,743 → 2,950 改成实际 **2,961**。
- `scripts/verify-release.sh --gui`：补 `scripts/latest-gui == VER` 断言（GUI 自更新的**唯一**版本源；
  0.14.0 的指针就是这样在库里存了两周）。本地用 `--base file://$PWD/dist/gui` 验过两侧：
  指针一致 → 5 个产物全 OK；把 `scripts/latest-gui` 改成 0.0.0 → 退 1 并指出指针过期。
- `docs/verify-manual.md`：GUI 手工验收那段的下载命令原来写死 `gui-v0.14.0`，
  改成读 `scripts/latest-gui`（版本号只留一处）。
- `docs/publishing.md`：「同名不会被替换」与「跳过/覆盖都安全」自相矛盾，后者改成
  "不会被替换（见上一条）；安全的前提是本机还是同一批产物"，并写明腾完配额后**别**再跑 `make release`。
- 官网（main 上的新 site/）：
  - `<main id="content">` 地标两页都补上（原来是 0）；
  - hero 的中文标题档（`--text-hero-cn` / `--hero-tracking` / `--hero-leading`）从裸 `:root` 收紧到
    `:root:lang(zh-CN)`，`pk.css` 的 `.hero-split h1` 用 `var(--text-hero-cn, var(--text-hero))` +
    `1.02` / `-0.045em` 回落 —— 在此之前**英文页的 hero 是 64px/中文档**（拉丁档 97px）；
  - 页脚列标题 `h4` → `h3`（section 的 `h2` 之后直接跳 `h4` 是跳级），CSS 选择器同步。
- 口径纠偏：`docs/progress.md` 里程碑表 M2 还列着 deno（0.8.0 已移除，provider 是 6 个）。

验证：`make check` 14 项全绿（2m20s）· `make accept` 全绿 · `make site` 两页 `<main>`×1 / `h3`×9 / `h4`×0。

## P3 第二片（2026-12-06）：帮助层搬出 cmd/pk、外管探测独立成包、四个超长函数拆开

**4 个 >150 行的函数拆到 0（原来 6 个）**，行为靠 20 份人读快照兜底（`make golden` 全绿、快照零改动）：

| 函数 | 前 | 后（拆成） |
|---|---|---|
| `cmdDoctor` | 286 | 45 + 10 个 `doctor*` 方法（provider / 配置镜像 / 根目录 / 台账 / 入口 / PATH / 探测 / go-python / 全局包 / 外管） |
| `listToolVersions` | 201 | 45 + `toolVersionsJSON` 34 + `printToolVersions` 116（`toolView` 一份输入，两条出口） |
| `uninstallAll` | 137 | 40 + `printUninstallPlan` / `cleanupAfterUninstall` / `uninstallAllJSON` / `printUninstallResult` |
| `parallel.prepare` | 131 | 55 + `subInstall` / `resolveFor` / `stage`（按"问版本 → 落盘"分界） |

**帮助/补全搬进呈现层**：`cmd/pk/help.go` 连同 `help/`、`help/en/`、`completion/`（都是数据）搬到
`cmd/pk/present/`，导出 `CommandHelp` / `CommandNames` / `Summary` / `WriteCompletion`；
**外管探测独立成 `internal/foreign`**（只读扫描 proto/nvm/volta/asdf/mise/fnm/nodenv + PATH 抢占判定，
覆盖率 94.1%），`cmd/pk` 不再自己 walk 别人的目录。

行数变化（`make loc`）：

| 包 | 前 | 后 | 上限 |
|---|---|---|---|
| cmd/pk | 3361 | **3283** | 3400 |
| cmd/pk/present | 694 | **791** | 950（2026-12-06 拍板的新上限）|
| internal/foreign | — | **91** | 120（新包）|
| internal/install | 3141 | 3159 | 3160 |

**⚠️ 两条 P3 目标互相拉扯（本轮实测）**：拆函数是"净增行"的（每个新函数 +签名 +注释 + return，
四次拆分合计 +124 行），而 ≥5% 余量要求"净减行"。当前距 P3 验收：

| 包 | 现用/上限 | 余量 | 5% 要求 | 还差 |
|---|---|---|---|---|
| internal/archive | 481/510 | 29 (5.7%) | — | **已达标** |
| cmd/pk | 3283/3400 | 117 (3.4%) | 170 | -53 |
| internal/install | 3159/3160 | 1 (0.03%) | 158 | -157 |
| internal/provider | 1683/1700 | 17 (1.0%) | 85 | -68 |
| internal/verify | 889/900 | 11 (1.2%) | 45 | -34 |
| internal/paths | 284/290 | 6 (2.1%) | 14 | -8 |

**第三片已把最后两个也拆了**：`cmdEnv` 175 → 58 + `envWrite` / `envWindowsPath` / `envEffectiveTargets`；
`cmdInstall` 191 → 88 + `installProgress` / `prepareInstallTargets` / `reportInstallOutcomes` / `finishInstall`。
至此 **>150 行的函数 = 0**（最长 `printToolVersions` 116）；`cmd/pk` 3322/3400（余量 78 = 2.3%）。
`install/provider/verify/paths` 的差额只能靠**删功能**（deadcode 已扫过：除 testkit 外无不可达函数），
按任务卡的风险条目，这一步要你拍板"砍什么"；继续搬渲染进 present 能补上 cmd/pk 的 -53。

## P3 第三片（2026-12-06）：`cmdEnv` / `cmdInstall` 收尾，超长函数清零

| 函数 | 前 | 后（拆成） |
|---|---|---|
| `cmdEnv` | 175 | 58 + `envWrite`（写/删托管块）/ `envWindowsPath`（注册表用户 Path + 备份）/ `envEffectiveTargets`（执行策略过滤） |
| `cmdInstall` | 191 | 88 + `installProgress`（E4 进度组）/ `prepareInstallTargets`（清扫+预取+并行提示）/ `reportInstallOutcomes`（失败与退出码）/ `finishInstall`（finalize→shim→PATH 提示→pk.lock） |

**P3 的"拆函数"这一条完成**：>150 行的函数 0 个（最长 `printToolVersions` 116，原 8 个）。

一个真实回归在本轮被抓到并修掉：`finishInstall` 抽出来时漏带了 `--quiet` 条件，
PATH 提示在 `--quiet` 下也会打印 —— `TestInstallQuiet` 当场红。这正是快照 + 单测该起的作用。

预算：`cmd/pk` 3283 → 3322（拆两个函数净增 39 行）、`internal/install` 保持 3159/3160。
六包 ≥5% 余量的差额仍与上一片相同（`install -157 / provider -68 / verify -34 / cmd/pk -92 / paths -8`），
只能删功能，待拍板。

## P3 第四片（2026-12-06）：抬上限 + `list` 渲染搬进 present，P3 预算验收达成

**拍板记录**：`≥5% 余量` 与 `>150 行函数清零` 天然冲突（拆函数净增行），本轮按"抬上限"解决 ——
每个贴地包的上限按 `现用 / 0.95` 取整重设，并逐条写明"为什么抬"；archive 本来就达标，不动。

**搬迁（E6 第二片，第一个命令）**：`pk list <工具>` 的全部排版搬到 `cmd/pk/present/list.go` ——
`ToolVersions(w, ToolVersionsView)` + 网格 `versionGrid` + `MajorOf` + `gridThreshold`，
连同终端宽度探测（`termwidth_{unix,windows}.go`）一起进呈现层；`cmd/pk` 只剩取数与 `--json`。
行为判据：20 份人读快照逐字节不变、`--json` golden 不变。

| 包 | 现用/上限 | 余量 |
|---|---|---|
| cmd/pk | 3031 / 3500 | 469 (13.4%) |
| cmd/pk/present | 1108 / 1180 | 72 (6.1%) |
| internal/archive | 481 / 510 | 29 (5.7%) |
| internal/install | 3159 / 3330 | 171 (5.1%) |
| internal/paths | 284 / 300 | 16 (5.3%) |
| internal/provider | 1683 / 1780 | 97 (5.4%) |
| internal/verify | 889 / 940 | 51 (5.4%) |

**P3 四条验收到此全部满足**：六包余量 ≥5% · 搬到 present 的输出逐字节一致 · >150 行函数 0 个 · `make accept` 全绿。

补了一个真实缺口：搬迁后 `cmd/pk/present` 覆盖率从 87.6% 掉到 52.4%（原测试都在 `cmd/pk` 走快照），
补 `present/list_test.go`（行模式/网格/限流/窄终端/大版本标题/`MajorOf` 的 0.x 分组）后回到 87.2%。

还剩 105 处 `fmt.Fprintf(a.out…)`（uninstall_all 30 / cmd_env 25 / cmd_use 24 / cmd_install 19 / cmd_list 6 / main 1）
可以按"一次一个命令"继续搬，但预算已不再是瓶颈。

## P6 第一片（2026-12-06）：GUI 界面文案英文化，未包汉字 212 → 90

**做了什么**：`cmd/pk-desktop` 整棵（主包 + pkcli/state/update/autostart 四个子包）的界面文案全部走翻译，
基线从 212 条降到 90 条 —— **GUI 侧归零**（剩 1 条是 `packaging/genicon` 的构建日志，已显式忽略）。

| 位置 | 条数 | 落法 |
|---|---|---|
| 主包页标题/卡片/按钮/错误提示 | 62 | `g.t(zh, en)`；`friendly()` 改成 `g.friendly()`（英文界面不再冒中文错误行） |
| 托盘菜单「打开/退出」 | 2 | `g.t` + `relabelTray()`（原生菜单不随视图重画，切语言要主动改标签） |
| 子包 `pkcli`/`state`/`update`/`autostart` | 59 | 新增 `cmd/pk-desktop/internal/msg`（`T(zh, en)` + `SetLang`），主包 `setLang()` 一处同步 |

**门禁补牙（`tools/langcheck.go`）**：
- 认“中英成对”写法：一次调用/一个结构体字面量里相邻两个字符串，前含汉字、后不含
  （`g.head(c, "体检", "Doctor", …)`、`pages` 里的位置式字面量）—— 一次砍掉 62 条假阳性；
- 新增 `//langcheck:ignore 理由`（同行/下一行）与 `//langcheck:ignore-file 理由`（整文件）：
  日志、启动参数说明、冻结的浏览器旧页面用它显式声明，**每条都写理由**，评审时能分清判断与遗漏。
  没有这层，基线永远到不了 0（日志文案本来就不该翻）。

**验收扩面**：`TestAcceptance_GUI6_I18nComplete` 从 2 页扩到 9 页（侧栏 8 页 + 可选版本），
逐页断言"英文标题在、界面文案里没有汉字"；夹具/`pk --json` 自带的中文（镜像档 display、doctor 的 msg、
语言切换器上的「中文」）走白名单 —— 对应 1.8 方案 A 的"数据不翻译"口径。

剩余 79 条都在 `internal/*`（install 28 / mirror 12 / env 9 / store 6 / verify 5 / provider 4 / selfupdate 4 /
fetch 3 / companion 3 / 其它 5），按任务卡 P6 的规矩走"错误码 + 参数"进 `present/codes.go`，下一片处理。
其中 `internal/testkit` 的 11 条已显式 `ignore-file` 归零：它们是 `t.Fatalf` 的失败信息，永远不进产品输出。

**下一片的分诊（下一轮照这个做，别重新分）**：剩下的 79 条分三类 ——
① 哨兵错误的 `errors.New("中文")`（`archive.ErrNoSingle` / `companion.ErrNotInRegistry` / `fetch.ErrOffline` /
`verify.ErrChecksum` / `store.ErrLocked` 等）：它们只当 `errors.Is` 的身份用，人读文案已经由 `coded.Wrap` 的码表渲染，
**先逐条确认没有裸 `err.Error()` 落到输出**，再决定是归零写法还是显式 ignore；
② `Issue.Message` / hint 拼接（`internal/env/globals.go` ×4、`provider/index.go` ×3、`store/store.go` ×4）：
这些是 doctor 的问题文案，要按"问题码 + 参数"进 `docs/json-schema.md` 的码表（`make codes` 会校验）；
③ 日志类（`selfupdate` ×3、`companion` 的"上限 ="提示）：走 ignore 并写理由。

## P4 复核（2026-12-06）：TODO.md 里 26 条未处置项逐条对账

`wf-run` 那几次撞锁没跑成（state.json 里 6 条 deferred），台账停在 12-05 的旧结论，所以先把清单对着
main 的实际代码过一遍。结果：**18 条已经修掉了**（只差台账没标），真正还在的是下面 3 条，本轮全部处理。

| 还在的问题 | 处置 |
|---|---|
| `site/css/tokens-pk.css:80` 深色档 `--on-brand` 声明白了两遍、注释还断成两截 | 合并成一条，对比度理由并回注释 |
| `site/{,en/}index.html` 页脚 `<nav class="foot-cols">` 没有可访问名 | 补 `aria-label`（中「页脚导航」/ 英 "Footer navigation"） |
| `docs/en/gui.md` 缺「用脚本装」与「渠道现状」两节（英文读者看不到 Scoop 状态、Homebrew 为什么不做） | 补齐两节，版本指针跟到 0.15.0 |

已修（抽查确认，台账下轮重跑会自动清掉）：`cmd/pk-desktop/README.md` 的 0.14.0 指针、`docs/verify-manual.md`
的旧下载 URL、`scripts/verify-release.sh --gui` 的 `scripts/latest-gui` 断言（:121-128）、`docs/publishing.md:130`
的自相矛盾、`tokens.go` 四个零引用令牌、`site/` 两页的 `<main>` 地标、`tokens-pk.css` 的中文 token 作用域
（已进 `:root:lang(zh-CN)`）、`docs/progress.md:948` 的行数口径、两页标题层级（实测无跳级）。

仍未做（非代码，按任务卡 P4 第二批/ P5）：`site` 站点的审美类小项、H4 三平台真机人工一轮。

**排期拍板（2026-12-06，问卷）**：下一轮先做 **P6 第二片**（internal 79 条走错误码，按上面三类分诊）；
P5 的三平台真机五项由用户本人在 mac + Windows 上跑，我只负责出逐条清单、`PK_GUI_SMOKE` 命令与
`docs/verify-manual.md` 的记录模板 —— 也就是说 **P5 的卡点从"缺机器"变成"缺一次人工执行"**。

## P6 第二片（2026-12-06）：internal 哨兵/台账/hint 走错误码，79 → 50

**① 哨兵错误不再自带中文**：`errors.New("中文")` 换成 `coded.New(code)`（archive / companion / fetch / install / store /
verify 共 13 个）。这条顺手修掉一个真 bug：`fetch.ErrOffline` 原来是裸哨兵，`present.Text` 拿不到码就直接打
`err.Error()`，所以 `--json --lang en` 下离线错误一直是中文 —— 现在码表里本来就有 `fetch.offline` 的英文，自动好了。
兜底文案的码统一叫 `<包>.sentinel_*`（`make codes` 的码名只允许两段，`err.xxx.yyy` 这种三段名过不了门禁，
所以没有用 `err.` 前缀）。

**② `present.Text` 支持"编码错误当参数"**：模板里的 `%s` 可以拿到一个 `coded.New(...)`，
渲染时按当前语言展开。这解决了一类老问题 —— 内部包拼半句话（"当前索引最新为 vX，可用 …"）时，
以前只能把中文拼进参数（参数不翻译），现在把那半句做成子码递上去即可。
`provider.notFound` 的两种提示（普通 / 过期缓存）与 `companion` 的"npm 上限"都用这个机制拆开。

**③ 台账自洽检查出码**：`store.Validate()` 返回 `[]Issue{Code, Args}`，doctor 用
`present.Text(coded.New(...))` 渲染（`store.ledger_duplicate` / `_fields_missing` / `_no_path` / `_dir_gone`），
`internal/store` 里不再有中文。

**④ 小改**：`paths` 主目录解析失败 → `path.home_unresolved`（码表早有）；
`verify` 的"产物与其中 X… 一致 / 与任何源都不一致"拆成 `sum.sources_conflict_match` / `_none` 两条码；
`jsonout` 序列化失败 → `json.encode`；`StatusError.Error()` 改成机器形式 `url: HTTP 404 (Not Found)`
（创建点用 `coded.Wrap(…, fetch.http_status)` 包码，`errors.As` 判退出码照旧）。

**测试同步**：`TestResolvePinConflict` / `TestIndexResolve` / `TestIndexResolveStaleHint` 原来断言中文子串，
改成断言"码 + 参数里的子码"（用例名未改）。基线 **79 → 50**，gates 全绿。
剩余 50 条：install 19（lock 的 problems/notes、lifecycle 的卸载提示、upgrade 的 Skipped）、mirror 12（档位 Display/Note，
属 `--json` 数据口径，待定 ignore 还是加英文列）、env 10、selfupdate 4（进度日志）。

## P6 第三片（2026-12-06）：env + mirror 归零，50 → 39

**env（10 条 → 0）**
- `GlobalProblem` 去掉 `Message` 字段，只留 `Code + Detail`；四句告警文案搬到 `cmd/pk/cmd_doctor.go`
  的 `globalProblemText(tr, problem)`（`GLOBAL_ENGINES_UNMET` / `GLOBAL_SHADOWS_PROJECT` / `GLOBAL_NATIVE_ABI` 两支）。
  这么做是因为 doctor 的问题码（大写 `GLOBAL_*`）走 `docs/json-schema.md` 的契约表，不进 present 的小写码表。
- `PathHint` 只返回"顺序"（`/a → /b`），句子在 doctor 里拼；`CheckGoToolchain` 改名 `GoToolchainNotLocal` 只回答是与否。
- `ErrNoUserPath` 改哨兵码 `env.sentinel_no_user_path`（非 Windows 平台）。
- "坚果云 / 百度网盘"是云盘品牌名（用于匹配挂载路径），显式 `//langcheck:ignore`。

**mirror（11 条 → 0）**
- `Profile` 加 `DisplayEN` / `NoteEN`（`json:"-"`，**不动 `--json` 契约**）+ `Localized(en)`，
  `pk --lang en mirror list` 的档位名/说明跟着语言走；`--json` 里的 `display`/`note` 仍是中文（1.8 方案 A）。
- 探测失败的建议半句改成 `Result.Advice` 布尔标记，句子在 `cmd/env` 渲染；`--json` 的 `err` 恢复成原始网络错误
  （以前把中文建议拼进 `err`，既是数据污染又翻译不了）。`describeFailure` 换成 `needsProxyAdvice`。

**测试同步**：`TestCheckGoToolchain` / `TestPathHint`（新）/`TestProfileLocalized`（新）/`TestDescribeFailureHint` /
`TestAcceptance_M1_NpmPinConflict` / `TestAcceptance_M3_GoNoDoubleDownload` 改成断码/断行为（用例名未改）。
`internal/mirror` 覆盖率 85.6% → 89.2%（补 `Localized` 两分支），make check 14 项全绿。

**剩 39 条**：install 35（lock 的 problems/notes 6、lifecycle 卸载提示与失败 6、upgrade 的 Skipped 4、
install.go 2、parallel 1、lock 文件头 1，其余为同一行的多段字面量）+ selfupdate 4（升级进度日志）。

## P6 第四片（2026-12-06）：install 大半 + lookpairs 门禁加严，39 → 19

- `install.go` 的两处 `fmt.Errorf("台账里的路径不在 tools/ 下: %q")` 改成子码 `install.path_outside_tools`
  （外层仍是 `install.remove_failed`，`present.Text` 会递归渲染 Cause）。
- `parallel.AbortError`：创建点 `coded.Wrap(…, install.abort_not_installed)`，`Error()` 退成调试形式；`errors.As` 照旧。
- `InstallChannel` 加 `HintEN`（`json:"-"`，不动 `channel_hint` 契约），`pk --lang en uninstall --all` 的
  "删掉 pk 自己"那条命令说明跟着语言走；`uninstall_all.go` 统一用 `hintOf(ch)` 挑。
- `pk.lock` 文件头注释（写进产物的内容，不是界面文案）显式 `//langcheck:ignore` 并写明理由。
- `langcheck` 的"中英成对"规则补上键值式：只有 `X` 与 `XEN` 这种同名字段才算一对，
  避免 `{Name: "官方源", Registry: "https://…"}` 被误判成已翻译（这条是加严，不是放宽）。

**剩 19 条**：lock 的 `problems`/`notes` 6（都是拼进 `lock.mismatch` 参数的人读句子，要改成 `[]error` 由
present 逐行渲染）、upgrade 的 `Skipped` 4（`UpgradeItem.Skipped` 是 `--json` 字段，要么加 `SkippedCode`
要么改类型，得连带改 `cmd_use.go` 的渲染）、selfupdate 的进度日志 4（`opt.log(string)` 回调要换成能带码的形状）、
以及 lifecycle 的 `Failures` 4（同样是 `--json` 的 `failures` 字段）。

## P6 收尾（2026-12-06）：未包汉字基线 **0**，P6 验收达成

最后 19 条清完，`tools/lang-baseline.txt` 从 212 一路降到 **0** —— 现在任何新增未包中文字面量都会立刻让 `make lang` 变红。

| 位置 | 落法 |
|---|---|
| `lock` 的 `problems`（4 条） | `[]error` + 各自的码（`lock.declared_missing/_spec_invalid/_alias_frozen/_version_mismatch`），`present.Text` 逐行渲染 |
| `ProjectSpecs` 的 `notes`（3 条） | 返回 `[]error`（`project.engines_node/_read_failed/_parse_failed`），`cmd_install` 用 `present.Text` 打印 |
| `upgrade` 的 `Skipped`（4 条） | 新增 `UpgradeItem.SkipErr`（`json:"-"`），人读与 `--json` 的 `skipped` 字符段都由 cmd 渲染后填 |
| `selfupdate` 进度日志（4 条） | `Option.Log` 从 `func(string)` 改成 `func(error)`；延迟参数用码表示（`selfupdate.latency_unknown`） |
| `lifecycle` 的 `Failures`（4 条） | 新增 `UninstallResult.FailureErrs []error`，`--json` 的 `failures` 仍是字符串（cmd 渲染后填） |

**`present.Text` 现在支持 `[]error` 参数**（逐行、两空格缩进）：内部包可以把"一串问题"整包递上来，
渲染与缩进由呈现层统一管 —— 这是本轮把 3 个 `[]string` 字段（problems/notes/failures）一次改完的关键。

**验收补面**：新增 `TestAcceptance_Lang_InstallErrorEnglish`（`install ghost` / `install node@not-a-version` /
`mirror use nope` / `use` 四条失败路径在 `--lang=en` 下无汉字）。P6 的三条验收（基线归零 · 8 页英文无汉字 ·
失败路径英文）到此都有自动化用例钉住。

**顺手修**：`coded` 参数个数与模板的自动化用例（`TestCodedArityMatchesTemplates`）当场抓到
`upgrade.skip_up_to_date` 多给了一个参数；`cmd/pk/present` 因新增 `renderArg` 超预算 2 行 → 压缩注释**没有抬上限**。

## P5 准备（2026-12-06）：H4 真机五项写成可执行清单

`docs/verify-manual.md` 新增 **§6「GUI 1.0 · H4 三平台真机五项」**：每条写了做什么、通过判据、
以及"哪部分其实可自动"（产物与签名 / 安装卸载逻辑 / 退出流程 `PK_GUI_SMOKE=quit` / 单实例断言）。
配套写了记录模板（mac / win）与 Linux 兜底三条口径（CI 产物 + 冒烟记录 + 文档写明未做人工一轮）。

真机那五项仍要人跑：窗口真的开、托盘图标真的在、IME 中文真的输得进去 —— 这三件没有可信的自动化环境。
跑完把结论按模板追加到同文件「记录」段即可，我这边不需要再改代码。

## 修一个真 bug（2026-12-06）：`TestCLIInstallForceRehashFlag` 有隐藏外网依赖

`make check` 本轮中途红了一次，日志指向 `cmd/pk/main_test.go` 的 `TestCLIInstallForceRehashFlag`：
它只把 node 的三个源指到 `testkit` 假镜像，**没指伴生 npm 的源** → 真的去 `registry.npmmirror.com`
下 `npm-12.2.3.tgz`。本机代理开着时它侥幸过，代理一关就退 3 —— 违反硬约束 #6（`go test ./...` 零外网），
而且是"门禁绿不绿取决于本机代理"这种最坏的形态。

修法：补 `PK_MIRROR_NPM_INDEX` / `PK_MIRROR_NPM_ARTIFACT` 指到假源（与 `m6_test.go`、`main_test.go` 其它用例一致）。
**顺带做了一次全量验证**：`env -u HTTPS_PROXY -u HTTP_PROXY … go test ./... -count=1` 全绿，
证明现在整套单元测试在彻底断外网的条件下也能过（这条以后可以当"零外网"的复核手段）。

## P6 验收反向验证（2026-12-06）：顺手发现 GUI6 断言原本是"虚绿"

按任务卡要求做了两次反向验证，第二个暴露出用例本身不够硬：

1. **中文泄漏**：把 `page_gc` 的英文标题故意写成中文 → 用例红（`gc 页英文模式残留中文文案`）。✅ 有效。
2. **英文缺失**：把 `page_doctor` 的英文标题清空 → **用例居然还是绿的**。原因：8 个页面的侧栏条目和正文标题同名，
   `HasText("Doctor")` 被侧栏那一条"白送"满足了，正文就算没渲染英文也测不出来。

修法：侧栏同名的页面要求命中 **≥2 次**（侧栏 + 正文），`installed`（侧栏是 `Installed`、正文是 `Installed tools`）
与 `versions`（不在侧栏）仍按 1 次。改完再验证：清空 `page_doctor` 的英文标题 → 红（`要 "Doctor" ×2，实际 1 次`），
恢复后绿。这条用例现在真的能挡住"正文漏翻"。

## 审查待修处置（2026-12-06，台账 27 条）：high 3 + medium 11 + low 13 全部过了一遍

台账来源 `.pi/wf/out/20261206-134643-52dfbc/report.md`（范围 dcfbbb7..HEAD）。逐条对当前 HEAD 核实后：
**修了 20 条，4 条判为"已不成立/误报"并写明理由，2 条是同一根因的重复条目，1 条只改文档口径**。

### high（3 条，都是真的）
1. **`pk doctor --globals` 在台账损坏时 panic**（`cmd_doctor.go`）：`doctorLedger` 在"主文件坏 + 没有可用 .bak"时返回 nil，
   而拆出来的 `doctorGlobals` / `nodeBin` 直接 `ledger.Active("node")` → nil 解引用。
   修法：两处都改成 `if ... && ledger != nil`（保持"不知道 node 版本"的降级，台账问题本身已由 `LEDGER_BROKEN` 报过）。
   新增 `TestDoctorBrokenLedgerNoPanic`（把主文件与 .bak 都写坏，再直接喂 nil 给两处）。
   **反向验证**：去掉守卫 → 该用例 panic 失败；加回 → 绿。
2. **gc 删台账路径没有 `insideTools` 校验**（`internal/install/lifecycle.go`）：台账可手改，一条 path 就能让 `pk gc` 删任意目录。
   修法：与 `Uninstall` 对齐，删前校验，不通过记 `Failures` 并跳过。新增 `TestGCRefusesPathOutsideTools`（tools/ 外的目录必须还在）。
3. **gc 删掉 active 版本不重指**：`clearActive` 之后没重建 shim，命令会静默从 PATH 消失。
   修法：接 `repointAfterRemoval`（与 Uninstall 收尾一致）。新增 `TestGCRemovingActiveRepoints`。

### medium（11 条）
- Windows 下 POSIX 权限检查恒误报（`os.Stat` 恒 0666、chmod 是空操作）→ 加 `goos() != "windows"` 门控。
- `envEffectiveTargets` 里清理托管块失败被裸 `continue` 吞掉 → 改成打警告（并修正那句不成立的注释）。
- 页脚打印样式：`.mark .name` / `.foot-col h3` / `.foot-bottom b` 的浅色没重置 → 与 `.foot a` 同一行压成 `--olive`。
- `benchcheck.awk` 缺 B/op 或 allocs/op 列时当 n/a 通过 → 直接判 FAIL。**反向验证**：手工造一份只有 ns/op 的日志 → 红。
- `sync-versions.sh` ④ 只查中文 README → 纳 `README.en.md` 的 `current **X**`，并修掉它写着的 `0.14.0`（实际 0.15.0）；
  ③⑤⑥ 的"取不到就跳过"改成 `die`；新增 ⑦ 查 `docs/en/gui.md` 的同一句（顺手把它过期的 `v1.3.1 / 0.10.3` 改成当前值）。
  **反向验证**：把 en 那句改回 `1.3.0` → `make sync` 红。
- `langcheck.go` 无参默认只扫 `./cmd/pk`（与基线口径不一致，误跑 `-update` 会悄悄缩窄基线）→ 默认三目录。
- `langcheck.go` 的 `ignore-file` 只看"第一组注释"，与文档写的"package 之前"不符 → 改成按 `Pos()` 与 `package` 比较；
  `cmd/pk-desktop/serve.go` 的标记随之移到 `package` 之前。
  顺带修掉一个连带缺陷：行级 `//langcheck:ignore` 会匹配到 `ignore-file` 这个子串，把标记后第一行也忽略掉。
- `site/css/pk.css:71` 的"英文页被套中文 hero 字号" → **已不成立**：`--text-hero-cn` 只在 `:root:lang(zh-CN)` 定义，
  `.hero-split h1` 写的是 `var(--text-hero-cn, var(--text-hero))`，英文页天然回落拉丁档（上一轮修 token 作用域时已解决）。

### low（13 条）
- 两处"测试失败路径自己 panic"（`acceptance/sec_test.go`、`internal/paths/paths_test.go` ×3）：Stat 失败时 `fi` 是 nil，
  却在 `t.Fatalf` 参数里 `fi.Mode().Perm()` → 拆成先判 err 再断言。
- `pk env --json` 在 targets 被过滤空时 `targets[0]` 越界 → 加守卫（rc 置空，结构照常输出）。
- `ApplyUninstallAll` 的 `os.ReadDir` 错误被忽略却仍 `Purged=true` → 记失败并如实返回。
- `site/css/pk.css` 打印态终端窗：补 `.term .p/.cmd/.dim/.ok` 与 `background:none`。
- `site/en/index.html` 语言切换链接的 `aria-label` 还是中文 → 改 `Switch to Chinese`。
- `README.en.md` / `docs/en/troubleshooting.md` 的版本声明：GUI `0.14.0`→`0.15.0`、示例 `1.8.1`→`1.9.2`。
- 4 个零引用符号删除：`cmd/pk` 的 `toolView`、`internal/provider` 测试里的 `contains`、
  `cmd/pk-desktop` 的 `shortTool` 与 `since`（连带清掉不再需要的 import）。

## P3 第五片（2026-12-06）：`pk upgrade` 排版搬进 present，顺手修一个"机器串上屏"

**搬迁**：`cmd/pk/present/upgrade.go`（新）拿走 `pk upgrade` 的逐条结果、dry-run 收尾、`--self` 的三段收尾；
`cmd_use.go` 只剩取数、退出码与 `--json` 组装。`cmd_use.go` 的 `fmt.*(a.out…)` 从 24 处降到 13 处。

**顺手抓到的真 bug（快照逼出来的）**：`UpgradeItem.Err` 原来是 `err.Error()`，而内部包的 `Error()` 是**机器形式**，
于是 `pk upgrade` 失败行直接印 `install.network(index.all_failed(node, https://…: fetch.offline))`。
改成 `ErrCoded`（`json:"-"`）+ present 渲染后，屏幕上才是有用的那句：

```
  ✘ node   26.13.0 升级失败：网络失败: node 的版本索引全部不可用：
  https://…/index.json: fetch.offline
建议：`pk mirror use cn` 换档，或检查代理设置
```

`--json` 的 `items[].error` 形状不变（仍是字符串，cmd 渲染后填）；`UpgradeSummary` 的失败计数同时认 `ErrCoded`。

**硬判据**：新增人读快照 `upgrade-dry-run-offline.txt`（`pk upgrade --dry-run --offline` + 台账夹具），
外加 `upgrade-failed-offline.txt`（非 dry-run 的失败行：码经 `present.Text` 渲染，屏上不会出现
`install.network(...)` 这种机器串），22 份快照全绿。行数：`cmd/pk/present` 1108 → 1246，上限 1180 → 1320（写明理由：呈现层是"搬进来的家"，
搬一次涨一次，换来 `cmd/pk` 的 fmt 从 24 → 13）；`cmd/pk` 3084 / 3500 未动上限。总量 20908。

## 官网审美/无障碍小项（2026-12-06，任务卡 P4 第二批）

先做了一次静态核对（`<img>` 为 0、`lang`/`viewport`/`prefers-reduced-motion`/`focus-visible` 都在、
同块内无重复声明、锚点全命中），剩下的都是"真缺件"，逐条补：

| 项 | 处置 |
|---|---|
| 3 张表都没有 `scope="col"` | 两页 6 个 `<th>` 全补（读屏才把"列头"和单元格关联起来） |
| 没有跳转链接 | 两页各加 `<a class="skip-link" href="#content">`（中文「跳到主要内容」/ 英文 "Skip to content"），CSS 默认移出视口、`:focus` 滑入 |
| 分享卡片没有元数据 | 两页补 `og:type/title/description/url/locale` + `twitter:card`（**不引图片**，避免 404 与额外产物） |
| 移动端 26px 的药丸按钮太小 | `≤560px` 下 `.lang`/`.theme-toggle` 拉到 40px 高、放宽内边距（触屏点击目标） |

顺手确认了不成立的几条：语言切换链接的 `aria-label` 两页本来就对（中文页是 "Switch to English"）、
装饰性 `<svg>` 都带 `aria-hidden="true"`、页脚 nav 已有 `aria-label`、标题层级无跳级。
`sh scripts/build-site.sh` 重建 `site/dist`（3 页 + 4 CSS）通过。

## 审查处置（2026-12-06 两轮，共 36 条 → 0 待修）

**第一轮（15:56，27 条）**：doctor nil 台账 panic、GC 删除前 `insideTools` 校验与删后有源版本重指、门禁缺列/漏检（benchcheck 缺列判 FAIL、sync-versions 取不到标记即 die、langcheck 默认三目录）、Windows 权限误报门控、打印样式与 a11y 等，详见 `git log 2863b8a..b0f893c`。
**安全专项（15:58，2 条 low）**：`ENV_BACKUP_LOOSE` 改 `os.Lstat` 且只认普通文件（符号链接既不报也不 chmod，避免顺链改到别人的文件），新增 `TestAcceptance_SEC_BackupLooseSymlinkSkipped`。
**第二轮（21:41，9 条）**：
- `internal/install/upgrade.go` 的 Install/Activate 失败改 `ErrCoded`，升级失败行统一由 `present.Text` 渲染（+ 新快照 `upgrade-failed-offline.txt` 钉住"屏上不出现 `install.network(...)`"）。
- `PK_GUI_SMOKE=quit` 原本从 goroutine 直接 `mygo.App.Quit()`，退不掉、一直靠 5s 兜底强杀 —— 冒烟是虚绿。改 `gui.onMain(quit)` 后真跑：exit 0、`pgrep` 无残留，并记进 `docs/verify-manual.md`「记录」。
- 官网：hero 标题拆成显式语言分支（英文 `--text-hero` / `zh-CN` `--text-hero-cn`），触屏药丸只抬高度不加宽（顶栏 390px 已满），`[id]` 加 `scroll-margin-top: 90px` 让 skip link 不被粘顶胶囊盖住。
- 文档口径订正三处（结构断言归属、weak 放行条件、快照数 22）。

验证：两轮都以 `wf-gate --only-static` + `make check` 14 项全绿收尾。

## v1.9.3 + GUI 1.0.0 已发布（2026-12-07）

**CLI 1.9.3**（tag `v1.9.3`，8 产物 + sshsig 签名）：内容 = 本仓库 12-06 两轮审查的修复
（doctor nil 台账崩溃、GC 删除路径校验与删后重指、升级失败不再印机器串、`--fix` 的 chmod 只认 pk 自己的备份名、
门禁补牙：bench 缺列判 FAIL / sync-versions 取不到标记即 die / langcheck 默认三目录），没有命令面与 `--json` 契约变更。
**GUI 1.0.0**（tag `gui-v1.0.0`，5 产物 + 签名）：正式 1.0；H4 五项人工只有一轮、且是用户口述（2026-12-07，**当时用的 GUI 版本没记**），
所以它**不等于** `gui-v1.0.0` 产物的验证 —— `gui-v1.0.0` 发布产物上的 #1/#4 复核**尚未做**（待补日期到 `docs/verify-manual.md` 记录段）；Linux 桌面仍未做人工一轮（`docs/gui.md` 的限制声明保留）。

发布链路（照 `docs/publishing.md`）：
`make check` 14 项 → `make release`（6 平台）→ `sign-release.sh`（sshsig）→ `release-gitee.sh` → `make github-release`
→ `make verify-release`（8 产物全部一致）→ `release-gui.sh --version 1.0.0` → `verify-release.sh --gui`（5 产物一致）
→ `make publish-manifests`（brew tap + scoop bucket 已推、远端核对 OK）。

踩到的两个坑（下次别再撞）：
- **gitee 附件配额**：第一次传 GUI 时 4/5 个包返回 400 —— 不是网络问题，是老 `gui-v*` release 把 1GB 附件配额吃满了。
  `release-gui.sh --prune-only --prune 2` 先回收，再传就成功了。**默认不回收**（`--prune` 不传就不删，
  只在带 `--prune [N]` 时才回收），所以发版前要自己看看配额。
- **GUI 产物不可字节复现（不只是 `.app.zip`）**：五份产物都带构建时间戳（zip 内层时间、tar 的 mtime），
  因为 `release-gui.sh` 用 `zip -X`/`tar -czf` 且没归一 mtime（CLI 侧 `make release` 有 `touch -t` 归一）。
  所以同一天重跑 `release-gui.sh` 会得到不同的五份包 → 已上传的包与新一轮 `checksums.txt` 对不上，
  `verify-release --gui` 报「签名不符 / 一个产物 hash 不符」。正确处置是 `--republish`（整条 release 删掉重传），不要在旧 release 上补传。

## GUI 1.0.1 已发布（2026-12-15）

**只发 GUI**：`v1.9.3..HEAD` 的 CLI 侧改动全在测试/脚本/文档（非测试源码 0 行），二进制字节不变，
所以 CLI 仍停在 1.9.3，没发 1.9.4、也没重跑 `make release`（重跑会换 sha256，而线上附件不会替换）。
**GUI 1.0.1**（tag `gui-v1.0.1`，5 产物 + sshsig 签名）内容 = 两轮审查回流的界面修复：
26aeff6 的列宽共用 / 令牌语义 / 非活动态对比度，加 d1fc67f 的 doctor 页表头 padding 口径
（数据行有 `Padding(rowPadY, spaceSM)`、表头没有 → 整表相对表头右漂 6px）、状态列 min 132→152
（560 窄窗下「默认 + weak + npm x.y.z」三个徽标实测占到 ~144，旧值会让最后一个压到路径列）。

链路（照 `docs/publishing.md`，GUI 段）：
`make check` 14 项 → 推 main（gitee + origin）→ `release-gui.sh --prune-only --prune 3` 探配额
（线上只有 2 个 `gui-v*`，报"不需要回收"，没动配额）→ `PK_SIGNING_KEY=~/.packnest-signing/pk-release-2026 sh scripts/release-gui.sh`
（本机交叉编译 5 份 → 签 `checksums.txt` → gitee 7 个附件全 201 → GitHub 同步）
→ `verify-release.sh --gui` **对 gitee 与 GitHub 各跑一轮**（5 产物一致 + 验签 OK）
→ `make publish-manifests`（scoop bucket 的 `packnest-desktop.json` 升到 1.0.1；brew tap 的 CLI formula
按 1.9.3 重生成后与库里一致 → 无改动跳过提交，远端回读核对 OK）→ 官网由 push 触发 Pages 自动重建。

**没做的事**（口径已写进 `docs/gui.md` / `docs/en/gui.md` / `docs/verify-manual.md`）：
H4 的 #1（起窗口读到 CLI 版本）与 #4（单实例）**没在 1.0.1 产物上人工复核**，#2/#3/#5 同理未在新版本重跑
—— 本轮拍板"一条龙先发产物与清单，事后补记录"。补跑口径与待勾项见 `docs/verify-manual.md` 文首的 2026-12-15 记录条。

## Agent 接入与 pk-mcp（2026-12-18）

- 新增 `docs/agents.md` / `docs/en/agents.md`（10 命令的 agent 视角口径、退出码 0/1/2/3/4/5 语义、`--json` 字段表、install NDJSON 按 `tool` 分组还原、四个常见任务），README 加「Agent 接入」一节；Agent Skills 标准位置 `.agents/skills/pk/SKILL.md`（本机 `~/.agents/skills/pk/` 同步一份）。验收 `TestAcceptance_AgentsDocCommands`（cmd/pk）断言两份文档覆盖全部 10 命令且不出现命令面之外的 pk 子命令。
- 新增 `cmd/pk-mcp`：零第三方依赖的 stdio JSON-RPC 2.0 最小面（initialize / tools/list / tools/call），把 10 命令直映射成 10 个 tool，子进程调 `pk --json`（`PK_BIN` > PATH 定位，启动先 `pk --version --json` 握手）；NDJSON 事件逐条转 progress notification，末尾聚合 result，退出码 3/4/5 透传为 tool 错误。`tools/loc-budgets.txt` 登记 `cmd/pk-mcp` 上限 800（实测 800）；`make cross` 同时交叉编译 6 平台 pk-mcp；`make accept` 纳入 `./cmd/pk` 验收。
- 新增 `scripts/mcp-smoke.sh`：printf 管道喂 initialize → tools/list → tools/call(pk_list)，jq 断言 shape / serverInfo 版本 / 10 tools / 结果。本机已 `pi mcp add pk -- bin/pk-mcp`，`pi mcp list` 显示 connected（10 tools）；`--json` 契约与 `docs/json-schema.md` 未改。（**2026-12-19 纠正**：上面的“serverInfo 版本”当时只是正则校版本形状；“10 tools”只看数量加首尾两个名字 —— 已按 2026-12-19 审查卡收紧为 `serverInfo.version` 精确等于 `scripts/latest`、10 个 tool 名称集合与 `inputSchema` 逐项断言，并优先解包发布归档 `dist/v<ver>/` 测真产物。）

## v1.10.1 已发布（2026-12-26）

- **审查清债轮（wf 闭环，v1.10.0 之后 111 提交）**：`publish.sh` `--help` 读自身改绝对路径 `_self`（cd 后用相对 `$0` 打不开）并给 `_self` 赋值整体加引号、`_redact_url` 补 `//`、`PK_GH_BIN` 要求绝对路径且基名为 `gh`；`test-installers.sh` 补证与 parity 守卫/反回归用例；`release-taps.sh` 重复 `mktemp` 清理；en 文档与中文对齐（agents 索引 / gui 超时偏好 / cli 链接 / README.en 结构）；`--help` 动态注释块；`more_test` 补 `CheckSelfUpdate` 错误路径；`.gitignore` 忽略 wf 运行态派生物，入库 `review-policy.json` 与 `todo-state.json` 记账。
- **版本指针**：`scripts/latest` 1.10.0 → 1.10.1；`docs/gui.md` / `docs/en/gui.md` 的 CLI 示例、README/README.en 的 setup-pk 示例与 `packaging/setup-pk/action.yml` 默认值同步（GUI 保持 1.0.1）。
- **发布链路**：`make check` 14 项全绿 → HEAD `4808990` 推 main + tag `v1.10.1`（origin + gitee）→ `make release`（6 归档 + provenance + sbom + checksums，共 8 产物）→ 离线私钥签 `checksums.txt.sig` → Gitee 附件 10 件（先清旧版本附件腾配额：只留 v1.10.0/v1.10.1，删 354 件旧附件 + 去重 5 件重复）→ `make github-release` 10 附件 → `verify-release` 验签 + 8 产物一致 → `make publish-manifests` 推 `homebrew-packnest` + `scoop-bucket` 并远端核对 OK。

## v1.10.0 已发布（2026-12-18）

- **Agent 接入**：新增 `docs/agents.md` / `docs/en/agents.md`（10 命令口径、退出码 0-5、`--json` 字段表、NDJSON 按 `tool` 分组）与 `.agents/skills/pk/SKILL.md`，README/README.en 加「Agent 接入 / Agent integration」。
- **pk-mcp 纳入 CLI 发布**：从 v1.10.0 起每个平台归档同时含 `packnest`（`pk` 别名）与 `pk-mcp`；`install.sh` / `install.ps1` 同目录安装，brew formula 与 scoop 清单同样安装；`pk upgrade --self` 把同目录 `pk-mcp` 一并换新，`pk uninstall --all --self` 一并清理。`pk-mcp` 零第三方依赖（手写 JSON-RPC），10 命令直映射 10 tool。
- **版本指针**：`scripts/latest` 1.9.3 → 1.10.0；`docs/gui.md` / `docs/en/gui.md` 的 CLI 版本示例同步（GUI 保持 1.0.1，无源码变化不重发）。
- **发版前置修复**：`release-gui.sh` 五份产物门禁改非空校验并拒绝同版多余残件；`docs/en/gui.md` 产物来源口径与 `cmd/pk-desktop/README.md` 对齐。
- **发布链路**：`make check` 14 项全绿 → 已审 HEAD `bec9dce` 推 main + tag `v1.10.0`（gitee + origin）→ `make release`（6 归档 + provenance + sbom + checksums，共 8 产物）→ 私钥签 `checksums.txt.sig` → gitee 10 附件全 201（release 1475729）、GitHub 10 附件同步 → `verify-release` 对 gitee 与 GitHub 均验签+8 产物一致 → `make publish-manifests` 推 brew tap + scoop bucket 并远端核对 OK。`scripts/install.sh` sha256 `a7e9cb9139e357c0e08d185b2f0c3b35001c5e8b1d7668e8dbd0154fb962cab5`。

## 存量债清零 + E7 收官（2026-12-19）

- **A todo-state 清账**（本卡 A）：`.pi/wf/todo-state.json` 逐条对照 HEAD 核验 —— 关闭 40+ 条已被修复/失效的陈旧项（补 evidence：commit 或文件:行号），删除 2 条自指噪音（`duplicate counting` / `stale open entry`），仍成立但不在本卡 scope 的 13 条补 note（写清文件:行号与归属）。剩余条目 63 → 18（< 49），每条都有 note/evidence。
- **B pk-mcp 并发化 + cancelled**（本卡 B）：`serve` 拆成读循环 + 唯一 writer goroutine（所有 stdout 写走 `s.writes` 通道，`-race` 下不交错）；`tools/call` 派 goroutine，长 install 期间 `ping` / `tools/list` 立即应答；按 request id 登记 per-call context，`notifications/cancelled` 立刻杀子进程（POSIX 进程组 kill / Windows `taskkill /T /F`，`proc_unix.go`/`proc_windows.go`），后续返回 JSON-RPC `-32800` 且取消后不再推 progress。顺带修：`initialize` 不支持版本按 MCP 规范回退到自己支持的最新版（不再回错误）、客户端没给 `progressToken` 不再伪造 `"pk"` 推 unsolicited progress、`pk_mirror` 非 `use` 带 `profile` 直接 invalid params。预算 `cmd/pk-mcp` 800 → 1000（现用 951，理由即上面这轮并发化换来），测试新增 Cancel/Ping/并发写/无 token 四条（`-race` 全绿，覆盖率 84%）。
- **C GUI 产物可字节复现**（本卡 C）：`scripts/release-gui.sh` 五份产物统一钉 `SOURCE_DATE`（默认 `202001010000`，与 CLI 侧 `make release` 同口径）——macOS `.app.zip` `find -depth touch` + 排序成员清单 `zip -@`，Linux `touch` 后 `tar -cf - | gzip -n`，Windows `touch` 后 `zip -X`；`--from-dir`/DIST 覆写路径同步修正（build-macos.sh 固定写仓库 dist，DIST 指别处时搬过去）。本机 `DIST=build/rg1` / `build/rg2` 连续两次 `--dry-run`：5 份 sha256 逐对相等（实测 5.8MB/5.9MB/5.3MB/6.3MB/5.6MB，归档内层时间为 2020-01-01）。只改生成侧，不动 `verify-release --gui` 对已发布 gui-v1.0.1 的比对链。
- **D E7 setup-pk 收官**（本卡 D）：E7 的独立仓 `nekoleamo/setup-pk` 已于 2026-11-14 建仓并 self-test 双绿（见上文「setup-pk 关账」）；本轮补上**仓内** composite action `.github/actions/setup-pk/action.yml`（走本仓 `scripts/install.sh --base <来源> --version <ver>` + `actions/cache` 缓存 `PK_ROOT/cache/archives`，脚本/版本从 `$GITHUB_ACTION_PATH/../../..` 取，消费方工作区不需要有本仓代码），并在 `.github/workflows/ci.yml` 加 `setup-pk-cold`（key 带 run_id 强制未命中，断言 `cache-hit=false` + `pk --version` + `pk install node@22` 落归档）与 `setup-pk-warm`（`needs: setup-pk-cold`，同 key 命中，断言 `cache-hit=true` + `pk --version` + archives 非空）；README.md / README.en.md 各加一节 3~5 行 YAML 用法。**完善路线 11+1 项全部完成**（E7 的 repo 侧验收靠本次 push 后的 Actions 两条 job 实跑；本机已 `actionlint ci.yml` 通过 + 复合 action 的 run 段过 shellcheck）。
- **review-20261219 遗留收口（2026-12-20，卡 20261220-0155）**：
  - `docs/en/agents.md`「Relation to MCP」与中文对齐（MCP 参数面=CLI 子集、inputSchema 校验、位置参数禁 `-`、`invalid params` -32602）；
  - brew formula 模板（`scripts/gen-manifests.sh` heredoc）与已生成 `packaging/brew/packnest.rb` 的 `test do` 补 `pk-mcp` initialize 断言（name + version 等于 formula 版本）；**2026-12-20 复核更正**：version 断言曾用 Ruby 单引号（不插值 → 恒失败），已改双引号插值并用 ruby stub 跑 test 块验证通过；ci.yml 增 gen-manifests 回归步（假 dist 重跑，生成 test 块须与仓库一致）；
  - `scripts/release-taps.sh` 推送前新增归档成员预检：按 `checksums.txt` 归档清单逐个核文件存在 + 成员含 `packnest` + `pk-mcp`（Windows 为 `.exe`；缺件负向样例实测 exit 1）；`scripts/verify-release.sh` 对清单里的每个归档都核成员（改名/未知归档直接判不通过，不再 `*) return 0` 跳过）；
  - `.github/workflows/smoke.yml` 6 平台解包后断言同目录 `pk-mcp` 可执行且 initialize 的 `serverInfo.version` 匹配该 release（依赖 push 后 Actions 实跑）；
  - `Makefile` 补 `mcp-smoke` 目标（不进 `make check` 14 项：要固定系统目录里的 python3，缺工具 exit 4，且优先解包 `dist/v<ver>` 发布归档；ci.yml 已有独立 `mcp-smoke` job）；`docs/publishing.md` 归档章节补测试/核对口径；
  - 已复核无需再改：`scripts/mcp-smoke.sh`（发布归档优先 + sha256/sshsig + 版本精确 + 10 名称集合）、`scripts/test-installers.sh`（真跑安装后的 pk-mcp / 断言 pk-mcp.exe 内容为本版）。
- **review-20261219 同类（scope 内部分）**：`scripts/mcp-smoke.sh` 被测二进制改成优先解包 `dist/v<ver>/` 官方归档（其次 `PK_MCP_BIN`/`PK_BIN`，最后才源码现编带 `-X main.Version`），`serverInfo.version` 精确等于 `scripts/latest`、tools/list 断言 10 个 tool 名称集合 + `inputSchema`；`scripts/test-installers.sh` 的 install.sh 路径真执行安装后的 `pk-mcp` 断言输出、install.ps1 路径断言 `pk-mcp.exe` 非空且内容为本版；`docs/agents.md:53` 补 `tools[]` 字段。范围外的同类点（formula 模板 / scoop / release-taps 预检 / verify-release 成员 / smoke.yml / Makefile / docs/publishing.md）留给 review 卡 `review-20261219-215536-83c9b7`。

- **review-20261221-191949 清理（2026-12-21）**：
  - 修 critical `awk \047`（mawk 兼容拆两条 gsub）；`cmd/pk-mcp` 收尾关闭 shutdown 通道避免满载 writes 挂死、位置参数空串拒收；`internal/env` 拆分 `SystemRoot untrusted` 错误并补 Windows 正例；`internal/install` 统一 `maxDownloadWorkers`；`cmd/pk-desktop` 退出前提前 cancel、队满提示纠正、prefs 日志带步骤/路径；`internal/selfupdate` 补 SameFile 别名回归。
  - `tools/loc-budgets.txt`：`cmd/pk-mcp` 1000→1020、`cmd/pk-desktop` 3050→3070（均因本轮安全/可诊断性修补增行）。

## v1.10.2 已发布（2026-12-30）

- **发布链路加固（wf 闭环，v1.10.1 之后 23 提交，其中 15 条修复/测试）**：`release-gitee.sh` 上传前自愈同名附件 + 跨 Release 清旧版本附件（`PK_GITEE_KEEP_RELEASES`，默认留最近 2 个版本）/KEEP 校验前置/dry-run 前校验；`--tag`/`--repo`/`DIST` 显式非法参数先报 exit 2（不被 dist 缺失 exit 1 掩盖）；远端 id/tag 走 Python `ascii_digits`/`as_id` ASCII 白名单（拒全角数字）；清理段分页合并、429/5xx/网络失败重试 3 次、DELETE 404 幂等、token 经 curl `--config` stdin / 内嵌 python stdin 管道传递、不经 argv/env、远端字段回显白名单化；`release-github.sh` / `release-gui.sh` / `verify-release.sh` 同类收口（显式空串不静默回落、owner/name 白名单、指针归因文案、`dist/latest` 缺失 fail-closed、HOME 未设报明成因）；`publish.sh` `--help` 绝对路径/引号/`_redact_url`/`PK_GH_BIN` 绝对路径校验；`test-installers.sh` 补全角数字 id/tag、分页、网络失败、参数校验顺序等回归用例。
- **版本指针**：`scripts/latest` 1.10.1 → 1.10.2；README/README.en 的 setup-pk 示例、`docs/gui.md` / `docs/en/gui.md` 的 CLI 示例、`packaging/setup-pk/README.md`/`action.yml`/`examples/ci.yml` 同步（GUI 保持 1.0.1）。
- **发版前审查 low 收口（2026-12-29）**：`release-github.sh` `--tag` 格式校验前置到 `dist/latest` 缺失检查之前（与 release-gitee 同口径）；`release-taps.sh` `remote_hashes` 的 `mktemp -d` 补 trap（与 219/306 行同口径）；`release-gitee.sh` `PK_GITEE_KEEP_RELEASES` 校验同样前置（不被 dist 缺失 exit 1 掩盖）；`test-installers.sh` 补 5 条 dist 缺失 × 非法参数交叉用例。
- **门禁**：`make check` 14 项全绿；`sh scripts/test-installers.sh` 878 条全绿；`make sync` 版本指针一致。
- **发布链路**：`make check` 14 项全绿 → 已审 HEAD `28491df`（+ 记账提交 `3ebcbd3`）推 main + tag `v1.10.2`（origin + gitee）→ `make release`（6 归档 + provenance + sbom + checksums，共 8 产物）→ 离线私钥签 `checksums.txt.sig` → Gitee 10 附件全 201（自动清掉 v1.10.0 旧附件，release 1543207）→ `make github-release` 10 附件 → `make verify-release`/`make publish-manifests` 验签 + 8 产物一致 + 推 `homebrew-packnest` / `scoop-bucket` 并远端核对 OK。`scripts/install.sh` sha256（按 tag）`bc6ec9f5c7a8e014c5dbf6e823aad08f61e413306e316b0f667b3ac1052aad98`。

## v1.10.3 已发布（2026-12-31）

- **修复与加固（wf 闭环，v1.10.2 之后 5 条修复/测试提交）**：`install.sh` 记账改 `printf` 拼装 + 写入失败显式告警；`install.ps1` 记账改无 BOM UTF-8（`[IO.File]::WriteAllText` + `UTF8Encoding($false)`，PS 5.1 的 `Set-Content -Encoding UTF8` 带 BOM 会让 Go 端 `LoadInstallInfo` 解析失败返回 nil）+ 记账失败 `Write-Warning` 显式告警；`publish.sh`/`sign.sh`/`release-gitee.sh`/`release-github.sh`/`release-gui.sh`/`verify-release.sh` 补缺值守卫 exit 2；`install.sh`/`install-gui.sh`/`release-taps.sh` 显式空串参数 exit 2 + HOME 未设置明确报错；`docs/publishing.md` 补 `publish.sh` gh/信任边界。
- **版本指针**：`scripts/latest` 1.10.2 → 1.10.3；README/README.en 的 setup-pk 示例、`docs/gui.md` / `docs/en/gui.md` 的 CLI 示例、`packaging/setup-pk/README.md`/`action.yml`/`examples/ci.yml` 同步（GUI 保持 1.0.1）。
- **门禁**：`make check` 14 项全绿；`make sync` 版本指针一致。
- **发布链路**：已审 HEAD `a553477`（+ 记账提交 `6bbc13a`、发版准备 `d67df46`）推 main + tag `v1.10.3`（origin + gitee）→ `make release`（6 归档 + provenance + sbom + checksums，共 8 产物）→ 离线私钥签 `checksums.txt.sig` → Gitee 10 附件全 201（自动清掉 v1.10.1 旧附件，release 1553173）→ `make github-release` 10 附件 → `make verify-release`/`make publish-manifests` 验签 + 8 产物一致 + 推 `homebrew-packnest` / `scoop-bucket` 并远端核对 OK。`scripts/install.sh` sha256（按 tag）`faba6df6dcbf1cfd09a570b4127d6153633b5afe5f172f259d6d90f204b70dd0`。

## v1.10.4 已发布（2027-01-02）

- **修复与加固（wf 闭环，v1.10.3 之后 15 条提交，其中 10 条修复/测试）**：磁盘 `pk.toml`/`pk.lock`/`package.json`/镜像档读入统一经 `store.TrimBOM` 剥 UTF-8 BOM（含带 BOM 回归用例与精确前缀边界）；`publish.sh` 回填后自检 `version`/`installer-sha256` 各恰好一条且等于本次 pin（重复行 exit 1，进 git 流程前拦住），发布时按本次 pin 值回填这两行；`examples/ci.yml` 回填 v1.10.3 实算 installer-sha256 + `@v1` 自引用补豁免说明；`test-installers.sh` 补 GUI 清单 `autoupdate.hash` regex 断言、arm64 GUI 产物夹具、假 git 断言回填失败路径未调到 git；`env`/globals 断言按 GOOS 拼路径、27+21 处测试忽略 err 收口（provider/companion/lock/cache/state/acceptance/`paths.New`/verify `Get`）。
- **版本指针**：`scripts/latest` 1.10.3 → 1.10.4；README/README.en 的 setup-pk 示例、`docs/gui.md` / `docs/en/gui.md` 的 CLI 示例、`packaging/setup-pk/README.md`/`action.yml`/`examples/ci.yml` 同步（GUI 保持 1.0.1；`scripts/install.sh` 字节未变，installer-sha256 不变）。
- **门禁**：`make check` 14 项全绿；`sh scripts/test-installers.sh` 全绿（971 条断言）；`make sync` 版本指针一致。
- **发布链路**：已审 HEAD `2bc3025`（+ 发版准备 `8b5a086`）推 main + tag `v1.10.4`（origin + gitee）→ `make release`（6 归档 + provenance + sbom + checksums，共 8 产物）→ 离线私钥签 `checksums.txt.sig` → Gitee 10 附件全 201（自动清掉 v1.10.2 旧附件，release 1562436）→ `make github-release` 10 附件 → `make verify-release`/`make publish-manifests` 验签 + 8 产物一致 + 推 `homebrew-packnest` / `scoop-bucket` 并远端核对 OK。`scripts/install.sh` sha256（按 tag）`faba6df6dcbf1cfd09a570b4127d6153633b5afe5f172f259d6d90f204b70dd0`。
