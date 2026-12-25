# packnest

**中文** · [English](README.en.md)

**国内网络开箱可用的多语言运行时安装器。**

命令行叫 `pk`（也提供 `packnest` 别名）。Go 单二进制、`CGO_ENABLED=0`、6 平台、只依赖 2 个第三方库，
装 **node / npm / pnpm / bun / go / python**，内置国内镜像档与真实网络探测，
node 装完自动配对「最新兼容的 npm」，卸载可回滚到零残留。

```bash
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ] && pk install node@22
```

> 官网（单页极简版）：<https://nekoleamo.github.io/packnest/> · 源码 [GitHub](https://github.com/nekoleamo/packnest) / 镜像 [gitee](https://gitee.com/null_593_5354/packnest)
>
> 完整设计见 `~/Documents/Plan/17-包管理器/pn-总体方案-20261109.md`；进度与踩坑见 [docs/progress.md](docs/progress.md)。

## 安装

```bash
# ① 一行（推荐；从 gitee 直取，不访问 GitHub；mktemp 落盘校验非空再执行，404/断网直接失败）
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]

# ② Windows PowerShell 一行（先落盘校验非空再执行，404/断网直接失败）
$f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }

# ③ Homebrew（自有 tap；formula 名 packnest，命令名 pk）
brew install nekoleamo/packnest/packnest

# ④ Scoop
scoop bucket add nekoleamo https://github.com/nekoleamo/scoop-bucket
scoop install packnest

# ⑤ 自托管（把 make release 的 dist/ 丢到任意静态 host，零成本）
f=$(mktemp) && curl -fsSL https://你的域名/install.sh -o "$f" && [ -s "$f" ] && sh "$f" --base https://你的域名/packnest; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
```

海外用户可直接从 GitHub Releases 取同一批产物（sha256 与 gitee 完全一致；该源没有 `latest` 资产，必须显式带 `--version <版本>`）：
`f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f" --base https://github.com/nekoleamo/packnest/releases/download --version <版本>; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]`

安装脚本开关：`--from gitee|base` · `--base URL` · `--repo owner/name` · `--version` · `--dir` · `--skip-verify` · `--dry-run`
（`--mirror cn|default` 保留兼容，两者现在都走 gitee）。下载后**先验 `checksums.txt.sig`（sshsig）再比 sha256**，
对不上退出码 4。PowerShell 版参数各不一样：`install.ps1` 用 `-Base` / `-Version` / `-Dir` / `-SkipVerify` / `-DryRun` / `-Mirror default|cn`（-Mirror 已退化为 gitee），gitee 仓库用环境变量 `PK_GITEE_REPO`（没有 `-Repo`）；`install-gui.ps1` 用 `-Base` / `-Version` / `-Dir` / `-Repo owner/name` / `-SkipVerify` / `-DryRun`（没有 `-Mirror`）。

`--base` / `-Base` 是**权威源**：自托管源上要放一个 `latest`（一行版本号）或显式给 `--version`，
否则脚本会直接报错而不是"回退到 gitee 的最新版本号"（那会拼出该源上不存在的目录，表现为下载 404）。

### 桌面端（可选，必须先装 CLI）

界面里有 **「更新」** 区块：同时看桌面端与 CLI 的版本，下载地址按当前网络自动挑（gitee / GitHub，复用 CLI 的探测结果），
CLI 的升级交给 `pk upgrade --self`、桌面端由 GUI 自己换产物（验签 + 比 sha256 后替换，提示重启）。


GUI（`pk-desktop`，当前 **1.0.1**，原生界面）只是 CLI 的可视化补充：它通过子进程调 `pk <命令> --json` 干活，
没有自己的台账（工具链的安装/升级仍交给 CLI），但桌面端自更新会验签 + 比 sha256 后替换自身产物。**先装上面的 `pk`**，再按平台选一种装法：

| 平台 | 方式 | 命令 / 文件 | 校验 |
|---|---|---|---|
| **macOS**（arm64） | 脚本一行（推荐） | `f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]`<br>可选 `--base URL`（权威源）/ `--repo owner/name` / `--version` / `--dir`（默认 `~/Applications`）/ `--dry-run` / `--skip-verify` | 先验 `checksums.txt.sig`（sshsig）再比 sha256（默认 fail-closed：缺 `.sig`/缺 `ssh-keygen`/缺公钥拒绝安装，仅显式 `--skip-verify` 或设 `PK_SKIP_VERIFY=1` 放行；PowerShell 一行式默认未带开关，可设 `$env:PK_SKIP_VERIFY=1`，或把 `-File $f` 改成 `-File $f -SkipVerify`） |
| | 手动 | `packnest-desktop_<版本>_darwin_arm64.app.zip` → 解压 → `open packnest.app` | 自己对清单 |
| **Windows**（amd64 / **arm64**） | PowerShell 一行（推荐） | `$f="$env:TEMP\pk-gui-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }` | 同 macOS（sshsig + sha256；默认 fail-closed） |
| | Scoop | `scoop bucket add nekoleamo https://github.com/nekoleamo/scoop-bucket`<br>`scoop install packnest-desktop`（`depends: packnest`，会先装 CLI） | 清单里的 sha256 |
| | 手动 | `packnest-desktop_<版本>_windows_amd64.zip` 或 `…_windows_arm64.zip` → 解压 → `pk-desktop.exe` | 自己对清单 |
| **Linux**（amd64 / **arm64**） | 手动（无安装脚本） | `packnest-desktop_<版本>_linux_<arch>.tar.gz` → 解压 → `./pk-desktop`<br>依赖：只要 GTK3；**托盘**另需 `libayatana-appindicator3`（缺了无托盘，关窗即退） | 自己对清单 |

产物挂在**独立 tag** `gui-v<版本>`（与 CLI 版本解耦）：
[gitee](https://gitee.com/null_593_5354/packnest/releases) · [GitHub Releases](https://github.com/nekoleamo/packnest/releases)，
同一个 release 里还有 `checksums.txt` + `checksums.txt.sig`（与 CLI 共用一把发布密钥）。

- macOS 是 **ad-hoc 签名**（未公证）：首次打开要去「系统设置 → 隐私与安全性」点「仍要打开」；
- 不发 Intel Mac 产物（要就自己 `make gui-app`）；**不做 Homebrew cask**（ad-hoc 签名过不了 Gatekeeper）；
- 不想装桌面运行时也能用浏览器形态：`pk-desktop --serve` → `http://127.0.0.1:7799/`；
- 界面里缺 CLI 时会直接给出当前平台的安装命令（带复制按钮）。

用户向说明见 [docs/gui.md](docs/gui.md)，开发/打包细节见 [cmd/pk-desktop/README.md](cmd/pk-desktop/README.md)。

> npm 分发渠道已于 2026-11-11 停用：npm 的 stage/approve 要 2FA，而且云端与本地构建出的归档字节不同，
> 容易出现两套 sha256。已经用 `npm i -g packnest` 装过的旧版本照常能用，`pk uninstall --all` 仍会识别这个渠道。

## 快速开始

```bash
pk install node@22          # 装 node，并自动替换成最新兼容的 npm
pk list                     # 已装工具（* 是当前全局默认，带占用空间）
pk list node                # 只看 node：已装 + 可装版本（版本多时自动按大版本分组网格）
pk list node --major 22     # 只看 22.x 的全部版本；--all 不截断
pk list --available         # 各工具最新可装版本（索引 24h 缓存，离线可读；--refresh 强制回源）
pk which node               # shim 指到哪个真实二进制
pk use node@22.23.4         # 切换全局默认版本
pk use node@22.22.2 --project   # 固定到当前项目（写 pk.toml + pk.lock，不动全局）
pk env --shell zsh          # 输出 PATH/registry 片段；--write 写进 rc 托管块
pk doctor                   # 环境体检（PATH / 台账 / 镜像 / 全局包 / 其他管理器）
pk doctor --fix             # 顺手修能自动修的两类：PATH 托管块、pk/packnest 入口（其余只报不改）
pk gc --dry-run             # 零引用版本与超限缓存的回收预演
pk gc --keep 2              # 每个工具保留最新 2 个版本，其余零引用的才回收
pk upgrade                  # 已装工具一次升到索引最新（旧版本保留，npm 跟着 node 走）
pk upgrade --self --check   # 只看 pk 自己有没有新版（地址按网络自动挑 gitee/GitHub）
pk upgrade --self           # 升级 pk 自己：下载 → 验签（sshsig+sha256）→ 原子替换
```

`pk list` 已装版本落后索引最新时会多一段可升级提示（只读 24h 索引缓存、不联网）：

```bash
可升级（索引缓存；详情 `pk list --available`）:
  node   22.23.4 → 26.13.0   pk install node@latest
```

命令面固定 10 个：`install` · `uninstall`（`<工具>[@<版本>]` / `--all`）· `use` · `list`（`[工具]` / `--available`）·
`which` · `mirror`（list/probe/use/write）· `doctor` · `env` · `gc` · `upgrade`（升已装工具；`--self` 升 pk 自己），
另加 `version` / `help`（`pk help install` 有逐命令详解）。

全局开关：`--json`（GUI 与脚本的唯一契约）· `--offline` · `--yes` · `--root`（调试）。
退出码固定：`0` 成功 / `1` 通用 / `2` 用法 / `3` 网络 / `4` 校验 / `5` 锁被占用。

## 英文输出

默认中文。`--lang=en` 或 `export PK_LANG=en` 把 CLI 输出与 `--help` 切成英文（`--json` 结构不变；
`msg` 类文案字段不保证英文，机器接口是 `code`/`ev`/退出码）。不跟随 `LANG`，CI 日志不会静默变英文。

## 桌面端（可选）

`pk-desktop` 是 CLI 的**可视化补充**（原生界面，mygo 的 ui 包：**纯 Go、无 cgo、无 webview**，独立模块）：**必须先装 `pk`**，
界面里每个动作都是子进程调 `pk <命令> --json` 干活，没有自己的台账（工具链的卸载/升级仍指回 CLI），但桌面端自更新会验签 + 比 sha256 后替换自身产物。

| 界面 | 背后的命令 |
|---|---|
| 已装工具表：`可升级` 提示（点一下 = `pk install <工具>@latest`）、`weak`/未校验/npm 徽标、设为默认、卸载、复制路径 | `pk list --json`、`pk use`、`pk uninstall --yes` |
| 多 spec 安装队列，每行独立进度（NDJSON 的 `progress` 事件） | `pk install <spec> --json` |
| 镜像档切换 + 各源延迟探测 | `pk mirror list/probe/use --json` |
| 体检页：全局包表格化、`--probe` 用 node 实测原生模块、**一键修复** | `pk doctor --json [--globals] [--probe] [--fix]` |
| 回收页：预演/真删、`--keep N` 每个工具保留最近 N 个版本 | `pk gc --json [--keep N]` |
| `which` / `env` 只读查看、深浅色切换 | `pk which --json`、`pk env --json` |

安装：产物挂在**独立 tag** `gui-v<版本>` 下（macOS arm64 / Windows amd64 / Linux amd64），
从 [gitee](https://gitee.com/null_593_5354/packnest/releases) 或 [GitHub Releases](https://github.com/nekoleamo/packnest/releases) 下载。
没装 CLI 时界面会直接给出当前平台的安装命令（带复制按钮）。
macOS 是 ad-hoc 签名（首次打开在「系统设置 → 隐私与安全性」放行一次）；**不依赖 WebView2 / WebKitGTK**（0.12 起），Linux 桌面只要 GTK3，托盘另需 `libayatana-appindicator3`。
不想装桌面运行时也能用浏览器形态：`pk-desktop --serve` → `http://127.0.0.1:7799/`。

用户向说明见 [docs/gui.md](docs/gui.md)，开发/打包细节见 [cmd/pk-desktop/README.md](cmd/pk-desktop/README.md)。

## 与 proto / mise / nvm 的差别

| 它们 | packnest |
|---|---|
| WASM 插件，首次使用从 GitHub/OCI 下 | provider 是**内嵌 TOML**，零下载；外部 provider 也只读 TOML，不执行代码 |
| 镜像要用户写正则重写 URL | 预置 `cn`/`tuna`/`aliyun`/`ustc` 档 + `auto` **真实探测**（国外走官方不多花请求，国内回落镜像，结果缓存 6h） |
| node 与 npm 完全解耦 | **npm 是 node 的伴生包**，按 `engines.node` 反查最新兼容版（含预发布排除与补丁号级分界） |
| 卸载靠删目录 | **台账驱动**：原子写 + `.bak` 自动恢复 + 引用计数 + GC + 只删自己记录的 |
| 装完不管 registry | 按档位生成 npm/pnpm/bun/pip/go 的 registry 环境，默认**不动** `~/.npmrc` |

## 安装具体版本

```bash
pk install node@22.22.2   # 精确版本（跳过索引解析，仍取校验和）
pk install node@22        # 22.x 最新补丁
pk install node@latest    # 最新稳定
pk install node@lts       # 最新 LTS
pk install node@22 --dry-run   # 只打印版本/产物 URL/校验方式：不下载、不写 pk.lock、不动盘
```

## 全局 vs 项目级

`install` 的**作用域由当前目录决定**；`use` 用开关显式指定作用域：

| 动作 | 行为 |
|---|---|
| `pk install`（目录**没有** `pk.toml`） | 装进共享目录 `~/.packnest/tools/<tool>/<ver>`；该工具还没有全局默认时**自动设为默认** |
| `pk install`（只有 `package.json`） | 读它的 `engines.node` 当 node 的版本范围（`pk.toml` 有声明则以其为准），**不写 `pk.lock`** |
| `pk install`（目录**有** `pk.toml`） | 按声明安装，并生成/更新 `pk.lock`（项目级锁定） |
| `pk use node@22.22.2` | 固定**全局**默认（config.toml + 台账引用 + 重指 shim 三处同步） |
| `pk use node@22.22.2 --project` | 固定**项目**：写当前目录 `pk.toml` + 重新生成 `pk.lock`，不动全局默认。该版本没装时会**先问一句**要不要装（`--yes` 直接装；`--json`/非交互退出 1） |
| `pk use --lock` | 只按现有 `pk.toml` 刷新 `pk.lock`（不切版本、不装东西；用 `latest`/`lts` 后用它对冲别名漂移） |
| `pk env --project` | 在项目内把锁定版本前置到 PATH（配合 direnv，实现"项目级覆盖全局默认"） |

磁盘上永远只有一份，项目级只体现「锁定 + PATH 顺序」，不复制副本。
`pk.toml` 的写入是**文本级合并**：保留你手写的注释、分段与顺序。

## 工程约束（写死为门禁）

- 第三方依赖 **2 个**：`Masterminds/semver/v3`、`BurntSushi/toml`
- 归档只支持 **tar.gz / zip**，解压零第三方（`archive/tar` + `compress/gzip` + `archive/zip`）
- 单根 `PK_ROOT`（默认 `~/.packnest`），**永不 sudo、永不写 shell rc**（`pk env --write` 的托管块除外）
- 唯一的例外是缓存：`PK_CACHE=<目录>` 可把 `archives/`、`alias/`、`meta/`、corepack/npm 缓存搬到别处（CI 挂卷），台账/shim/锁不动
- 默认**不动**用户已有配置：不写 `~/.npmrc`（要写用 `pk mirror write`，写前备份、只增不改）
- 默认 `go test ./...` **零外网**；真网测试一律 `//go:build nettest`，不进门禁
- 门禁 **14 项**（`make check`）：gofmt+vet · 按包行数预算（`make loc`，总量只统计）· 英文覆盖（`make lang`，存量基线只许降）· 六处签名公钥一致（`make keys`）·
  问题码契约（`make codes`）· 版本指针一致（`make sync`）· `-race` 测试与覆盖率（一趟跑完）· 6 平台交叉编译 · fuzz（五目标并行）· benchmark 阈值（ns/op + B/op + allocs/op）· `--json` golden · GUI 无窗口验收。
  fuzz 是 5 个目标并行、各 30s（`Makefile` 的 `FUZZ_TARGETS`）；`make codes` 要求代码里扫出的 doctor 码与
  `docs/json-schema.md` 的问题码表完全一致；`make sync` 要求 `scripts/latest*`、两个 `main.go` 与 5 份文档的版本指针一致

## 下载与校验

- 下载：Range 续传（`.part` + `.part.meta`）、ETag/304、超时分档（连接 5s / 首字节 8s）、单源最多重试 2 次；
  **多连接默认开着**：产物 ≥8MB、冷启动、源支持 Range 时按大小自适应取 2~8 段（每段约 8MB），
  任何异常（含 `.part` 续传现场、源不支持 Range）都自动退回单流；`--jobs 1` 强制单流、`--jobs N` 固定段数、`PK_JOBS=N` 改默认。
  实测（npmmirror 48MB node 包）单流 1.46s → 8 段 0.84s（≈1.7×）；
  分片走独立 HTTP/1.1 连接（HTTP/2 下所有分片共用一条 TCP、受同一套流控，反而更慢）
- 校验：`SHASUMS256.txt` / 每产物 `.sha256sum` / registry integrity（sha1 或 sha512 SRI）/ go 索引内联 sha256
- **TOFU + 多源交叉验证**：首次装要求 ≥2 个源给出相同摘要（否则标 `weak`），写进 `state/known.json`；此后同版本**完全离线可验证**
- 源之间矛盾 → 硬失败并说明"产物与哪个源一致"，`--insecure` 可放行（标 unverified，且不写 TOFU 表，后续离线/打包流程不可用）；仅在**与产物同 host 的校验源认可新摘要且另一 host 给出不同摘要**（跨源分裂）时才按 `weak` 接受并改写 TOFU 记录（无需 `--insecure` / `--force-rehash`）——这不是无条件默认行为，同源不认账或没有另一 host 给出不同摘要时仍硬失败；且该判定只以 host 溯源为准（同 host 校验源与产物下载面并非独立信任根），写死在 TOFU 的既有记录会被这个条件覆写；拿不到任何校验和源时 `--insecure` 也会标 unverified，但写入 unverified 条目（离线重装可用，仍标未校验）
- **发布签名**（1.6 起）：`checksums.txt` 带 `checksums.txt.sig`（`ssh-keygen -Y` 的 sshsig，namespace `pk-release`）。
  `install.sh` / `install.ps1` / `install-gui.sh` / `install-gui.ps1` 在比对 sha256 之前先验签，镜像站与自托管源都改不了清单；**默认 fail-closed**：缺 `.sig`、缺 `ssh-keygen`、缺内置公钥一律拒绝安装（`install.sh` exit 4；`.ps1` throw），只有显式 `--skip-verify`（ps1 是 `-SkipVerify`）或设 `PK_SKIP_VERIFY=1` 才跳过签名与 sha256 校验（不再校验任何完整性）；PowerShell 一行式传不了开关，只能设 `$env:PK_SKIP_VERIFY=1`（或把 `-File $f` 改成 `-File $f -SkipVerify`）。
  `brew` / `scoop` 只认 sha256，这是渠道能力边界
- **发布物 10 件**（1.8 起）：6 归档 + `provenance.json`（commit / Go 版本 / ldflags / 可重复构建基准，无时间戳所以可复现）
  + `sbom.cdx.json`（CycloneDX 1.5，`trivy sbom` 可解析）+ `checksums.txt` + `checksums.txt.sig`；GUI 是独立 tag，自己一份清单 + 签名
- **上游重新发布**（同一版本产物被上游换了）：本地 TOFU 记录与实际不符时不再直接要求 `--force-rehash` ——
  只有在「与产物同 host 的校验源认可新摘要」且「另一个 host 的源给出不同摘要」（跨源分裂）两个条件同时成立时，
  才会按 `weak` 接受并改写记录（单 host 溯源即可覆写既有钉记录，因此仍只认 host —— 要求强独立信任根的场景不要依赖这一分支）；
  事件流里 `verify` 的 `msg` 会说明原因；同源不认账或没有另一 host 给出不同摘要时仍硬失败（那可能就是镜像被换）

## 外部 provider 清单（长尾工具不用等发版）

内嵌 TOML 只有 6 个工具；想装 zig / uv / jdk 这类长尾，自己写一份清单放进去就行 —— **清单是纯数据，不执行任何代码**。
每个字段的合法值与示例见 **[docs/providers.md](docs/providers.md)**。

```bash
~/.packnest/providers/zig.toml     # 文件名必须等于 id（zig.toml ↔ id = "zig"）
PK_PROVIDERS_DIR=/opt/corp/pk:/srv/more   # 追加目录（可多个，冒号分隔；不支持指向 http(s)://）
```

加载顺序：内嵌 → `$PK_ROOT/providers` → `PK_PROVIDERS_DIR`。**内嵌永远赢**（同 id 时外部被忽略，
`pk doctor` 报 `PROVIDER_EXTERNAL_CONFLICT`），外部之间按文件名排序、先加载的赢。

外部清单的安全边界（不满足就拒绝加载该文件，`pk doctor` 报 `PROVIDER_EXTERNAL_INVALID` 并带文件名与原因）：

- URL 必须是 `https://`；内网 http 源要 `PK_ALLOW_HTTP=1` 显式放行（`pk doctor` 报 `PROVIDER_HTTP_URL`）
- `layout.single` / `bin_targets` / `layout.bins` / `[companions.*].target` 都要是相对路径且不含 `..`（bins 只能是命令名，不许带路径分隔符）；`strip` 不许为负
- 禁用 `index.kind = "pbs"`（python 的目录列举解析在内嵌逻辑里）
- URL 模板只能用 `{version} {platform} {ext} {registry} {tool} {filename} {tag}`
- 校验和：`checksum.urls` 必填（`registry-integrity` / `index-inline` 例外，摘要在索引里）；
  `{filename}` 在没有文件清单的索引（`github-releases` / `dirlist`）上会回落成产物 URL 的末段
- `[companions.<名>]` 的 `registry` 必须指向已存在的工具 id；`mode = bundled|latest-compatible|pinned`，
  `target` 是相对工具根目录的落地位置（**同样不许绝对路径或 `..`**：伴生包是写进主产物目录里的，越界就能写到 `PK_ROOT` 外面）；
  node 的 npm 走 `latest-compatible` + engines 反查，属于特例；
  `pinned` 要同时写 `version`，否则清单非法。伴生包是宿主的一部分：跟着宿主一起卸载/回收，不单独进台账
- 单个清单 ≤ 256KB（防止误把二进制当清单）

**校验强度按校验源算，不按产物**：产物与校验和都走 http 时最多判 `weak`（摘要可以跟着一起被换掉）；
产物走 http 但校验和走 https 且 ≥2 源一致，仍然是 `strong`。台账里会留 `transport: "http"` 的痕。

`--json` 失败时会多一条**没有 `ev` 字段**的对象：`{"schema":1,"error":{"code","args","tool","spec","msg","exit"}}`
（1.8 起，只增不改；人读的 stderr 与退出码不变，`code` 没登记时省略）。脚本判定仍以退出码优先。

`pk list` 里外部工具带 `*`，`--json` 每条工具多一个 `"source": "embedded" | "external"`（只增字段）。
外部清单**任何一个坏文件都不会让 CLI 起不来**：跳过它、记一条 issue，其余照常。

## 工具链自带的那些东西（corepack / pip / `go install`）

- **corepack**（node ≤24 自带）：`pk install node@22 --corepack` 会在 `~/.packnest/global/corepack/bin`
  （PATH 第 2 段）装 `yarn`/`yarnpkg`/`pnpm` 的 shim，`pk install node@22 --no-corepack` 关闭（写在 `config.toml`）。
  provider 装的 `pnpm` 永远优先。node 25+ 已移除 corepack，敲 `--corepack` 会**明确报错**并建议 `pk install pnpm`。
  首次使用会联网拉包，走 `COREPACK_NPM_REGISTRY`（= 当前镜像档），缓存进 `~/.packnest/cache/corepack`。
- **pip**：`pip3` 是 python 自带的，`PIP_INDEX_URL` 已由 `pk env` 导出；**用户级安装（`~/.local/lib/pythonX`）不归 pk 管**
  （`pk doctor` 用 `PIP_USER_SITE_UNMANAGED` 说明），要隔离请用 venv。
- **`go install`**：产物落到 `GOBIN`（默认 `~/go/bin`），**我们不替你设 GOBIN、也不加 PATH 段**；
  它不在 PATH 时 `pk doctor` 报 `GO_INSTALL_NOT_IN_PATH`。

## 全局包（`npm i -g`）与切版本

- 共享前缀 `~/.packnest/global`（`npm_config_prefix`），`globalconfig` 也引出来 → **切 node 版本不丢全局包、不丢 `npm config set -g`**
- 包缓存在 `~/.npm`（不迁移不复制）；`global/bin` 是固定目录 → 新装全局包**无需 reshim**
- `pk doctor --globals` 三级检测：`GLOBAL_ENGINES_UNMET`（engines 不满足）、`GLOBAL_NATIVE_ABI`（原生模块，N-API 预编译不告警）、`GLOBAL_SHADOWS_PROJECT`（命令遮蔽项目 bin）
- 三种包管理器的全局目录都扫（`detail.manager` 标来源）：npm（`global`）、pnpm（`global/pnpm/global/<N>`）、bun（`global/bun/install/global`）
- 托管块**不注入** `npm_config_prefer_offline`（1.9.1 起）：离线优先会让 npm 跳过缓存元数据的新鲜度检查，
  `npm i -g x@latest` / `npx x@latest` 会一直解析到旧版本 —— 用 1.9.0 及更早版本写过托管块的机器，
  升级后跑一次 `pk env --write` 清掉那行（详见 [docs/troubleshooting.md](docs/troubleshooting.md) §2.7）
- 想回 nvm 式行为：`global_mode = "per-version"`

## 与已有管理器共存

`pk` 只写 `~/.packnest`，**绝不改别人的目录**。`pk doctor --foreign` 会只读列出 proto/nvm/volta/asdf/mise/fnm 的 node 版本，
并在别人的 shim 抢在 `~/.packnest/bin` 前面时告警（`FOREIGN_SHIM_PRIORITY`）。

推荐：先并存 → `pk install node@22 && pk which node` 验证 → 再决定是否从 rc 里删掉对方的初始化行（这一步由你手动做）。

## 项目锁与 CI

```toml
# pk.toml（入库）
[tools]
node = "22"
npm  = "auto"
```

`pk install` 会生成 `pk.lock`（只写 version/sha256/source，不写 URL → 换镜像不影响锁）。
日常改版本用 `pk use node@X --project`（一条命令同时改清单和锁），只改锁用 `pk use --lock`。
CI 里 `pk install --frozen` 严格按锁安装，清单与锁不一致即非 0 退出（别名也会被拒，必须先钉住）。

### GitHub Actions

```yaml
- uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
- uses: nekoleamo/packnest/.github/actions/setup-pk@18456fbbb495095e79ac1e4fe31985f5691ded27   # 装 pk（版本默认读 scripts/latest，可传 version）；钉 commit（v1.10.0 及更早 tag 无此 action，下个 release 后可改钉 tag）
  with:
    version: 1.10.1
- run: pk install --frozen    # 按 pk.lock 装（会缓存归档目录）
```

## 开发

```bash
make build      # CGO_ENABLED=0 本地构建 ./bin/pk
make test       # 零外网单测
make accept     # 只跑验收用例 TestAcceptance_*
make test-installers  # 安装脚本集成测试（离线，四个安装脚本全套关键路径）
make check      # 14 项门禁（提交前必跑，含行数预算、英文覆盖与问题码契约）
make release    # 6 平台发布包 + provenance.json + sbom.cdx.json + checksums.txt → dist/
make npm-dry    # 只打 npm 包并校验 manifest（不发、不需要凭据）
```

## Agent 接入

agent（pi / Claude / Cursor 等）零门槛使用 pk：先读 [docs/agents.md](docs/agents.md)
（10 命令的 agent 视角口径、退出码 0/1/2/3/4/5 语义、`--json` 字段表、install NDJSON 按 `tool` 分组还原、
四个常见任务样例；英文版 [docs/en/agents.md](docs/en/agents.md)）。
仓库内置 Agent Skills 标准位置的技能 [`.agents/skills/pk/SKILL.md`](.agents/skills/pk/SKILL.md)
（本机 `~/.agents/skills/pk/` 同步一份），pi 等宿主可从工作目录祖先递归发现。

需要 MCP 时用 `pk-mcp`：v1.10.0 起随发布归档与安装脚本安装（与 `pk` 同目录；也可从本仓库 `cmd/pk-mcp` 构建）。它是零第三方依赖的 stdio JSON-RPC server，把 10 个命令直接映射成
`pk_install` / `pk_uninstall` / `pk_use` / `pk_list` / `pk_which` / `pk_mirror` / `pk_doctor` /
`pk_env` / `pk_gc` / `pk_upgrade` 十个 tool，内部子进程调 `pk --json`（与 GUI 同构）。

```bash
pi mcp add pk -- "$(command -v pk-mcp)"   # 或 go build -o bin/pk-mcp ./cmd/pk-mcp
sh scripts/mcp-smoke.sh   # 源码仓库离线协议冒烟（initialize / tools/list / tools/call）
```

## 文档

| 文档 | 内容 |
|---|---|
| [docs/cli.md](docs/cli.md) | **操作手册**：10 个命令全量示例（可直接用于网站发布） |
| [README.en.md](README.en.md) · [docs/en/](docs/en/README.md) | 英文版介绍与文档（CLI 参考、故障排查） |
| [docs/progress.md](docs/progress.md) | 里程碑进度、每轮交付与踩过的坑 |
| [docs/troubleshooting.md](docs/troubleshooting.md) | 故障排查（含与 proto/nvm/mise 共存） |
| [docs/agents.md](docs/agents.md) | **Agent 接入**：agent 视角的 10 命令口径、退出码、NDJSON 分组与 MCP |
| [docs/json-schema.md](docs/json-schema.md) | `--json` v1 契约（字段与问题码） |
| [docs/publishing.md](docs/publishing.md) | 发布渠道（gitee / brew / scoop）、凭据、唯一发布者规则 |
| [docs/verify-1.0.md](docs/verify-1.0.md) | 1.0 前实装验证记录（6 平台矩阵、发现的问题与修复） |
| [docs/providers.md](docs/providers.md) | **外部清单的字段级说明**：`[index]/[artifact]/[checksum]/[layout]/[companions]/[toolchain]` 每个字段的合法值与占位符 |
| [docs/verify-manual.md](docs/verify-manual.md) | 原"需要人工确认"的两项（Windows ARM64 运行时、macOS Gatekeeper 首启）的步骤与通过标准 —— **2026-11-15 起两项都已确认**，内容保留作 CI 挂了时的手动复核清单 |
| [docs/gui.md](docs/gui.md) | **桌面端使用说明**：下载/安装/首次放行、界面与 CLI 命令的对照、故障排查 |
| [cmd/pk-desktop/README.md](cmd/pk-desktop/README.md) | **GUI（可视化补充）**：必须先装 CLI，子进程调 `pk --json`；`--serve` 浏览器形态与 macOS `.app` 打包 |

## 彻底卸载

分两层：**pk 装过的东西**用 pk 自己清，**pk 自己**要用当初安装它的渠道删。

```bash
pk uninstall --all --yes            # 所有运行时 + shim + rc/Path 托管块（保留缓存，可离线重装）
pk uninstall --all --yes --purge    # 连 ~/.packnest 一起删（工具、缓存、台账、配置）
pk uninstall --all --yes --purge --keep-cache   # 只留 cache/，下次装同版本不联网
```

`--all` 会依次：① 删掉台账里每个运行时目录；② 删 `~/.packnest/bin` 里的 shim；
③ 清掉 shell rc 里的 `# >>> packnest >>>` 托管块（Windows 还有**注册表用户 Path** 里的五段目录）；
④ 按"你当初怎么装的 pk"给出删二进制的确切命令（brew / npm / scoop / 脚本）。
不带 `--yes` 只打印计划，什么都不动。

pk 二进制本身（按渠道）：

| 渠道 | 命令 |
|---|---|
| Homebrew | `brew uninstall packnest && brew untap nekoleamo/packnest` |
| npm | `npm uninstall -g packnest` |
| Scoop | `scoop uninstall packnest && scoop bucket rm nekoleamo` |
| curl 脚本（macOS/Linux） | `rm -f ~/.local/bin/pk ~/.local/bin/packnest`（默认 `~/.local/bin`，装了 `--dir` 就用那个目录） |
| iwr 脚本（Windows） | `Remove-Item -Recurse -Force "$env:LOCALAPPDATA\packnest\bin"` |
| 自托管 / 手动 | 删掉那个文件即可 |

脚本装的这两个渠道，`pk` 自己知道装到哪了（安装时写了 `state/install.json`），所以可以一条命令连自己一起删：

```bash
pk uninstall --all --yes --purge --self     # 删运行时 + 缓存 + 配置 + pk 二进制本身
```

`--self` 在 macOS/Linux 上直接删掉进程自己（unlink 正在运行的文件没问题）并收掉空目录；
Windows 上系统不允许删除正在运行的 exe，会打印出要你执行的那条 `Remove-Item`。

**pk 只写 `~/.packnest` 和它自己的托管块**，所以上面的步骤之后不会剩什么。特别地：
`~/.npm` 缓存、`~/.npmrc`、别的版本管理器目录**从来没被动过**，也不需要清理。

## 已知限制

- python 的索引只声明 npmmirror（官方 GitHub 无目录列举接口）；go 的索引只声明官方 `?mode=json&include=all`，拉不到时用 24h stale 缓存
- pnpm 走 registry 平台包 `@pnpm/exe.<os>-<arch>`（真二进制），不再有"启动器首次运行自己下平台二进制"的下载面；平台包上游从 **11.0.0-rc.3** 才发布（pk 的 `min_version` 门槛是 11.0.0），`pk install pnpm@10` 会立即报错并建议 corepack 或 `npm i -g pnpm@10`
- 缓存按内容寻址：`cache/archives/<sha256>.<ext>`（TOFU 表里已知摘要时直接按内容找，同内容跨版本只存一份）；
  `cache/alias/<algo>-<hex>` 记「上游公布的摘要 → 归档」的映射，所以**换一台机器（state 全空）也能只凭
  热缓存 + 一次几 KB 的校验和请求命中归档**，不必先下 50MB（R-CACHE-1，1.8 解决）
- 项目内自动覆盖全局版本需要 direnv（`pk env --project`）；未装 direnv 时 `node` 仍解析到全局默认
- `[companions]` 通用：node→npm 走 engines 反查，其它键按 `bundled|latest-compatible|pinned` 装进宿主的 `<target>`（1.1）；GUI（`pk-desktop`，当前 **1.0.1**，原生界面：纯 Go、无 webview）是 CLI 的补充界面，必先装 `pk`；产物 **5 件**（macOS arm64 / Windows amd64+arm64 / Linux amd64+arm64），带可升级提示、`doctor --fix`、`gc --keep` 与「检查更新」（1.9）

## 许可证

MIT，见 [LICENSE](LICENSE)。
