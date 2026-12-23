# 人工确认项（2026-11-15 起**已全部自动化**）

> **2026-11-15 更新**：
> - 第 1 项 **Windows ARM64 运行时已自动化** —— GitHub 提供公共 arm64 Windows 托管 runner
>   （标签 `windows-11-arm`，public preview 期对**公开仓库免费**），`smoke.yml` 加进矩阵后
>   实测通过：`packnest v1.8.1 (…, windows/arm64)`、装 node@22.23.5 + pnpm@12.21.0、
>   PowerShell 里 `.cmd` 分派正常、卸载零残留。
> - 第 3 项 **macOS Gatekeeper 首启已确认通过**（用户实操，见文末记录）。
>
> 本文保留各步骤，作为"CI 挂了怎么手动复核"的清单。

> 出处：`docs/progress.md` 的「剩余项」表。这两项**不是没做**，而是没有可信的自动化环境：
> 无公共 ARM Windows runner、Gatekeeper 首启只能由真人点。
> 下面每条都写了"怎么做"和"通过的标准"，做完把结论追加到本文件末尾。
>
> **2026-11-13 更新**：原来第 2 条「Windows `.cmd` shim 被 PowerShell 调用」已自动化 ——
> `smoke.yml` 新增 Windows 专属 `pwsh` 步骤，真 PowerShell 调 `pk.cmd` / `packnest.cmd` /
> `node.cmd` / `npm.cmd` 并断言输出，再走零残留卸载（首次运行即通过：`pk.cmd --version ->
> packnest v1.3.1 (windows/amd64)（v1.4.0 起同样通过，v1.5.1 复测通过）`、`node.cmd -v -> v22.23.5`、`npm.cmd -v -> 12.2.2`）。
> 下面保留原文，作为"如果 CI 挂了怎么手动复核"的步骤清单。

## 1. Windows ARM64 运行时（✅ 已自动化，2026-11-15）

**现状**：`smoke.yml` 矩阵里的 `windows-11-arm` 就是 ARM64 Windows 托管 runner
（GitHub `windows-11-arm`，public preview 期对公开仓库免费；私有仓库会直接失败）。
它跑完整的用户路径：从 gitee 取 `packnest_<ver>_windows_arm64.zip` → 装 → `pk install node@22` →
PowerShell 里 `pk.cmd` / `node.cmd` → 零残留卸载。

**为什么曾只能人工**：2026-11 之前 GitHub 没有公共 ARM Windows runner（下面留作手动复核步骤）。

**怎么做**（任意一台 ARM64 Windows 11 机器，PowerShell 7）：

```powershell
iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -OutFile install.ps1
pwsh -NoProfile -File install.ps1 -DryRun      # 先看它解析出的平台是不是 windows-arm64
pwsh -NoProfile -File install.ps1
pk --version                                    # 期望：packnest v<版本> (…, windows/arm64)
pk doctor                                       # 期望：ok:true，无 SHIM_MISSING / LEDGER_*
pk install node@22
node -v
pk uninstall --all --yes --purge
Test-Path $env:PK_ROOT                          # 期望：False（零残留）
```

**通过标准**：`--version` 显示 `windows/arm64`；`pk install node@22` 成功且 `node -v` 正常；
`uninstall --all --purge` 后 `PK_ROOT` 目录消失、用户 Path 里的 packnest 条目被清掉。

## 2. Windows `.cmd` shim 被 PowerShell 调用（✅ 2026-11-13 已自动化，见文首说明）

**自动化位置**：`.github/workflows/smoke.yml` 的 `Windows：PowerShell 调 .cmd shim` 步骤
（`shell: pwsh`，装完 node 后逐个调 `pk.cmd` / `packnest.cmd` / `node.cmd` / `npm.cmd`）。
**手动复核为什么仍需这份清单**：本地 git-bash 不认 `.cmd` 分派，CI 挂了时要有人真机确认。

**怎么做**（amd64 Windows 即可）：

```powershell
pk install node@22
Get-Command npm                                 # 期望：npm.cmd，路径在 <PK_ROOT>\bin
npm --version
npm config get registry                         # 期望：当前镜像档的 registry
npm i -g pnpm
pnpm --version                                  # 全局包 bin 也能从 PATH 找到
pk doctor --globals                             # 期望：没有 GLOBAL_* warn
```

**通过标准**：`npm`/`pnpm` 都能直接执行（不需要 `npm.cmd` 后缀），`npm config get registry` 走镜像档；
`pk doctor --globals` 无 `GLOBAL_ENGINES_UNMET` / `GLOBAL_NATIVE_ABI`。

## 3. macOS Gatekeeper 首启

**为什么只能人工**：产物是 **ad-hoc 签名**（2026-11-12 拍板不做 Developer ID / 公证），
首次打开必须由用户在「隐私与安全性」里放行一次；这一步没有 API 能自动化。

**怎么做**（任意一台**没装过**的 Mac）：

```bash
# 从发布页下载 GUI（gui-v*，只发 Apple Silicon）
VER=$(cat scripts/latest-gui)          # 版本号只认这一处（make sync 盯着它，别手写死）
curl -LO "https://gitee.com/null_593_5354/packnest/releases/download/gui-v${VER}/packnest-desktop_${VER}_darwin_arm64.app.zip"
unzip -q "packnest-desktop_${VER}_darwin_arm64.app.zip"
spctl -a -vvv -t exec packnest.app ; echo "退出码=$?"   # 期望：rejected（ad-hoc）
open packnest.app                                      # 期望：弹"无法验证开发者" → 系统设置里放行 → 再次 open 能起窗口
```

同时确认 CLI 一侧（用户主路径）：

```bash
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
pk --version      # brew/脚本装的 CLI 不在 Gatekeeper 管辖内（未签名二进制 + 无 quarantine 属性时可直接跑）
```

**通过标准**：`spctl` 判 rejected（符合 ad-hoc 预期，不是 bug）；放行一次后 GUI 能正常起窗口、
能读到 CLI（顶部显示 `CLI <版本> · <路径>`）；CLI 用脚本装完直接可用。

## 4. Windows 首次运行（只能人工）

**为什么只能人工**：`pk-desktop.exe` 是 GUI 子系统（`-H windowsgui`），行为只有在真机上双击才看得见；
agent 只能静态核对 PE 头 `subsystem=2`。

**怎么做**：

```powershell
# 解压 gui-v* 的 windows zip，然后**双击** pk-desktop.exe（不要从 PowerShell 启动）
#   · 期望：直接出窗口，**没有任何黑色控制台窗口**
#   · 期望：任务栏/Alt-Tab 里是 packnest 的图标（不是白图标）
#   · 期望：先装好的 CLI 能被读到（顶部显示 CLI 版本 + 路径）
```

**通过标准**：不弹控制台；窗口出得来；托盘图标可见；点托盘「退出」后**任务管理器里没有残留进程**。

## 5. 退出行为（三平台，0.12.1 起）

| 操作 | 期望 |
|---|---|
| 点窗口关闭按钮 | 窗口消失 → 托盘图标还在（0.11 时代就是这样，故意保留） |
| 托盘菜单「退出」 | 窗口、托盘、**进程全部结束**（0.12.0 的 bug：进程留在后台） |
| macOS ⌘Q / Windows 任务管理器结束任务 | 同上，进程结束；偏好文件已落盘 |

**通过标准**：`pgrep -f pk-desktop`（或任务管理器）里没有残留；再打开时主题/语言/上次的页都还在。

## 6. GUI 1.0 · H4 三平台真机五项（人工，一次性）

**为什么要人**：窗口真的能开、托盘图标真的在、IME 中文真的输得进去 —— 这三件事没有可信的自动化环境
（`ui.Tester` 是无窗口渲染；CI 没有桌面会话）。其余能自动化的部分下面都标了"可自动"。

**前置**（每平台都从**发布产物**开始，不是本地 `make gui`）：

```bash
sh scripts/verify-release.sh --gui --version "$(cat scripts/latest-gui)"   # 可自动：产物齐全 + 签名清单一致（本地 mac 即可跑）
                                                     # 版本号必须用 --version 传，脚本不认位置参数（会报「未知参数」退 2）
```

装法见 `docs/gui.md` 的「下载与安装」。装完先在终端确认 CLI 在位：`pk --version`。

### 五项（逐条勾）

| # | 做什么 | 通过判据 | 可自动部分 |
|---|---|---|---|
| 1 | 用**发布产物**装一遍，起窗口 | 窗口出得来；顶部读到 `CLI x.y.z` + 路径；没有控制台窗口（Windows） | 产物与签名：`verify-release.sh --gui` |
| 2 | 装一个 node → 卸载 | 安装队列走完、`pk list` 能看到、卸载后目录干净（`pk doctor` 无 `LEDGER_*`） | 逻辑：`make accept`（无窗口） |
| 3 | 托盘图标出现；关窗收进托盘；托盘点「退出」 | 关窗窗口消失但托盘还在；点退出后**进程真的没了**；再开时主题/语言/上次的页都还在 | 退出流程：`PK_GUI_SMOKE=quit`（见下） |
| 4 | 再起一个实例 | 必须报「已经有一个 packnest 界面在运行（…）」而不是开出第二个窗口 | 单实例逻辑：`TestAcceptance_GUI2_TrayAndSingleInstance` |
| 5 | 安装队列的输入框**输一次中文** | IME 组合输入正常上屏；回车只发一次、不会把拼音上屏后重复提交 | 无（IME 只能人工） |

**第 3 项的"可自动"写法**（三平台通用，起窗口后自己走一遍退出）：

```bash
# macOS（.app 里）
PK_GUI_SMOKE=quit open -a packnest        # 或先 export 再双击
# Windows（PowerShell）
$env:PK_GUI_SMOKE="quit"; .\pk-desktop.exe
# 退出后确认没有残留进程：
pgrep -f pk-desktop          # macOS / Linux，期望空
tasklist | findstr pk-desktop  # Windows，期望空
```

**第 1 项的另一条硬证据**（Windows 不需要人看）：zip 里的 `pk-desktop.exe` 必须是 GUI 子系统 ——
`make gui-test` 会解 PE 头断言 `subsystem=2`。

### 记录（跑完把结论追加到本文件末尾的「记录」段）

```
### <日期> 第 6 项 H4 · <平台> ✅/❌
平台/版本：macOS 15.x (Apple Silicon) / Windows 11 24H2 (amd64|arm64) · GUI <ver>（gui-v<ver>）· CLI <ver>
来源：发布产物（gui-v<ver>，双源） / Scoop（若走渠道装，需另记）
五项：#1 ✅ #2 ✅ #3 ✅ #4 ✅ #5 ✅
失败点与诉求：<没有就写"无">
```

**Linux 兜底口径**（口径 §六允许）：没有 Linux 桌面真机时按下面三条收口 ——
① CI 构建产物齐全（`make gui-cross` 交叉编译五份，结构断言在那之前由 `make gui-test` 对新编译的等价产物跑过）；
② `PK_GUI_SMOKE=quit` 在有桌面的机器上跑过（挂在 CI 或人工各一次）；
③ 文档写明「Linux 桌面未做人工一轮」，且**不把 CI 说成做过断言/冒烟**（CI 只交叉编译、不跑断言，见 `docs/gui.md`）。

**当前状态（2026-12-07）**：① 在 mac 上成立（本机 `make gui-cross` 交叉编译五份产物）；
② `PK_GUI_SMOKE=quit` 已在 mac 本机真跑（GUI 0.15.0 源码构建，见文末 2026-12-06 条）；Windows 侧未跑——
目前**没有**带桌面的 CI runner，`make gui-test` 的无窗口验收（`ui.Tester` 渲染）**不等于**真窗口退出冒烟，两件事别混用；
人工五项：**macOS + Windows 已由用户执行并报告全部通过**（2026-12-07，见文末「记录」；未留档细节）。
Linux 侧既无桌面又无桌面的 CI runner，所以只做到"构建产物齐全"，
限制声明已写进 `docs/gui.md` 与 `docs/en/gui.md` 的下载章节（>>> Linux 桌面：仍没做人工一轮）。
补跑条件：任一 Linux 桌面机器（GNOME/KDE 均可），装 `libayatana-appindicator3` 后按上表跑五项。

## 记录格式

```
### <日期> 第 N 项 ✅
平台/版本：Windows 11 ARM64 (24H2) · pk 1.1.0
结果：全部通过 / 失败点与诉求
```

## 附：已确认的自动化覆盖（不需要人工）

- 6 平台产物结构与静态链接：`make release` + `make verify-release`（本地 mac）
- Linux/macOS 三平台真机装一遍 + 卸载零残留：`smoke.yml` 5 个 runner
- `install.ps1` 的语法与 `-DryRun` 分支：`smoke.yml` 的 windows 步骤（PowerShell 7 解析）
- GUI ↔ CLI 的 `--json` 契约：`ci.yml` 的 `gui-contract` job（真 `pk`）

## 记录

### 2026-12-15 第 6 项 H4 · `gui-v1.0.1` 发布（人工项待补）⏸
平台/版本：GUI **1.0.1**（`gui-v1.0.1`，双源 5 产物 + `checksums.txt` + `.sig`）· CLI 1.9.3（本轮未重发）
已做的自动化：本机交叉编译五份 → `scripts/lib/sign.sh` 签 `dist/gui/checksums.txt` →
gitee（7 个附件全 201）+ GitHub 上传 → `sh scripts/verify-release.sh --gui` 对 **gitee 与 GitHub 各跑一轮**，
5 产物均 OK 且 sshsig 验签通过。
**未做**的人工项：#1 起窗口读到 CLI 版本、#4 单实例（本轮拍板“先发产物与清单、事后补记录”）；
#2 装/卸、#3 托盘与退出、#5 IME 中文也未在新版本上重跑。
补跑口径（macOS 本机，约 2 分钟）：解开 `packnest-desktop_1.0.1_darwin_arm64.app.zip` → 首次“仍要打开”→
确认顶栏读到 `CLI 1.9.3 · <路径>`（#1）→ 已开着时再 `open` 一次，确认**不起第二个窗口**而是旧窗口置前（#4）。
跑完把本条改成 ✅ 并补上平台/系统版本。
### 2026-12-07 第 6 项 H4 · 五项人工验证（用户执行）✅
平台/版本：macOS + Windows（用户本机；具体系统大版本未记录）
结果：**五项全部通过**（①装产物起窗口 ②装/卸 node ③托盘与退出 ④单实例 ⑤IME 中文），失败点与诉求：无
结论来源：**用户口述**，未逐项留档 —— 不是我在本文件跑出来的证据；可自动化的对应项在
`make gui-test` / `verify-release --gui` / `PK_GUI_SMOKE=quit`（见上文本条 §6 表格与 2026-12-06 第 3 项记录）。
待补：验证时用的 GUI 版本没记。`gui-v0.15.0` 之后到 `gui-v1.0.0` 之间有真实代码改动（i18n 切换、自升级 apply、
视图与覆盖），两者**不等价**；发版后建议在 `gui-v1.0.0` 发布产物上只复核最便宜那两项（#1 起窗口读到 CLI 版本、#4 单实例），
把日期补进本段即可。（2026-12-15 更新：复核对象改为 `gui-v1.0.1`，两项**仍未做**，见文首同日记录条。）

### 2026-12-06 第 3 项（退出流程）✅ · 仅 macOS 本机、非发布产物
平台/版本：macOS（Apple Silicon）· GUI **0.15.0**（源码 `make gui` 出来的 `bin/pk-desktop`，不是 .app）· CLI 1.9.2
结果：`PK_GUI_SMOKE=quit ./bin/pk-desktop` → 1.5s 后自己退出，退出码 0，`pgrep -f pk-desktop` 无残留。
备注：
- 首跑时退出走的是「5s 兜底强制结束」日志分支：冒烟代码从 goroutine 直接调 `mygo.App.Quit()`，退不掉。
  已改成 `gui.onMain(quit)` 回到主线程，复跑干净退出（这条修复本身也说明「靠兜底退出」不等于「退出流程通」）；
- 这条**只覆盖第 3 项的退出流程**，第 1/2/4/5 项（起窗口读版本、装/卸、单实例、IME）仍需按上表人工跑；
- 0.11.2 那条记录是 Wails 时代的，换壳后的**完整五项**仍待重跑。

### 2026-11-15 第 3 项 ✅
平台/版本：macOS（Apple Silicon）· GUI **0.11.2**（`gui-v0.11.2`，ad-hoc 签名）· CLI **1.8.1**
结果：**通过**。首次 `open packnest.app` 被 Gatekeeper 拦下（"无法验证开发者"），在
「系统设置 → 隐私与安全性」点「仍要打开」后正常起窗口，界面能读到先装好的 CLI
（顶部显示 `CLI 1.8.1 · <路径>`），装/切/卸载等操作都走 CLI 正常完成。

备注：
- `spctl -a -vvv -t exec` 判 `rejected` 是**符合预期**的（ad-hoc 签名未公证），不是 bug；
- 这次**没有**记录具体 macOS 大版本；后续若要写进发布说明，补一句系统版本即可；
- ⚠️ 这条记录是 **0.11.2（Wails + Vue）** 时代的；0.12 起界面是 mygo 原生 UI（无 webview），
  ad-hoc 签名与首启放行流程不变，但换壳后**应当按 0.12.x 重跑一次**再引用；
- 由此**不能**推出"可以做 Homebrew cask"：cask 的准入要求是 Gatekeeper 默认放行（Developer ID + 公证），
  与"手动放行一次能用"是两件事（见 `docs/gui.md` 的渠道表）。
