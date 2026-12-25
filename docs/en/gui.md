# Desktop app `pk-desktop` (GUI)

> **One line**: a visual supplement to the CLI. **The CLI must be installed first** — every action in the UI is a
> subprocess call to `pk <command> --json`. It ships no ledger of its own and no second implementation of upgrading; uninstall and
> upgrade still go through the CLI.
>
> **Since 0.12 the UI is native** (`github.com/egoist/mygo`'s `ui` package): pure Go, `CGO_ENABLED=0`,
> **no WebView2 / WebKitGTK dependency**, no embedded JS page, opens a window on launch. The 0.11.4 Wails + Vue3 shell is retired.

- Contract: `pk --json` ([../json-schema.md](../json-schema.md))
- One-click fix on the doctor page: after fixing it shows an **"environment updated, but this window is not yet affected"** notice,
  with the per-shell command to run (zsh/bash `source <rc>`, PowerShell `. <profile>`, Windows registry Path → reopen the window) and a copy button — text comes from the CLI `--json` `reload` field (1.8.2)
- Build / package / release details: [../../cmd/pk-desktop/README.md](../../cmd/pk-desktop/README.md)

## 1. Download and install

Artifacts live under a **separate tag** `gui-v<version>` (the GUI version is independent of the CLI version: the CLI may
be `v1.10.0` while the GUI is `1.0.1`). Both hosts publish the same five platform artifacts (plus checksums.txt and its sshsig):

```
https://gitee.com/null_593_5354/packnest/releases/tag/gui-v<version>
https://github.com/nekoleamo/packnest/releases/tag/gui-v<version>
```

| Platform | File | How to run |
|---|---|---|
| macOS (arm64) | `packnest-desktop_<version>_darwin_arm64.app.zip` | unzip → `packnest.app`; on first launch allow it once in System Settings → Privacy & Security (ad-hoc signed, not notarized) |
| Windows (amd64 / **arm64**) | `packnest-desktop_<version>_windows_{amd64,arm64}.zip` | unzip and run `pk-desktop.exe`; **no WebView2 needed** and it is a GUI-subsystem binary (no console window). Use the `arm64` one on ARM machines (available since 0.11.2) |
| Linux (amd64 / **arm64**) | `packnest-desktop_<version>_linux_<arch>.tar.gz` | unzip and run `pk-desktop`; needs only GTK3 (shipped by the desktop). The **tray** additionally needs `libayatana-appindicator3` (without it the window closes to exit, no crash) |

macOS ships arm64 only (Apple Silicon); Intel Macs must build it themselves with `make gui-app`.
The one-time Gatekeeper approval **has been verified** (2026-11-15, GUI 0.11.2 + CLI 1.8.1): blocked → "Open Anyway" in Privacy & Security → the window starts and the CLI is picked up. See `docs/verify-manual.md` §3.

> **Linux desktop: still no manual round** (the §6 fallback in the criteria, decided 2026-12-06).
> The one manual five-item round exists **only as an oral report from the user** (macOS + Windows,
> 2026-12-07) and **the GUI version used was never recorded** — so it does **not** amount to a
> verification of the release artifacts (see the record section of `docs/verify-manual.md`).
> Re-checking #1/#4 (window reads CLI version / single instance) on **1.0.1** (the current release,
> published 2026-12-15) **has not been done yet**: that round deliberately shipped the artifacts and
> channel manifests first and backfills the manual item later (decided 2026-12-15), while everything
> automated (build / signing / dual-host upload / live verification) is green. The same item is still
> open for the 1.0.0 artifacts.
> Linux stays "**builds, tests, but nobody has looked at it**": the five artifacts are **4 cross-compiled
> binaries (Windows/Linux, `make gui-cross` / CI) plus 1 macOS `.app.zip` built natively by `build-macos.sh`**;
> **the structural assertions only run in `make gui-test`** (against freshly built
> artifacts of the same configuration, `cmd/pk-desktop/acceptance_test.go`) — CI only cross-compiles and uploads
> the artifact, it runs no assertions, so the asserted bytes are not the CI-produced ones.
> The native UI also runs the whole acceptance suite
> headlessly through `ui.Tester` (`make gui-test`) — but there is **no Linux desktop machine** to run the five
> checks in `docs/verify-manual.md` §6 (window / tray / install-uninstall / single instance / Chinese IME).
> On Linux these two therefore have **code-level guarantees only**: the tray icon (degrades to "no tray, closing
> the window exits" when `libayatana-appindicator3` is missing) and Chinese IME input. Once a machine is
> available, run §6, append the result to the record section of that file, and delete this note.

### Install with the script (recommended; same verification strength as the CLI)

```bash
# macOS: verify checksums.txt's sshsig -> compare sha256 -> unpack into ~/Applications (user dir only, never sudo)
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]

# Windows (PowerShell one-liner: land in a file, check non-empty, then run)
$f="$env:TEMP\pk-gui-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
```

The script checks that `pk` is on `PATH` first: **the desktop app is only a visual shell over the CLI, so it has
nothing to open without one**.

### Channel status (requirement R-GUI-1)

| Channel | Status | Notes |
|---|---|---|
| Install script (curl / iwr) | ✅ available | Same release key and same manifest verification as the CLI; missing manifest / `.sig` / `ssh-keygen` refuses install by default; opt out only when you trust the source: `--skip-verify` (or `PK_SKIP_VERIFY=1`) for sh, `-SkipVerify` for ps1 (the one-liner accepts `-File $f -SkipVerify`, or set `$env:PK_SKIP_VERIFY=1`; only the old `iwr|iex` form cannot pass switches); `PK_SKIP_VERIFY` accepts only `1/true/yes` or `0/false/no` (case-insensitive), any other value aborts (sh exit 2, ps1 throws); surrounding whitespace: sh does not trim (so `" "` also exits 2), while ps1 trims before normalizing (`" 1 "` is treated as `1` and `" "` as unset/off) |
| Manual zip download | ✅ | See the table above; run `shasum -a 256` against the manifest first |
| Scoop | ✅ published (1.0.1, amd64 + arm64) | `scoop install packnest-desktop` (`depends: packnest`, so the CLI comes first); the manifest ships `shortcuts` (Start menu) and keeps the GUI off `PATH`; the unsigned exe triggers a SmartScreen prompt on first launch. **The manifest only declares architectures that `checksums.txt` actually has** — never an empty hash |
| **Homebrew cask** | ❌ **not planned** | The artifact is ad-hoc signed (not notarized) and cannot pass Gatekeeper, and Homebrew removed `--no-quarantine` and disables casks that fail the check. A cask needs a **Developer ID + notarization ($99/yr)** first; decided 2026-11-14 to **not schedule it** |
| winget | ❌ not planned | Dropped 2026-11-11 |

The same release also carries **`checksums.txt` + `checksums.txt.sig`** (the CLI and GUI share one release key):
compare `shasum -a 256 <file>` with the manifest, then
`ssh-keygen -Y verify -f <allowed_signers> -I release@packnest.dev -n pk-release -s checksums.txt.sig < checksums.txt`
to prove the manifest itself was not swapped by a mirror. The public key is `internal/verify/keys/allowed_signers`
(the same one built into `pk doctor`). Verify an existing release with `sh scripts/verify-release.sh --gui`
(version from `dist/gui/latest`, or pass `--version 1.0.1`).

## 2. Install the CLI first

On start the app looks for `pk` on `PATH`, then in the usual install locations, and checks its contract version
(`schema ≥ 1` and a recent enough version). If it cannot find one, the header shows the install command for **your
platform** (PowerShell on Windows, `sh` elsewhere) with a copy button, and the main panels stay hidden. The app never
downloads a second runtime itself.

```bash
# macOS / Linux
f=$(mktemp) && curl -fsSL https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.sh -o "$f" && [ -s "$f" ] && sh "$f"; _rc=$?; rm -f "$f"; [ "$_rc" = 0 ]
# or: brew install nekoleamo/packnest/packnest

# Windows PowerShell (land in a file, check non-empty, then run)
$f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
```

## 2.5 Check for updates (since 1.9)

The **Updates** card looks at both versions (they are decoupled):

- **source auto-picked**: it runs `pk upgrade --self --check --json`, and the CLI returns the sources it probed with
  latencies already sorted — the GUI keeps that order, so China usually lands on gitee and overseas on GitHub;
- **upgrade the CLI**: delegated to `pk upgrade --self` (channel rules, signature check and atomic replace live in one place);
- **upgrade the desktop app**: the GUI downloads its own artifact, verifies `checksums.txt.sig` with `ssh-keygen`,
  compares sha256, swaps the bundle/binary (whole `packnest.app` on macOS) and asks you to reopen;
- **channel-aware**: a scoop-installed GUI only gets `scoop update packnest-desktop`;
- without `ssh-keygen` (Windows needs the OpenSSH client feature) it **refuses** to self-update and points at the
  install script — no "sha256 only" downgrade;
- **timeouts**: the whole check is capped at 20 s and each HTTP request at 15 s (since 0.12.2). A timeout says so
  explicitly ("this request did not finish in 20 s") instead of spinning forever.

## 3. Browser form (no desktop runtime needed)

```bash
pk-desktop --serve                                            # 127.0.0.1:7799
pk-desktop --serve --addr 0.0.0.0:7799 --token <random>        # non-loopback address requires a token
```

`http://127.0.0.1:7799/` serves the **legacy 0.11-era Vue page, frozen since 0.12** (no longer updated): it shares
the same `/api/*` and the same assembly layer as the native UI, but **the native UI is the source of truth for
layout and features**. It is kept only for machines where the window cannot start and for remote debugging.
When served remotely, `/api/*` calls need `?token=` or `Authorization: Bearer <token>`.

## 3.5 UI language and launch at login

- **Language**: the header has a `中文 / EN` switch; the default follows `navigator.language` and the choice is stored
  locally in the preferences file `gui.json` (macOS `~/Library/Application Support/packnest/gui.json`, Linux
  `~/.config/packnest/gui.json`, Windows `%AppData%\packnest\gui.json`) — reopening keeps the last choice. The theme
  tri-state (follow system / light / dark) is stored there too. The UI strings are the GUI's own; **CLI output
  (doctor findings, install logs) stays Chinese** — on purpose: `--json` is the machine interface, human prose is
  maintained once to avoid drift.
- **Launch at login**: a switch in Settings, **off by default**. Enabling writes a **user-level** entry only
  (macOS LaunchAgent, Windows `HKCU\...\Run`, Linux `~/.config/autostart`); disabling removes just that entry.

## 4. What calls what

| UI | CLI call | Notes |
|---|---|---|
| installed tools table | `pk list --json` | version, size, `weak`/unverified/npm badges, `source` (embedded/external manifest) |
| upgrade hint | `outdated[]` from `pk list --json` | **read from the 24h index cache only, never networked**; "Upgrade" = `pk install <tool>@latest` |
| set default / uninstall | `pk use` / `pk uninstall --yes` | the UI confirms first; exit code 5 (another pk running) is surfaced as "try again later" |
| available versions | `pk list --available --json`, `pk list <tool> --json [--all]` | full list plus local filtering |
| install queue | `pk install <spec> --json` | NDJSON events; per-row progress uses `progress.bytes_done/bytes_total` |
| mirror profiles | `pk mirror list/use/probe --json` | probe results cached 6h; the "write ~/.npmrc" button is `pk mirror write` (backs up, append-only) |
| doctor | `pk doctor --json [--globals] [--probe]` | `--probe` really loads `.node` files via node's `process.dlopen` (binary only, no package code) |
| fix now | `pk doctor --json --fix` | repairs only the PATH managed block and the pk/packnest entries; lists `fixed[]` |
| reclaim | `pk gc --json [--keep N]` | GET = preview, POST = delete; `--keep N` keeps the newest N versions per tool |
| `which` / `env` | `pk which --json`, `pk env --json [--project]` | read-only |

## 5. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| "cannot find pk" (CLI not installed) | install the CLI first (see section 2 above for the write-to-file, verify-non-empty one-liner) |
| "cannot find pk" (installed but not on `PATH`) | run `pk env --write` and reopen; installing both into the same bin dir also works |
| "another pk is running" | CLI exit code 5 (`state/lock` held): wait for the running install/uninstall |
| 404 / 401 | `--serve --addr` on a non-loopback address without `--token`: add one, or pass the token in the browser |
| macOS refuses to open the app | ad-hoc signature: System Settings → Privacy & Security → "Open Anyway" once |
| **After clicking "Quit" the process is still alive** (tray icon remains, `pk-desktop` still in Activity Monitor) | bug in 0.12.0: `OnClose` also blocked quitting in order to "hide to tray". **Upgrade to 0.12.1+**; the new version also adds a 3-second fallback forcing exit when the normal quit path hangs |
| **First open shows only two or three rows, then fills in after a second** | bug in 0.12.0: the list was nested inside an outer scroll container, so the first frame estimated the height from only a few rows. **Upgrade to 0.12.1+** |
| **"Check for updates" spins forever** | 0.12.1 and older set no deadline on the self-update request (it waits forever when the host is blocked). **Upgrade to 0.12.2+**: 20s total, 15s per request, timeouts show a clear message |
| Windows shows a black console window on launch | the 0.12.0 exe used the console subsystem. **Upgrade to 0.12.1+** (`-H windowsgui`) |
| **Clicking "Upgrade app" and confirming does nothing** | 0.12.2 and older: the upgrade shows no phase/progress and a failure only pops a 4-second toast. **Upgrade to 0.12.3+**: the page shows a "Downloading …" phase + percentage + progress bar, and leaves the result on the page when done (success says "reopen the window to take effect", failure gives a reason + copy button) |
| **Any "Copy" button makes the app vanish** | bug in 0.13.0: `copyText` called itself in the windowed branch, overflowing the stack (the windowless test path took the other branch, so it slipped through). **Upgrade to 0.14.0+** |
| **The install queue installs nothing after "Start"** | bug in 0.13.0: the queue posted "take the next item" with the async `Window.Update` and read the result immediately, so it always saw an empty slot and exited. **Upgrade to 0.14.0+** |
| **"Upgrade app" downloads a second time right after succeeding** | bug in 0.13.0: `update_available` was never cleared after the replace. **Upgrade to 0.14.0+** (the success line now says "tray → Quit → reopen") |
| Linux tray icon missing | install `libayatana-appindicator3`; without a tray the window closes to exit (no crash) |
| UI shows an old version | the desktop shell embeds its frontend: reinstall the GUI to upgrade it; the CLI version is shown at the top |

## 5.5 Stability promise (GUI 1.0 contract)

Since 1.0.0 the four things below are a **release contract**: `1.0.x` only fixes bugs and never changes them; changing one means a major bump (or `schema:2` with a compatible read path).

| # | Contract | Value |
|---|---|---|
| C1 | Preferences file | `gui.json` (`~/Library/Application Support/packnest/` on macOS, `~/.config/packnest/` on Linux, `%AppData%\packnest\` on Windows) holding `schema`/`theme`/`lang`/`page`; **fields are only added, never renamed** |
| C2 | Single instance and browser form | occupies `--addr` (default `127.0.0.1:7799`); a second instance reports "a packnest window is already running **or the port is taken**" and suggests `--addr`; the same address is the `--serve` browser form, whose `/api/*` accepts `?token=` or `Authorization: Bearer` **and since 0.14.0 rejects cross-origin requests** (`Origin` must match the local host, `Sec-Fetch-Site: cross-site` gets 403; curl and scripts are unaffected) |
| C3 | Self-update path | version from `scripts/latest-gui` → download the artifact → `ssh-keygen -Y verify` against `checksums.txt.sig` → compare sha256 → replace the whole `packnest.app` on macOS (or the executable when it is not in a `.app`), the executable on Windows/Linux → tell the user "tray → Quit → reopen"; quitting mid-replace waits for the swap to finish; a scoop/brew install only prints the channel command; **only the five published platforms are offered an update** (a self-built Intel-mac binary is not, so nobody clicks into a 404) |
| C4 | Install locations | preferences only under the app config dir; launch-at-login only writes the user-level entry (`~/Library/LaunchAgents/packnest-desktop.plist`, `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, `~/.config/autostart/packnest-desktop.desktop`) and removes only its own entry |

`gui.json` version policy:

- an **old file** (no `schema` field, written before 1.0) is read as before and gets `"schema": 1` on the next save;
- a **higher `schema`** (you downgraded after running a newer GUI) → run on defaults, **do not write back this session**, leave the file untouched and say so in the log — a downgrade must never destroy a newer format.

The CLI-side contract the GUI relies on is `pk --json` with `schema ≥ 1` (see [json-schema.md](../json-schema.md)); both sides only add fields.

## 6. Uninstall

The GUI is a single executable — delete it. Everything it installed lives in `~/.packnest` and is managed by the CLI:

```bash
pk uninstall --all --yes            # remove runtimes, keep pk
pk uninstall --all --yes --purge    # also remove ~/.packnest
```
