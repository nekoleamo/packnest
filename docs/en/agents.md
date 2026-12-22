# Agent guide (pk)

> How AI agents (pi / Claude / Cursor, etc.) should drive **pk**: which command to call, how to read
> exit codes, and which `--json` fields are stable. The full machine contract lives in
> [docs/json-schema.md](../json-schema.md) (`schema: 1`, frozen).
> Kept in sync with [docs/agents.md](../agents.md).

## Hard rules

1. **Always pass `--json`**: it is the only machine contract for GUI and scripts (`schema: 1`, fields are additive only).
2. **Check the exit code first**, then read the JSON. Never string-match Chinese human text
   (`msg` in events and `error.msg` are best-effort human prose).
3. **Never rely on interactivity**: destructive commands such as `uninstall` / `uninstall --all`
   exit 1 without `--yes` when non-interactive. Confirm intent with the user first, use `--yes` after
   confirmation, and use `--dry-run` where a command offers it.
4. **Pass `--offline` when network is forbidden**: a cache hit installs with zero network access.
5. **The command surface is fixed at 10 commands**: `install` / `uninstall` / `use` / `list` / `which` /
   `mirror` / `doctor` / `env` / `gc` / `upgrade`. Do not invent other commands; equivalent actions are flags.

## When to use which command

| Command | Use it for | Key flags |
|---|---|---|
| `pk install` | Install/reinstall runtimes (node / npm / pnpm / bun / go / python); no args reads `pk.toml` or `package.json` `engines.node` | `--dry-run` `--offline` `--force` `--frozen` `--jobs N` `--atomic` `--quiet` `--corepack` `--no-corepack` `--insecure` |
| `pk uninstall` | Ledger-driven uninstall of a tool/version, or `--all` to remove everything installed by pk | `--force` `--all` `--purge` `--keep-cache` `--self` `--yes` |
| `pk use` | Switch the global default to an installed version, `--project` to pin in `pk.toml`, or `--lock` to refresh the lock only | `--project` `--lock` `--yes` |
| `pk list` | List installed tools/versions, available versions, and outdated entries | `--available` `--refresh` `--all` `--limit N` `--major X`; optional tool name |
| `pk which` | Resolve a command name (shim) to the real binary | none |
| `pk mirror` | Mirror profiles: `list` / `probe` / `use <profile>` / `write` | probe `--tool`; write `--file` |
| `pk doctor` | Environment check (PATH/shim/ledger/mirror/globals/other managers) | `--globals` `--foreign` `--probe` `--fix` |
| `pk env` | Print a shell env snippet, or write/remove the managed rc block | `--shell S` `--write` `--unset` `--completion S` `--rc F` `--project` |
| `pk gc` | Reclaim zero-reference versions and over-quota cache | `--dry-run` `--cache-max 20G` `--keep N` |
| `pk upgrade` | Upgrade installed tools to the latest index version (old versions kept, npm follows node); `--self` checks/upgrades the CLI binary | `--dry-run` `--self` `--check` `--force` |

## Exit codes (fixed)

| Code | Meaning | What an agent should do |
|---|---|---|
| `0` | Success | Read the `--json` result |
| `1` | General failure (business/environment) | Read `error.code` / `error.msg`, fix as suggested |
| `2` | Usage error (bad command/flags) | Fix the arguments; do not retry the same call |
| `3` | Network error | Try another mirror profile or `--offline` |
| `4` | Verification failure (sha256/signature/digest mismatch) | Stop and tell the user; never bypass verification |
| `5` | Ledger lock held by another running instance | Wait for the other process, then retry |

## `--json` field summary (see [docs/json-schema.md](../json-schema.md) for the full contract)

| Command | Stable fields |
|---|---|
| `pk install --json` | NDJSON event stream (below); on failure an extra `error` object without `ev` |
| `pk uninstall <tool> --json` | `tool`, `removed[]` (`error` when failing) |
| `pk uninstall --all --json` | `removed[]`, `purged`, `root`, `channel`, `self_hint`, `failures[]` |
| `pk use --json` | `tool`, `version`, `config` (project fields when `--project`) |
| `pk list --json` | `tools[].{name,version,active,path,npm{version,replaced},requires,verified,size_bytes,source}`, `outdated[].{name,installed,latest,advice}` |
| `pk list --available --json` | `tools[]` (installed ledger entries, same shape as `pk list --json`), `mirror`, `available[].{name,latest,lts,recent,requires,stale,source,error}` |
| `pk list <tool> --json` | `tool`, `latest`, `lts`, `total`, `installed[]`, `available[]`, `stale` |
| `pk which --json` | `name`, `path`, `shim` |
| `pk mirror list --json` | `current`, `mirrors[].{name,display,registry,current}` |
| `pk mirror probe --json` | `results[].{url,ok,status,latency_ms,checked_at,err}` |
| `pk mirror use <profile> --json` | `mirror` (current profile) |
| `pk doctor --json` | `ok`, `issues[].{code,severity,message,detail}`, `fixed[]`, `reload` |
| `pk env --json` | `shell`, `path[]`, `env[].{key,value}`, `script_hint`; `--write` adds `rc`/`rcs[]`/`block`/`reload` |
| `pk gc --json` | `Removed`, `CacheRemoved`, `KeptRef`, `KeptRecent`, `FreedBytes`, `DryRun`, `cache_max_bytes`, `keep` |
| `pk upgrade --json` | `dry_run`, `changed`, `failed`, `items[].{tool,from,to,changed,skipped,error}` |
| `pk upgrade --self --json` | `current`, `latest`, `update_available`, `channel`, `channel_hint`, `source`, `sources[]`, `applied` |

`pk --version --json` returns `{schema,name,version,go,os,arch}` and is handy for a version handshake.

## install NDJSON: regroup by `tool`

`pk install --json` emits one JSON object per line with `ev` as the discriminator. When installing
several tools in parallel, groups can interleave; **every line carries `tool`**, so regroup by `tool`
to reconstruct each single-tool stream:

```json
{"ev":"resolve","tool":"node","version":"22.23.4"}
{"ev":"resolve","tool":"pnpm","version":"12.18.0"}
{"ev":"download","tool":"node","version":"22.23.4","bytes":47100000,"source":"https://…"}
{"ev":"verify","tool":"node","version":"22.23.4","mode":"network","ok":true}
{"ev":"companion","tool":"node","version":"22.23.4","replaced":"11.20.9","path":"…"}
{"ev":"done","tool":"node","version":"22.23.4","path":"…"}
{"ev":"done","tool":"pnpm","version":"12.18.0","path":"…"}
```

- Order per tool: `resolve → (cache|download) → verify → [companion] → done`;
  `--dry-run` is `resolve → plan` (no `done`); `--atomic` emits `abort` for a failed target.
- `ev` values are additive: **ignore unknown events** instead of failing.
- On failure there is also an object **without `ev`** (`schema:1` + `error`); treat it as a non-event.
  Decide failure by exit code first; use `error.code` / `error.args` / `error.exit` for detail.

## Common tasks

### 1. Install node 22 and verify

```bash
pk install node@22 --json
# exit 0: find the done event whose tool=node (its path is the install dir)
pk which node --json        # path points at the node you just installed
pk list --json              # node entry has active=true and the matched npm version
```

### 2. Find outdated installed versions

```bash
pk list --json              # read outdated[]: name / installed / latest / advice
pk upgrade --dry-run --json # preview from -> to without downloading
```

### 3. Switch the global default version

```bash
pk use node@22.23.4 --json  # switches among installed versions; prompts if missing, add --yes
# --project pins into the current project's pk.toml + pk.lock; --lock only refreshes the lock
```

### 4. Clean old versions

```bash
pk gc --dry-run --json      # preview what would be removed (Removed / CacheRemoved / FreedBytes)
pk gc --keep 2 --json       # keep the latest 2 versions per tool and reclaim the rest
```

## Relation to MCP

This repo ships `cmd/pk-mcp`, a dependency-free stdio JSON-RPC MCP server that maps the 10 commands to
10 tools (`pk_install` / `pk_uninstall` / `pk_use` / `pk_list` / `pk_which` / `pk_mirror` /
`pk_doctor` / `pk_env` / `pk_gc` / `pk_upgrade`). Internally it still spawns `pk --json`.
The MCP argument surface is a **subset** of the CLI: each tool declares its fields in `inputSchema` and
validates types/required/enums (enums accept every CLI alias, case-insensitively after CLI-side lowercasing of shell/action/completion;
an empty optional string means default, never a positional value), and positional values must not be empty and must not start with `-` (empty is rejected rather than folded into "omitted"; flag-injection guard). Invalid input always
returns JSON-RPC `invalid params` (-32602) and never silently coerces values into CLI flags. For flags not
declared in the schema, use the CLI directly. Since v1.10.0 release archives and install scripts ship
`pk-mcp` next to `pk`, and `pk upgrade --self` replaces both together.
If unsure whether to use the shell or MCP, check the tool's `inputSchema` for the flag you need; otherwise
pick whichever fits the host environment.
