# pk CLI reference (English)

> **English** · [中文](../cli.md)
>
> Applies to **packnest v1.10.x**. Every example can be copy-pasted; lines starting with `$` are
> commands, everything else is sample output. The command surface is fixed at 10: `install`
> `uninstall` `use` `list` `which` `mirror` `doctor` `env` `gc` `upgrade`, plus `version` and `help`.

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
# pick a mirror profile (once; afterwards `auto` decides by itself)
$ pk mirror use cn
mirror profile switched to cn (wrote /Users/you/.packnest/config.toml)

# install Node — the newest compatible npm comes with it
$ pk install node@22
resolved node@22.23.4
downloading node@22.23.4: 47.7 MB
verified node@22.23.4 (network)
downloading npm@12.2.2: 2.9 MB
companion npm@12.2.2 (replaced 11.20.9)
installed node@22.23.4 -> /Users/you/.packnest/tools/node/22.23.4 (npm 12.2.2 <- bundled 11.20.9)  (now the global default)

# make the shim directory visible to your shell
$ pk env --write
wrote the managed block into /Users/you/.zshrc (nothing outside it changed; backup at /Users/you/.zshrc.pk.bak)
$ source ~/.zshrc

$ node -v && npm -v
v22.23.4
12.2.2
```

---

## 1. install

```bash
pk install [tool[@version]]... [--dry-run] [--frozen] [--insecure] [--force] [--force-rehash] [--quiet] [--jobs N] [--atomic] [--corepack|--no-corepack]
```

### 1.1 Version syntax

| Spec | Meaning | Example |
|---|---|---|
| `node@22.22.2` | exact version | `pk install node@22.22.2` |
| `node@22` | newest patch of 22.x | installs 22.23.4 |
| `node@latest` | newest stable | |
| `node@lts` | newest LTS | |
| `node` | the version pinned in `pk.toml`; otherwise newest stable | |

```bash
$ pk install node@22.22.2
resolved node@22.22.2
downloading node@22.22.2: 47.1 MB
verified node@22.22.2 (network)
installed node@22.22.2 → /Users/you/.packnest/tools/node/22.22.2 (npm 12.2.2 ← bundled 11.19.0)
```

### 1.2 Tools

| Tool | Notes |
|---|---|
| `node` | after install the bundled npm is swapped for the **newest compatible** one (resolved by reverse `engines.node` lookup, prereleases excluded) |
| `npm` | normally not installed on its own; it is Node's companion package |
| `pnpm` | needs Node: run `pk install node` first (runtimes are never installed implicitly). The artifact is the registry **platform package** `@pnpm/exe.<os>-<arch>` (a real binary, usable offline right after install); those platform packages exist from pnpm **11** onwards — for older versions use corepack or `npm i -g pnpm@10` |
| `bun` | single binary with its runtime included |
| `go` | `pk env` adds `GOTOOLCHAIN=local` (otherwise go would download another toolchain itself) |
| `python` | only python-build-standalone prebuilt archives, never built from source |

`--corepack` / `--no-corepack` is a **global toggle** persisted in `config.toml`'s `corepack` (off by
default): after installing node, that node's bundled corepack shims go into `$PK_ROOT/global/corepack/bin`
(PATH segment 2; a provider-installed `pnpm` always wins).

**Only node ≤24 bundles corepack**; on node 25+ passing `--corepack` fails with an explicit error
("this node ships no corepack: use `pk install pnpm` for pnpm/yarn") instead of silently skipping.
corepack's first fetch of pnpm/yarn goes online through `COREPACK_NPM_REGISTRY` (= the current mirror profile).

```bash
$ pk install pnpm            # when node is not installed yet
pk: missing prerequisite: pnpm needs node; run `pk install node` before installing pnpm (we never install runtimes implicitly)
```

### 1.3 See what would happen (no download, no disk writes)

`--dry-run` is a **read-only preview**: no download, no extraction, no `pk.lock` write, no stale cleanup,
no corepack replay.

```bash
$ pk install go@1.27.3 --dry-run
mirror for go: cn (132ms)
resolved go@1.27.3
  artifact https://mirrors.aliyun.com/golang/go1.27.3.darwin-arm64.tar.gz
  checksum index-inline(tofu-then-verify)
plan: go@1.27.3 (tar.gz)
```

### 1.4 Offline install (cache hit = zero network)

```bash
# prerequisite: this machine has installed node@22.23.4 before and written the TOFU digest table (see 12.6)
$ pk uninstall node@22.23.4 && pk --offline install node@22.23.4
cache hit node@22.23.4 (47.7 MB, 0 network requests)
verified node@22.23.4 (tofu)
installed node@22.23.4 → /Users/you/.packnest/tools/node/22.23.4
```

**A warm cache also works on a brand-new machine (since 1.8):** `alias/` inside `PK_CACHE=<dir>` records
「upstream-published digest → archive」, so a second machine (or a fresh CI runner with an empty `state/`)
only needs a few KB of checksums to hit a 50 MB archive directly:

```bash
# machine A (cold): really download and record the alias
PK_ROOT=/tmp/a PK_CACHE=/tmp/cache pk install node@22
# machine B (fresh state, same PK_CACHE): only cache events, no artifact download
PK_ROOT=/tmp/b PK_CACHE=/tmp/cache pk install node@22 --json | grep '"ev":"\(cache\|download\)"'
```

### 1.5 Project install / CI strict install

```bash
$ cat pk.toml
[tools]
node = "22"
npm  = "auto"

$ pk install              # install per pk.toml and write/refresh pk.lock
resolved node@22.23.4
installed node@22.23.4 -> …/tools/node/22.23.4 (npm 12.2.2 <- bundled 11.20.9)
updated pk.lock (node@22.23.4, npm@12.2.2)

$ pk install --frozen     # CI: follow the lock strictly, no resolution
$ after changing node to 24 in pk.toml, --frozen says:
pk: lock mismatch: pk.toml and pk.lock disagree (--frozen never resolves):
  node is locked at 22.23.4, which does not satisfy "24" from pk.toml
suggestion: run `pk install` locally, then commit the lock
```

**No pk.toml? `package.json` is enough (since 1.5).** When the directory only has a `package.json`,
its `engines.node` becomes the node range:

```bash
$ cat package.json
{ "engines": { "node": "^20.17 || >=22.9" } }
$ pk install
installing node per package.json engines.node: ^20.17 || >=22.9
installed node@24.15.0 → …/tools/node/24.15.0
no pk.lock written (this project has no pk.toml; add one to pin versions)
```

Precedence: command-line args > `pk.toml` `[tools]` > `package.json` `engines.node` (node only, read-only).
An unparsable range fails immediately with advice; a malformed `package.json` only prints a note and never
blocks an install. `pk.lock` is written **only** when `pk.toml` exists — pk does not drop extra files
into your repo.

**Cache outside `PK_ROOT`:** `PK_CACHE=/mnt/ci-cache` (CI volumes, pre-warmed runners) moves the artifact
cache (`archives/`), the cache alias map (`alias/`), the index cache (`meta/`) and the corepack/npm caches
there; ledger, lock and shims stay in `PK_ROOT`.

The warm cache also works for a **brand-new machine**: `archives/` uses content-addressed names
(`<sha256>.<ext>`) and `alias/` records 「upstream-published digest (registry integrity / shasum, go index
sha256, SHASUMS256.txt) → archive」. So on a new runner `pk install` only issues one few-KB checksum
request to hit a 50MB archive — provided `PK_CACHE` is cached/mounted too (which is exactly what the
`setup-pk` action caches). `pk uninstall --all --purge` does **not** delete the `PK_CACHE` directory
(it is usually a mounted volume); clean it yourself.

### 1.6 Other flags

```bash
pk install node@22 --force      # reinstall an existing version
pk install node@22 --quiet      # errors only, no progress
pk install node@22 --insecure   # allow an unverified install (marked unverified; written as an unverified entry when no checksum source is reachable, not written to the TOFU table on source conflict)
pk install node@22 --force-rehash   # ignore the local TOFU record, re-evaluate against the checksum sources and overwrite (use when upstream re-published)
pk install node@22 --json       # NDJSON event stream (for GUIs/scripts)
pk install node@22 --jobs 1     # force a single stream (default is adaptive segments; PK_JOBS=N changes the default)
pk install node@22 --atomic     # all-or-nothing: if any tool fails, the whole batch is abandoned (no ledger writes, no default switch)
```

**Multi-connection download is on by default (since 1.3):** for artifacts ≥8MB from Range-capable sources,
a cold start (no `.part` resume state) picks 2–8 segments by size (roughly 8MB each); `.part` resume,
no `Range` support, or any error falls back to a single stream. `--jobs 1` forces a single stream,
`--jobs N` fixes the segment count, `PK_JOBS=N` changes the default.

---

## 2. list

```bash
$ pk list
Installed:
  * node   22.23.4      252.3 MB (npm 12.2.2 ← bundled 11.20.9)
    node   20.18.1      238.1 MB (npm 11.21.2 ← bundled 10.8.2)
  * pnpm   12.18.0       12.4 MB
```

`*` marks the current **global default** version.

```bash
$ pk list --available                 # newest installable version per tool (index cached 24h, readable offline)
Installable (profile auto; cache 24h, offline reads cache; each tool checks "latest + a few recent + LTS"):
  bun     1.4.4       recent: 1.4.4, 1.4.3, 1.4.2, 1.4.1, 1.4.0
  go      1.27.3      recent: 1.27.3, 1.27.2, 1.27.1, 1.27.0, 1.26.10
  node    22.23.4     recent: 26.13.0, 24.15.0, 22.23.4, …
  python  3.13.18     recent: 3.13.18, 3.13.17, …

$ pk list --available --refresh        # ignore the cache and go to the network
$ pk list --json                      # machine-readable (schema 1)
$ pk list --available --json
```

---

### 2.1 One tool, all versions

```bash
$ pk list node                     # newest 20 by default
node: installable 877 version(s) (latest in index 26.13.0 · lts 26.13.0)
  installed * 22.23.4
  installable   (latest 20, oldest first, newest at the bottom)
         26.11.0
         26.11.1
         26.12.0
         26.12.1
         26.13.0  latest · lts: Lithium
         ...857 older versions not shown (pk list node --all, or --limit N)
  to install one: pk install node@<version>

$ pk list node --all               # all 877 -> switches to the grouped grid
node: installable 877 version(s) (latest in index 26.13.0 · lts 26.13.0)
  installed   (not installed locally)
  installable   (all 877, oldest first, newest at the bottom)
   22.x  22.0.0     22.1.0     22.2.0     22.3.0     22.4.0     22.5.0     22.6.0
        22.7.0     22.8.0     22.9.0     22.10.0    22.11.0l   22.11.1l …
   24.x  24.0.0     24.0.1     …
   26.x  26.0.0     …         26.13.0 *
         legend: * latest · l LTS · + installed · @ current default
  to install one: pk install node@<version>

$ pk list node --limit 5           # just the newest 5
$ pk list node --major 22          # every 22.x
$ pk list node --major 0.10        # 0.x groups by major.minor
```

**Two layouts**: when there are ≤40 versions, one version per line (right-aligned column plus `latest` /
`lts: <codename>` / `installed` tags); with more it switches to a 「grouped by major + multi-column grid」
whose column count follows the terminal width (`COLUMNS` or ioctl), using single-character markers:
`*` latest, `l` LTS, `+` installed, `@` current default.

Layout follows nvm ls-remote / pyenv install --list / fnm ls-remote: **one version per line, ascending,
newest at the bottom**, right-aligned into a column with a tag column after it:

| Tag | Meaning |
|---|---|
| `latest` | newest stable in the index |
| `lts: <codename>` | upstream-marked LTS (node has codenames like Lithium; boolean-only gets plain `lts`) |
| `installed` / `installed · current default` | installed locally / and the global default for that tool |

`--json` returns `{tool, latest, lts, total, installed[], available[]}` (`available` entries carry `lts`
and `installed`).

> Index fetches for npm/pnpm use the registry's **abbreviated metadata** (~2 MB instead of ~25 MB) and
> every index fetch has a 45 s total timeout — a slow source reports "index fetch timed out" instead of
> hanging forever.

## 3. which

```bash
$ pk which node
/Users/you/.packnest/tools/node/22.23.4/bin/node

$ pk which pk          # must resolve to the same file as packnest
/Users/you/.packnest/bin/pk
$ pk which packnest
/Users/you/.packnest/bin/pk

$ pk which npm
/Users/you/.packnest/tools/node/22.23.4/bin/npm

$ pk which nope
pk: command "nope" is not in /Users/you/.packnest/bin (see `pk list` for installed tools, `pk env` for PATH)
```

---

## 4. use

### 4.1 Switch the global default

```bash
$ pk use node@20.18.1
switched to node@20.18.1 (global default written to /Users/you/.packnest/config.toml, shims re-pointed)
$ node -v
v20.18.1
```

`pk use` **only switches to already installed** versions; it never downloads behind your back. When the
target version is not installed it asks first:

```bash
$ pk use node@18.20.4
node@18.20.4 is not installed, install it now? [y/N] y
installing node@18.20.4 first, then continuing……
…(same as `pk install`)…
switched to node@18.20.4 (global default written to ~/.packnest/config.toml, shims re-pointed)
```

- `--yes`: confirm directly (for scripts/CI) — equivalent to "install if missing, then switch";
- `--json` or non-interactive: **no prompt**, exits 1 with `install.use_not_confirmed`
  ("not confirmed to install … (add `--yes`, or confirm in an interactive terminal and retry)") so scripts
  can decide whether to re-run with `--yes`;
- answering `n` (or just Enter): do nothing, exit 1.

### 4.2 Pin to the project (global untouched)

```bash
$ cd ~/work/my-app
$ pk use node@22.22.2 --project
node@22.22.2 is not installed, install it now? [y/N] y     # omitted when already installed
…(install output)…
pinned to project: node = "22.22.2" (written to pk.toml and pk.lock updated)
use inside the project: echo 'eval "$(pk env --project)"' > .envrc && direnv allow
```

`pk.toml` becomes:

```toml
[tools]
node = "22.22.2"
```

`pk.toml` is edited by textual merge, so your comments, ordering and grouping survive.

### 4.3 Refresh the lock only (no switch, no install)

```bash
$ pk use --lock
updated pk.lock (node@22.22.2, npm@12.2.2)
```

> After using a floating alias (`latest` / `lts`), run `pk use --lock` to pin the concrete version —
> otherwise `pk install --frozen` in CI will reject the alias.

---

## 5. uninstall

### 5.1 Full uninstall (`--all`)

```bash
$ pk uninstall --all                # print the plan only
$ pk uninstall --all --yes          # runtimes + shims + rc/Path managed block (keeps cache)
$ pk uninstall --all --yes --purge  # also delete the whole ~/.packnest
$ pk uninstall --all --yes --purge --self   # also remove the pk binary itself (script channel)
```

`--all` removes: ① every runtime directory ② the shims in `~/.packnest/bin` ③ the managed block in your
shell rc (on Windows also the five user Path registry entries) ④ prints the command that removes the `pk`
binary itself for your install channel. Without `--yes` it only prints the plan; `--purge --keep-cache`
keeps only `cache/` (including the `cache/meta/` index cache) — `state/known.json` (the TOFU digest
table) and everything else under `state/` is deleted as well; before an offline reinstall, save a copy
of `state/known.json` (`--offline` needs it for the first checksum lookup and content-addressed cache
hits; without it you must go online once to rebuild the TOFU table). Exit code: 0 all succeeded / 1
something was left behind (each listed).

The curl / iwr installers record `state/install.json` so `--self` can delete precisely: on macOS/Linux it
unlinks the running binary (legal), and empty parent directories are removed; on Windows a running exe
cannot be deleted, so it writes a `.cmd` script under `%TEMP%` and hands it to `cmd.exe` for a delayed
self-delete (effective in ~3s, log at `%TEMP%\packnest-self-remove.log`); if self-removal fails
(including no usable `cmd.exe`, script write failure, or start failure) it prints the manual removal
command for your install channel — the script channel uses `Remove-Item`, while scoop/npm/brew print
their own manager command.

```bash
$ pk uninstall node@20.18.1
pk: node@20.18.1 is still referenced (global:); add --force to delete anyway

$ pk uninstall node@20.18.1 --force
uninstalled node@20.18.1 (cache kept; offline reinstall possible)
```

- Only directories recorded in the ledger are removed: anything not in `state/installs.json` is **only
  reported, never deleted**
- Removing the default version automatically switches to the newest remaining one and re-points shims
- The artifact cache is kept → reinstalling offline still works

---

## 6. mirror

```bash
$ pk mirror list
current profile: cn
    default  official        https://registry.npmjs.org
      direct abroad; may be unreachable without a proxy
  * cn       npmmirror (Alibaba)    https://registry.npmmirror.com
      China default; the only complete npm-ecosystem mirror
    tuna     Tsinghua TUNA           https://registry.npmmirror.com
    …
  (auto means automatic probing: normal commands probe only the preferred + previous best; results cached 6h)

$ pk mirror probe               # probe each tool's index sources in parallel (results cached 6h)
  OK     132ms https://registry.npmmirror.com/-/binary/node/index.json
  OK     211ms https://registry.npmmirror.com/node
  FAIL     0ms https://nodejs.org/dist/index.json
       └ request failed: context deadline exceeded

$ pk mirror use cn              # switch profile (writes config.toml)
$ pk mirror use auto            # auto: official abroad, mirror in China (result cached 6h)
$ pk mirror probe --tool node   # probe one tool only
$ pk mirror write               # write the registry into ~/.npmrc (backs up first, additive only)
```

**Profiles and `auto`**: `auto` probes the official index once (500ms HEAD) on the first install: if it
answers it uses the official source directly (no extra request abroad), otherwise it falls back to a
domestic mirror. **The result is cached for 6h and not re-probed during that window** (actually honoured
since 1.5 — before that every install re-probed, wasting 0.7s each time). Use `pk mirror probe` to
re-check now, `pk mirror use cn` to pin a profile.

---

### 6.9 After one-shot doctor fix: the environment does not take effect automatically (1.8.2)

`pk doctor --fix` repairs only two things: the PATH managed block (`pk env --write`) and the
pk/packnest entry. **The current shell does not pick up the new PATH automatically** — so the command
tells you what to do:

```bash
$ pk doctor --fix
  fixed rebuilt pk/packnest entry (pointing at the current binary)
  fixed rewrote the shell PATH managed block (`pk env --write`, idempotent)

⚠ these changes only apply to newly opened shells (the current window does not update itself):
    source /Users/you/.zshrc
    (or just open a new terminal window)
```

Advice is given per shell dialect (`reload.command` in `--json`, shown and copyable by the GUI's
"one-shot fix"):

| Environment | Advice |
|---|---|
| zsh / bash | `source <your rc>` (zsh is `~/.zshrc`, bash is `~/.bashrc`) |
| PowerShell | `. <profile>` (dot-source), or open a new PowerShell window |
| Windows registry user Path | only applies to newly opened terminals; for the current window temporarily `pk env --shell powershell \| Invoke-Expression` |
| cmd.exe / unrecognized | open a new terminal window |

## 7. doctor

```bash
$ pk doctor
  [info ] MIRROR_AUTO            mirror profile is auto: first install probes and caches for 6h
  [warn ] PATH_ORDER             /Users/you/.packnest/bin is not first on PATH
  [warn ] SHIM_MISSING           missing packnest entry (`pk install` restores it)
  [info ] FOREIGN_MANAGER        detected /Users/you/.proto; when both manage node, decide the precedence yourself (we never edit others' directories)
```

```bash
$ pk doctor --json               # machine-readable (issues array + severity decides exit code)
$ pk doctor --globals            # global package three-level check
$ pk doctor --globals --probe    # extra: tries loading .node via the current node's process.dlopen (loads the binary only, never runs package JS)
$ pk doctor --foreign            # list proto/nvm/volta/asdf/mise/fnm node versions + PATH precedence warnings
$ pk doctor --probe              # probe mirror reachability (MIRROR_UNREACHABLE)
$ pk doctor --fix                # repair the PATH block and pk/packnest entry
```

Issue codes are a stable contract (GUIs and scripts depend on them):

| Code | Meaning | Fix |
|---|---|---|
| `PATH_ORDER` / `PATH_MISSING` | bin dir not first / not on PATH | `pk env --write && source ~/.zshrc` |
| `ROOT_ON_SYNC_DIR` | `PK_ROOT` is inside a cloud-sync directory (OneDrive / Dropbox / iCloud / Google Drive / Nutstore): the sync process competes for files with pk | move it to a local disk, or use `--root <local dir>` |
| `LEDGER_SCHEMA_NEWER` | the ledger schema is newer than this binary (an older pk opened data written by a newer one) | upgrade pk: `brew upgrade packnest` or re-run the install script |
| `SHIM_ALIAS_MISMATCH` | the `pk` / `packnest` entries point at different files | `pk install`, or reinstall after `pk uninstall --all` |
| `LEDGER_BROKEN` / `LEDGER_RECOVERED` | ledger corrupt / recovered from `.bak` | the former needs manual repair, the latter is fine |
| `MIRROR_UNREACHABLE` | index source unreachable | `pk mirror use cn` or point `PK_MIRROR` at an internal mirror |
| `GO_TOOLCHAIN_NOT_LOCAL` | Go installed but `GOTOOLCHAIN != local` | `eval "$(pk env --shell bash)"` |
| `GO_INSTALL_NOT_IN_PATH` | `go install` output dir (`GOBIN`, default `~/go/bin`) not on PATH | add it to PATH, or `GOBIN=<a dir already on PATH> go install ...` (we never set GOBIN for you) |
| `PIP_USER_SITE_UNMANAGED` | pip user-site installs (`~/.local/lib/pythonX`) are outside pk's scope | use a venv if you need isolation |
| `PROVIDERS_DIRS` | effective external provider manifest dirs (info) | absent ⇒ no external manifests |
| `PROVIDER_EXTERNAL_INVALID` | external manifest rejected (http not opted in / absolute path / `..` / pbs / unknown placeholder / >256KB / id ≠ filename) | fix the TOML; `pk doctor` names the file and reason |
| `PROVIDER_EXTERNAL_CONFLICT` | external manifest duplicates an embedded (or earlier) id and is ignored | embedded always wins; pick a new id |
| `PROVIDER_HTTP_URL` | external manifest has `http://` sources let in by `PK_ALLOW_HTTP=1` | verification caps at `weak`; prefer https |
| `GLOBAL_ENGINES_UNMET` | global package `engines.node` not satisfied by the current node | switch node versions or upgrade that package |
| `GLOBAL_NATIVE_ABI` | global package contains native modules (no N-API prebuilds) | switch back to the old version or `npm rebuild <pkg>` |
| `GLOBAL_SHADOWS_PROJECT` | global commands shadow the project's `node_modules/.bin` | use `./node_modules/.bin/<cmd>` |
| `FOREIGN_MANAGER` | proto / nvm / volta / asdf / mise / fnm / nodenv detected (read-only) | |
| `FOREIGN_SHIM_PRIORITY` | another manager's shims come before `~/.packnest/bin` and will win | move `~/.packnest/bin` to the front of PATH |

Exit code is 1 when any `error`-severity issue is present, 0 otherwise.

---

## 8. env

```bash
$ pk env --shell bash
export PATH=/Users/you/.packnest/bin:/Users/you/.packnest/global/corepack/bin:/Users/you/.packnest/global/bin:…:$PATH
export npm_config_prefix=/Users/you/.packnest/global
export npm_config_globalconfig=/Users/you/.packnest/global/etc/npmrc
export npm_config_cache=/Users/you/.npm
export npm_config_registry=https://registry.npmmirror.com
export PNPM_HOME=/Users/you/.packnest/global/pnpm
export BUN_INSTALL=/Users/you/.packnest/global/bun
export COREPACK_HOME=/Users/you/.packnest/cache/corepack
export COREPACK_NPM_REGISTRY=https://registry.npmmirror.com
export GOTOOLCHAIN=local
export GOPROXY=https://goproxy.cn
```

> The managed block **does not inject** `npm_config_prefer_offline` (since 1.9.1): npm's offline
> preference bypasses the staleness check on cached packuments, so `npm i pkg@latest` / `npx pkg@latest`
> keep resolving to an old version. Machines whose block was written by an older pk should re-run
> `pk env --write` after upgrading (see [troubleshooting.md §2.7](troubleshooting.md)).

```bash
$ pk env                                          # print only (bash dialect by default; follows $SHELL)
$ pk env --shell zsh | source /dev/stdin          # apply for this shell (--shell: bash/zsh/sh/powershell; aliases posix/pwsh/ps)
$ eval "$(pk env --shell bash)"                   # apply for this shell (recommended)
$ pk env --write                                  # write the managed block into your rc (idempotent, nothing outside the block touched, backs up .pk.bak first)
$ pk env --write --rc ~/.zshrc                   # choose the rc file (default guessed from $SHELL, e.g. ~/.zshrc)
$ pk env --unset                                  # remove the managed block
$ pk env --completion zsh                         # print the completion script (bash/zsh/powershell)
$ eval "$(pk env --completion zsh)"               # enable completion (same for bash/powershell)
$ pk env --project                                # project-level: put the versions locked in pk.lock first on PATH
$ pk env --json                                   # machine-readable
```

The snippet contains the five PATH segments (`bin` → `global/corepack/bin` → `global/bin` →
`global/pnpm` → `global/bun/bin`) plus registry/shared-prefix variables (`npm_config_prefix`,
`npm_config_cache`, `PNPM_HOME`, `BUN_INSTALL`, `COREPACK_HOME`, `COREPACK_NPM_REGISTRY`, `GOPROXY`,
`PIP_INDEX_URL`, `GOTOOLCHAIN=local`).

Project-level activation (direnv recommended):

```bash
$ cd ~/work/my-app
$ echo 'eval "$(pk env --project)"' > .envrc
$ direnv allow
$ node -v            # uses the version locked in this project's pk.lock
```

---

## 9. gc

```bash
$ pk gc --dry-run
would reclaim (dry-run) 1 unreferenced version, 0 cache files, freeing about 238.1 MB
  version node@20.18.1
kept (still referenced): 2
  node@22.23.4 (global)
  pnpm@12.18.0 (global)

$ pk gc                          # really delete unreferenced versions + trim cache to cache_max (default 5GB, LRU)
$ pk gc --keep 2                 # keep the newest 2 versions per tool (reclaim other unreferenced ones)
$ pk gc --cache-max 20G          # temporarily raise the cache limit
$ pk gc --json
```

- Only ledger records are deleted; referenced ones (global default / project lock / tool dependency) are
  always kept
- `--keep N` sorts by **semver** (not string comparison: `20.10.0` is newer than `20.9.0`)
- The cache is evicted by last-used time (`state/cache.json`)
- Startup also sweeps crash leftovers (`*.tmp.*` / `*.old` / `*.part`, only older than 24h)

---

## 10. upgrade

```bash
$ pk upgrade --dry-run
  → node   22.23.4 → 26.13.1 (dry-run, not downloaded)
  ·  pnpm   12.18.0  already up to date
  ·  npm                npm is node's companion package and moves with node (upgrading it alone would mismatch engines)
dry-run: nothing was downloaded; drop --dry-run to really upgrade.

$ pk upgrade              # really upgrade: install the new version + switch the global default
  ✔ node   22.23.4 → 26.13.1
upgraded 1 tool (old versions kept; `pk gc --keep 2` cleans them up)

$ pk upgrade node         # upgrade only the named tool (pass several names to upgrade several)
$ pk upgrade --json       # {schema, changed, failed, items[{tool,from,to,changed,skipped,error}]}
```

- **Old versions are kept**: an upgrade = install the new version + switch the default; clean up with
  `pk gc --keep N`
- **npm does not participate**: it is node's companion package, paired per exact node version, so it
  moves together with node (upgrading it alone would mismatch `engines`)
- Uninstalled tools are not an error, just one line "not installed yet (run `pk install <tool>@latest`)"
- Exit code: `0` when everything succeeded, `1` when some tool failed (the rest still complete, failures
  listed one by one)
- The "upgradable" hint in `pk list` prints the `pk upgrade <tool>` command directly

---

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

- **Source auto-picked**: gitee / GitHub are ranked with the same probe `pk mirror probe` uses (6h
  cache); the fastest one wins, and the rest are tried in order if it fails
- **Channel-aware**: `brew` / `scoop` / `npm` installs are **never** replaced in place (that would desync
  the package manager ledger) — you only get the command to run; `--force` overrides the check
- **No downgrade of verification**: the sshsig on `checksums.txt` (built-in key) plus the artifact
  sha256 must both pass, otherwise nothing is touched
- `--json` shape: [docs/json-schema.md](../json-schema.md)

## 11. version / help

```bash
$ pk --version
packnest v1.9.3 (go1.27.4, darwin/arm64)

$ pk version
packnest v1.9.3 (go1.27.4, darwin/arm64)

$ pk --json version
{
  "schema": 1,
  "name": "packnest",
  "version": "1.9.3",
  "go": "go1.27.4",
  "os": "darwin",
  "arch": "arm64"
}

$ pk help                    # overview
$ pk help install            # per-command help
$ pk install --help          # same
```

---

## 11.9 Language (1.7)

Chinese is the default. `--lang=en` (or `export PK_LANG=en`) switches the CLI output and `--help`
text to English:

```bash
pk --lang=en install node@22
PK_LANG=en pk list
```

- The command line wins over `PK_LANG`; `LANG` is deliberately ignored (a `C`/`en_US` CI locale should not
  silently change log language).
- `--json` structure never depends on the language: `code`, `ev` and exit codes are the contract;
  `msg`/`message` text follows the language where possible, but machine checks always read
  `code`/`ev`/exit code.
- Since 1.8 `internal/*` returns stable codes + args only, with wording in `cmd/pk/present` tables
  (zh/en; a few Windows system-probe errors still carry raw text), so `--lang en` also gets English
  errors from internal packages.

## 12. Global flags and exit codes

| Flag | Effect |
|---|---|
| `--json` | machine-readable output; `install` is an NDJSON event stream (`resolve` / `mirror` / `plan` / `cache` / `download` / `verify` / `companion` / `done` / `abort`) |
| `--offline` | forbid every network request (cache hits still install) |
| `--yes` | no interactive confirmation |
| `--root DIR` | override `PK_ROOT` (debugging / isolation) |

| Exit code | Meaning |
|---|---|
| `0` | success |
| `1` | generic failure (including "still referenced, needs `--force`") |
| `2` | usage error |
| `3` | network failure (including all probes failing) |
| `4` | checksum failure (hash mismatch, missing checksum, disagreeing sources) |
| `5` | another `pk` holds the global lock |

On failure (since 1.8) stdout also emits one extra object **without** an `ev` field, so scripts can branch
on the code:

```json
{"schema":1,"error":{"code":"install.not_in_ledger","args":["node","1.0.0"],"tool":"node","spec":"1.0.0","msg":"…","exit":1}}
```

`code` is the stable issue code (omitted when not registered), `args` are the code-table arguments, `msg`
is just human text, `exit` matches the process exit code. See [docs/json-schema.md](../json-schema.md)
「失败输出」 for the full contract.

---

## 13. Common recipes

### 12.1 Fresh machine (in China) from zero to usable

```bash
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]   # recommended: land in a private mktemp file first, then run; 404/network errors fail loudly
# Windows PowerShell: $f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
# Or: brew install nekoleamo/packnest/packnest / scoop install packnest

pk mirror use cn
pk install node@22
pk env --write && source ~/.zshrc
node -v && npm -v && pnpm -v   # pnpm requires `pk install pnpm` first
```

### 12.2 Pin versions in a project (and in CI)

```bash
cd my-app
pk install node@22            # install first
pk use node@22.22.2 --project # pin to pk.toml + pk.lock
git add pk.toml pk.lock && git commit -m "chore: pin node"
# CI:
pk install --frozen
```

### 12.3 Use project versions automatically (direnv)

```bash
echo 'eval "$(pk env --project)"' > .envrc && direnv allow
```

### 12.4 Keep several Node versions for compatibility testing

```bash
for v in 18 20 22 24; do pk install node@$v; done
pk use node@18 && node -v
pk use node@24 && node -v
pk gc --dry-run                       # see which versions are unreferenced and reclaimable
```

### 12.5 Internal / self-hosted mirror

```bash
export PK_MIRROR_REGISTRY=https://nexus.local/repository/npm/
export PK_MIRROR_NODE_INDEX=https://nexus.local/node/index.json
export PK_MIRROR_NODE_ARTIFACT=https://nexus.local/node/v{version}/node-v{version}-{platform}.{ext}
export PK_MIRROR_NODE_CHECKSUM=https://nexus.local/node/v{version}/SHASUMS256.txt
pk install node@22
```

### 12.6 Pure offline install (bring the artifact in first)

```bash
# networked machine: install once → pack the cache dir + the TOFU digest table
pk install node@22.23.4
tar czf packnest-cache.tgz -C ~/.packnest cache state/known.json

# offline machine: unpack, then --offline install (use an exact version)
tar xzf packnest-cache.tgz -C ~/.packnest
pk --offline install node@22.23.4
```

Bring both `cache/` and `state/known.json`: cached archives are content-addressed (`<sha256>.<ext>`),
so without the TOFU table the offline machine cannot find the file, and the first verification needs
the SHASUMS file (`--offline` forbids that network call). The networked machine must have installed
normally so the TOFU table was written: an `--insecure` install behaves differently by case — with no
checksum source it writes an unverified entry (offline reinstall works but stays marked unverified),
while on a source conflict it writes no TOFU entry, so this offline flow fails outright (re-run a
normal online install to regenerate it).
Prefer an exact version: aliases such as `node@22` need a version index lookup; `--offline` can resolve
them on the spot only when the pack includes the index cache under `cache/meta/` (offline reads stale
cache without network), and fails if the cache was not packed or was cleared.

### 12.7 Check results from scripts

```bash
if pk install node@22 --quiet; then
  echo "installed $(pk which node)"
else
  case $? in
    3) echo "network problem: pk mirror probe" ;;
    4) echo "checksum problem: the mirror may be poisoned or upstream re-released the artifact" ;;
    5) echo "another pk is running, retry later" ;;
  esac
fi
```

---

## 14. Troubleshooting

Full list in [troubleshooting.md](troubleshooting.md); the most common ones:

| Symptom | Fix |
|---|---|
| `node` command missing after install | `pk env --write && source ~/.zshrc`; confirm with `pk which node` |
| `every version index for <tool> is unavailable` (Chinese: `<tool> 的版本索引全部不可用`) | `pk mirror probe`; `pk mirror use cn`; check `HTTPS_PROXY` |
| `verification failed: no checksum source for <tool> is reachable` (Chinese: `校验失败: 拿不到 <tool> 的校验和（所有源都不可用）`) | use `PK_MIRROR_<TOOL>_CHECKSUM` on an intranet; `--insecure` if you trust the source (marked unverified and written as an unverified entry so offline reinstall works, but stays unverified) |
| `verification failed: checksum sources disagree for <tool>` (Chinese: `校验失败: <tool> 的校验和源之间不一致（…）`) | the error names which source agrees with the artifact; `--insecure` after confirmation (also happens if upstream re-released; marked unverified and not written to the TOFU table, so later offline/packing flows are unavailable); only when a checksum source on the artifact's own host accepts the new digest **and** a source on another host reports a different digest (cross-source split) is it accepted as `weak` and the TOFU record rewritten automatically (no `--insecure` / `--force-rehash` needed) - this is not the unconditional default: when the same origin does not agree or no other host reports a different digest it still fails hard; the check is host-provenance only (the same-host checksum source is not an independent trust root from the artifact download host), so an existing TOFU pin is overwritten |
| `--frozen` reports a mismatch | run `pk use --lock` or `pk install` locally to refresh the lock and commit it |
| `another pk is running` | wait for it to finish; if nothing is running, remove `~/.packnest/state/lock` |
| total rollback | `rm -rf ~/.packnest` — back to "never installed" |
| command conflicts with another manager | `pk doctor --foreign`; put `~/.packnest/bin` first on PATH |
