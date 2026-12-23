# pk CLI reference (English)

> **English** · [中文](../cli.md)
>
> Applies to **packnest v1.10.x**. Every example can be copy-pasted; lines starting with `$` are
> commands, everything else is sample output. The Chinese version ([docs/cli.md](../cli.md)) carries
> the same material with more narrative detail — this page is the practical reference.
>
> The command surface is fixed at 10: `install` `uninstall` `use` `list` `which` `mirror` `doctor`
> `env` `gc` `upgrade`, plus `version` and `help`.

## Contents

- [0. One-minute start](#0-one-minute-start)
- [1. install](#1-install)
- [2. list](#2-list)
- [3. which](#3-which)
- [4. use](#4-use)
- [5. uninstall](#5-uninstall)
- [6. mirror](#6-mirror)
- [7. doctor](#7-doctor)
- [8. env](#8-env)
- [9. gc](#9-gc)
- [10. upgrade](#10-upgrade)
- [11. version / help](#11-version--help)
- [12. Global flags and exit codes](#12-global-flags-and-exit-codes)
- [13. Common recipes](#13-common-recipes)
- [14. Troubleshooting](#14-troubleshooting)

---

## 0. One-minute start

```bash
# install packnest itself (recommended: one line from gitee, no GitHub access)
$ curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh | sh
# Windows: iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB | iex
# Or: brew install nekoleamo/packnest/packnest / scoop install packnest

# pick a mirror profile (once; afterwards `auto` decides by itself)
$ pk mirror use cn

# install Node — the newest compatible npm comes with it
$ pk install node@22

# make the shim directory visible to your shell
$ pk env --write && source ~/.zshrc
$ node -v && npm -v
```

`pk env --write` is the only command that touches your shell rc, and it only rewrites its own
`# >>> packnest >>>` block. Without it you can use `eval "$(pk env --shell bash)"` per session.

## 1. install

```
pk install [tool[@version]]... [--dry-run] [--frozen] [--insecure] [--force] [--force-rehash] [--quiet] [--jobs N] [--atomic] [--corepack|--no-corepack]
```

Scope is decided by the current directory, not by a flag:

| Directory | Behaviour |
|---|---|
| has `pk.toml` | installs what the file declares and writes/refreshes `pk.lock` |
| no `pk.toml` | installs into the shared root and **sets it as the global default** if that tool has none |

### 1.1 Version syntax

| Spec | Meaning |
|---|---|
| `node@22` | newest patch of 22.x |
| `node@22.22` | newest patch of 22.22.x |
| `node@22.22.2` | exact version |
| `node@latest` | newest stable |
| `node@lts` | newest LTS |
| `node@^20.17` / `node@>=20` | semver range, passed to the constraint solver |

```bash
$ pk install node@22            # newest 22.x
$ pk install node@22.22.2       # exact; still fetches checksums
$ pk install node@22 --dry-run  # resolve only: version + artifact URL + checksum source (writes nothing)
$ pk install                    # install everything declared in ./pk.toml
```

### 1.2 Tools

`node` · `npm` · `pnpm` · `bun` · `go` · `python`

`npm` is not installed on its own: it is a companion of Node, paired by exact Node version. `pnpm`
requires Node to be present first — runtimes are never installed implicitly. Its artifact is the
registry **platform package** `@pnpm/exe.<os>-<arch>` (a real binary, usable offline right after
install); those platform packages exist from pnpm **11** onwards — for older versions use corepack or
`npm i -g pnpm@10`.

### 1.3 Offline install

If the artifact is already cached, the install performs **zero network requests** and verifies
against the local TOFU table:

```bash
$ pk --offline install node@22.22.2
```

### 1.4 CI: strict lock file

```bash
$ pk install --frozen
```

`--frozen` resolves nothing: it installs exactly what `pk.lock` says and exits non-zero if
`pk.toml` and the lock disagree (floating aliases such as `latest`/`lts` are rejected — pin them with
`pk use --lock` first).

**No `pk.toml`? `package.json` is enough (since 1.5).** When the directory only has a `package.json`,
its `engines.node` becomes the node range:

```bash
$ pk install                      # engines.node: "^20.17 || >=22.9"
installing node per package.json engines.node: ^20.17 || >=22.9
```

Precedence: command-line args > `pk.toml` `[tools]` > `package.json` `engines.node` (node only, read-only).
An unparsable range fails immediately with advice; a malformed `package.json` only prints a note and never
blocks an explicit install. `pk.lock` is written **only** when `pk.toml` exists — pk does not drop extra files
into your repo.

**Cache outside `PK_ROOT`:** `PK_CACHE=/mnt/ci-cache` moves the artifact cache (`archives/`), the index cache
(`meta/`) and the corepack/npm caches there; ledger, lock and shims stay in `PK_ROOT`.
`pk uninstall --all --purge` does **not** delete the `PK_CACHE` directory (it is usually a mounted volume).

### 1.5 Other flags

| Flag | Effect |
|---|---|
| `--insecure` | allow an install whose checksums cannot be cross-verified; marked `unverified` and **not** written to the TOFU table |
| `--force-rehash` | ignore the local TOFU record, re-evaluate against the checksum sources and overwrite that entry (use when upstream re-published an artifact, or the table went stale) |
| `--force` | reinstall a version that already exists |
| `--quiet` | errors only, no progress |
| `--jobs N` | parallel download segments (0 = adaptive 2-8 by artifact size, 1 = single stream; `PK_JOBS=N` sets the default; only for artifacts ≥8MB from Range-capable sources) |
| `--atomic` | all-or-nothing: if any tool fails, the whole batch is abandoned (no ledger writes, no default switch; `--json` emits `abort`) |
| `--corepack` / `--no-corepack` | global toggle persisted in `config.toml` (default off): put node's bundled corepack shims on PATH; only node ≤ 24 bundles corepack |
| `--json` | NDJSON event stream: `resolve` / `mirror` / `plan` / `cache` / `download` / `verify` / `companion` / `done` |

## 2. list

```
pk list [--available [--refresh]] [--json]
```

```bash
$ pk list
Installed:
  * node   22.23.4   177.5 MB (npm 12.2.2, bundled 10.9.9)
    pnpm   12.19.0    49.4 MB

$ pk list node                 # one tool: installed versions + installable versions
node: 877 versions installable (index latest 26.13.0, lts 26.13.0)
  installed  * 22.23.4
  available  (latest 20 shown, oldest → newest, newest at the bottom)
             26.11.0
             26.11.1
             26.12.0
             26.12.1
             26.13.0  latest · lts: Lithium
             …872 older ones above (pk list node --all, or --limit N)
  install one: pk install node@<version>

$ pk list node --all           # all 877 → switches to the grouped grid
node: 877 versions installable (index latest 26.13.0, lts 26.13.0)
  installed  (nothing yet)
  available  (all 877, oldest → newest, newest at the bottom)
   22.x  22.0.0     22.1.0     …  22.11.0l  22.11.1l …
   26.x  26.0.0     …         26.13.0 *
         legend: * latest · l LTS · + installed · @ current default
  install one: pk install node@<version>

$ pk list node --limit 5       # just the newest 5
$ pk list node --major 22      # every 22.x
$ pk list node --major 0.10    # 0.x groups by major.minor

$ pk list --available          # one line per tool: latest + 5 recent (24h cache, offline-readable)
$ pk list --available --refresh  # ignore the cache and go to the network
$ pk list node --json          # {tool, latest, lts, total, installed[], available[]}
```

Layout follows nvm/pyenv/fnm: **one version per line, ascending, newest at the bottom**, right-aligned
into a column with a tag column after it (`latest`, `lts: <codename>`, `已装` / `已装 · 当前默认`). Index fetches for npm/pnpm use the registry's **abbreviated
metadata** (~2 MB instead of ~25 MB) and every index fetch has a 45 s total timeout, so a slow
mirror reports "index fetch timed out" instead of hanging forever.

`*` marks the global default. `--json` returns `{schema, tools:[{name, version, active, path, npm,
requires, verified, size_bytes}]}`.

## 3. which

```
pk which <command> [--json]
```

```bash
$ pk which node
/Users/you/.packnest/tools/node/22.23.4/bin/node
```

`pk which pk` and `pk which packnest` must resolve to the same file — that is the dual-name
consistency check.

## 4. use

```
pk use <tool>@<version> [--project]
pk use --lock
```

| Form | Effect |
|---|---|
| `pk use node@22.22.2` | switch the **global** default: config.toml + ledger reference + shim re-point |
| `pk use node@22.22.2 --project` | pin to the **current project**: write `pk.toml` and regenerate `pk.lock`, global default untouched. If that version is not installed yet, `pk use` asks before installing it (`--yes` confirms; under `--json` / non-TTY it exits 1 with `install.use_not_confirmed`) |
| `pk use --lock` | only regenerate `pk.lock` from the existing `pk.toml` (no switch, no install) |

`use` only switches between **already installed** versions. `pk.toml` is edited by textual merge, so
your comments, ordering and grouping survive.

> After using a floating alias (`latest` / `lts`), run `pk use --lock` to pin the concrete version —
> otherwise `pk install --frozen` in CI will reject the alias.

## 5. uninstall

```
pk uninstall <tool>@<version> [--force]
pk uninstall --all [--self] [--purge] [--keep-cache] [--yes]
```

`--self` also removes the `pk` binary itself (the installer scripts record their target directory in
`state/install.json`): on macOS/Linux it unlinks the running binary; on Windows, since a running exe
cannot be deleted, it writes a `.cmd` script under `%TEMP%` and hands it to `cmd.exe` for a delayed
self-delete (effective in ~3s, log at `%TEMP%\packnest-self-remove.log`); if self-removal fails
(including no usable `cmd.exe`, script write failure, or start failure) it prints the manual removal
command for your install channel — the script channel uses `Remove-Item`, while scoop/npm/brew print
their own manager command.

`--all` removes everything pk installed: every tool directory, the shims in `~/.packnest/bin`, the
managed block in your shell rc (on Windows also the user Path registry entries), and prints the
command that removes the `pk` binary itself for your install channel. Without `--yes` it only prints
the plan. `--purge` also deletes `~/.packnest`; add `--keep-cache` to keep `cache/` for offline
reinstalls.

```
pk uninstall <tool>@<version> [--force]
```

Ledger-driven: only directories recorded in `state/installs.json` are removed, and referenced
versions (global default / project lock / required by another tool) need `--force`. The artifact
cache is kept, so reinstalling offline still works. Empty `tools/<tool>/` directories are cleaned up.

## 6. mirror

```
pk mirror list|probe|use <profile>|write
```

| Sub-command | Effect |
|---|---|
| `list` | built-in profiles (`default` / `cn` / `tuna` / `aliyun` / `ustc` / `auto`) and the current one |
| `probe` | probe index sources in parallel (results cached 6h); `--tool node` probes just one |
| `use` | switch profile (writes `config.toml`) |
| `write` | write the current profile's registry into `~/.npmrc` (backs up first, additive only) |

`auto` probes the official index once (500ms HEAD) on the first install: reachable means direct with
no extra request abroad, otherwise it falls back to a domestic mirror. The result is cached for 6h
and shows up in `pk mirror list` — and since 1.5 that cache is actually honoured, so later commands
no longer pay the 0.7s re-probe. Use `pk mirror probe` to re-check now, `pk mirror use cn` to pin.

## 7. doctor

```
pk doctor [--json] [--globals] [--probe] [--foreign]
```

Issue codes are a stable contract (GUIs and scripts depend on them):

| Code | Meaning |
|---|---|
| `PATH_ORDER` / `PATH_MISSING` | the shim directory is not first on PATH / not on PATH at all |
| `LEDGER_BROKEN` / `LEDGER_RECOVERED` | ledger corrupt / recovered from `.bak` |
| `CONFIG_BROKEN` / `MIRROR_PROFILE_INVALID` | config unreadable / unknown profile |
| `MIRROR_UNREACHABLE` | index source unreachable (`--probe` only) |
| `GO_TOOLCHAIN_NOT_LOCAL` | Go is installed but `GOTOOLCHAIN != local` |
| `GO_INSTALL_NOT_IN_PATH` | `go install` output dir (`GOBIN`, default `~/go/bin`) is not in PATH | add it to PATH or set `GOBIN` (we never set it for you) |
| `PIP_USER_SITE_UNMANAGED` | pip user-site installs (`~/.local/lib/pythonX`) are outside pk's scope | use a venv |
| `PROVIDERS_DIRS` | effective external provider manifest dirs (info) | absent ⇒ no external manifests |
| `PROVIDER_EXTERNAL_INVALID` | external manifest rejected (http not opted in / absolute path / `..` / pbs / unknown placeholder / >256KB / id ≠ filename) | fix the TOML; `pk doctor` names the file and reason |
| `PROVIDER_EXTERNAL_CONFLICT` | external manifest duplicates an existing id and is ignored | embedded always wins; pick a new id |
| `PROVIDER_HTTP_URL` | external manifest has `http://` sources let in by `PK_ALLOW_HTTP=1` | verification caps at `weak`; prefer https |
| `GLOBAL_ENGINES_UNMET` / `GLOBAL_NATIVE_ABI` / `GLOBAL_SHADOWS_PROJECT` | global package checks (`--globals`) |
| `FOREIGN_MANAGER` | proto / nvm / volta / asdf / mise / fnm / nodenv detected (read-only) |
| `FOREIGN_SHIM_PRIORITY` | another manager's shims come before `~/.packnest/bin` and will win |

Exit code is 1 when any `error`-severity issue is present, 0 otherwise.

## 8. env

```
pk env [--shell bash|zsh|sh|powershell] [--write] [--unset] [--completion SHELL] [--project] [--rc PATH]
# --shell also accepts aliases posix (bash/zsh/sh) and pwsh/ps (powershell); --completion: bash/zsh/powershell only
```

```bash
$ pk env --shell zsh               # print only, nothing on disk
$ pk env --write                   # write the managed block into your rc (idempotent)
                                   # Windows: PATH goes to the user Path registry value (immune to
                                   # ExecutionPolicy); the other vars go to the PowerShell profile
$ pk env --unset                   # remove that block again
$ pk env --completion zsh          # shell completion: eval "$(pk env --completion zsh)"
$ pk env --project                 # put the locked project versions first on PATH (direnv)
```

The snippet contains the five PATH segments (`bin` → `global/corepack/bin` → `global/bin` →
`global/pnpm` → `global/bun/bin`) plus registry/shared-prefix variables
(`npm_config_prefix`, `npm_config_cache`, `PNPM_HOME`, `BUN_INSTALL`, `COREPACK_HOME`,
`COREPACK_NPM_REGISTRY`, `GOPROXY`, `PIP_INDEX_URL`, `GOTOOLCHAIN=local`).

> The block **does not inject** `npm_config_prefer_offline` (since 1.9.1): npm's offline preference bypasses the
> staleness check on cached packuments, so `npm i pkg@latest` keeps resolving to an old version. Machines whose
> block was written by an older pk should re-run `pk env --write` after upgrading
> (see [troubleshooting.md §2.7](troubleshooting.md)).

## 9. gc

```
pk gc [--dry-run] [--cache-max 5GB] [--json]
```

Reclaims unreferenced versions (referenced ones are listed under `KeptRef`) and prunes the artifact
cache by LRU down to `cache_max` (default from `config.toml`). `--dry-run` reports without touching
the disk.

## 10. upgrade

```
pk upgrade [tool...] [--dry-run] [--json]
```

Upgrades every installed tool to the newest release in its index, then switches the global default to
the new version. **Old versions are kept** — clean them up with `pk gc --keep N`.

- no arguments = every tool in the ledger; pass names to upgrade a subset
- `npm` is skipped on purpose: it is node's companion package and is paired per exact node version,
  so it moves together with node (upgrading it alone would mismatch `engines`)
- tools that are not installed are reported, not treated as errors
- exit code `0` when everything succeeded, `1` when some tool failed (the rest still complete)
- `--json`: `{schema, dry_run, changed, failed, items[].{tool,from,to,changed,skipped,error}}`

`pk list` prints the same information as an upgrade hint, pointing at `pk upgrade <tool>`.

### 10.9 Upgrading pk itself (`--self`, since 1.9)

```bash
$ pk upgrade --self --check     # check only
  source: gitee (320ms)
current 1.9.2, latest 1.9.3 (source: gitee)
a newer release is available: pk upgrade --self (channel: script-posix)

$ pk upgrade --self             # really upgrade: download → verify → sha256 → atomic replace
  source: gitee (298ms)
  downloading packnest_1.9.3_darwin_arm64.tar.gz (gitee)
  upgraded to 1.9.3: /Users/you/.local/bin/pk
current 1.9.2, latest 1.9.3 (source: gitee)
upgraded; the next command already uses the new binary.
```

- **Source auto-picked**: gitee / GitHub are ranked with the same probe `pk mirror probe` uses (6h cache);
  the fastest one wins, and the rest are tried in order if it fails.
- **Channel-aware**: `brew` / `scoop` / `npm` installs are **never** replaced in place (that would desync the
  package manager ledger) — you only get the command to run. `--force` overrides the check.
- **No downgrade of verification**: the sshsig on `checksums.txt` (built-in key) plus the artifact sha256 must both
  pass; otherwise nothing is touched. `--json` shape: [docs/json-schema.md](json-schema.md).


## 11. version / help

```bash
$ pk version          # packnest v1.9.3 (go1.27.4, darwin/arm64)
$ pk version --json   # {schema, name, version, go, os, arch}
$ pk help install     # per-command help
```

---

## 11.9 Language (1.7)

Chinese is the default. `--lang=en` (or `export PK_LANG=en`) switches the CLI output and
`--help` text to English. The command line wins over `PK_LANG`; `LANG` is deliberately ignored
(a `C`/`en_US` CI locale should not silently change log language).

`--json` structure never depends on the language: `code`, `ev` and exit codes are the contract;
`msg`/`message` text follows the language where possible, but machine checks always read
`code`/`ev`/exit code. Since 1.8 `internal/*` mostly returns stable codes + args, with wording in
`cmd/pk/present` tables (zh/en; a few Windows system-probe errors still carry raw text), so
`--lang en` also gets English errors from internal packages.

## 12. Global flags and exit codes

| Flag | Effect |
|---|---|
| `--json` | machine-readable output — the only contract for GUIs and scripts (`schema: 1`, additive only) |
| `--json` on failure | one extra object **without** an `ev` field: `{"schema":1,"error":{"code","args","tool","spec","msg","exit"}}` (since 1.8) |
| `--offline` | forbid every network request |
| `--yes` | no interactive confirmation |
| `--root DIR` | override `PK_ROOT` (debugging / testing) |

| Exit code | Meaning |
|---|---|
| `0` | success |
| `1` | generic failure |
| `2` | usage error |
| `3` | network failure |
| `4` | checksum failure |
| `5` | another `pk` holds the lock |

## 13. Common recipes

```bash
# project-scoped pin (writes pk.toml + pk.lock, global default untouched)
$ pk use node@22.22.2 --project

# what would gc reclaim?
$ pk gc --dry-run

# which mirror actually answers right now?
$ pk mirror probe --tool node

# point every tool at an internal mirror
$ export PK_MIRROR_REGISTRY=https://npm.internal.example.com
$ export PK_MIRROR_NODE_ARTIFACT=https://mirror.internal/node/v{version}/node-v{version}-{platform}.{ext}

# verify a checksum mismatch story before overriding anything
$ pk install node@22.22.2 --dry-run      # shows artifact URL + checksum mode
```

Environment overrides: `PK_MIRROR_REGISTRY`, `PK_MIRROR_<TOOL>_INDEX`, `PK_MIRROR_<TOOL>_ARTIFACT`,
`PK_MIRROR_<TOOL>_CHECKSUM`, `PK_ROOT`, `PK_GITEE_REPO`, `PK_NPM_REGISTRY`, `PK_INSTALL_BASE`.

## 14. Troubleshooting

Full list in [troubleshooting.md](troubleshooting.md); the most common ones:

| Symptom | Fix |
|---|---|
| `node` command missing after install | `pk env --write && source ~/.zshrc`; confirm with `pk which node` |
| `every version index for <tool> is unavailable` (Chinese: `<tool> 的版本索引全部不可用`) | `pk mirror probe`; `pk mirror use cn`; check `HTTPS_PROXY` |
| `verification failed: no checksum source for <tool> is reachable` (Chinese: `校验失败: 拿不到 <tool> 的校验和（所有源都不可用）`) | use `PK_MIRROR_<TOOL>_CHECKSUM` on an intranet; `--insecure` if you trust the source |
| `verification failed: checksum sources disagree for <tool>` (Chinese: `校验失败: <tool> 的校验和源之间不一致（…）`) | the error names which source agrees with the artifact; `--insecure` after confirmation (also happens if upstream re-released) |
| `--frozen` reports a mismatch | run `pk use --lock` or `pk install` locally to refresh the lock and commit it |
| `another pk is running` | wait for it to finish; if nothing is running, remove `~/.packnest/state/lock` |
| total rollback | `rm -rf ~/.packnest` — back to "never installed" |
| command conflicts with another manager | `pk doctor --foreign`; put `~/.packnest/bin` first on PATH |
