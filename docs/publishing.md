# 发布指南（gitee / brew tap / scoop / 官网）

> npm 分发渠道已于 **2026-11-11 停用**（原因见文末「为什么不再发 npm」）。
> 现在的发布链路只有一条：**本机**构建 → gitee release → 渠道清单（brew tap / scoop bucket）。

## 一、唯一发布者：只在这台机器发

**发布者只能有一个。** 0.8.0 / 0.9.0 都因为「本机 + GitHub Actions 同时发布」出了事：

| 谁来构建 | darwin_arm64 的 sha256（0.9.0 实测） |
|---|---|
| 本机 macOS（= gitee 上真正被下载到的文件） | `5b8bdf5a…` |
| GitHub Actions ubuntu | `8cc7f131…` |

同一份源码、同一套 checksums 口径，**两台机器构建出的 tar.gz/zip 字节不同**（gzip/zip 实现差异），
于是同一个版本存在两套 sha256；而 gitee 的 `attach_files` 对同名文件**不替换**，
最后就是「tap 里的 hash ≠ 用户下载到的文件」→ `brew install` 报 `reports different checksum`。

现行规则：

- 云端 CI 只保留 `pages.yml`（官网）与 `gitee-mirror.yml`（代码/tag 镜像），**不再发布任何产物**；
- 旧的 `npm-publish.yml` 已删除（它既是 npm 发布，也是云端 gitee/tap 发布的来源）；
- 仓库变量 `PUBLISH_TAPS` / `PUBLISH_GITEE` 置为 `false`（历史遗留，现已无对应 job）。

## 二、凭据放哪儿（AI 不读凭据）

- 文件：`~/.pi/agent/local/secrets.env`（`chmod 600`，模板见 `packaging/secrets.env.example`）；
- 需要的键：`GITEE_TOKEN`（上传 release 用，勾 projects / releases 权限）；
- 推 brew tap / scoop bucket 走 `gh`（自己的 keyring），不需要额外 token；
- **凭据围栏**：AI 读这个文件会被直接拒绝，脚本在子进程里读到内存，日志只打「用了哪个来源」。

## 三、发布流程（照着做）

```bash
cd ~/Documents/Working/packnest

make check                              # ① 14 项门禁（含 make loc 行数红线）
make release                            # ② 6 平台产物 + checksums.txt → dist/v<ver>/
sh scripts/release-gitee.sh             # ③ 上传 gitee release（凭据只在本机）
make github-release                     # ③b 同步 GitHub Releases（海外主源，gh 自带凭据）
make verify-release                     # ④ 把线上产物拉回来对 checksums.txt（必跑）
# ⑤ 仓库里改版本号 → commit → tag → push（两个远端 + tag）
make publish-manifests                  # ⑥ verify-release → gen-manifests → release-taps（自带线上核对）

# ⑦ GUI（可选，独立 tag gui-v<ver>；见「五点五」）
make gui-test                           # 先跑 GUI 契约测试（用真 bin/pk 校验 --json）
PK_SIGNING_KEY=~/.packnest-signing/pk-release-2026 sh scripts/release-gui.sh
#    版本号取自 cmd/pk-desktop/main.go 的 guiVersion（--version 只在与之**完全相同**时才接受，
#    不一致或取不到就 exit 2，且发生在构建/写 scripts/latest-gui **之前**）
#    0.12 起纯 Go 原生界面：mac/win/linux **五份产物都在本机构建**（mac .app.zip + win/linux 各 2 份，不再需要 CI 的 --from-dir）
#    重发同一个 tag 必须加 --republish（详见「五点六」）
#    旧做法（仅存档）：gh run download <run-id> -n gui-all -D /tmp/gui && \
#                      sh scripts/release-gui.sh --from-dir /tmp/gui
```

**顺序不能乱**：清单里的 sha256 必须指向**已经发布**的那批产物。`make publish-manifests` 依赖
`verify-release`，而 `release-taps.sh` 自己推之前也会跑一次线上核对（`PK_SKIP_LIVE_CHECK=1` 可跳过并打印提示，
仅用于 `make publish-manifests` 在 `verify-release` 已校验后的重复下载场景）——清单与线上不一致时**拒绝推送**。

发布后自检：

```bash
brew uninstall packnest && brew install nekoleamo/packnest/packnest   # 清缓存再装，验证 tap 与产物一致
pk --version
```

## 三点五、GitHub Releases（海外主源，和 gitee 同一批产物）

```bash
make github-release      # 用 gh 把 dist/v<ver>/ 的 6 产物 + checksums.txt 同步到 GitHub Releases
```

为什么要有：gitee 对**海外数据中心 IP 常返回 404**（GitHub Actions runner 实测），海外用户也慢；
`smoke.yml` 因此改从 GitHub Releases 取产物。产物仍是本机构建的同一批文件，**唯一发布者规则不变**。

海外/CI 安装（GitHub Releases 没有 `latest` 资产，必须显式带 `--version <ver>`）：
`sh scripts/install.sh --base https://github.com/nekoleamo/packnest/releases/download --version <ver>`

⚠️ 两个实测踩过的坑（2026-11-13，v1.3.1）：

- **release 不能停在 draft**：`/releases/latest` 看不到 draft，`smoke.yml` 会退而安装**上一个版本**
  （v1.3.1 的 smoke 因此装了 v1.3.0）。`release-github.sh` 现在建完强制 `--draft=false`；手动建 release 后
  务必确认 `gh release list` 里没有 `Draft`。
- **别删已经发过产物的 tag**：gitee 的 release 附件挂在 tag 上，删 tag 会让所有附件 404
  （1.3.1 挪 tag 到修好的提交后就是这样）。正确做法是**重跑** `sh scripts/release-gitee.sh` 重传附件。

## 三点七、发布签名（1.7 起）

产物清单可以签 sshsig，客户端（`install.sh` / `install.ps1` / `install-gui.sh` / `install-gui.ps1`）在比 sha256 之前先验签。
**默认 fail-closed**：缺 `.sig`、或本机缺 `ssh-keygen` / 脚本未内置公钥导致无法验签时，安装脚本
拒绝安装并提示（sh 侧 `exit 4`；ps1 侧是未捕获 throw，`$?` 非 0，没有退出码 4）——只有显式 `--skip-verify`（ps1 是 `-SkipVerify`）或 `PK_SKIP_VERIFY=1` 才跳过签名与 sha256 校验（不再校验任何完整性，并打印显式警告）。
`verify-release.sh` 同样把缺 `.sig` 与无法验签算核对失败（旧版的“兼容期正常/跳过”已删除）。

```bash
make release                                            # 6 归档 + provenance.json + sbom.cdx.json + checksums.txt
PK_SIGNING_KEY=/Volumes/usb/pk-release-2026 sh scripts/sign-release.sh
sh scripts/release-gitee.sh && sh scripts/release-github.sh
make verify-release                                     # 缺 .sig 或无法验签即核对失败（fail-closed）
```

**顺序不能换**：`provenance.json` / `sbom.cdx.json` 必须在 `checksums.txt` **之前**生成
（`make release` 里已排好），否则它们的 sha256 进不了清单，签名就覆盖不到它们。

规则（细节见 `~/Documents/Plan/17-包管理器/pn-1.7-产物签名-方案.md`）：
- **私钥离线**，只在发版时临时挂载；签名必须人工触发（自动签等于没签）。
- 只签 `checksums.txt`（覆盖清单里的每一件），产物变 **10 件**：6 归档 + `provenance.json` +
  `sbom.cdx.json` + `checksums.txt` + `checksums.txt.sig`。
- `provenance.json` 记 commit / tag / Go 版本 / 平台 / ldflags / 可重复构建基准 / 构建者 / 模块数
  （**没有时间戳**：同一 commit 重跑一次必须字节一致，否则清单一变，已发布版本的 sha256 就永远对不上）。
- `sbom.cdx.json` 是 CycloneDX 1.5（`go list -m all` 的全部模块 + purl），`trivy sbom` 等工具可直接解析。
- GUI 产物走同一个签名函数（`scripts/lib/sign.sh`），自己一份 `checksums.txt` + `.sig`；
  签名统一在**本机**做，CI 只产二进制、不碰私钥。
- 公钥要同时写进**六处**（`make keys` 门禁逐处核对，清单以 `tools/keys-sync.sh` 为准）：
  `internal/verify/keys/allowed_signers`、`scripts/install.sh` 的 `ALLOWED_SIGNERS`、
  `scripts/install.ps1` 的 `$AllowedSigners`、`scripts/install-gui.sh` 的 `ALLOWED_SIGNERS`、
  `scripts/install-gui.ps1` 的 `$AllowedSigners`、`cmd/pk-desktop/internal/update/allowed_signers`（GUI 自更新器）。
- 轮换时 allowed_signers 最多留两把（当前 + 下一把），先发带新公钥的版本，下一版才用新钥签。
- **备份**：可以用 Time Machine 等自动备份防丢失，但备份盘常连且未加密时，本机被接管就多了一条读私钥的路径；
  至少勾选「加密备份」，或把私钥排除出自动备份、只留一份离线冷备。半年做一次恢复演练（恢复 → 签一份清单 → 验签通过）。
- **撤销要清历史**：TM / 快照 / 云盘版本历史会留旧私钥副本。轮换或泄露处置后要一并删掉含旧钥的快照，
  否则六处公钥都删了，旧私钥仍能签出看起来合法的清单。
- **brew / scoop 不验签名**（只认清单里的 sha256），这是渠道能力边界，别在文档里承诺覆盖。
- **发版时顺手记下 `scripts/install.sh` 的 sha256**（**按 tag 取，不是工作树**：`f=$(mktemp) && curl -fsSL "https://gitee.com/null_593_5354/packnest/raw/v<ver>/scripts/install.sh" -o "$f" && [ -s "$f" ] && shasum -a 256 "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]`；或直接跑 `sh packaging/setup-pk/publish.sh`，它在**官方 packnest 仓库的 clone 内**按本地 `v<版本>` tag 现算（不在 clone 内 / origin 不是官方仓库 / 本地缺该 tag 都 `exit 3`，需先 `git fetch --tags`；也可 `--version <ver> --sha256 <值>` 显式指定）并设仓库变量）：CI 侧用它做版本 pin
  （`packaging/setup-pk` 的 `installer-sha256` 输入），这样"执行的安装脚本"和"发布的产物"都能被独立核对。
  发布 `nekoleamo/setup-pk` 重打 `v1` 后必须把 `.github/workflows/ci.yml` 里 `setup-pk` v1 白名单的 `want=` 换成新 peeled commit SHA（publish.sh 会打印），否则 main 的 check job 会判红。
- `publish.sh` 的 gh/git 解析与信任边界：gh 只从固定口径取（`PK_GH_BIN`，或 `/usr/local/bin`、`/opt/homebrew/bin`、sysbin 五目录；不查 PATH），缺 gh 或 `PK_GH_BIN` 校验不过按固定文案 exit 4；`git` 走 sysbin 固定目录。origin 锚定只认 `github.com/nekoleamo/packnest` 与 `gitee.com/null_593_5354/packnest`（pin 只信官方 clone 的 tag），但它只是对本机 `git config` 里 URL 的文案比对，`url.<base>.insteadOf` 等仍能改写 remote/tag 指向——真正的信任根是本机用户与 tag 签名链；要绕过本地 clone/tag 直接发，就显式传 `--version` 与 `--sha256`。

## 四、gitee（国内二进制主源）

- GUI 的 Scoop 清单（`packaging/scoop/packnest-desktop.json`）由 `gen-manifests.sh` 在**有** `dist/gui/checksums.txt` 时一起生成，
  与 CLI 清单同批推 bucket；预检是"子集"判据（清单只管 windows 产物，hash 必须都能在 GUI checksums 里找到）。
- `sh scripts/release-gitee.sh` 建/复用 tag 对应的 release，逐个上传 `dist/v<ver>/packnest_*`、`provenance.json`、`sbom.cdx.json`、`checksums.txt` 与 `checksums.txt.sig`；任何非 2xx 都计入上传失败并 exit 3，没有"已存在则跳过"；
- **上传前自愈 + 清配额（2026-12-26 补，v1.10.2 起生效）**：脚本先删本 Release 上**同名**附件（gitee `attach_files` 接口同名不替换，直传会叠重复件，故先删再传），再跨 Release 清旧版本附件——只留最近 `PK_GITEE_KEEP_RELEASES` 个版本外加当前 tag（默认 2；0 = 不清理旧版本附件，本 Release 同名附件仍先删；非法值 exit 2 不静默回落）；**只删附件不删 Release 页**（被清理的旧版本 Release 上的附件会被全部删除，包括手工上传的附件；被清掉附件的旧版本 gitee 装不到，需从 GitHub 下或调大/关闭清理）；清理阶段列/删附件请求非 2xx 即 exit 3、不再上传（DELETE 404 视为已删，429/5xx/网络失败最多尝试 3 次）；配额满时（HTTP 400）打印固定提示「Gitee 仓库附件配额已满」并 exit 3（响应体不回显）；
- 同名附件由脚本**先删后传**：换产物重跑脚本会替换线上字节，无需手工删；仅在不重跑脚本（如手工在网页上传）时才需先删同名附件或换版本号；结果以 `sh scripts/verify-release.sh` 复核线上字节；
- `install.sh` / `install.ps1` 默认从 `https://gitee.com/<owner>/<repo>/releases/download/v<ver>/<文件>` 取，
  版本号从 gitee release API → 仓库里的 `scripts/latest`（`make release` 自动更新，记得提交）。
- 版本指针核对（`sh scripts/verify-release.sh`）：CLI 侧 `scripts/latest` 与 `dist/latest` **各自**必须等于本次核对版本（`--version` / `PK_VERSION` / 默认取 `dist/latest`）；`dist/latest` 分支只与本次核对版本比较，不与 `scripts/latest` 互比；两者由 `make release` 同一步写入。
- **1 GB 是"整个仓库"的附件配额，CLI 与 GUI 共用**（2026-11-18 v1.9.2 实测：6 个 CLI 归档全返
  `400 验证失败：文件大小已超出仓库附件配额：1 GB`，而 GUI 只占其中一小部分）。满了按这个顺序腾：
  ① 通常不用手工腾：`release-gitee.sh` 上传前已自动清旧版本附件（保留最近 2 个版本，`PK_GITEE_KEEP_RELEASES` 可调；见上一条）；
  ② 还想腾 GUI 就 `sh scripts/release-gui.sh --prune-only --prune 3`（删最旧 `gui-v*`，gitee + GitHub 一起，腾 ~50MB）；
  ③ 仍满只能手工清更老的 `v1.x` release 附件 —— 附件挂在 tag 上，删掉的那些版本从此装不到；
  腾完重跑 `sh scripts/release-gitee.sh`，结果以 `sh scripts/verify-release.sh` 复核线上字节；
  反过来，腾完**别**再跑 `make release`：重建会换掉 sha256，而旧附件仍挂在 release 上，线上就对不上了。

## 四点五、归档内容（v1.10.0 起）

每个平台的 `packnest_<ver>_<os>_<arch>.{tar.gz,zip}` 同时包含 `packnest`（`pk` 别名）与 `pk-mcp`
（零依赖 MCP stdio server）：`install.sh` / `install.ps1` 把两者装进同一目录，brew formula 与 scoop
清单也安装 `pk-mcp`；`pk upgrade --self` 会把同目录的 `pk-mcp` 一并换新，`pk uninstall --all --self`
一并清理。checksums.txt 仍只列归档与 provenance/sbom，不单独出 pk-mcp 附件。

测试与核对口径（v1.10.0 后补齐，防"hash 对但漏打包"）：
- `packaging/brew/packnest.rb` 的 `test do` 断言 `pk --version` 且 `pk-mcp` initialize 回
  `serverInfo.name=pk-mcp`、`serverInfo.version=<formula version>`（模板在 `scripts/gen-manifests.sh`，
  重生成不会回退；version 断言必须双引号插值，Ruby 单引号不插值会恒失败。ci.yml 有回归步：用假 dist
  重跑 gen-manifests，生成 formula 的 test 块必须与仓库已提交的一致）；scoop 清单只有 `bin` 声明，
  不写 test，靠下面三条兜住；
- `scripts/release-taps.sh` 推送前预检除 hash 双向外，还**按 `checksums.txt` 列出的归档清单**逐个要求
  本地文件存在并核成员含 `packnest` + `pk-mcp`（Windows 为 `packnest.exe` + `pk-mcp.exe`）；缺文件、
  改名或未知归档名直接拒绝推清单（不静默 continue）；
- `scripts/verify-release.sh` 对清单里的每个归档都核成员（CLI 归档要 `packnest`+`pk-mcp`，GUI 归档要
  `packnest.app/...` 或 `pk-desktop(.exe)`）；改名/未知归档名直接判核对不通过，非归档只放行
  `provenance.json`/`sbom.cdx.json`/`checksums.txt(.sig)`/`latest`；
- `.github/workflows/smoke.yml` 的平台矩阵（4 个必备平台 + 2 个 `optional` 平台，共 6 个，见 matrix）解包真发布产物后断言同目录 `pk-mcp` 可执行，且 initialize
  的 `serverInfo.version` 精确匹配该 release 版本（验签/哈希/解包/成员解析工具全部走固定系统目录）；
  `scripts/mcp-smoke.sh`（`make mcp-smoke`）优先解包 `dist/v<ver>/` 官方归档并跑完整协议断言（版本、
  10 名称集合、inputSchema、`pk_list`），缺归档时默认退回源码现编（只测协议行为、不覆盖打包）并打印
  提示；`PK_MCP_REQUIRE_ARCHIVE=1` 时缺归档直接 exit 4；ci.yml 的 `mcp-smoke` job 没有 dist，用源码
  现编跑协议断言，官方归档断言由 `smoke.yml` 平台矩阵与本地有 dist 的 `make mcp-smoke` 覆盖。

## 五、Homebrew tap / Scoop bucket

- 模板：`packaging/brew/packnest.rb`、`packaging/scoop/packnest.json`（由 `scripts/gen-manifests.sh` 从
  `dist/v<ver>/checksums.txt` 生成，**别手改**）；
- 仓库：`nekoleamo/homebrew-packnest`（`Formula/packnest.rb`）、`nekoleamo/scoop-bucket`（`bucket/packnest.json`）；
- `sh scripts/release-taps.sh` 会推这两个仓库，推完回读核对（用 `git clone`，不用有 CDN 缓存的 raw）；
- winget 渠道已于 2026-11-11 放弃（不再生成草稿，也不再向 winget-pkgs 提 PR）。

## 五点五、GUI（pk-desktop）的产物

GUI 是**独立产物**（0.12 起纯 Go、`CGO_ENABLED=0`、无 webview；五份产物 = mac `.app.zip` + windows/linux 各 2 份，全部在本机构建），但有两条硬规则：

1. **必须先装 CLI**：GUI 只通过子进程调 `pk <cmd> --json` 干活（`docs/progress.md` 的"GUI 定位"）；
2. **发布仍守"本机唯一发布者"**：CI 只构建、不发布；上传动作全部在本机（默认 `release-gui.sh`
   本机构建/打包五份产物；`--from-dir` 可复用外部/CI 预构建的同一批文件原样上传）。

### 产物与 tag 约定

| 项 | 约定 |
|---|---|
| tag | `gui-v<guiVer>`（**不是** CLI 的 `v<cliVer>`）：GUI 有独立版本号（`cmd/pk-desktop/main.go` 的 `guiVersion`），产物文件名里的 `<ver>` 就是这个数，与 tag 一致 |
| 文件 | `packnest-desktop_<ver>_<os>_<arch>.{app.zip,zip,tar.gz}` |
| 为什么单独 tag | `GET /releases/tags/{tag}` 的 assets 不返回附件 id（附件级删除接口见 `scripts/release-gitee.sh` 的 `attach_files`）；`release-gui.sh` 不做附件级删除（只能整体 `--republish`），GUI 会频繁重发，单独一个 release 才能整体删掉重建（`DELETE /releases/{id}`） |
| 配额 | gitee **单仓库附件总量 1GB**（单文件 100MB），GUI 每版 ≈25–40MB → 用 `--prune N` 只保留最近 N 个 `gui-v*`（默认 3，回收前会打印清单，`--dry-run` 只打印不删） |
| 用户怎么装 | `sh scripts/install-gui.sh`（macOS，验签+校验后解压到 `~/Applications`）· Windows PowerShell 一行（落盘校验非空再执行，完整命令见 README 安装表）· 手动下载 zip。**GUI 必须先装 CLI** |

### 本机打包（macOS 上构建五份产物）

```bash
sh scripts/release-gui.sh                         # 构建五份产物并上传（版本取自 main.go 的 guiVersion）
sh scripts/release-gui.sh --prune 3               # 构建上传后只留最近 3 个 gui-v*
sh scripts/release-gui.sh --from-dir dist/gui --prune 3   # 复用已有五份产物上传（不重编）并只留最近 3 个
# 只打包 mac .app 不上传：
sh cmd/pk-desktop/packaging/build-macos.sh <版本> arm64   # → dist/gui/packnest.app
```

mac `.app` 打包逻辑只有一处（`cmd/pk-desktop/packaging/build-macos.sh`）：图标（`sips`/`iconutil` → `icon.icns`）、
`Info.plist` 版本注入、签名都在里面；`release-gui.sh` 负责本机构建/打包五份产物（win/linux 交叉编四份 + mac `.app.zip`）并上传
（**mac intel/amd64 已放弃**，2026-11-12 拍板；Intel Mac 要 GUI 就自己 `make gui-app` 出本机构建）。

### 签名与公证（2026-11-12 拍板：不做）

产物一律 **ad-hoc 签名**（别人首次打开要在「隐私与安全性」放行）。机制保留，将来想发 Developer ID
只需设两个环境变量、不改代码：

```bash
xcrun notarytool store-credentials notary        # 一次：填 Apple ID / 团队 / app 专用密码
PK_SIGN_IDENTITY="Developer ID Application: 你的名字 (TEAMID)" \
PK_NOTARY_PROFILE="notary" \
sh cmd/pk-desktop/packaging/build-macos.sh <版本> arm64
```

- 有 `PK_SIGN_IDENTITY` → 硬化运行时 + 时间戳签名；有 `PK_NOTARY_PROFILE` → `notarytool submit --wait` + `stapler staple`
- 都不设 → ad-hoc（**当前默认**）

### Windows / Linux

**0.12 起这部分不再依赖 CI**：界面是纯 Go 原生 UI（无 cgo、无 webview），mac/win/linux 五份产物
都在本机构建（mac `.app.zip` + win/linux 各 2 份；`release-gui.sh` 里的构建段，等价于 `make gui-cross`）。
`.github/workflows/gui-build.yml` 退化成**一个 macOS job 的冗余校验**（单 job 交叉编四份 + mac 打 `.app.zip`），
需要时仍可 `gh run download -n gui-all` 再用 `--from-dir` 上传。

历史（0.11 及更早，Wails 时代）：矩阵 4 项、Linux 需 GTK4 + WebKitGTK 6.0、Windows 需 WebView2 运行时，
Windows 靠 `CGO_ENABLED=0` 在 x64 runner 上交叉出 arm64。

### 三个实测坑（2026-11-13，gui-v0.10.3 / v0.10.4）

- **`releases/latest` 会指向 GUI 的 tag**：GUI 有独立的 `gui-v*` release，发完 GUI 之后
  gitee/GitHub 的 `releases/latest` 返回的就是它 —— 所有"取最新 CLI 版本"的脚本必须校验 tag 形状
  （只认 `^v\d+\.\d+\.\d+$`，否则退回 `scripts/latest`）。v0.10.4 发布后 `install.sh` 真的拼出了
  `…/download/vgui-v0.10.4/…` 并 404，`smoke.yml` 也因此整条红。三处已修：
  `scripts/install.sh`、`scripts/install.ps1`、`.github/workflows/smoke.yml`。

- **CI 产物的版本号取自 `cmd/pk-desktop/main.go` 的 `guiVersion`**，不是 `scripts/latest`（那是 CLI 的）。
  之前用 CLI 版本命名，`release-gui.sh --version 0.10.3` 按 0.10.3 找 CI 产物自然一个都找不到。
- **`release-gui.sh` 只上传真实存在的产物**：早先把 `*.tar.gz` 等通配符直接写进 `gh release upload`，
  只构建了 mac 时整条命令每次都失败、重试 5 次后仍打印“已上传”，结果 GitHub release 上一个附件都没有。
  现在先按 `[ -f ]` 只收集真实存在的产物文件构造参数列表再传，重试 5 次仍失败以退出码 5 报出。

### 重发同一个 GUI 版本：必须 `--republish`（2026-11-17，gui-v0.12.2 实测）

`release-gui.sh` 每次都会**重新构建**产物并重写 `checksums.txt`/`.sig`，但脚本本身不做附件级删除（只能整体 `--republish`；附件级删除接口见 `scripts/release-gitee.sh` 的 `attach_files`），同名附件会被"已存在，跳过"。于是重跑一次就会得到
**"产物是上一批、清单是新的"** → `verify-release --gui` 必然报 hash 不符。

- 重发同一版本：`sh scripts/release-gui.sh --republish`（先删整条 release 再整套重传，
  tag 也会跟着删，重建后仍指向远端 main；版本必须等于 main.go 的 guiVersion）
- **附件配额**：gitee 单仓库附件总量 **1GB**，满了会返回
  `400 验证失败：文件大小已超出仓库附件配额：1 GB`（表现是某个产物 404）。先回收：
  `sh scripts/release-gui.sh --prune-only --prune 3`
- 上传后**必跑** `sh scripts/verify-release.sh --gui`：它逐文件比 sha256 + 验 sshsig，
  "少传一个 linux_arm64"这种事故只有它能发现

### 两个实测坑（2026-11-15，gui-v0.11.1）

- **`checksums.txt` 里一个产物都没有**：脚本在 `cd $DIST/gui` 之后又去 glob `$DIST/gui/packnest-desktop_*`
  （路径失效 → 文件列表为空），而 `shasum -a 256`（无参数）会读 stdin 得到一行 `e3b0c442…  -`。
  结果是"清单有内容、签名也有效、但没有任何产物的哈希"，用户侧 `install-gui.sh` 必然报"拿不到 sha256"。
  现在先按 `$DIST/gui` 产出清单并校验五份齐全/空清单直接 exit 4，再用 basename+sort -u 归一名单，
  最后 `cd "$DIST/gui"` 用 xargs 算哈希并校验行数 == 产物数；全部上传成功后才写 `dist/gui/latest` 与 `scripts/latest-gui`
  （`verify-release --gui` 靠它取版本）。
  ⚠️ 同一 bug 让 **gui-v0.11.0 及更早的 release 没有 `checksums.txt`**：0.11.0 已按"删 release 重建"补上
  （三个产物从 GitHub 原样取回 → 重新算清单 → 用同一把密钥签名 → 复核通过）。
- **`verify-release --gui` 要看本地清单的版本**：不传 `--version` 时它读 `dist/gui/latest`；以前没有这个文件
  就回落到 `dist/latest`（CLI 的 1.8.0），于是拿 `gui-v1.8.0` 的 URL 去核对、全 404。

### 只回收、不重发（`--prune-only`）

```bash
sh scripts/release-gui.sh --prune-only --prune 3 --dry-run   # 先看会删哪几个
sh scripts/release-gui.sh --prune-only --prune 3            # 真删（gitee + GitHub 一起）
```

不需要产物、不构建、不上传；最新的那个与"当前 TAG"永远保留。gitee 1GB 配额只算附件，
但"删掉旧 release"同时消除了"脚本装不上旧版本"这个坑，所以两个远端一起收。

2026-11-15 实际执行：删掉 gui-v0.10.0 ~ 0.10.3（这四版没有 `checksums.txt`，脚本装不了），
保留 0.10.4 / 0.11.0 / 0.11.1；0.10.4 与 0.11.0 的清单按"删 release 重建"补齐后，
三个保留版本的 `checksums.txt` 都是 3 行且签名可验。随后发了 **0.11.2**（新增 Windows ARM64 产物，4 件），
再次回收后线上只剩 0.11.0 / 0.11.1 / 0.11.2。

### GUI 版本的单一真源：`scripts/latest-gui`

GUI 的「检查更新」需要"最新 GUI 版本号"，所以发布流程多了一个随库提交的小文件：
`scripts/latest-gui`（一行版本号，`release-gui.sh` 发完自动写）。它和 CLI 的 `scripts/latest` 一样
放在两个 raw 地址上（gitee raw / GitHub raw），**不依赖 release API**（国内 API 常被限流）。

### 重发同一版本

gitee 不允许替换同名附件，所以**先删整条 release 再重建**；直接用脚本的 `--republish`（它会对 gitee 与 GitHub 都先删后建，删除失败即 exit 3 拒绝继续，避免旧附件残留）：

```bash
sh scripts/release-gui.sh --republish   # 删旧 release（gitee + GitHub）→ 重建 → 上传（版本取自 main.go 的 guiVersion）
```

## 六、官网

`make site` 渲染 `site/` → `site/dist`（只注入版本号，来源是 `git describe` 的 tag），GitHub Pages 由 `pages.yml` 部署；
`pages.yml` 在**每次推 main**与**打 `v*` tag**时都会重跑（不用 paths 过滤 —— 版本号是 `git describe` 算的，
只改代码/只打 tag 时也得重建，否则站点会一直挂着上一个版本；2026-11-12 实测踩过：线上还显示 1.0.1）。
手动重建：`gh workflow run pages.yml --repo nekoleamo/packnest`。

版本号还有两个坑（2026-11-12 都踩过，已修在 `pages.yml` 与 `scripts/build-site.sh`）：

- `actions/checkout` 默认 **`fetch-tags: false`** —— 只给 `fetch-depth: 0` 拿不到 tag，
  `git describe` 退化成短 SHA，站点会渲染成 `vdev`（或把 `635c593` 这种短 SHA 误当版本号）；
- 所以 `build-site.sh` 只认 `vX.Y.Z` 形式的 tag（`--match 'v[0-9]*' --abbrev=0`，不用 `--always`），
  取不到就依次回退 `scripts/latest` → `dist/latest`，最后才 `dev`。
站点里的安装命令与渠道矩阵要和本文件保持一致（npm 那条已删）。

**第三个坑（2026-11-13，v1.5.0 踩到）：`github-pages` 环境保护规则默认只放行 `main`**，
而 `pages.yml` 也在 `v*` tag 上触发 —— 直接用 tag 触发会被拒：
`Tag "v1.5.0" is not allowed to deploy to github-pages due to environment protection rules`，
run 显示红叉（虽然随后的 main 推送会把站点刷成新版本）。一次修好：

```bash
gh api repos/nekoleamo/packnest/environments/github-pages/deployment-branch-policies \
  --jq '.branch_policies[] | {name,type}'          # 应同时有 main(branch) 与 v*(tag)
# 缺 tag 策略就补一条：
gh api -X POST repos/nekoleamo/packnest/environments/github-pages/deployment-branch-policies \
  -f name='v*' -f type='tag'
```

补完后 `gh run rerun <run-id>` 会转绿。线上版本核对：
`curl -s https://nekoleamo.github.io/packnest/ | grep -o 'v1\.[0-9]\.[0-9]'`（中英文各一次）。

## 七、为什么不再发 npm

1. **2FA**：npm 的 staged publish 需要 `npm stage approve` 带 OTP 或浏览器批准，`www.npmjs.com`
   大陆直连基本打不开（实测经代理也被 Cloudflare 拦 curl，返回 403；`registry.npmjs.org` 才通）。
2. **构建差异**：npm 平台包也是从归档来的，云端与本机构建的字节同样不同，会引入第二套 sha256。
3. **收益下降**：国内用户的主路径已经是 gitee + chubby 的脚本一行安装；brew/scoop 覆盖 macOS/Windows。

影响与保留：

- `install.sh` / `install.ps1` 的 npm 通道（`--from npm`、`-Mirror cn`）已移除/退化为 gitee；
- 已经用 `npm i -g packnest` 装过的旧版本照常能用，`pk uninstall --all` 仍识别这个渠道；
- 历史 staged 记录（0.9.0 的 7 个包）会在 npm 侧自然过期（约 7 天），不清理也不影响任何人。

## 八、发布前自检清单

```bash
make check                        # 14 项门禁（含 loc/lang/keys/codes/sync）
make release && ls dist/v*/       # 6 产物 + checksums.txt
make verify-release               # 线上 vs 本地清单（发布后必跑）
sh scripts/release-taps.sh --dry-run   # 只打印将要推送的清单文件
brew install nekoleamo/packnest/packnest   # 渠道实装一次（先 brew uninstall）
```

### 账号 2FA（2026-11-13）

GitHub 对贡献者账号强制 2FA；未开启会在宽限期后**无法访问 GitHub.com**。发布链路全部是 token/密钥认证，
不靠交互登录，开启 2FA 后行为不变（只有 `gh auth login` 重授权、改密码、增删 SSH key 这类真敏感操作要输一次 TOTP）。
开启后跑一次三条自检：

```bash
gh auth status                     # 应仍显示 Logged in（keyring），scopes 含 repo / workflow
git ls-remote origin -q >/dev/null  # HTTPS + 凭据助手通道
gitee + curl 不受影响，可跑 make verify-release 顺带确认整链路
```

（最后一行不是命令：`make verify-release` 走 gitee + curl，与 GitHub 账号无关，顺手确认整条链路。）
