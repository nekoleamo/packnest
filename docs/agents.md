# Agent 接入指南（pk）

> 给 AI agent（pi / Claude / Cursor 等）的 **pk 视角口径**：什么时候调哪条命令、
> 退出码怎么读、`--json` 里哪些字段稳定。机器契约的完整定义见
> [json-schema.md](json-schema.md)（`schema: 1` 冻结）。
> 本文件与 [docs/en/agents.md](en/agents.md) 同步维护。

## 硬约定

1. **一律带 `--json`**：这是 GUI 与脚本的唯一机器契约（`schema: 1`，字段只增不改）。
2. **先看退出码**，再看 `--json` 输出；不要对中文人读文案做字符串匹配
   （事件里的 `msg` 与失败对象的 `error.msg` 只是尽力而为的人话）。
3. **不要交互**：`uninstall` / `uninstall --all` 这类破坏性命令在非交互下没有 `--yes`
   会直接退出 1；确认过用户意图后带 `--yes`，
   先跑 `--dry-run` 的命令先用 `--dry-run`。
4. **需要断网时加 `--offline`**：缓存命中时安装是 0 网络。
5. **命令行 10 个命令固定**：`install` / `uninstall` / `use` / `list` / `which` / `mirror` / `doctor` / `env` / `gc` / `upgrade`。
   不要发明其它命令；等价能力都在这些命令的开关里。

## 何时用哪个命令

| 命令 | 什么时候用 | 关键开关 |
|---|---|---|
| `pk install` | 装/重装运行时（node / npm / pnpm / bun / go / python）；无参数时读 `pk.toml` 或 `package.json` 的 `engines.node` | `--dry-run` `--offline` `--force` `--frozen` `--jobs N` `--atomic` `--quiet` `--corepack` `--no-corepack` `--insecure` |
| `pk uninstall` | 台账驱动卸载；删某个工具/版本，或 `--all` 清掉 pk 装过的一切 | `--force` `--all` `--purge` `--keep-cache` `--self` `--yes` |
| `pk use` | 把已装版本切成全局默认，或 `--project` 固定到项目 `pk.toml`，或 `--lock` 只刷锁 | `--project` `--lock` `--yes` |
| `pk list` | 看已装工具/版本、可装版本、以及是否过期 | `--available` `--refresh` `--all` `--limit N` `--major X`；也可跟工具名 |
| `pk which` | 某个命令名（shim）最终解析到哪个真实二进制 | 无 |
| `pk mirror` | 镜像档：`list` / `probe` / `use <档位>` / `write` | probe 有 `--tool`；write 有 `--file` |
| `pk doctor` | 环境体检（PATH/shim/台账/镜像/全局包/其它管理器） | `--globals` `--foreign` `--probe` `--fix` |
| `pk env` | 输出 shell 环境片段；或把托管块写进 rc / 删掉 | `--shell S` `--write` `--unset` `--completion S` `--rc F` `--project` |
| `pk gc` | 回收零引用版本与超限缓存 | `--dry-run` `--cache-max 20G` `--keep N` |
| `pk upgrade` | 把已装工具升到索引最新（旧版本保留，npm 随 node）；`--self` 检查/升级 pk 自己 | `--dry-run` `--self` `--check` `--force` |

## 退出码（固定，不随版本变）

| 退出码 | 含义 | agent 处置 |
|---|---|---|
| `0` | 成功 | 读 `--json` 结果 |
| `1` | 通用失败（业务/环境原因） | 读 `error.code` 与 `error.msg`，按提示修 |
| `2` | 用法错误（命令/参数不合法） | 修调用参数，别重试同一参数 |
| `3` | 网络错误 | 可换镜像档或用 `--offline` 重试 |
| `4` | 校验失败（sha256/签名/摘要不符） | 停下报人，不要绕过校验 |
| `5` | 台账锁被另一个 pk 进程占用 | 等其它 pk 结束再重试 |

## `--json` 字段表（摘要，完整见 [json-schema.md](json-schema.md)）

| 命令 | 稳定字段 |
|---|---|
| `pk install --json` | NDJSON 事件流（见下节）；失败时追加一条无 `ev` 的 `error` 对象 |
| `pk uninstall <工具> --json` | `tool`、`removed[]`（失败带 `error`） |
| `pk uninstall --all --json` | `removed[]`、`purged`、`root`、`channel`、`self_hint`、`failures[]` |
| `pk use --json` | `tool`、`version`、`config`（`--project` 另有项目范围字段） |
| `pk list --json` | `tools[].{name,version,active,path,npm{version,replaced},requires,verified,size_bytes,source}`、`outdated[].{name,installed,latest,advice}` |
| `pk list --available --json` | `tools[]`（已装台账条目，与 `pk list --json` 同形）、`mirror`、`available[].{name,latest,lts,recent,requires,stale,source,error}` |
| `pk list <工具> --json` | `tool`、`latest`、`lts`、`total`、`installed[]`、`available[]`、`stale` |
| `pk which --json` | `name`、`path`、`shim` |
| `pk mirror list --json` | `current`、`mirrors[].{name,display,registry,current}` |
| `pk mirror probe --json` | `results[].{url,ok,status,latency_ms,checked_at,err}` |
| `pk mirror use <档位> --json` | `mirror`（当前档位） |
| `pk doctor --json` | `ok`、`issues[].{code,severity,message,detail}`、`fixed[]`、`reload` |
| `pk env --json` | `shell`、`path[]`、`env[].{key,value}`、`script_hint`；`--write` 另有 `rc`/`rcs[]`/`block`/`reload` |
| `pk gc --json` | `Removed`、`CacheRemoved`、`KeptRef`、`KeptRecent`、`FreedBytes`、`DryRun`、`cache_max_bytes`、`keep` |
| `pk upgrade --json` | `dry_run`、`changed`、`failed`、`items[].{tool,from,to,changed,skipped,error}` |
| `pk upgrade --self --json` | `current`、`latest`、`update_available`、`channel`、`channel_hint`、`source`、`sources[]`、`applied` |

`pk --version --json` 返回 `{schema,name,version,go,os,arch}`，可用于握手校验可执行版本。

## install 的 NDJSON：按 `tool` 分组还原

`pk install --json` 每行一个独立 JSON 对象，`ev` 是判别字段；
多工具并行安装时组间可以交错，**每行都带 `tool`**，
按 `tool` 分组即可还原单工具事件流：

```json
{"ev":"resolve","tool":"node","version":"22.23.4"}
{"ev":"resolve","tool":"pnpm","version":"12.18.0"}
{"ev":"download","tool":"node","version":"22.23.4","bytes":47100000,"source":"https://…"}
{"ev":"verify","tool":"node","version":"22.23.4","mode":"network","ok":true}
{"ev":"companion","tool":"node","version":"22.23.4","replaced":"11.20.9","path":"…"}
{"ev":"done","tool":"node","version":"22.23.4","path":"…"}
{"ev":"done","tool":"pnpm","version":"12.18.0","path":"…"}
```

- 单工具顺序保证：`resolve → (cache|download) → verify → [companion] → done`；
  `--dry-run` 是 `resolve → plan`（没有 `done`）；`--atomic` 失败时该目标出现 `abort`。
- `ev` 只增不改：**忽略不认识的 `ev`**，不要因为新事件报错。
- 失败时还会有一条**没有 `ev` 的对象**（`schema:1` + `error`），把它当非事件处理：
  失败判定优先看退出码，`error.code` / `error.args` / `error.exit` 用于细分。

## 常见任务

### 1. 装 node 22 并验证

```bash
pk install node@22 --json
# 退出码 0 后：从 NDJSON 里找 tool=node 的 done 事件（path 是落盘目录）
pk which node --json        # path 指向刚装的 node
pk list --json              # tools 里 node 条目 active=true，npm 为配对版本
```

### 2. 查哪些已装版本过期

```bash
pk list --json              # 读 outdated[]：name / installed / latest / advice
pk upgrade --dry-run --json # 只看会从哪个版本升到哪个，不下载
```

### 3. 切全局默认版本

```bash
pk use node@22.23.4 --json  # 只切已安装版本；没装时会要求确认，可加 --yes
# --project 固定到当前项目的 pk.toml + pk.lock；--lock 只刷新锁
```

### 4. 清理旧版本

```bash
pk gc --dry-run --json      # 先看会删什么（Removed / CacheRemoved / FreedBytes）
pk gc --keep 2 --json       # 每个工具保留最新 2 个版本，其余零引用版本回收
```

## 与 MCP 的关系

仓库自带 `cmd/pk-mcp`（零第三方依赖的 stdio JSON-RPC MCP server）：把 10 个命令映射成
`pk_install` / `pk_uninstall` / `pk_use` / `pk_list` / `pk_which` / `pk_mirror` /
`pk_doctor` / `pk_env` / `pk_gc` / `pk_upgrade` 十个 tool，内部仍是子进程调用 `pk --json`。
MCP 的参数面是 CLI 的**子集**：每个 tool 用 `inputSchema` 声明自己的字段，
校验类型/必填/枚举（枚举收 CLI 合法别名、
大小写不敏感；可选项空串按缺省；CLI 入口对 shell/action/completion 统一转小写），
位置参数不许为空串、也不许以 `-` 开头（空串不折叠成未传，防旗标注入）；不合法输入一律回 JSON-RPC
`invalid params` (-32602)，不会把值静默塞进 CLI 参数。
没在 schema 里声明的开关请直接用 CLI。
v1.10.0 起发布归档与安装脚本会同时装好 `pk-mcp`（与 `pk` 同目录），`pk upgrade --self` 一并换新。
不确定直接用 shell 还是 MCP 时，先看该 tool 的 `inputSchema` 有没有你要的参数，否则按宿主环境选 shell。
