# 故障排查（含与 proto / nvm / mise 共存）

> **中文** · [English](en/troubleshooting.md)

先跑 `pk doctor`（加 `--json` 给脚本用，`--globals` 查全局包，`--probe` 会发 HEAD 探测镜像）。
问题码的完整表在 [json-schema.md](json-schema.md)。

### Windows：`iwr … | iex` 报"远程主机强迫关闭了一个现有的连接"

下载 3MB 的 zip 时连接被重置。上层原因通常是 Windows PowerShell 5.1 的老 TLS 默认值，
或者系统代理对国内长连接不友好。0.7.7 起安装脚本自己扛：

- 显式 `SecurityProtocol = Tls12`
- 每轮先试 **绕过系统代理的 WebClient**，再试系统代理，最后 IWR；失败重试 3 轮（1s/2s 退避）
- 仍然失败 → 提示重试 / 换网络 / 用 `-Base` 指向自托管源（npm 平台包通道已于 2026-11-11 停用）
- `.zip` 解压用 `Expand-Archive`（`install.ps1` 只下 zip，没有 tar/.tgz 分支）

手动兜底（任选）：

```powershell
# 1) 存到本地再跑（便于看报错、可加重试）
iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile pk.ps1
$ok=((Test-Path pk.ps1) -and (Get-Item pk.ps1).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File pk.ps1; $ok=($? -and ($LASTEXITCODE -eq 0)) }; if (-not $ok) { throw 'packnest install failed' }   # 下载失败/空文件（HTTP 200 空内容）显式报错，不静默退出 0

# 2) 自己下 zip 再用本地静态源装
#    <base>/latest（一行版本号）＋ <base>/v<版本>/packnest_<版本>_windows_amd64.zip + checksums.txt + checksums.txt.sig
#    在 <base> 起 http 服务后（显式 -Version 时可省略 latest）：
.\pk.ps1 -Base http://127.0.0.1:8000 -Version <版本>

# 3) 浏览器下载 zip 解压，把 packnest.exe 放进 %LOCALAPPDATA%\packnest\bin，改名 pk.exe
```

## 1. 装不上 / 一直失败

| 现象 | 判断 | 处置 |
|---|---|---|
| `网络失败: 索引全部不可用` | 档位选错或代理没生效 | `pk mirror probe --tool node` 看哪一路通；`pk mirror use cn`；`HTTPS_PROXY` 要 export |
| `校验失败: 拿不到…校验和` | 所有校验和源都不可用（首次装、纯内网） | 有内网源就 `PK_MIRROR_<TOOL>_CHECKSUM=<url>`；否则确认产物来源可信后 `--insecure`（标 unverified，并写入 unverified 条目供离线重装，但仍标未校验；与源冲突不同：后者不写 TOFU 表，后续离线/打包流程不可用） |
| `校验失败: 校验和源之间不一致` | 镜像被污染 **或上游重新发布过产物** | 报错里会写"产物与哪个源一致"；确认后 `--insecure`（上游重发过产物也会这样；标 unverified 且不写 TOFU 表，后续离线/打包流程不可用）；仅当与产物同 host 的校验源认可新摘要且另一 host 给出不同摘要（跨源分裂）时，才按 `weak` 接受并改写 TOFU 记录（无需 `--insecure` / `--force-rehash`）——这不是无条件默认行为，同源不认账或没有另一 host 给出不同摘要时仍硬失败；该判定只以 host 溯源为准（同 host 校验源与产物下载面并非独立信任根），既有 TOFU 钉记录会被覆写，不要盲目加 |
| `校验失败: sha256 与本地记录不一致` | TOFU 表里记的和现在下到的不一样（上游重新发布过、或表被写脏） | 先确认不是镜像问题；若属上游重发且满足「同 host 校验源认可新摘要 + 另一 host 给出不同摘要」（跨源分裂）会按 `weak` 自动接受并改写，否则再加 `--force-rehash`（重新向校验源求值并覆盖这一条；等价于只重算这一个版本，不用删整张表） |
| `解压失败（产物可能被截断）` | 缓存里是半截文件 | 已自动删除缓存，重试即可；反复失败就 `pk gc --cache-max 1` 清空缓存 |
| `--frozen` 报不一致 | `pk.toml` 与 `pk.lock` 漂移 | 本地跑一次 `pk install` 更新锁并提交；CI 不解析版本 |

### Windows：`pk env --write` 之后新开 PowerShell 还是不认识 `node`

两个坑，都已在 0.7.3 修掉（旧版本手动处理见下）：

1. **写错了文件**：PowerShell 有两套互不相干的 profile——
   `Documents\WindowsPowerShell\…`（系统自带的 5.1）和 `Documents\PowerShell\…`（pwsh 7）。
   旧版只写 7 那一份，5.1 里永远不生效。现在按环境判断版本，判不出来就**两份都写**；
   `Documents` 被 OneDrive 重定向时也写进 OneDrive 那份。
2. **语法写错了**：Windows 上没有 `$SHELL`，旧版把 shell 判成 bash，于是把 `export PATH=…`
   写进了 `~/.bashrc`——Windows 上没人会读这个文件。现在 Windows 默认按 PowerShell 处理
   （Git Bash 里 `$SHELL` 有值，仍按 bash 写）。

自查：

```powershell
pk env --shell powershell                 # 先看片段对不对（PATH 里应有 ~\.packnest\bin）
pk env --write                            # 再写；输出会列出实际写入的每个 profile
$PROFILE                                  # 确认是哪一个 profile 在生效
Test-Path $PROFILE                        # 以及文件是否真的存在
```

### Windows：profile 存在但每个 shell 启动都报"禁止运行脚本"

`PowerShellScriptsBlocked` 会先看执行策略。`Restricted` / `AllSigned` 会拒绝加载**未签名**的
profile 脚本（我们写的正是这种），表现是每次开窗口都弹：

```
无法加载文件 …\Microsoft.PowerShell_profile.ps1，因为在此系统上禁止运行脚本。
```

0.7.4 起的行为：

- `pk env --write` 先判断策略；**被禁时不写 profile**（写了只会每次报错），并清掉旧块；
- PATH 改走**注册表里的用户 Path**（`HKCU\Environment`），不受执行策略影响，cmd / PowerShell /
  Git Bash 都认——`node` 立刻可用；
- 旧 Path 备份在 `<PK_ROOT>\state\user-path.bak.txt`，撤销用 `pk env --unset`。

如果你还想让 `npm_config_registry` / `GOPROXY` 这些也常驻（它们只能放在 profile 里），二选一：

```powershell
# 1) 放开当前用户的脚本策略（不需要管理员；只允许本地脚本，下载来的仍需签名）
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned

# 2) 不改策略，每次会话手动接一次
pk env --shell powershell | Invoke-Expression
```

旧版本手动处理（任选其一）：`pk env --write --shell powershell` 直到输出里出现 `Documents\WindowsPowerShell\…`；
或者直接把 `%USERPROFILE%\.packnest\bin` 加进「系统属性 → 环境变量 → Path」。

## 2. 命令找不到 / 版本不对

```bash
pk which node          # shim 指到哪个真实二进制
pk list                # * 是当前全局默认
pk use node@22.22.2    # 切默认（只会切到已安装的）
pk env --shell bash    # 看 PATH 五段与 registry 变量
```

- `PATH_ORDER`：`~/.packnest/bin` 必须**在 PATH 最前**，否则会被系统/其他管理器的 node 抢。
- `SHIM_MISSING`：跑一次任意 `pk install`/`pk use` 就会补齐 `pk` 与 `packnest` 两个入口。
- 装了但 `which` 找不到：确认 `eval "$(pk env --shell bash)"` 已生效（`pk env --write` 可写进 rc 托管块）。

## 2.4 下载慢 / 老断流

- **开多连接**：`pk install node@22 --jobs 8`（或 `PK_JOBS=8` 环境变量）。只在「冷启动 + 源支持 Range +
  产物 ≥8MB」时生效，任何异常都会自动退回单流，不用担心中途坏掉。实测 npmmirror 上 48MB 的 node 包：
  单流 1.46s → 8 段 0.84s（≈1.7×）。
- 分片走独立 HTTP/1.1 连接（HTTP/2 下所有分片共用一条 TCP、受同一套流控，实测反而更慢），
  所以公司代理只允许 HTTP/2 时可能看不到收益 —— 那就继续用单流。
- **断点续传**：中断后重跑同一条命令即可（`.part` 留在缓存目录，源支持 Range 就从断点接着下，
  不支持就自动从头来）。`pk gc` 不会删未完成的 `.part`。
- **换档**：`pk mirror probe` 看哪个源快，`pk mirror use cn` 或 `PK_MIRROR_NODE_INDEX=<url>` 指向内网源。

## 2.5 外部 provider 清单不生效

```bash
pk doctor --json | grep -A3 PROVIDER_     # 哪个文件、什么原因
pk list --available                       # 外部工具带 * 号
ls ~/.packnest/providers                  # 文件名必须等于 id（zig.toml ↔ id = "zig"）
```

| 码 | 常见原因 | 处置 |
|---|---|---|
| `PROVIDER_EXTERNAL_INVALID` | 文件名与 `id` 不符 / URL 不是 https 且没设 `PK_ALLOW_HTTP=1` / `layout.single` 是绝对路径或含 `..` / 用了 `index.kind = "pbs"` / 模板里有未知占位符 / 文件超过 256KB | 按 `doctor` 给的原文改；`PK_ALLOW_HTTP=1` 放行的 http 源最多判 `weak` |
| `PROVIDER_EXTERNAL_CONFLICT` | 与内嵌清单（或先加载的外部清单）同 id | 内嵌永远赢，改个新 id；清单按文件名排序，先加载的生效 |
| `PROVIDER_HTTP_URL` | http 源已被 `PK_ALLOW_HTTP=1` 放行 | 能换 https 就换；否则接受最高 `weak` 的校验强度 |

外部清单出问题**不会**让 `pk install node` 之类失败：坏文件被跳过、只记 issue。

校验和写法的两个坑：

- `checksum.urls` **必填**（`registry-integrity` / `index-inline` 例外，摘要在索引里）；写成 `mode = "none"` 才允许全省略，
  但那样安装只会标 `unverified`。
- 模板里的 `{filename}` 在没有文件清单的索引（`github-releases` / `dirlist`）上会**回落到产物 URL 的末段**，
  所以 `.../{version}/{filename}.sha256` 这种写法可以直接用（1.0.1 起；之前会渲染成空串去抓 `.../.sha256` 而 404）。
`PK_PROVIDERS_DIR` 是**追加**语义（可多个目录，用 `os.PathListSeparator` 分隔），不支持指向 `http(s)://`。

## 2.5.5 报「与本地记录不一致」怎么办

先判断是不是**上游重新发布了同一版本**（产物与上游自己的校验和一起变了）：

- `pk install <工具>@<版本>` 仅在「同 host 的校验源认可新摘要」且「另一 host 的源的校验和与本次产物不一致」（跨源分裂）两个条件同时成立时，
  才按 `weak` 接受并改写 TOFU 表（通常是旧摘要，但代码只看"不一样"），`--json` 的 `verify` 事件里 `msg` 会写明原因；
  这不是无条件默认行为，判定只以 host 溯源为准（同 host 校验源与产物下载面并非独立信任根），既有 TOFU 钉记录会被覆写；
- 同源不认账或没有另一 host 给出不同摘要时仍然硬失败（那可能说明镜像把产物和校验和一起换了）——
  确认来源可信后用 `pk install <工具>@<版本> --force-rehash` 覆盖一次；
- 之前用旧产物装过、缓存里还是旧字节：`pk gc` 清缓存后再装，或直接 `--force-rehash`。

## 2.6 pnpm 装不上

`pnpm` 的产物是 registry 上的平台包 `@pnpm/exe.<os>-<arch>`（真二进制）。两个已知坑：

- **`pk install pnpm@10` / `@9` 会直接报错**（解析完就拦，不会去撞 404）：平台包从 `11.0.0-rc.3` 才发布。老版本请用
  `corepack`（`pk install node@22 --corepack` 后 `corepack prepare pnpm@10 --activate`）或 `npm i -g pnpm@10`。
- **重装同一版本报「与本地记录不一致」**：如果你在这台机器上之前用旧方式（JS tarball）装过该版本，
  TOFU 表里是旧产物的摘要。用 `pk install pnpm@<版本> --force-rehash` 覆盖一次即可。

## 2.7 `npm i -g <pkg>@latest` 一直装到旧版本（1.9.1 修）

**现象**：上游明明发了新版，`npm view <pkg> version` 还是旧的，`npx <pkg>@latest` 也一样；等多久都不自愈。
**原因**：1.9.0 及更早的 `pk env --write` 会往托管块里写 `npm_config_prefer_offline=true`。
npm 的离线优先按官方语义**绕过缓存元数据的新鲜度检查**，`latest` 这个 dist-tag 于是长期解析成缓存里的旧版本。
pnpm / bun 不认这个 npm 配置项，pk 自己也不调 npm，所以只有你手跑的 npm 命令中招。

1.9.1 起不再注入该变量。**被旧版本写过托管块的机器要做一步**：

```bash
pk env --write                 # 或 pst doctor --fix：重写托管块，那行才会消失
exec zsh                       # 重开 shell（当前会话的环境变量还是旧值）
echo "${npm_config_prefer_offline:-<unset>}"   # 期望 <unset>
```

手工在 rc 里把 `true` 改成 `false` 是**临时态**：下次 `pk env --write` / `pk doctor --fix` 会按默认表重写整个块。

## 2.8 备份文件把 token 放宽成 0644（1.9.3 修）

**现象**：`pk doctor` 报 `ENV_BACKUP_LOOSE`，或 `ls -l ~/.npmrc.pk.bak` 看到 `-rw-r--r--`。
**原因**：1.9.2 及更早的 `pk env --write` / `pk mirror write` 用 0644 复制备份，而 `~/.npmrc` 里常有
`//registry.npmjs.org/:_authToken=...`、原件本身就是 0600 —— 备份反而把凭据降权成同机所有用户可读。
1.9.3 起备份权限跟随原文件（原件 0600，备份就是 0600）。

**老机器三步收拾**：

```bash
pk doctor --json | grep -o 'chmod 600 [^"]*'    # 1) 列出要收紧的备份
chmod 600 ~/.npmrc.pk.bak ~/.zshrc.pk.bak       # 2) 逐条照做（路径以第 1 步输出为准）
rm ~/.npmrc.pk.bak                              # 3) 不需要这份备份就直接删
```

多人共用的机器、或备份曾被同步盘 / 备份工具带走过，顺手在 registry 侧把对应 token **轮换一次**。

## 3. 全局包（`npm i -g`）相关的三个告警

| 码 | 含义 | 处置 |
|---|---|---|
| `GLOBAL_ENGINES_UNMET` | 全局包声明的 `engines.node` 不满足当前 node | 换 node 版本，或升级/降级该全局包 |
| `GLOBAL_NATIVE_ABI` | 含原生模块、无 N-API 预编译 → 换 node 版本会失效 | 换回原版本，或 `npm rebuild <pkg>`（离线，走缓存） |
| `GLOBAL_SHADOWS_PROJECT` | 全局命令名与项目 `node_modules/.bin` 同名 | `npm run` 里不受影响；交互 shell 里用 `./node_modules/.bin/<cmd>` |

全局包挂在 `~/.packnest/global`（`npm_config_prefix`），`npm_config_globalconfig` 也引到了这里，
所以**切 node 版本不会丢全局包，也不会丢 `npm config set -g`**。缓存沿用 `~/.npm`（不迁移不复制）。

## 4. 与 proto / nvm / mise 共存

`pk` 只写 `~/.packnest`，**绝不改别人的目录**。三者都会往 PATH 里塞 shim，所以顺序决定谁生效：

```bash
echo $PATH | tr ':' '\n' | head -5      # 看谁在最前
pk doctor | grep FOREIGN_MANAGER        # 会列出检测到的其他管理器
```

三选一（`pk doctor` 也会这么建议）：

1. **只让 pk 管**：从 shell rc 里去掉对方初始化行（proto 的 `~/.proto/env`、nvm 的 `nvm.sh`）。
2. **只让 pk 管 node**，其他工具继续用对方的：把 `~/.packnest/bin` 放在对方面前。
3. **明确分工**：比如 node 用 pk、rust/go 用 proto —— 但注意 go 两边都管会抢 `GOROOT/PATH`。

`pk doctor` 对 proto 的提示是只读的：**不会删、不会改** `~/.proto` 里的任何东西。
想迁移全局包：`pk doctor --globals` 先看 engines/ABI，再在新 prefix 里 `npm i -g` 一遍（缓存命中，不联网）。

## 5. 断电 / 强杀之后

- 崩溃残留（`tools/*/*.tmp.*`、`*.old`、`cache/archives/*.part`）会在**下一次写操作前**被清扫（只清 24h 以上的）。
  1.9.2 起也扫**版本树内部**的残留：伴生包替换时的 `lib/node_modules/npm.tmp.<rand>` / `<target>.old`
  （有界下钻 6 层，不碰 `node_modules` 的正常嵌套）。
- 台账损坏：`pk list` 会自动用 `installs.json.bak` 恢复（`LEDGER_RECOVERED`）；两个都坏才会 `LEDGER_BROKEN`，
  这时删掉 `state/installs.json*` 重装（`tools/` 下的目录**不会**被自动删，确认后手工清理）。
- `another pk is running`（退出码 5）：有另一个 pk 进程持锁，等它结束；确认没有残留进程时可以删 `state/lock`。

### Windows：`pk uninstall --all --self` 之后 pk.exe 还在

Windows 不允许删正在运行的程序，所以 `--self` 不是"立刻删"，而是**安排一个分离进程延时删**：
起一个隐藏的 `cmd.exe`，等约 3 秒（此时 pk 已退出、文件句柄释放），再删掉安装目录里的
`pk.exe` / `packnest.exe`，目录空了再一并移除。**只删这两个文件，绝不 `rd /s` 整个目录**
（你可能用 `-Dir` 指到了共享目录，比如 `C:\Tools\bin`）。

**为什么 0.7.8 那次没删掉**：旧实现把 `ping … & del "路径" & rd "路径"` 整串交给
`cmd.exe /c`，而 Go 会按 Windows 规则给带空格的参数加引号、把内部引号转义成 `\"…\"`，
cmd.exe 不认识反斜杠转义 —— 命令行被拼坏，cmd.exe 什么都没做（错误还被 `>nul` 吞了）。
0.7.9 起改成把命令写成 `%TEMP%\packnest-self-remove-*.cmd`，只把**文件路径**交给 cmd.exe。

排查有没有真的执行：看 `%TEMP%\packnest-self-remove.log`（每次会写一行 REMOVED / FAILED）。

如果 3 秒后还在（极少见，通常是某个进程仍占着文件）：

```powershell
# 确认没人占用（关掉所有 PowerShell / Windows Terminal 窗口）
Get-Process pk, packnest -ErrorAction SilentlyContinue
# 手动删
Remove-Item -Force "$env:LOCALAPPDATA\packnest\bin\pk.exe","$env:LOCALAPPDATA\packnest\bin\packnest.exe"
Remove-Item "$env:LOCALAPPDATA\packnest\bin" -ErrorAction SilentlyContinue   # 目录空了才删
```

另外，`install.ps1` 会把**安装目录**写进用户 Path（和 `pk env --write` 写的五段 `~/.packnest`
目录不是一回事）。0.7.7 起 `uninstall --all` 会把这两拨一起从注册表用户 Path 里摘掉，
不会再留一个指向空目录的死项。

## 5.5 1.9.2 起的几条新行为（报错时能对上号）

| 现象 / 报错码 | 含义 | 处置 |
|---|---|---|
| `archive.too_large` | 归档解压后总量超过 **4 GiB**（投毒、或者镜像给了一个异常大的归档），pk 拒绝继续写并删掉半成品 | 换镜像档（`pk mirror use default`）或换版本；确认来源可信再反馈 |
| `archive.bin_not_found` | 装完了但在解压树里找不到**主命令**（`layout.bins` 的第一个）。1.9.2 起这是硬错误（以前静默跳过，于是"装成功但没有 `node`"） | 多半是清单的 `layout` 过时：对照 `docs/providers.md` 改，或升级 pk |
| 路径特别深（Windows） | 解压阶段对超过 240 字符的路径自动加 `\\?\` 前缀，npm 的 `node_modules` 层层嵌套不再撞 260 上限 | 无需操作；`pk which` / `--json` 里仍是普通路径（没有前缀） |
| `pk env --write` / `pk mirror write` 中途被打断 | rc 与 `.npmrc` 改成**原子写**（同目录临时文件 + rename），不会再留半截文件；原文件权限（如 `.npmrc` 的 0600）保持不变，备份 `.pk.bak` 也跟随原文件权限（1.9.3 起） | 重跑一次即可 |
| 装第二个工具时提示缓存被清 | `state/cache.json` 的读改写已加锁（并行安装不再互相覆盖 LRU 记录） | 无需操作 |

## 6. 想彻底回滚

```bash
rm -rf ~/.packnest      # 回到"没装过"，这是"无损"的最强定义（方案 §8.2 第 5 条）
```

卸载单个工具用 `pk uninstall node@22.22.2`（被引用要 `--force`），缓存会保留，离线可重装。

## 安装时报"签名校验失败"（退出码 4）

1.6 起 `install.sh` / `install.ps1` 会先验 `checksums.txt.sig`（sshsig）再比 sha256；GUI 安装脚本 `install-gui.sh` / `install-gui.ps1` 走同一套 fail-closed 校验。下表按脚本列出对应提示（放行方式：sh 侧 `--skip-verify` 或 `PK_SKIP_VERIFY=1`，ps1 侧 `-SkipVerify`；PowerShell 一行式在 `-File $f` 后加 `-SkipVerify` 即可（旧 `iwr|iex` 才传不了），或设 `$env:PK_SKIP_VERIFY=1`；各行只在标注的脚本成立）。

| 现象 | 含义 | 怎么办 |
|---|---|---|
| `签名校验失败：… 与内置公钥不匹配`（install.sh / install-gui.sh）或 `Signature verification failed for …`（install.ps1 / install-gui.ps1） | 清单被改过，或脚本里的内置密钥已过期；旧版 ssh-keygen（<8.0）不认 `-Y verify` 也会执行失败并落到本行（脚本不检查版本号） | 重新从官方地址拉一次安装脚本再跑；核对官方公布的密钥指纹；装 OpenSSH 8.0+ |
| `拿不到校验清单 …`（install.sh / install-gui.sh 退出码 4；按 HTTP 状态码与 curl rc 分流：404/410=`该源没有这个文件（HTTP <码>）`、000=`网络不通/无 HTTP 响应`、200+rc≠0=`响应可能不完整，curl rc=…`、200+rc=0 但内容为空=`该源返回 HTTP 200 但内容为空`、其它=`HTTP <码>`（网络错误时补 `，curl rc=…`）；install.ps1 原文 404/410=`Cannot fetch … (HTTP <码>: this source does not publish version …)`、其它=`Cannot fetch … (network/HTTP error: …)`；install-gui.ps1 原文 404/410=`No checksums.txt for version … (HTTP <码>: this source does not publish that version…)`、其它=`Cannot fetch … (<原因>)`；均未捕获 throw → `$?` 非 0） | 校验清单 `checksums.txt` 拉不到：404/410 是该版本/该源没有这个文件（确定性缺失，重试无用）；网络/5xx/响应截断才是传输失败；都默认 fail-closed 拒绝安装 | 404/410 换已有版本或检查自托管源是否放了清单；网络/截断修网络后重跑；确认来源可信时可显式加 `--skip-verify` / `-SkipVerify` |
| `有发布签名 … 但无法验签`（install.sh / install-gui.sh 退出码 4；install.ps1 / install-gui.ps1 原文 `Release signature … present but cannot be verified`，未捕获 throw → `$?` 非 0） | 固定系统目录里没有 `ssh-keygen`（或没有内置公钥）：脚本只按固定路径查工具是否存在、不检查 OpenSSH 版本，默认 fail-closed 拒绝安装 | 装 OpenSSH 客户端（8.0+）后重跑；确认来源可信时可显式加 `--skip-verify` / `-SkipVerify` |
| `缺少发布签名`（install.sh / install-gui.sh 退出码 4；install.ps1 / install-gui.ps1 原文 `Missing release signature`） | 发布物缺 `.sig` 或拉不到 `.sig`：sh 侧读 HTTP 状态码与 curl rc，404/410=`该源没有签名文件`，000/5xx 与 HTTP 200 空内容也落本行（括号内分别标 `拉取失败（连接失败/无 HTTP 响应）` / `拉取失败（HTTP <码>）` / `该源返回 HTTP 200 但内容为空`），200+rc≠0 截断另见下行；ps1 侧只读 HTTP 状态码（不读 curl rc）：404/410 报 `Missing release signature`，200 空内容/5xx/无状态码均报下行 `Failed to download release signature … (network/HTTP error: …)`；默认 fail-closed 拒绝安装（没有"兼容期照装"） | 从官方地址重拉；自托管源要把 `.sig` 一起放上去，或显式加 `--skip-verify` / `-SkipVerify` |
| `缺少发布签名 …：拉取失败（响应可能不完整，curl rc=…）`（install.sh / install-gui.sh 退出码 4）或 `Failed to download release signature … (network/HTTP error: …)`（install.ps1 / install-gui.ps1 未捕获 throw → `$?` 非 0） | `.sig` 存在但下载失败（网络错误/5xx/200 但响应被截断），与缺签名分开报，不再误报「未签名」 | 修网络/代理或换镜像后重跑；确认来源可信时可 `-SkipVerify` / `--skip-verify` / `PK_SKIP_VERIFY=1` |
| `下载失败（HTTP 404/410）`（install.sh / install-gui.sh 退出码 3）、`No packnest artifact for version … (HTTP 404/410)`（install.ps1）或 `No packnest desktop artifact for version … (HTTP 404/410)`（install-gui.ps1，未捕获 throw → `$?` 非 0） | 该源没有这个版本/平台文件：确定性缺失，重试无用；其余 HTTP/网络/响应截断才落到重试建议（sh 侧：`下载失败（连接失败/无 HTTP 响应）` / `下载失败（响应可能不完整，curl rc=…）` / `下载失败（HTTP 5xx）`；ps1 侧：`Download failed: <url> -- retry once, fix the network, or self-host with -Base.`） | `--version` 指定该源上已有的版本；或省略版本用源上 `latest`；或换源（`--base`）；只有网络/5xx/截断才修网络重试 |
| `PK_SKIP_VERIFY 只接受 1/true/yes 或 0/false/no（实得 …），拒绝继续`（install.sh / install-gui.sh 退出码 2）或 `Invalid PK_SKIP_VERIFY value '…': use 1/true/yes or 0/false/no.`（install.ps1 / install-gui.ps1 未捕获 throw，`$?` 非 0） | `PK_SKIP_VERIFY` 被设成非白名单值（大小写不敏感：只认 `1/true/yes` 与 `0/false/no`，空值当关；空白口径：sh 侧不裁剪，`" "` 也 exit 2；ps1 侧先 Trim 再归一，两侧空白被忽略，`" 1 "` 等同 `1`、`" "` 等同空关）；旧版可能静默按真/假处理，现在 fail-closed 拒绝继续 | 改成白名单值或删掉该环境变量后重跑 |
| `读不到 <base>/latest`（退出码 3；仅 install.sh / install-gui.sh）/ `Cannot read …/latest`（install.ps1 / install-gui.ps1 是未捕获 throw，`$?` 非 0，没有退出码 3） | `--base` 是**权威源**（install.sh / install-gui.sh / install.ps1 / install-gui.ps1 同口径）：上面没有 `latest` 文件，或 `latest` 内容不是 X.Y.Z 纯数字三段，都不会替你回退到 gitee 的版本号 | 在源上放一个 `latest`（一行纯数字三段版本号，如 `1.9.3`；带后缀（如 `1.9.3-rc1`）一律拒绝；带 `v` 前缀会被脚本自动剥掉后等价接受） |
| `拿不到最新版本（…）` / `拿不到 GUI 版本（…）`（install.sh / install-gui.sh 退出码 3）或 `Cannot detect the latest version (…)` / `Cannot detect the GUI version (…)`（install.ps1 / install-gui.ps1 未捕获 throw → `$?` 非 0） | 未给 `--version` 时探测最新版失败：gitee API 网络/限流/HTTP 错误、返回内容不是合法 tag、release 列表为空或没有 `gui-vX.Y.Z`；`install.sh` 在 gitee API 失败时还会回退 `scripts/latest`，回退源也区分 404/410、网络、截断与内容非法 | 用 `--version vX.Y.Z` 指定版本；或 `--base` 指向含 `latest` 的权威源；网络/限流稍后重试 |
| `固定系统位置缺少本脚本需要的文本工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（退出码 4；各脚本原文：`固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/head/tr/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（install.sh）· `固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/sort/tail/tr/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（install-gui.sh）· `固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/grep/sort 等）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-taps.sh）· `固定系统位置缺少本脚本需要的文本工具（/usr/bin：grep/tr/cat/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（verify-release.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：sed/grep/sort/cut/head/tail/tr/wc/basename/dirname/python3/mktemp/rm/mkdir/cp/find/touch/ls/du/xargs/zip/tar/gzip）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-gui.sh）· `固定系统位置缺少凭据解析需要的工具（/usr/bin：awk）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（scripts/lib/secrets.sh，**不走 exit 4**：_secrets_tool 返回 1，经 secret_from_file 包装返回 2；release-gitee.sh / release-gui.sh 在 `$(secret_from_file …)` 里把它当空串，最终按缺凭据 exit 3）） | 固定系统目录（/usr/bin 等）里缺脚本实际用到的工具（awk/sed/grep/cut/head/tr/python3 等，精简容器/NixOS 较少见）：fail-closed 拒绝继续 | 装上基础工具（如 Debian/Ubuntu：`apt-get install coreutils gawk sed grep python3`）后重跑；各脚本只要求自己真正调用的工具 |
| `固定系统位置缺少本脚本需要的工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（退出码 4；`固定系统位置缺少本脚本需要的工具（/usr/bin：python3/mktemp/rm/cat/basename/du/cut）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-gitee.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（sign-release.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：awk/sed/cut/head/tr/basename/python3/mkdir/rm/mktemp/uname）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（mcp-smoke.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-gitee.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（verify-release.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-gui.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（install.sh / install-gui.sh）· 测试钩子（release-gitee.sh / release-gui.sh / verify-release.sh / install.sh / install-gui.sh，仅 `PK_TEST=1` + 以路径调用 + 脚本同目录存在 `.pk-test-curl-hook`（内容锚 `pk-test-curl-hook-v1`，>24h 视为不存在）时才可用 `PK_CURL_BIN` 覆盖）· `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（verify-release.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（scripts/lib/sign.sh，返回 2；release-gui.sh 按原因映射：缺固定目录工具或 PK_SIGNING_KEY 不可用→exit 4，签名/自验失败→exit 6；sign-release.sh 同样按原因映射（2→exit 4，1/其它→exit 6））· `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/awk/mkdir）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（gen-manifests.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/ls/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（release-github.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：git/sed/grep/head/rm/mkdir/find/cp/sort/tr）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（build-site.sh）· `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/tr/cut/sed/grep/sort/tail/cp/mkdir/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（packaging/setup-pk/publish.sh） · `固定系统位置缺少本脚本需要的工具（/usr/bin：git）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（packaging/setup-pk/publish.sh） · `固定系统位置缺少本脚本需要的工具（/usr/bin：gh）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH；gh 另查固定目录 /usr/local/bin、/opt/homebrew/bin，或设 PK_GH_BIN 显式指定），不查 PATH，拒绝继续`（packaging/setup-pk/publish.sh，退出码 4；macOS 的 /usr/bin/gh 受 SIP 保护不存在，brew 装在其它前缀时设 PK_GH_BIN 指过去或链到 /usr/local/bin）） | 固定系统目录（/usr/bin 等）里缺 python3/基础工具：fail-closed 拒绝继续 | 装上对应工具（如 Debian/Ubuntu：`apt-get install coreutils gawk sed grep python3`）后重跑；各脚本只要求自己真正调用的工具 |
| `当前目录不是 git 仓库：publish.sh 需在 packnest 仓库的 clone 内运行（…）` / `当前 clone 不是官方 packnest 仓库（…）` / `本机仓库没有 tag v…（先 git fetch --tags，或用 --sha256 显式指定）` / `本机仓库没有 vX.Y.Z tag（先 git fetch --tags，或用 --version 指定）` / `tag v… 上没有 scripts/install.sh，或该文件为空`（packaging/setup-pk/publish.sh 退出码 3） | publish.sh 取版本或现算 install.sh sha256 时：不在 git 仓库内、clone 的 origin 不指向官方 packnest 仓库（只认 github.com/nekoleamo/packnest 与 gitee.com/null_593_5354/packnest，pin 只信官方 clone 的 tag）、本地没有对应 `v<版本>` tag、或无 `--version` 且仓库没有任何 `vX.Y.Z` tag、或该 tag 上没有非空 `scripts/install.sh` | 在官方 packnest 仓库 clone 内先 `git fetch --tags` 再跑；或显式传 `--version`/`--sha256`（两者一起给时无需本地 clone/tag）；gh 必须能从固定口径解析（PK_GH_BIN，或 /usr/local/bin、/opt/homebrew/bin、sysbin 五目录；不查 PATH） |
| `PK_GH_BIN 指向的 gh 不存在/不可执行：…（须为以 gh 结尾的绝对路径可执行文件），拒绝继续` / `PK_GH_BIN 未通过校验（须为以 gh 结尾的绝对路径）：…`（`packaging/setup-pk/publish.sh` 退出码 4） | 设了 `PK_GH_BIN` 但该文件不存在/不可执行（前者），或不是「绝对路径且基名 `gh`」（后者） | 改成指向真实的 `gh` 可执行文件，或取消 `PK_GH_BIN` 走固定白名单解析（/usr/local/bin、/opt/homebrew/bin、sysbin 五目录；不查 PATH） |
| `固定系统位置缺少落盘/解包工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（退出码 4；install.sh：`固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`）或 `固定系统位置缺少解包/落盘工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`（退出码 4；install-gui.sh：`固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`） | 固定系统目录（/usr/bin 等）缺解包/落盘工具：fail-closed 拒绝继续 | 装上对应工具（如 Debian/Ubuntu：`apt-get install tar unzip coreutils`）后重跑 |
| 自己 `--base` 指向的源 | 同上：缺 `.sig` 或缺 ssh-keygen 都拒绝安装（不再只比 sha256） | 放好 `.sig`，或显式加 `--skip-verify` |


`--skip-verify` 会跳过签名与 sha256 **两者**，只在确认来源可信时用。`pk doctor` 的
`TRUST_KEYS` / `TRUST_KEYS_UNCONFIGURED` 告诉你本版 pk 内置了几把公钥。
