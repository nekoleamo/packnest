# setup-packnest（GitHub Action）

在 CI 里装 `pk` 并按 `pk.toml` 装好项目工具链，**装一次，缓存后面全命中**。

```yaml
- uses: nekoleamo/setup-pk@v1
  with:
    version: 1.10.0
    installer-sha256: 9f2c…（见下）
- run: node -v && pnpm -v      # 版本都来自你的 pk.toml
```

## 输入

| 输入 | 默认 | 说明 |
|---|---|---|
| `version` | `1.10.0` | packnest（`pk` CLI）的版本，不带 `v` |
| `installer-sha256` | **必填** | 该版本 `scripts/install.sh` 的 sha256 |
| `install-dir` | `$RUNNER_TOOL_CACHE/pk/<ver>/bin` | pk 装到哪 |
| `cache` | `true` | 是否缓存 `PK_CACHE` |
| `cache-dir` | `$RUNNER_TEMP/pk-cache` | 缓存目录（只放 Archives/meta/corepack/npm 缓存） |
| `cache-key-extra` | 空 | 追加到缓存 key（例如别的清单文件 hash） |
| `skip-verify` | `false` | 透传安装脚本 `--skip-verify`（不推荐） |
| `install` | `true` | 装完 pk 后是否立刻 `pk install` |
| `working-directory` | `.` | 读 `pk.toml` / `pk.lock` 的目录 |

输出：`pk-version`、`cache-hit`。

## 怎么算这个 `installer-sha256`

安装脚本会随每个 tag 发布，值必须**跟着版本换**：

```bash
# 换成你要 pin 的版本；不写死时注释掉下面这行 V=1.10.0、取消注释它下一行的派生（同块只留一种 V 来源，否则会被派生行覆盖）
V=1.10.0
# V=$(git tag --list 'v[0-9]*' | sed 's/^v//' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1); [ -n "$V" ] || { echo "没找到 vX.Y.Z tag" >&2; exit 1; }
rel="https://gitee.com/null_593_5354/packnest/releases/download/v${V}"
raw="https://gitee.com/null_593_5354/packnest/raw/v${V}"
tmp=$(mktemp -d) || exit 1
# 全部先落盘再校验非空：404/断网时 curl -f 直接失败，不会拿空串去 shasum 出一个“合法”的 e3b0c…
curl -fsSL -o "$tmp/install.sh" "$raw/scripts/install.sh" && [ -s "$tmp/install.sh" ] \
  && curl -fsSL -o "$tmp/checksums.txt" "$rel/checksums.txt" && [ -s "$tmp/checksums.txt" ] \
  && curl -fsSL -o "$tmp/checksums.txt.sig" "$rel/checksums.txt.sig" && [ -s "$tmp/checksums.txt.sig" ] \
  && curl -fsSL -o "$tmp/provenance.json" "$rel/provenance.json" && [ -s "$tmp/provenance.json" ] \
  && curl -fsSL -o "$tmp/allowed_signers" "$raw/internal/verify/keys/allowed_signers" && [ -s "$tmp/allowed_signers" ] \
  || { echo "下载失败（404/断网），未产出哈希" >&2; rm -rf "$tmp"; exit 1; }
# 校验链（注意 ① 的 allowed_signers 与产物同取一个下载面，只算 TOFU 层、不是独立信任根；
# 真正的独立锚是 ③ 本机 git 仓库 tag 互证）：
# ① 用仓库下载的发布公钥验 checksums.txt.sig（sshsig）
ssh-keygen -Y verify -f "$tmp/allowed_signers" -I release@packnest.dev -n pk-release \
  -s "$tmp/checksums.txt.sig" < "$tmp/checksums.txt" >/dev/null 2>&1 \
  || { echo "checksums.txt.sig 验签失败，拒绝 pin" >&2; rm -rf "$tmp"; exit 1; }
# ② 验签过的清单里有 provenance.json（记着 commit），它的 sha256 必须与清单一致
want=$(awk '$2=="provenance.json"{print $1}' "$tmp/checksums.txt")
got=$(shasum -a 256 "$tmp/provenance.json" | cut -d' ' -f1)
[ -n "$want" ] && [ "$want" = "$got" ] || { echo "provenance.json 与验签后的清单不一致，拒绝 pin" >&2; rm -rf "$tmp"; exit 1; }
# ③ 该 commit 必须就是本机 git 仓库里 tag v${V} 指向的提交，且它上面的 scripts/install.sh 与下载内容逐字一致
commit=$(sed -n 's/.*"commit"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{40\}\)".*/\1/p' "$tmp/provenance.json")
[ -n "$commit" ] && [ "$(git -C <本机 packnest 仓库> rev-parse "v${V}^{commit}")" = "$commit" ] \
  && git -C <本机 packnest 仓库> show "${commit}:scripts/install.sh" | cmp -s - "$tmp/install.sh" \
  || { echo "install.sh 与验签过的 commit 里那份不一致，拒绝 pin" >&2; rm -rf "$tmp"; exit 1; }
shasum -a 256 "$tmp/install.sh" | cut -d' ' -f1; rm -rf "$tmp"
# 输出就是 installer-sha256 的值（也记录在仓库 docs/publishing.md 的发版清单里）
```

实例（v1.6.0 的值，**仅为格式展示**——已人工核验；新版本禁止照抄这条现算命令，按上面 ① ② ③ 的验签链算）：

```bash
$ tmp=$(mktemp) && curl -fsSL -o "$tmp" "https://gitee.com/null_593_5354/packnest/raw/v1.6.0/scripts/install.sh" && [ -s "$tmp" ] && shasum -a 256 "$tmp" | cut -d' ' -f1; rm -f "$tmp"
f4cbfab385f94bd15d4cbbb5345a2ed37e4ef71a7024179dbec6827283a6729c
```

为什么自己 pin 而不是"信任 https"：action 会**执行**这段脚本。pin 住 tag 的内容，镜像站就算被换包也执行不了
别人的脚本 —— 这与 pk 对产物的 sshsig 签名是同一个威胁模型（`pk` 二进制本身仍会被安装脚本验签）。

## 缓存怎么命中

key = `pk-cache-<os>-<arch>-<version>-<pk.toml/pk.lock/package.json 的 hash>-<cache-key-extra>`，
restore-keys 前缀回退到"同 os/arch/version 的最近一份"。

- **第一次**：未命中 → 下载产物、校验、解压，缓存目录写满；
- **第二次往后**：命中 → `pk install` 读缓存里的归档与索引，**零网络**（可离线跑）；
- `pk.toml` / `pk.lock` 一改 key 就变（清单变了必须重新解析，不能吃旧缓存）。

缓存只挂 `PK_CACHE` 是有意的：台账（`state/`）、shim（`bin/`）、锁（`pk.lock`）每次都重新算，
否则会出现"缓存里的台账说装了 node@20，清单写着 22"这种互相矛盾的状态。

## 示例

| 文件 | 用途 |
|---|---|
| `examples/ci.yml` | 项目里的日常用法（装完直接跑测试） |
| `examples/self-test.yml` | 本 action 自己的验收：**冷缓存 → 热缓存** 两条路径，命中时断言零网络 |

## 已知边界

- 只有 `linux/macOS`（跑 bash）与 `windows`（Git Bash）三种 runner；别的系统自己 `sh install.sh`；
- `pk install --frozen` 需要仓库里提交了 `pk.lock`（没提交就按 `pk.toml` 解析）；
- 这个 action **不替你做** `npm ci` / `pnpm install`：它只保证"运行时与包管理器版本正确"，依赖安装仍是你自己的事。

## 建仓步骤（一次性，约 2 分钟）

这个目录是给**独立仓库** `nekoleamo/setup-pk` 用的；packnest 仓库只留源文件。

**gh 的固定解析口径**（publish.sh 不查任意 PATH，防同名命令劫持）：gh 必须能从 `PK_GH_BIN`（显式绝对路径可执行文件，如 `PK_GH_BIN="$(command -v gh)"`）、标准固定目录 `/usr/local/bin`、`/opt/homebrew/bin` 或 `scripts/lib/sign.sh` 的 sysbin 五目录之一解析到。macOS 的 `/usr/bin/gh` 受 SIP 保护不存在；Homebrew 装在 `/opt/homebrew/bin` 或 `/usr/local/bin` 时可直接命中，装在其它前缀就用 `PK_GH_BIN` 指过去或把 gh 链到 `/usr/local/bin`。下面的手动步骤在普通 shell 里直接跑 `gh` 不受此限，但 `publish.sh` 自身必须按上述口径能找到 gh（缺了 exit 4 并列出固定目录与 `PK_GH_BIN`）。

**最省事：一条命令**（幂等，可重复跑；会自己算好 pin 值）：

```bash
sh packaging/setup-pk/publish.sh --dry-run   # 先看它要做什么
sh packaging/setup-pk/publish.sh             # 建仓 + 推四件 + 设变量 + 打 v1
```

它默认取**最近一个 `vX.Y.Z` tag**（按数字三段排序，`gui-v*` 等别的 tag 不算），并用那个 tag 上 `scripts/install.sh` 的 sha256 做 pin；
要换版本：`sh packaging/setup-pk/publish.sh --version <版本>`。
需要在本仓库的 git clone 内运行、且本地已有对应 `v<版本>` tag（缺 tag 先 `git fetch --tags`；也可显式传 `--sha256`；`--version` 与 `--sha256` 都给时无需本地 clone/tag）。

> 打完 `v1` 后脚本会打印新的 peeled commit SHA（`V1_COMMIT`）；若发布的是 `nekoleamo/setup-pk`，**必须**把 packnest 仓库 `.github/workflows/ci.yml` 里 `setup-pk` v1 白名单的 `want=` 一行同步改成这个 SHA，否则 main 的 check job 会因 v1 指向与白名单不符而判红而判红（发版强制重打 v1，CI 每轮用 `git ls-remote` 核验 tag 指向）。发布其它 owner/repo 不涉及。

**手动做**的话是下面四步：

```bash
# 1) 建空仓库（public，Action 必须 public 才能被外部仓库引用）
gh repo create nekoleamo/setup-pk --public \
  --description "Install packnest (pk) and the toolchain declared in pk.toml"

# 2) 只把这四件推过去（不要带 packnest 的整棵树）
work=$(mktemp -d) && cd "$work" && git init -q
cp <packnest>/packaging/setup-pk/action.yml .
cp <packnest>/packaging/setup-pk/README.md .
mkdir -p .github/workflows && cp <packnest>/packaging/setup-pk/examples/self-test.yml .github/workflows/
cp <packnest>/packaging/setup-pk/examples/ci.yml examples-ci.yml   # 示例，不放 workflows
git add -A && git commit -qm "setup-packnest action" && git branch -M main
git remote add origin git@github.com:nekoleamo/setup-pk.git && git push -q -u origin main

# 3) 仓库变量（Settings → Variables，或 gh api）：self-test 会用它们
#    PK_VERSION 必须 ≥ 1.8（warm 断言依赖 PK_CACHE/alias 上游摘要别名），示例取当前 1.10.0
V=1.10.0
gh variable set PK_VERSION --repo nekoleamo/setup-pk --body "${V}"
#    PK_INSTALLER_SHA256：最省事是直接跑 publish.sh（在本机 git 仓库按 v<版本> tag 取 scripts/install.sh 现算并设变量，不从下载面拉）；
#    手动设就按上面「怎么算这个 installer-sha256」那节跑验签链（checksums.txt.sig 验签 →
#    provenance.json 的 commit 与本地 tag 互证 → 与下载内容逐字比对）得出的哈希再贴进来
_sha=<上面那节输出的 64 位哈希>
[ ${#_sha} -eq 64 ] || { echo "installer sha256 必须是 64 位（按上面那节算，别现算）" >&2; exit 1; }
gh variable set PK_INSTALLER_SHA256 --repo nekoleamo/setup-pk --body "$_sha"

# 4) 打 tag 让外部仓库能按主版本引用（`uses: nekoleamo/setup-pk@v1`）
git tag -a v1 -m "setup-packnest v1" && git push -q origin v1
# 拿到 v1 实际指向的 commit（peeled SHA），同步填进 packnest 仓库 .github/workflows/ci.yml
# 的 setup-pk v1 白名单 `want=` 一行（否则 main 的 check job 判红）
git rev-parse 'v1^{commit}'
```

**验收（DoD，已达成 2026-11-14；2026-12-21 订正为现有五个 job）**：`nekoleamo/setup-pk` 的 `self-test` 五个 job 全绿 ——
`version-gate-negative` 非法 version 在解析步骤 exit 2 且报错含 `X.Y.Z`；`cold` 断言 `cache-hit=false` 且
真的出现 `download` 事件；`warm` 断言 `cache-hit=true`，删掉工具树与 `state/` 后重装出 `cache` 事件且**没有** `download`；
`sha256-gate-negative` 错误/含内部空白的 `installer-sha256` exit 4；`install-dir-space` 验证含空格安装目录。

两处测试自身的坑（踩过，别重犯）：
1. 冷路径要 `install: 'false'` 自己跑 `pk install --json`，否则 action 已经装完，事件里只有 resolve；
2. 使用缓存的 `cold` / `warm` 两个 job 都必须传 `cache-key-extra: ${{ github.run_id }}`，否则第二次运行 cold 就命中缓存，"冷"不冷。

⚠️ 已知边界（R-CACHE-1）：pk ≥ 1.8 靠 `PK_CACHE/alias` 上游摘要别名，新 runner 删掉 `state/` 后只挂 `PK_CACHE` 也能热命中（warm job 正断言零 `download`）；只有 pk < 1.8 或 alias 缺失时才会退回重新下载产物。

> 为什么 `installer-sha256` 用仓库变量而不是写死在 action 里：变量可以按版本改，而 action 代码不变；
> 且换版本时 pin 值必须跟着换（tag 下的脚本内容变了），写死会静默失效。
