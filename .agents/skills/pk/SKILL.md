---
name: pk
description: Install, switch, inspect, and clean up Node/npm/pnpm/bun/Go/Python runtimes with pk (packnest). Use when a user asks to install a runtime version, check installed/outdated toolchains, switch the default node version, clean old versions, or diagnose PATH/shim/mirror issues.
---

# pk（packnest）Agent Skill

当任务涉及**多语言运行时安装与管理**（node / npm / pnpm / bun / go / python）时使用本技能。

1. 先读完整 agent 口径：仓库内 `docs/agents.md`（本机路径 `~/Documents/Working/packnest/docs/agents.md`；
   英文版 `docs/en/agents.md`）。那里有 10 个命令的适用场景、退出码 0/1/2/3/4/5 语义、`--json` 字段表、
   install NDJSON 按 `tool` 分组还原的方法，以及四个常见任务样例。
2. 调用原则：**一律带 `--json`**，先看退出码再读 JSON，不要对中文人话做字符串匹配；
   破坏性命令先 `--dry-run` 或问用户，确认后加 `--yes`。
3. 命令面固定 10 个：`install` `uninstall` `use` `list` `which` `mirror` `doctor` `env` `gc` `upgrade`。
4. 宿主支持 MCP 时，可用本仓库的 `cmd/pk-mcp`（stdio JSON-RPC，零第三方依赖）把同 10 个命令暴露成
   `pk_*` tool；命令语义与 CLI 一致（内部仍是子进程调 `pk --json`），但**参数面是 CLI 的子集**并经 `inputSchema` 严格校验（位置参数空串或以 `-` 开头一律拒收；未声明的开关请直接用 CLI，见 `docs/agents.md`）。

最小示例：

```bash
pk install node@22 --json     # NDJSON 事件流，按 tool 分组找 done
pk list --json                # 已装/过期
pk use node@22.23.4 --json    # 切全局默认（只切已装版本）
pk gc --keep 2 --json         # 清旧版本
```
