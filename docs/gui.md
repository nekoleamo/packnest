# 桌面端 `pk-desktop`（GUI）

> **一句话**：CLI 的可视化补充。**必须先装 `pk`**，界面里每个动作都是子进程调 `pk <命令> --json`；
> 它没有自己的台账，也不重复实现升级逻辑：CLI 的升级交给 `pk upgrade --self`，桌面端只替换自己的产物。
>
> **0.12 起界面是原生 UI**（`github.com/egoist/mygo` 的 `ui` 包）：纯 Go、`CGO_ENABLED=0`、
> **不依赖 WebView2 / WebKitGTK**、没有内嵌的 JS 页面，启动即开窗口。0.11.4 的 Wails + Vue3 壳已退役。

- 命令面与契约：`pk --json`（[docs/json-schema.md](json-schema.md)）
- 体检页的「一键修复」：修完会显示"**环境已更新，但当前窗口还没生效**"的提示块，
  按 shell 给出要执行的命令（zsh/bash 的 `source <rc>`、PowerShell 的 `. <profile>`、
  Windows 注册表 Path 则提示重开窗口）并带复制按钮 —— 文案来自 CLI `--json` 的 `reload` 字段（1.8.2）
- 开发/打包/发布细节：[cmd/pk-desktop/README.md](../cmd/pk-desktop/README.md)

## 一、下载与安装

产物挂在**独立 tag** `gui-v<版本>` 下（GUI 与 CLI 版本解耦：CLI 是 `v1.10.1` 时 GUI 是 `1.0.1`），
gitee 与 GitHub 的 releases 页各一份：

```
https://gitee.com/null_593_5354/packnest/releases/tag/gui-v<版本>
https://github.com/nekoleamo/packnest/releases/tag/gui-v<版本>
```

| 平台 | 文件 | 怎么用 |
|---|---|---|
| macOS（arm64） | `packnest-desktop_<版本>_darwin_arm64.app.zip` | 解压得到 `packnest.app`，拖进「应用程序」；**首次打开**去「系统设置 → 隐私与安全性」点「仍要打开」（ad-hoc 签名，没有公证） |
| Windows（amd64 / **arm64**） | `packnest-desktop_<版本>_windows_{amd64,arm64}.zip` | 解压跑 `pk-desktop.exe`；**不需要 WebView2**，也是 GUI 子系统（不会先弹一个黑控制台窗口） |
| Linux（amd64 / **arm64**） | `packnest-desktop_<版本>_linux_<arch>.tar.gz` | 解压跑 `pk-desktop`；只要 GTK3（桌面自带），**托盘**另需 `libayatana-appindicator3`（缺了就是"无托盘、关窗即退"，不会崩） |

macOS 只发 arm64（Apple Silicon）；Intel Mac 需要自己 `make gui-app`（2026-11-12 拍板放弃 intel 产物）。
首次放行这一步**已实测通过**（ad-hoc 签名 → 被拦 → 隐私与安全性点「仍要打开」→ 正常起窗口并读到 CLI），
详见 `docs/verify-manual.md` §3。

> **Linux 桌面：仍没做人工一轮**（口径 §六 兜底，2026-12-06 拍板）。
> 人工五项**只有一轮、且是用户口述**（macOS + Windows，2026-12-07；**当时用的 GUI 版本没记**，
> 所以不等于发布产物的验证 —— 详见 `docs/verify-manual.md`「记录」段）。
> `1.0.1`（2026-12-15 发的当前版）产物上的 #1/#4 复核（起窗口读到 CLI 版本 / 单实例）**尚未做**：本轮走
> 「先发产物与清单、事后补人工」（2026-12-15 拍板），自动化部分（构建 / 签名 / 双源上传 / 线上核对）已全绿；
> `1.0.0` 产物上的同一项也仍未补。
> Linux 的现状是"**能构建、能测、没人工看过**"：五份产物中 **4 份 Windows/Linux 产物由 `make gui-cross` / CI 交叉编译，macOS `.app.zip` 由 `build-macos.sh` 原生构建**；
> **结构断言只在 `make gui-test` 里跑**（对同配置新编译的产物，`cmd/pk-desktop/acceptance_test.go`），
> CI 只交叉编译并上传 artifact、不跑断言 —— 断言对象不是 CI 产出的那批字节。
> 原生界面用 `ui.Tester` 无窗口跑全量验收（`make gui-test`），但**没有 Linux 桌面真机**跑
> `docs/verify-manual.md` §6 的五项（起窗口 / 托盘 / 装卸 / 单实例 / 中文 IME）。
> 因此 Linux 上以下两条**只有代码级保证**：托盘图标（缺 `libayatana-appindicator3` 时降级为"无托盘、关窗即退"）
> 与 IME 中文输入。拿到机器后按 §6 跑一轮，把结论追加到该文件「记录」段，并删掉这段限制。

### 用脚本装（推荐，和 CLI 一样的校验强度）

```bash
# macOS：验 checksums.txt 的 sshsig → 比 sha256 → 解压到 ~/Applications（只写用户目录，永不 sudo）
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]

# Windows（PowerShell 一行，先落盘校验非空再执行）
$f="$env:TEMP\pk-gui-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
```

新版脚本会先检查 `pk` 在不在 PATH 上：**桌面端只是 CLI 的可视化壳，没装 CLI 装了也打不开东西**。

### 渠道现状（需求 R-GUI-1）

| 渠道 | 状态 | 说明 |
|---|---|---|
| 安装脚本（curl / iwr） | ✅ 已提供 | 与 CLI 同一把发布密钥、同一套清单校验；缺清单/缺 `.sig`/缺 `ssh-keygen` 时默认拒绝安装，确认来源可信才可放行：sh 侧加 `--skip-verify`（或设 `PK_SKIP_VERIFY=1`），ps1 侧用 `-SkipVerify`（一行式在 `-File $f` 后可直接加 `-SkipVerify`，也可设 `$env:PK_SKIP_VERIFY=1`；只有旧 `iwr|iex` 形式才传不了开关）；`PK_SKIP_VERIFY` 只接受 `1/true/yes` 或 `0/false/no`（大小写不敏感），其它值直接拒绝继续（sh 退出码 2，ps1 throw）；两侧空白：sh 侧不裁剪（如 `" "` 也 exit 2），ps1 侧先 Trim 再归一（两侧空白会被忽略，`" 1 "` 等同 `1`、`" "` 等同空关） |
| 手动下载 zip | ✅ | 见上面表格；先 `shasum -a 256` 对清单 |
| Scoop | ✅ 已发布（1.0.1，amd64 + arm64） | `scoop install packnest-desktop`（`depends: packnest`，会先装 CLI）；manifest 带 `shortcuts`（开始菜单），GUI 不进 PATH；未签名 exe 首次启动有 SmartScreen 提示。**清单按 `checksums.txt` 里实有的架构声明**，不写空 hash 的架构 |
| **Homebrew cask** | ❌ **不做** | 产物是 ad-hoc 签名（未公证），过不了 Gatekeeper；而 Homebrew 已移除 `--no-quarantine` 并会禁用过不了检查的 cask。要做 cask 的前提是先买 **Developer ID + 公证（$99/年）**，2026-11-14 拍板**不排期** |
| winget | ❌ 不做 | 2026-11-11 已放弃 |

分析全文（含 gitee 1GB 配额测算与拆仓判据）：`~/Documents/Plan/17-包管理器/pn-GUI分发渠道与仓库形态-调研.md`。

同一个 release 里还有 **`checksums.txt` + `checksums.txt.sig`**（CLI 与 GUI 共用一把发布密钥）：
下载后先 `shasum -a 256 <文件>` 与清单比对，再
`ssh-keygen -Y verify -f <allowed_signers> -I release@packnest.dev -n pk-release -s checksums.txt.sig < checksums.txt`
确认清单本身没被镜像站换过。公钥在 `internal/verify/keys/allowed_signers`（与 `pk doctor` 内置的那份同源）。
核对现成的发布用 `sh scripts/verify-release.sh --gui`（版本取自 `dist/gui/latest`，也可 `--version 1.0.1` 指定）。

## 一点五、检查更新（1.9 起，0.12.2 收紧超时）

界面里的「更新」区块同时看 **桌面端** 与 **CLI** 两个版本（它们版本号解耦）：

- **进页自动查**：先跑 `pk upgrade --self --check --json`，CLI 会把探测到的源与延迟带回来
  （`sources[]` 已按延迟排好），GUI 直接沿用这个顺序 —— 国内通常落到 gitee，海外落到 GitHub；
- **升级 CLI**：完全交给 `pk upgrade --self`（渠道判断、验签、原子替换都只有一份实现）；
- **升级桌面端**：GUI 自己下载 → `ssh-keygen` 验 `checksums.txt.sig` → 比 sha256 → 替换
  （macOS 换整个 `packnest.app`，Windows/Linux 换可执行文件），然后提示「退出并重新打开」；
- **渠道分流**：`scoop` 装的 GUI 只提示 `scoop update packnest-desktop`，不自替换；
- 没有 `ssh-keygen` 时（Windows 需安装「OpenSSH 客户端」功能）**拒绝自更新**并提示用安装脚本 ——
  不做"只比 sha256"的降级；
- **超时**：整次检查 20 秒、单个 HTTP 请求 15 秒（0.12.2 起）。超时会明确说"这次请求 20 秒没完成"，
  而不是一直转圈。

## 二、先装 CLI

GUI 启动时会按 `PATH` → 常见安装目录的顺序找 `pk`，并检查它的契约版本（`schema ≥ 1` 且版本够新）。

```bash
# 还没装 CLI 的话（macOS / Linux）
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
# 或 brew install nekoleamo/packnest/packnest

# Windows PowerShell（先落盘校验非空再执行）
$f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
```

找不到时界面顶部会直接给出**当前平台**的安装命令（Windows 是 PowerShell 落盘 `-OutFile` 校验非空再执行的一行，其余是 mktemp 落盘校验非空再 `sh` 的一行——与 README 同口径），旁边有「复制」按钮。装完 CLI 点顶栏「刷新」即可，
GUI 不会自己去下第二份运行时。

## 三、浏览器形态（`--serve`，已冻结）

```bash
pk-desktop --serve                    # 默认 127.0.0.1:7799
pk-desktop --serve --addr 0.0.0.0:7799 --token <随机串>   # 绑非回环地址必须给 token
```

打开 `http://127.0.0.1:7799/` 是**0.11 时代的旧 Vue 页面，0.12 起不再更新**：它和原生界面共用同一套
`/api/*` 与同一个装配层，但**排版与功能以原生界面为准**。留着它只为两种情况：窗口起不来的机器、远程排障。
远程使用时访问 `/api/*` 要带 `?token=` 或 `Authorization: Bearer <token>`。

## 三点五、界面语言与开机自启

- **语言**：顶栏 `中文 / EN` 切换，首次按系统语言猜一次，之后记在偏好文件里
  （macOS `~/Library/Application Support/packnest/gui.json`、Linux `~/.config/packnest/gui.json`、
  Windows `%AppData%\packnest\gui.json`），重开仍是上次那个。主题三态（跟随系统 / 浅 / 深）同样记这里。
  界面文案是 GUI 自己的；**CLI 的输出（体检问题、安装日志）仍然是中文** —— 这是刻意的：`--json` 才是机器接口，
  人类文案只维护一份，避免两边漂移。
- **开机自启**：设置里一个开关，**默认关**。打开后只写**用户级**条目：
  macOS `~/Library/LaunchAgents/packnest-desktop.plist`、Windows `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`、
  Linux `~/.config/autostart/packnest-desktop.desktop`；关闭只删自己写的那一条，不碰别人的同类条目。

## 四、界面与 CLI 命令的对照

| 界面 | 实际调用 | 说明 |
|---|---|---|
| 已装工具表 | `pk list --json` | 版本、大小、`weak`/未校验/npm 徽标、`source`（内嵌/外部清单）；行尾「⋯」菜单里是设为默认 / 复制路径 / 卸载 |
| 可升级提示 | `pk list --json` 的 `outdated[]` | **只读 24h 索引缓存，不联网**；没缓存就不提示。点「升级」= `pk install <工具>@latest` |
| 设为默认 / 卸载 | `pk use` / `pk uninstall --yes` | 卸载前界面自己弹确认；退出码 5（另一个 pk 在跑）会提示稍后重试 |
| 可装版本 / 版本选择 | `pk list --available --json`、`pk list <工具> --json [--all]` | 全部版本 + 本地过滤 |
| 安装队列 | `pk install <spec> --json` | NDJSON 事件流；每行进度吃 `progress.bytes_done/bytes_total` |
| 镜像档 | `pk mirror list/use/probe --json` | 探测结果缓存 6h；写 `~/.npmrc` 的按钮背后是 `pk mirror write`（先备份、只增不改） |
| 体检 | `pk doctor --json [--globals] [--probe]` | `--probe` 用当前 node 的 `process.dlopen` 试加载 `.node`（只加载二进制、不跑包代码） |
| 一键修复 | `pk doctor --json --fix` | 只修 PATH 托管块与 pk/packnest 入口，其余问题只报不改；修完把 `fixed[]` 逐条显示 |
| 回收 | `pk gc --json [--keep N]` | GET = 预演、POST = 真删；`--keep N` = 每个工具保留最近 N 个版本 |
| `which` / `env` | `pk which --json`、`pk env --json [--project]` | 只读，用来回答"这个 node 是哪来的" |

## 五、故障排查

| 现象 | 原因 / 处置 |
|---|---|
| 顶部显示"找不到 pk"（没装 CLI） | 先装 CLI（见上面「二、先装 CLI」的落盘校验非空一行式：sh 与 Windows PowerShell 两版都在该节） |
| 顶部显示"找不到 pk"（装了但不在 `PATH`） | `pk env --write` 后重开窗口；也可以把 GUI 和 `pk` 装在同一个 bin 目录 |
| "另一个 pk 正在运行" | CLI 退出码 5（`state/lock` 被占用）：等当前安装/卸载结束 |
| 404 / 401 | `--serve --addr` 绑了非回环地址却没给 `--token`：加 `--token <随机串>`，或在浏览器带上 token |
| macOS 提示"无法验证开发者" | ad-hoc 签名：系统设置 → 隐私与安全性 → 「仍要打开」一次即可 |
| **点「退出」后进程还在**（托盘图标还在、活动监视器里还有 `pk-desktop`） | 0.12.0 的 bug：`OnClose` 为了"关窗收进托盘"把退出也拦掉了。**升到 0.12.1+**。新版还带 3 秒兜底：正常退出流程走不完会强制结束 |
| **首次打开时列表只显示两三行、过几秒才补全** | 0.12.0 的 bug：列表嵌在外层滚动容器里，第一帧按估算高度只画了几行。**升到 0.12.1+** |
| **「检查更新」一直转圈** | 0.12.1 及更早没有给自更新请求设上限（源被墙时会一直等）。**升到 0.12.2+**：整次 20 秒、单请求 15 秒，超时会明确提示 |
| Windows 双击后弹一个黑色控制台窗口 | 0.12.0 的 exe 是控制台子系统。**升到 0.12.1+**（`-H windowsgui`） |
| **点「升级界面」确认后没有任何反应** | 0.12.2 及更早：升级过程不显示阶段/进度，失败只弹一条 4 秒 toast。**升到 0.12.3+**：页面上有「下载 …」阶段文字 + 百分比 + 进度条，结束后结果留在页面上（成功会说"重开窗口生效"，失败给原因 + 复制按钮） |
| **点任意「复制」按钮，程序直接消失** | 0.13.0 的 bug：`copyText` 在有窗口的分支里调用了自己，栈溢出把整个进程带走了（无窗口的测试路径走另一分支，所以当时没测出来）。**升到 0.14.0+** |
| **安装队列点「开始」什么都不装**（每行都停在 wait） | 0.13.0 的 bug：队列用异步的 `Window.Update` 投递"取下一条"，投递完立刻读结果恒为空，循环第一次就退出了。**升到 0.14.0+** |
| **「升级界面」成功后再点一次又下载一遍** | 0.13.0 的 bug：替换完成后没把 `update_available` 降下来，`Restart` 分支永远走不到。**升到 0.14.0+**（成功后提示「托盘 → 退出 → 重新打开」） |
| Linux 托盘图标不出现 | 缺 `libayatana-appindicator3`：装上就有；没有托盘时关窗口会直接退出（不会崩） |
| 界面显示旧版本号 | 桌面端版本是编译进去的：换版本要重装 GUI；CLI 版本看界面顶部 `CLI x.y.z` |

## 五点五、GUI 1.0 契约（不再破坏性改）

1.0.0 起，下面四件事属于**发布契约**：`1.0.x` 只修 bug，不动它们；要改就是大版本（或先加到 `schema:2` 并保留兼容读）。

| # | 契约 | 具体取值 |
|---|---|---|
| C1 | 偏好文件 | `gui.json`（macOS `~/Library/Application Support/packnest/`、Linux `~/.config/packnest/`、Windows `%AppData%\packnest\`）里的 `schema`/`theme`/`lang`/`page`；**字段只增不改** |
| C2 | 单实例与浏览器形态 | 占住 `--addr`（默认 `127.0.0.1:7799`）实现单实例，第二个实例报「已经有一个 packnest 界面在运行**或端口被占用**」并给出 `--addr` 换端口的下一步；同地址就是 `--serve` 的浏览器形态，`/api/*` 认 `?token=` 或 `Authorization: Bearer`，**并且从 0.14.0 起拒绝跨源请求**（`Origin` 必须是本机 Host、`Sec-Fetch-Site: cross-site` 直接 403；curl/脚本不受影响） |
| C3 | 自更新路径 | `scripts/latest-gui` 取版本 → 下载产物 → `ssh-keygen -Y verify` 验 `checksums.txt.sig` → 比 sha256 → macOS 换整个 `packnest.app`（不是 `.app` 的扁平二进制换文件）、Windows/Linux 换可执行文件 → 提示「托盘 → 退出 → 重新打开」；换代期间点退出会等替换收尾再退；scoop/brew 渠道只提示不自替换；**只在发布矩阵的 5 个平台提示可升**（Intel mac 等自建产物不提示，避免点了 404） |
| C4 | 安装位置 | 偏好只在 App 配置目录；开机自启只写**用户级** `~/Library/LaunchAgents/packnest-desktop.plist`、`HKCU\Software\Microsoft\Windows\CurrentVersion\Run`、`~/.config/autostart/packnest-desktop.desktop`，关闭只删自己那条 |

配套的 `gui.json` 版本策略：

- **老文件**（1.0 之前没有 `schema` 字段）照旧读，下次回写补上 `"schema": 1`；
- **读到更高的 `schema`**（比如用新版 GUI 后降级）→ 按默认值运行、**本会话不回写**、文件原样保留，只在日志里说明一句 —— 降级不能把新格式的偏好毁掉。

GUI 依赖的 CLI 侧契约是 `pk --json` 的 `schema ≥ 1`（见 [json-schema.md](json-schema.md)），两侧都只增不改。

## 六、卸载

GUI 自己只是个可执行文件，删掉即可；它装的运行时都在 `~/.packnest` 里，统一走 CLI：

```bash
pk uninstall --all --yes            # 清运行时不删 pk
pk uninstall --all --yes --purge    # 连 ~/.packnest 一起删
```
