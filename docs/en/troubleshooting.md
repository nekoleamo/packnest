# Troubleshooting (including coexistence with proto / nvm / mise)

> **English** · [中文](../troubleshooting.md)

Start with `pk doctor` (`--json` for scripts, `--globals` for global packages, `--probe` to send
HEAD requests at the mirrors). The complete issue-code table lives in
[json-schema.md](../json-schema.md).

### Windows: `iwr … | iex` fails with "the remote host forcibly closed the connection"

The ~3 MB zip download gets reset. The usual culprits are Windows PowerShell 5.1's old TLS default,
or a system proxy that dislikes long-lived connections to domestic hosts. Since 0.7.7 the installer
handles both:

- forces `SecurityProtocol = Tls12`
- each round tries **WebClient with the system proxy bypassed**, then WebClient with the proxy, then
  IWR; three rounds with a 1s/2s backoff
- if it still fails it prompts you to retry / switch networks / point `-Base` at a self-hosted source
  (the npm platform-package channel was retired on 2026-11-11)
- `.zip` extraction uses `Expand-Archive` (`install.ps1` only downloads zip; there is no tar/.tgz branch)

Manual fallbacks: serve a local source with `<base>/latest` (one version line) plus
`<base>/v<version>/packnest_<version>_windows_amd64.zip` + `checksums.txt` + `checksums.txt.sig`, then run
`.\pk.ps1 -Base http://127.0.0.1:8000 -Version <version>` (`-Version` lets you omit `latest`); or simply unzip the
release asset into `%LOCALAPPDATA%\packnest\bin` as `packnest.exe` + `pk.exe`.

## 1. Installs keep failing

| Symptom | Diagnosis | Fix |
|---|---|---|
| `网络失败: 索引全部不可用` | wrong profile, or the proxy is not in effect | `pk mirror probe --tool node` to see which route answers; `pk mirror use cn`; make sure `HTTPS_PROXY` is exported |
| `校验失败: 拿不到…校验和` | every checksum source is unreachable (first install, air-gapped network) | point at an internal source with `PK_MIRROR_<TOOL>_CHECKSUM=<url>`, else confirm the artifact's origin and use `--insecure` (marked `unverified` and written as an unverified entry so offline reinstall works, but it stays unverified; unlike a source conflict, which is not recorded in the TOFU table and makes later offline/packing flows unavailable) |
| `校验失败: 校验和源之间不一致` | the mirror is poisoned **or upstream re-published the artifact** | the error states which source the artifact matches; confirm, then use `--insecure` (also happens if upstream re-released; marked `unverified` and not written to the TOFU table, so later offline/packing flows are unavailable); only when a checksum source on the artifact's own host accepts the new digest **and** a source on another host reports a different digest (cross-source split) is it accepted as `weak` and the TOFU record rewritten automatically (no `--insecure` / `--force-rehash` needed) - this is not the unconditional default: when the same origin does not agree or no other host reports a different digest it still fails hard; the check is host-provenance only (the same-host checksum source is not an independent trust root from the artifact download host), so an existing TOFU pin is overwritten - never add it blindly |
| `校验失败: sha256 与本地记录不一致` | the TOFU record differs from what was downloaded (upstream re-published, or the table went stale) | verify it is not a mirror problem; an upstream re-release that matches the cross-source split (same-host checksum source accepts the new digest **and** another host reports a different digest) is auto-accepted as `weak` and rewritten, otherwise add `--force-rehash` which re-evaluates and overwrites just that entry - no need to delete the whole table |
| `解压失败（产物可能被截断）` | the cached artifact is truncated | the cache entry is deleted automatically, retry; if it repeats, `pk gc --cache-max 1` empties the cache |
| `--frozen` reports a mismatch | `pk.toml` drifted from `pk.lock` | run `pk install` locally, commit the refreshed lock; CI never resolves versions |

### Windows: `pk env --write` done, new PowerShell still cannot find `node`

Two bugs, both fixed in 0.7.3 (workaround for older builds below):

1. **Wrong file**: PowerShell has two unrelated profiles — `Documents\WindowsPowerShell\…` (the
   built-in 5.1) and `Documents\PowerShell\…` (pwsh 7). Older builds only wrote the 7 one, so 5.1
   users saw nothing. Now the version is detected from the environment and, when it cannot be
   determined, **both are written**; a OneDrive-redirected `Documents` is handled too.
2. **Wrong syntax**: Windows sets no `$SHELL`, so the old build decided "bash" and wrote a POSIX
   block into `~/.bashrc`, which nothing on Windows reads. Windows now defaults to PowerShell
   (Git Bash still reports `$SHELL`, so it keeps getting bash syntax).

### Windows: profile exists, but every shell errors "running scripts is disabled"

`Restricted` / `AllSigned` refuses to load an **unsigned** profile script (ours is unsigned), so
each new window shows `… cannot be loaded because running scripts is disabled on this system`.

Since 0.7.4:

- `pk env --write` checks the policy first; when scripts are blocked it **does not write the
  profile** (a file that can never load) and removes any old block;
- PATH goes into the **user Path registry value** (`HKCU\Environment`) instead — unaffected by
  ExecutionPolicy, honoured by cmd / PowerShell / Git Bash, so `node` works immediately;
- the previous Path is backed up to `<PK_ROOT>\state\user-path.bak.txt`; `pk env --unset` reverts.

Want `npm_config_registry` / `GOPROXY` persisted too (those can only live in a profile)? Either:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned   # no admin; local scripts only
pk env --shell powershell | Invoke-Expression         # or per session
```

Workaround for older builds (pick one): run `pk env --write --shell powershell` until the output lists `Documents\WindowsPowerShell\…`; or add `%USERPROFILE%\.packnest\bin` to System Properties → Environment Variables → Path by hand.

Self-check:

```powershell
pk env --shell powershell   # inspect the snippet first (PATH must contain ~\.packnest\bin)
pk env --write              # then write; the output lists every profile it touched
$PROFILE                    # which profile actually loads
```

## 2. Command not found / wrong version

```bash
pk which node          # where the shim actually points
pk list                # * marks the current global default
pk use node@22.22.2    # switch (only between installed versions)
pk env --shell bash    # inspect the five PATH segments and registry variables
```

- `PATH_ORDER`: `~/.packnest/bin` must come **first** on PATH, otherwise the system Node or another
  manager wins.
- `SHIM_MISSING`: any `pk install` / `pk use` recreates both `pk` and `packnest` entries.
- Installed but `which` finds nothing: make sure `eval "$(pk env --shell bash)"` is active
  (`pk env --write` puts it into the managed rc block).

## 2.4 Slow downloads / connections keep dropping

- **Parallel connections**: `pk install node@22 --jobs 8` (or the `PK_JOBS=8` environment variable). It only kicks in
  for "cold start + the source supports Range + the artifact is >= 8MB"; anything unexpected falls back to a single
  stream automatically, so a half-finished download is not a concern. Measured on the 48MB node artifact from
  npmmirror: single stream 1.46s -> 8 shards 0.84s (~1.7x).
- Shards use separate HTTP/1.1 connections (over HTTP/2 every shard shares one TCP connection and one flow-control
  window, which measured *slower*), so behind a proxy that only allows HTTP/2 you may see no gain - keep the single
  stream in that case.
- **Resume**: just rerun the same command after an interruption (the `.part` file stays in the cache; a source that
  supports Range continues from the offset, otherwise it restarts). `pk gc` never deletes an unfinished `.part`.
- **Switch mirrors**: `pk mirror probe` shows which source is fast; `pk mirror use cn`, or point
  `PK_MIRROR_NODE_INDEX=<url>` at an internal mirror.

## 2.5 External provider manifests are ignored

```bash
pk doctor --json | grep -A3 PROVIDER_     # which file, and why
pk list --available                       # external tools are marked with *
ls ~/.packnest/providers                  # filename must equal the id (zig.toml <-> id = "zig")
```

| code | common cause | fix |
|---|---|---|
| `PROVIDER_EXTERNAL_INVALID` | filename != `id` / URL not https without `PK_ALLOW_HTTP=1` / `layout.single` absolute or containing `..` / `index.kind = "pbs"` / unknown placeholder / file > 256KB | fix per the message; http sources let in by `PK_ALLOW_HTTP=1` can only reach `weak` |
| `PROVIDER_EXTERNAL_CONFLICT` | duplicate id against the embedded set (or an earlier external file) | embedded always wins; pick a new id; manifests are sorted by filename, so the first loaded one wins |
| `PROVIDER_HTTP_URL` | http sources are in use (opted in) | prefer https; otherwise accept verification capped at `weak` |

A broken external manifest **never** breaks `pk install node`: the file is skipped and recorded as an issue.
`PK_PROVIDERS_DIR` is **additive** (multiple dirs via the path separator) and may not point at `http(s)://`.

Two pitfalls when writing checksum sources:

- `checksum.urls` is **required** (except `registry-integrity` / `index-inline`, whose digests live in the index); only
  `mode = "none"` lets you omit it, and installs are then marked `unverified`.
- On indexes without a file list (`github-releases` / `dirlist`), `{filename}` in a template **falls back to the last
  segment of the artifact URL**, so `.../{version}/{filename}.sha256` works as-is (since 1.0.1; earlier it rendered to
  an empty string and fetched `.../.sha256`, 404).

## 2.5.5 "Differs from the local record" - what to do

First decide whether it is **an upstream re-release of the same version** (the artifact *and* upstream's own
checksum changed together):

- `pk install <tool>@<version>` only accepts that cross-source split as `weak` (rewriting the TOFU table) when **both** hold: a checksum source on the artifact's own host accepts the new digest, *and* a source on another host reports a digest that differs from this artifact (usually still the old
  digest - the condition is "differs", not "is the old one"); the `verify` event's `msg` in `--json` says why. This is not the unconditional default, and the check is host-provenance only (the same-host checksum source is not an independent trust root from the artifact download host), so an existing TOFU pin can be overwritten.
- When the same origin does not agree or no other host reports a different digest it still fails hard (that is what a mirror swapping both the
  artifact and the checksum looks like) - after confirming you trust the source, override once with
  `pk install <tool>@<version> --force-rehash`.
- Installed from the old bytes earlier and the cache still holds them: run `pk gc` to drop the cache and install
  again, or just pass `--force-rehash`.

## 2.6 pnpm cannot be installed

`pnpm` installs the registry **platform package** `@pnpm/exe.<os>-<arch>` (a real binary). Two known traps:

- **`pk install pnpm@10` / `@9` fails fast** (rejected right after resolution, no 404 hunt): platform packages start at `11.0.0-rc.3`. For older versions use
  corepack (`pk install node@22 --corepack`, then `corepack prepare pnpm@10 --activate`) or `npm i -g pnpm@10`.
- **Reinstalling the same version reports a digest mismatch**: if this machine installed that version the old
  way (JS tarball), the TOFU table holds the old digest. Re-run with `pk install pnpm@<version> --force-rehash`.

## 2.7 `npm i -g <pkg>@latest` keeps installing an old version (fixed in 1.9.1)

**Symptom**: upstream has released a new version, yet `npm view <pkg> version` stays old — and so does
`npx <pkg>@latest`. It never heals on its own, no matter how long you wait.
**Cause**: `pk env --write` on 1.9.0 and earlier wrote `npm_config_prefer_offline=true` into the managed block.
npm's offline preference **bypasses the staleness check on cached packuments** (by design), so the `latest`
dist-tag keeps resolving from a stale cache entry. pnpm / bun ignore this npm setting and pk itself never
shells out to npm, so only the npm commands you type by hand are affected.

1.9.1 no longer injects that variable. **Machines whose block was written by an older pk must do one step**:

```bash
pk env --write                 # or pk doctor --fix: rewrites the block so the line disappears
exec zsh                       # reopen the shell (this session still has the old env value)
echo "${npm_config_prefer_offline:-<unset>}"   # expect <unset>
```

Editing `true` to `false` in your rc by hand is **temporary**: the next `pk env --write` / `pk doctor --fix`
regenerates the whole block from the default table.

## 2.8 Backups widen a token-bearing config to 0644 (fixed in 1.9.3)

**Symptom**: `pk doctor` reports `ENV_BACKUP_LOOSE`, or `ls -l ~/.npmrc.pk.bak` shows `-rw-r--r--`.
**Cause**: `pk env --write` / `pk mirror write` on 1.9.2 and earlier copied the backup with mode 0644, while
`~/.npmrc` often holds `//registry.npmjs.org/:_authToken=...` and is itself 0600 — so the backup handed the
credential to every local user. Since 1.9.3 the backup follows the original file's mode (0600 stays 0600).

**Three steps for older machines**:

```bash
pk doctor --json | grep -o 'chmod 600 [^"]*'    # 1) list the backups to tighten
chmod 600 ~/.npmrc.pk.bak ~/.zshrc.pk.bak       # 2) run each one (paths come from step 1)
rm ~/.npmrc.pk.bak                              # 3) or just delete the backup
```

On a shared machine, or if the backup was ever picked up by a sync client / backup tool, **rotate** the
corresponding token in your registry.

## 3. The three global-package warnings

| Code | Meaning | Fix |
|---|---|---|
| `GLOBAL_ENGINES_UNMET` | the package's `engines.node` does not accept the current Node | switch Node, or upgrade/downgrade that package |
| `GLOBAL_NATIVE_ABI` | native modules without N-API prebuilds → broken when switching Node | switch back, or `npm rebuild <pkg>` (offline, served from cache) |
| `GLOBAL_SHADOWS_PROJECT` | a global command shadows the project's `node_modules/.bin` | `npm run` is unaffected; in an interactive shell use `./node_modules/.bin/<cmd>` |

Global packages live under `~/.packnest/global` (`npm_config_prefix`), and `npm_config_globalconfig`
points there too, so **switching Node neither loses global packages nor `npm config set -g`**. The
package cache stays at `~/.npm` (never migrated, never copied).

## 4. Coexisting with proto / nvm / mise

`pk` only writes `~/.packnest` and **never touches other managers' directories**. All of them inject
shims into PATH, so order decides who wins:

```bash
echo $PATH | tr ':' '\n' | head -5      # who is first?
pk doctor | grep FOREIGN_MANAGER        # lists the other managers found
```

Three options (`pk doctor` suggests the same):

1. **Let pk own everything**: remove the other manager's init line from your shell rc
   (proto's `~/.proto/env`, nvm's `nvm.sh`).
2. **Let pk own Node only**: put `~/.packnest/bin` ahead of the other manager and keep the rest.
3. **Split duties explicitly**: e.g. Node via pk, Rust/Go via proto — note that two managers both
   claiming Go will fight over `GOROOT`/PATH.

`pk doctor`'s proto hints are read-only: nothing under `~/.proto` is deleted or modified.
Migrating global packages: check `pk doctor --globals` for engines/ABI first, then
`npm i -g` them again in the new prefix (cache hits, no network).

## 5. After a crash or kill -9

- Crash residue (`tools/*/*.tmp.*`, `*.old`, `cache/archives/*.part`) is swept **before the next
  write** — only entries older than 24h, so another running process is never robbed.
  Since 1.9.2 the sweep also goes **inside version trees**: companion replacement leaves
  `lib/node_modules/npm.tmp.<rand>` / `<target>.old` there (bounded to 6 levels, so the normal
  `node_modules` nesting is never walked).
- Corrupt ledger: `pk list` restores from `installs.json.bak` automatically (`LEDGER_RECOVERED`).
  Only when both are broken do you get `LEDGER_BROKEN`; then delete `state/installs.json*` and
  reinstall. Directories under `tools/` are **not** deleted automatically — clean them by hand
  after checking.
- `another pk is running` (exit code 5): another process holds the lock. Wait for it; once you are
  sure no stale process exists you may delete `state/lock`.

### Windows: `pk.exe` is still there after `pk uninstall --all --self`

Windows refuses to delete a running executable, so `--self` schedules the delete instead of doing it
inline: a hidden detached `cmd.exe` waits ~3 seconds (pk has exited by then, the file handle is
released), deletes `pk.exe` / `packnest.exe` in the install directory, and removes the directory if it
ends up empty. It deletes **only those two files — never `rd /s` the whole directory**, because you may
have installed with `-Dir` into a shared folder.

**Why 0.7.8 still left it behind**: the old build handed the whole
`ping … & del "path" & rd "path"` string to `cmd.exe /c`. Go quotes arguments that contain spaces
and escapes embedded quotes as `\"…\"`, which cmd.exe does not understand — the command line was
mangled and cmd.exe did nothing (with the error swallowed by `>nul`). Since 0.7.9 the commands are
written to `%TEMP%\packnest-self-remove-*.cmd` and only the **file path** is passed to cmd.exe.
Check `%TEMP%\packnest-self-remove.log` for a REMOVED/FAILED line.

If it is still there after a few seconds (rare — something still holds the file):

```powershell
Get-Process pk, packnest -ErrorAction SilentlyContinue
Remove-Item -Force "$env:LOCALAPPDATA\packnest\bin\pk.exe","$env:LOCALAPPDATA\packnest\bin\packnest.exe"
Remove-Item "$env:LOCALAPPDATA\packnest\bin" -ErrorAction SilentlyContinue
```

Note the installer script adds the **install directory** to the user Path, which is not the same thing as
the five `~/.packnest` segments written by `pk env --write`. Since 0.7.7 `uninstall --all` removes both
sets from the user Path registry value, so no dangling entry is left behind.

## 5.5 Behaviours new in 1.9.2 (for matching error output)

| Symptom / code | Meaning | What to do |
|---|---|---|
| `archive.too_large` | the archive expands past the **4 GiB** budget (poisoned or absurd artifact); pk stops writing and removes the partial file | switch mirror (`pk mirror use default`) or version; report it if the source is trusted |
| `archive.bin_not_found` | the primary command (first `layout.bins` entry) is missing from the extracted tree. Since 1.9.2 this is a hard error (it used to be skipped silently, leaving "install succeeded but no `node`") | usually a stale manifest `layout`: fix it per `docs/providers.md`, or upgrade pk |
| Very deep paths (Windows) | during extraction, paths beyond 240 characters get the `\\?\` prefix automatically, so npm's nested `node_modules` no longer hit the 260 limit | nothing; `pk which` and `--json` still report plain paths (no prefix) |
| `pk env --write` / `pk mirror write` interrupted | rc files and `.npmrc` are written **atomically** (temp file in the same directory + rename), so no half-written file is left; the original mode (e.g. `0600` on `.npmrc`) is preserved, and the `.pk.bak` backup follows it too (since 1.9.3) | just run it again |
| cache evicted right after use | the `state/cache.json` read-modify-write is now locked, so parallel installs no longer overwrite each other's LRU entry | nothing |

## 6. Full rollback

```bash
rm -rf ~/.packnest      # back to "never installed" — the strongest form of lossless
```

Uninstalling a single tool is `pk uninstall node@22.22.2` (add `--force` when referenced); the cache
is kept, so an offline reinstall still works.

## "Signature verification failed" during install (exit code 4)

Since 1.6 the install scripts verify `checksums.txt.sig` (sshsig) before comparing sha256; the GUI installers `install-gui.sh` / `install-gui.ps1` use the same fail-closed verification. The table below lists the corresponding messages per script (opt out only when you trust the source: sh `--skip-verify` or `PK_SKIP_VERIFY=1`, ps1 `-SkipVerify`; the PowerShell one-liner takes `-SkipVerify` after `-File $f` (only the old `iwr|iex` form cannot pass switches), or set `$env:PK_SKIP_VERIFY=1`; each row applies only to the scripts named).

| Symptom | Meaning | Fix |
|---|---|---|
| `Signature verification failed for …` (install.ps1 / install-gui.ps1) or `签名校验失败：… 与内置公钥不匹配` (install.sh / install-gui.sh) | manifest was rewritten, or the built-in key in your installer is stale; builds of ssh-keygen older than 8.0 do not know `-Y verify`, so verification fails and lands in this row (the scripts do not check the version number) | fetch the install script again from the official URL; compare the published key fingerprint; install OpenSSH 8.0+ |
| `Cannot fetch … (HTTP <code>: this source does not publish version …)` (install.ps1, 404/410) / `No checksums.txt for version … (HTTP <code>: this source does not publish that version…)` (install-gui.ps1, 404/410) / `Cannot fetch … (network/HTTP error: …)` (install.ps1 non-404/410) or `Cannot fetch … (<reason>)` (install-gui.ps1 non-404/410); both ps1 scripts throw so `$?` is non-zero. Or `拿不到校验清单 …` (install.sh / install-gui.sh, exits 4; branches on HTTP status + curl rc: 404/410 = `该源没有这个文件（HTTP <code>）`, 000 = `网络不通/无 HTTP 响应`, 200+rc≠0 = `响应可能不完整，curl rc=…`, 200 with empty body = `该源返回 HTTP 200 但内容为空`, other = `HTTP <code>` (network errors append `，curl rc=…`)) | the checksums manifest cannot be fetched: 404/410 means that version/file does not exist on the source (deterministic, retrying is useless); network/5xx/truncated response is a transport failure; both fail closed and refuse to install | for 404/410 pass an existing version or serve `checksums.txt` on the self-hosted source; for network/truncation fix the network and rerun; pass `--skip-verify` / `-SkipVerify` only if you trust the source |
| `Release signature … present but cannot be verified` (install.ps1 / install-gui.ps1; throws so `$?` is non-zero) or `有发布签名 … 但无法验签` (install.sh / install-gui.sh, exits 4) | no `ssh-keygen` in the fixed system dirs (or no built-in key): the script only checks whether the tool exists at the fixed paths and does not check the OpenSSH version; fail-closed by default, install refused | install the OpenSSH Client (8.0+) and rerun, or pass `--skip-verify` if you trust the source |
| `Missing release signature` (install.ps1 / install-gui.ps1) or `缺少发布签名` (install.sh / install-gui.sh, exits 4) | the release has no `.sig` or it cannot be fetched: the sh scripts read the HTTP status code and curl rc, where 404/410 gives `该源没有签名文件`, while 000/5xx and HTTP 200 with an empty body also land here (with `拉取失败（连接失败/无 HTTP 响应）` / `拉取失败（HTTP <code>）` / `该源返回 HTTP 200 但内容为空` in parentheses); 200+rc≠0 truncation is reported in the next row; the ps1 scripts read only the HTTP status code (not curl rc): 404/410 reports `Missing release signature`, while 200 with an empty body / 5xx / missing status all report the next row's `Failed to download release signature … (network/HTTP error: …)`; fail-closed by default (no transition grace) | fetch from the official URL, serve the `.sig` on a self-hosted source, or pass `--skip-verify` / `-SkipVerify` |
| `缺少发布签名 …：拉取失败（响应可能不完整，curl rc=…）` (install.sh / install-gui.sh, exits 4) or `Failed to download release signature … (network/HTTP error: …)` (install.ps1 / install-gui.ps1; throws so `$?` is non-zero) | the `.sig` does exist but the download failed (network error / 5xx / HTTP 200 with a truncated body): reported separately instead of misreported as missing | fix the network/proxy or switch mirrors and rerun; pass `-SkipVerify` / `--skip-verify` / `PK_SKIP_VERIFY=1` if you trust the source |
| `下载失败（HTTP 404/410）` (install.sh / install-gui.sh, exits 3), `No packnest artifact for version … (HTTP 404/410)` (install.ps1) or `No packnest desktop artifact for version … (HTTP 404/410)` (install-gui.ps1; throws so `$?` is non-zero) | that source has no such version/platform file: deterministic missing, retrying is useless; other HTTP/network/truncated cases land in the retry hints (sh side: `下载失败（连接失败/无 HTTP 响应）` / `下载失败（响应可能不完整，curl rc=…）` / `下载失败（HTTP 5xx）`; ps1 side: `Download failed: <url> -- retry once, fix the network, or self-host with -Base.`) | pass an existing `--version` on that source, or omit the version to use its `latest`, or switch source (`--base`); only network/5xx/truncation warrants a network retry |
| `PK_SKIP_VERIFY 只接受 1/true/yes 或 0/false/no（实得 …），拒绝继续` (install.sh / install-gui.sh, exits 2) or `Invalid PK_SKIP_VERIFY value '…': use 1/true/yes or 0/false/no.` (install.ps1 / install-gui.ps1 throw uncaught, `$?` non-zero) | `PK_SKIP_VERIFY` was set to a non-whitelisted value (case-insensitive: only `1/true/yes` and `0/false/no`, empty means off; whitespace: sh does not trim, so `" "` also exits 2, while ps1 trims before normalizing, treating `" 1 "` as `1` and `" "` as unset/off); older builds might silently treat it truthy/falsey, now fail-closed refuses to continue | set it to a whitelisted value or remove the environment variable and rerun |
| `固定系统位置缺少本脚本需要的文本工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (exits 4; exact wording per script: `固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/head/tr/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (install.sh) · `固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/sort/tail/tr/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (install-gui.sh) · `固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/grep/sort 等）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-taps.sh) · `固定系统位置缺少本脚本需要的文本工具（/usr/bin：grep/tr/cat/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (verify-release.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：sed/grep/sort/cut/head/tail/tr/wc/basename/dirname/python3/mktemp/rm/mkdir/cp/find/touch/ls/du/xargs/zip/tar/gzip）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-gui.sh) · `固定系统位置缺少凭据解析需要的工具（/usr/bin：awk）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (scripts/lib/secrets.sh, **not exit 4**: `_secrets_tool` returns 1 and `secret_from_file` wraps it into 2; release-gitee.sh / release-gui.sh run it inside `$(secret_from_file …)`, so the empty token ends in exit 3)) | fixed system dirs (/usr/bin etc.) lack a tool the script actually calls (awk/sed/grep/cut/head/tr/python3 ..., rare on minimal containers/NixOS): fail-closed, refuses to continue | install the base tools (e.g. Debian/Ubuntu: `apt-get install coreutils gawk sed grep python3`) and rerun; each script only requires the tools it calls |
| `固定系统位置缺少本脚本需要的工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (exits 4; `固定系统位置缺少本脚本需要的工具（/usr/bin：python3/mktemp/rm/cat/basename/du/cut）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-gitee.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (sign-release.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：awk/sed/cut/head/tr/basename/python3/mkdir/rm/mktemp/uname）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (mcp-smoke.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-gitee.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (verify-release.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-gui.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (install.sh / install-gui.sh) · test hook (`PK_CURL_BIN` is honoured only with `PK_TEST=1`, invoked by path, and a fresh `.pk-test-curl-hook` next to the script whose content anchor matches `pk-test-curl-hook-v1`; older than 24h counts as absent; supported by release-gitee.sh / release-gui.sh / verify-release.sh / install.sh / install-gui.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (verify-release.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (scripts/lib/sign.sh, returns 2; release-gui.sh maps by cause: missing fixed-dir tool or unusable PK_SIGNING_KEY -> exit 4, signing/self-verify failure -> exit 6; sign-release.sh maps the same way (2 -> exit 4, 1/other -> exit 6)) · `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/awk/mkdir）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (gen-manifests.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：cat/ls/sed）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (release-github.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：git/sed/grep/head/rm/mkdir/find/cp/sort/tr）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (build-site.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/tr/cut/sed/grep/sort/tail/cp/mkdir/cat）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (packaging/setup-pk/publish.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：git）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (packaging/setup-pk/publish.sh) · `固定系统位置缺少本脚本需要的工具（/usr/bin：gh）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH；gh 另查固定目录 /usr/local/bin、/opt/homebrew/bin，或设 PK_GH_BIN 显式指定），不查 PATH，拒绝继续` (packaging/setup-pk/publish.sh, exit 4; `/usr/bin/gh` does not exist on macOS under SIP, so when brew installs elsewhere set PK_GH_BIN or link gh into /usr/local/bin)) | fixed system dirs (/usr/bin etc.) lack python3/base tools: fail-closed, refuses to continue | install the tools (e.g. Debian/Ubuntu: `apt-get install coreutils gawk sed grep python3`) and rerun; each script only requires the tools it calls |
| `当前目录不是 git 仓库：publish.sh 需在 packnest 仓库的 clone 内运行（…）` / `当前 clone 不是官方 packnest 仓库（…）` / `本机仓库没有 tag v…（先 git fetch --tags，或用 --sha256 显式指定）` / `本机仓库没有 vX.Y.Z tag（先 git fetch --tags，或用 --version 指定）` / `tag v… 上没有 scripts/install.sh，或该文件为空` (packaging/setup-pk/publish.sh, exit 3) | publish.sh resolving the version or computing the install.sh sha256 locally: not inside a git repo, the clone's origin does not point at the official packnest repo (only github.com/nekoleamo/packnest and gitee.com/null_593_5354/packnest are trusted for pins), no matching `v<version>` tag locally, no `--version` and no `vX.Y.Z` tag in the repo, or that tag has no non-empty `scripts/install.sh` | run inside an official packnest clone after `git fetch --tags`; or pass `--version`/`--sha256` explicitly (both together need no local clone/tag); gh must resolve from fixed locations only (`PK_GH_BIN`, `/usr/local/bin`, `/opt/homebrew/bin`, or the five sysbin dirs; PATH is never consulted) |
| `PK_GH_BIN 指向的 gh 不存在/不可执行：…（须为以 gh 结尾的绝对路径可执行文件），拒绝继续` / `PK_GH_BIN 未通过校验（须为以 gh 结尾的绝对路径）：…` (`packaging/setup-pk/publish.sh` exits 4) | `PK_GH_BIN` is not an absolute path ending in `gh` (former), or it is not executable / does not exist (latter) | point it at the real `gh` binary, or unset `PK_GH_BIN` to use the fixed whitelist (/usr/local/bin, /opt/homebrew/bin, the five sysbin dirs; PATH is never searched) |
| `固定系统位置缺少落盘/解包工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (exits 4; install.sh: `固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`) or `固定系统位置缺少解包/落盘工具…（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）` (exits 4; install-gui.sh: `固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）（扫描范围：/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH，不查 PATH）`) | fixed system dirs (/usr/bin etc.) lack extraction/placement tools: fail-closed, refuses to continue | install the tools (e.g. Debian/Ubuntu: `apt-get install tar unzip coreutils`) and rerun |
| self-hosted `--base` source | same as above: missing `.sig` or missing ssh-keygen refuses install (no sha256-only fallback) | serve the `.sig` alongside the archive, or pass `--skip-verify` |
| `Cannot read <base>/latest` (exit 3 for install.sh / install-gui.sh only; install.ps1 / install-gui.ps1 throw uncaught, so `$?` is non-zero, never 3) | `--base` is an **authoritative source** (same for install.sh / install-gui.sh / install.ps1 / install-gui.ps1): it will not fall back to gitee's newest version when `latest` is missing or its content is not plain X.Y.Z | serve a `latest` file (one line, plain X.Y.Z e.g. `1.9.3`; any suffix such as `1.9.3-rc1` is rejected, while a leading `v` is stripped by the scripts and accepted as equivalent), or pass `--version v1.9.3` |
| `拿不到最新版本（…）` / `拿不到 GUI 版本（…）` (install.sh / install-gui.sh, exits 3) or `Cannot detect the latest version (…)` / `Cannot detect the GUI version (…)` (install.ps1 / install-gui.ps1; throws so `$?` is non-zero) | detecting the newest version without `--version` failed: gitee API network/rate-limit/HTTP error, returned tag is not valid, release list is empty or has no `gui-vX.Y.Z`; `install.sh` also falls back to `scripts/latest` when the gitee API fails, distinguishing 404/410, network failure, truncation and invalid content | pass `--version vX.Y.Z`; or point `--base` at an authoritative source that serves `latest`; retry later on network/rate-limit |

`--skip-verify` skips both the signature and the sha256 comparison — only when you trust the source.
`pk doctor` reports how many keys the binary embeds (`TRUST_KEYS` / `TRUST_KEYS_UNCONFIGURED`).
