<#
packnest installer for Windows (never touches GitHub)

  $f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1";
  iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f;
  $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
  (比 iwr ... | iex 安全：404/断网不会被管道吞成退出 0，也不会执行截断响应)

  -Mirror default|cn   default = gitee release zip (fast in China too, recommended)
                       cn      = 保留兼容（2026-11-11 起都走 gitee；npm 通道已停用）
  -Base URL            any static host base URL (self-hosted OSS/CDN/intranet), highest priority
  -Version vX.Y.Z      exact version
  -Dir DIR             install dir (default: $env:LOCALAPPDATA\packnest\bin)
  -SkipVerify          skip signature + sha256 verification (not recommended; fail-closed refuses install when .sig/ssh-keygen is missing; only when you trust the source).
                       with the saved-file one-liner pass -SkipVerify after -File $f; in a piped (`iwr|iex`) session set $env:PK_SKIP_VERIFY=1 instead.
  -DryRun              print the plan only

NOTE: every user-facing message is ASCII on purpose. Recommended use is the saved-file
one-liner (`iwr -OutFile` then `powershell -File`, see README); the legacy `iwr ... | iex`
form decodes the response with the console codepage, so on a GBK/legacy console a UTF-8
body turns Chinese literals into mojibake. Comments stay Chinese (harmless).
#>
param(
  [ValidateSet('default', 'cn')][string]$Mirror = 'default',
  [string]$Base = $env:PK_INSTALL_BASE,
  [string]$Version = '',
  [string]$Dir = '',
  [switch]$SkipVerify,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # 大文件下载别刷进度条

$GiteeRepo = if ($env:PK_GITEE_REPO) { $env:PK_GITEE_REPO } else { 'null_593_5354/packnest' }

if (-not $Dir) {
  $Dir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'packnest\bin' } else { Join-Path $HOME '.packnest\bin' }
}
$TempRoot = if ($env:TEMP) { $env:TEMP } elseif ([IO.Path]::GetTempPath()) { [IO.Path]::GetTempPath() } else { '.' }

$arch = switch ($env:PROCESSOR_ARCHITECTURE) {
  'ARM64' { 'arm64' }
  'AMD64' { 'amd64' }
  default { throw "Unsupported architecture: $env:PROCESSOR_ARCHITECTURE" }
}

# Get-LatestVersion resolves the newest version for the gitee/base channel.
#
# Order matters: ask **gitee** first, because that is where the artifact comes from.
# Asking npm first bit us in the field: gitee had 0.7.6 published while npm's `latest`
# was still 0.7.4 (0.7.5/0.7.6 were staged and not yet approved), so the one-liner
# installed 0.7.4 and looked "broken".
# Download-File fetches $url into $out, surviving flaky networks.
#
# Why this exists: on a real Windows box `Invoke-WebRequest` aborted with
# "remote host forcibly closed the connection" while curl fetched the same 3.2 MB asset fine.
# Two usual causes: Windows PowerShell 5.1 defaults to old TLS, and IWR goes through the
# system proxy (which may reset long transfers to domestic hosts). So each attempt tries
# WebClient-without-proxy first, then IWR, with a short backoff between rounds.
# 系统 OpenSSH 的 ssh-keygen：不采信任意 PATH 中的同名工具（工作区同名 exe 可被劫持）——
# Windows 只认 %SystemRoot%\System32\OpenSSH\ssh-keygen.exe；类 Unix 按安装脚本 sysbin 同款五目录白名单
# （/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH）查找；
# PATH 一律不查，找不到返回 $null（fail-closed）。
function Find-SshKeygen {
  # SystemRoot 只采信盘符锚定的绝对路径（C:\... 或 C:/...，可含子目录）：拒相对路径、盘符相对（C:evil）、
  # UNC（\\server\share 与 //server/share）与含 '..' 子串的值；为空时回退系统默认根 C:\Windows。
  # 与 install-gui.ps1 的 Find-SshKeygen 及 internal/env.TrustedWindowsRoot 保持同口径（均拒 '..' 任意子串；独立下载的脚本无法共享代码）。
  $root = $env:SystemRoot
  if (-not $root -and ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop' -or $env:OS -eq 'Windows_NT')) { $root = 'C:\Windows' }
  if ($root) {
    if ($root -notmatch '^[A-Za-z]:[\\/]' -or $root -match '\.\.' -or $root -match '^(\\\\|//)') { return $null }
    $p = Join-Path $root 'System32\OpenSSH\ssh-keygen.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    return $null   # Windows 只认系统 OpenSSH；PATH 命中一律不采信（fail-closed）
  }
  foreach ($d in @('/usr/bin', '/bin', '/sbin', '/usr/sbin', '/c/Windows/System32/OpenSSH')) {
    if (Test-Path -LiteralPath "$d/ssh-keygen") { return "$d/ssh-keygen" }
  }
  return $null
}

# PATH 成员判定：按 ';' 分段后做大小写不敏感的整段相等比较（去首尾空白/引号/尾分隔符）。
# 不能用 -like "*$Dir*" 子串匹配：PATH 里已有 ...\.packnest\bin-x 时会把 .packnest\bin 误判为已存在。
# 归一：去首尾空白/引号 → 分隔符统一成 '/' → 去尾部 '/'；
# 手写的 C:/x/.packnest/bin/ 与原生 C:\x\.packnest\bin\ 是同一个目录，不能因写法不同被误判为不存在。
function Test-UserPathHasDir {
  param([string]$UserPath, [string]$Dir)
  if (-not $Dir) { return $false }
  $want = $Dir.Trim().Trim('"').Replace('\', '/').TrimEnd('/')
  foreach ($seg in @($UserPath -split ';')) {
    if ($seg.Trim().Trim('"').Replace('\', '/').TrimEnd('/') -ieq $want) { return $true }
  }
  return $false
}

function Download-File {
  param([string]$url, [string]$out, [int]$rounds = 3)
  try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 } catch { }
  $last = $null
  $lastStatus = $null
  # 粘性的确定性缺失状态码（与 install-gui.ps1 同口径）：404/410 重试不会变，
  # 一旦取到就记住，不被后续跳的无状态码网络错误抹掉；下一轮起不再重试。
  $missingStatus = $null
  for ($i = 1; $i -le $rounds -and -not $missingStatus; $i++) {
    foreach ($mode in @('webclient-noproxy', 'webclient', 'iwr')) {
      try {
        if (Test-Path $out) { Remove-Item $out -Force -ErrorAction SilentlyContinue }
        switch ($mode) {
          'webclient-noproxy' {
            $wc = New-Object System.Net.WebClient
            $wc.Proxy = $null
            $wc.Headers.Add('User-Agent', 'packnest-installer')
            $wc.DownloadFile($url, $out)
          }
          'webclient' {
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add('User-Agent', 'packnest-installer')
            $wc.DownloadFile($url, $out)
          }
          default {
            Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing -MaximumRedirection 10 -TimeoutSec 300
          }
        }
        if ((Test-Path $out) -and ((Get-Item $out).Length -gt 0)) { return }
        $last = "$mode produced an empty file"
      } catch {
        $last = "$mode : $($_.Exception.Message)"
        $st = $null
        # 状态码解包兼容两种包装：PS7 的 WebClient 异常外层是 MethodInvocationException
        #（真正的 WebException 在 InnerException）；IWR 异常自带 .Response / .StatusCode。
        $exc = $_.Exception
        for ($depth = 0; $depth -lt 3 -and $null -ne $exc -and -not $st; $depth++) {
          try {
            $resp = $exc.Response
            if ($resp -and $resp.StatusCode) { $st = [int]$resp.StatusCode }
          } catch { }
          if (-not $st) {
            try { if ($exc.StatusCode) { $st = [int]$exc.StatusCode } } catch { }
          }
          try { $exc = $exc.InnerException } catch { $exc = $null }
        }
        if ($st) { $lastStatus = $st }
        if (($st -eq 404) -or ($st -eq 410)) { $missingStatus = $st }
      }
    }
    if (-not $missingStatus -and $i -lt $rounds) {
      Write-Host "  download failed ($last); retry $i/$rounds"
      Start-Sleep -Seconds $i
    }
  }
  $ex = New-Object System.Exception("Download failed after $rounds attempts ($url). Last error: $last")
  $finalStatus = if ($missingStatus) { $missingStatus } else { $lastStatus }
  if ($finalStatus) { $ex.Data['HttpStatus'] = $finalStatus }
  throw $ex
}

# Get-Text 把任意响应体转成去空白的字符串。
#
# 为什么不能直接 `.Content.Trim()`：python 的 http.server 对没有扩展名的 `latest` 文件
# 返回 application/octet-stream，这时 Invoke-WebRequest 的 .Content 是 **byte[]**，
# 调 .Trim() 直接抛 MethodException，被 catch 吞掉之后就去问 gitee 了——
# 2026-11-15 实测：局部源 `-Base http://127.0.0.1:PORT` 反而拼出 gitee 上的最新版本号，
# 下载一个本地根本不存在的 vX 目录（404）。
function Get-Text {
  param([Parameter(Mandatory)][string]$url, [int]$timeout = 15)
  $resp = Invoke-WebRequest -Uri $url -TimeoutSec $timeout -UseBasicParsing
  $raw = $resp.Content
  if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
  return ([string]$raw).Trim()
}

function Get-LatestVersion {
  if ($Base) {
    # -Base 是权威源：本地/自托管源上查不到版本就直接失败，**绝不**回退到 gitee 的
    # 最新版本号（那会拼出一个该源上不存在的目录，表现为下载 404，极难看出原因）。
    # 失败原因要分清「网络拉不到」与「内容不是 X.Y.Z」，别把网络错误说成内容缺失（与 install-gui.ps1 同口径）。
    $why = 'no attempt reached the verifier'
    try {
      $v = (Get-Text -url "$($Base.TrimEnd('/'))/latest").TrimStart('v')
      if ($v -and $v -match '^[0-9]+\.[0-9]+\.[0-9]+\z') { return $v }
      if ($v) {
        $show = ($v -replace '[^0-9A-Za-z._-]', '?')
        if ($show.Length -gt 40) { $show = $show.Substring(0, 40) }
        $why = "content is not plain X.Y.Z (got '$show')"
      } else { $why = 'the file is empty' }
    } catch {
      $why = "fetch failed: $($_.Exception.Message)"
    }
    throw "Cannot read $($Base.TrimEnd('/'))/latest ($why); pass -Version explicitly (a -Base source is authoritative, gitee is never used as a fallback)."
  }
  $gwhy = 'no attempt reached the release list'
  try {
    $release = Invoke-RestMethod -Uri "https://gitee.com/api/v5/repos/$GiteeRepo/releases/latest" -TimeoutSec 15
    # releases/latest can point at the GUI's own tag (gui-vX.Y.Z), which has no CLI artifacts —
    # relying on it produced a "vgui-v0.10.4" download URL (404). Only accept plain vX.Y.Z.
    if ($release.tag_name -match '^v\d+\.\d+\.\d+\z') { return $release.tag_name.TrimStart('v') }
    $gwhy = "gitee releases/latest tag is not vX.Y.Z (got '$($release.tag_name)')"
  } catch {
    $gwhy = "gitee API request failed: $($_.Exception.Message)"
  }
  # gitee's API occasionally answers 401 anonymously: fall back to the single source of truth
  # in the repo (scripts/latest, bumped by `make release` and checked by verify-release).
  $lwhy = 'no attempt reached scripts/latest'
  try {
    $v = (Get-Text -url "https://gitee.com/$GiteeRepo/raw/main/scripts/latest").TrimStart('v')
    if ($v -and $v -match '^[0-9]+\.[0-9]+\.[0-9]+\z') { return $v }
    $lwhy = if ($v) { 'scripts/latest content is not plain X.Y.Z' } else { 'scripts/latest is empty' }
  } catch {
    $lwhy = "scripts/latest fetch failed: $($_.Exception.Message)"
  }
  throw "Cannot detect the latest version ($gwhy; $lwhy); pass -Version explicitly."
}

# 管道 `iwr | iex` 传不了开关（保存后用 -File 跑可加 -SkipVerify），用环境变量代替；白名单与 sh 侧一致（1/true/yes 开，0/false/no/空 关，其它 fail-closed），
# 但 ps1 先 Trim 再归一（两侧空白被忽略，" 1 " 等同 1），sh 侧不裁剪（" 1 " 直接拒绝）—— 口径差异见 docs/troubleshooting.md。
$skipRaw = $env:PK_SKIP_VERIFY
$skipEnv = if ($null -ne $skipRaw) { $skipRaw.Trim().ToLowerInvariant() } else { '' }
if ($skipEnv -in @('', '0', 'false', 'no')) { }
elseif ($skipEnv -in @('1', 'true', 'yes')) { $SkipVerify = [switch]$true }
else { throw "Invalid PK_SKIP_VERIFY value '$skipRaw': use 1/true/yes or 0/false/no." }

# 发布签名公钥（allowed_signers 格式，与 pk 内置的那份同源）。
# 发版前把 scripts/sign-release.sh 打印的那行填进来；为空则无法验签、默认拒绝安装（fail-closed）。
$AllowedSigners = 'release@packnest.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJEVfrMrDRIA2v/PHcPC6gzhU4q0cc+ak8KRr5idL/Xm pk-release-2026 pk-release-2026'
if (-not $Version -and $env:PK_VERSION) { $Version = $env:PK_VERSION }
if ($env:PK_INSTALL_DIR) { $Dir = $env:PK_INSTALL_DIR }

# channel: explicit -Base > gitee release（npm 平台包通道已于 2026-11-11 停用）
if ($Mirror -eq 'cn') { Write-Host 'note: -Mirror cn now also uses gitee (npm channel retired)' }
$from = if ($Base) { 'base' } else { 'gitee' }

if (-not $Version) { $Version = Get-LatestVersion }
if ($Version) { $Version = $Version.TrimStart('v') }   # allow -Version v0.7.0
if (-not $Version -or $Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+\z') {
  throw "Invalid -Version '$Version' (must be plain X.Y.Z, e.g. 1.2.3)."
}

$tmp = New-Item -ItemType Directory -Path (Join-Path $TempRoot ("pk-" + [guid]::NewGuid())) -Force
try {
  $final = $null   # path of the extracted packnest.exe we will install

  $name = "packnest_${Version}_windows_${arch}"
  $url = if ($from -eq 'base') {
    "$($Base.TrimEnd('/'))/v${Version}/${name}.zip"
  } else {
    "https://gitee.com/$GiteeRepo/releases/download/v${Version}/${name}.zip"
  }
  $sumsUrl = if ($Base) {
    "$($Base.TrimEnd('/'))/v${Version}/checksums.txt"
  } else {
    "https://gitee.com/$GiteeRepo/releases/download/v${Version}/checksums.txt"
  }

  Write-Host "Installing packnest $Version (windows-$arch)"
  Write-Host "  source: $url"
  Write-Host "  target: $Dir"
  if ($DryRun) { return }

  $zip = Join-Path $tmp.FullName 'pk.zip'
  try {
    Download-File -url $url -out $zip
  } catch {
    # 状态码分流：404/410 = 该源上没有这个版本（确定性缺失，别让用户以为是网络抖动）；
    # 其余（无状态码/5xx/超时）才按网络失败给重试/自托管建议。
    $dlStatus = $null
    try { if ($_.Exception.Data.Contains('HttpStatus')) { $dlStatus = $_.Exception.Data['HttpStatus'] } } catch { }
    if (($dlStatus -eq 404) -or ($dlStatus -eq 410)) {
      throw "No packnest artifact for version $Version at $url (HTTP $dlStatus): this source does not publish that version. Pass an existing -Version, or omit it to use the source latest. ($($_.Exception.Message))"
    }
    throw "Download failed: $url -- retry once, fix the network, or self-host with -Base. ($($_.Exception.Message))"
  }

  if (-not $SkipVerify) {
    $sumsErr = $null
    $sums = try {
      $sumsTmp = Join-Path $tmp.FullName 'checksums.txt'
      Download-File -url $sumsUrl -out $sumsTmp -rounds 2
      Get-Content -Raw $sumsTmp
    } catch { $sumsErr = $_; $null }
    if (-not $sums) {
      # 清单下载失败也按状态码分流（404/410 = 该源没发布这一版；其余才是网络）；保留 Cannot fetch 字样供文档/测试匹配
      $sumsStatus = $null
      $sumsWhy = if ($sumsErr) { $sumsErr.Exception.Message } else { 'empty response body' }
      try { if ($sumsErr -and $sumsErr.Exception.Data.Contains('HttpStatus')) { $sumsStatus = $sumsErr.Exception.Data['HttpStatus'] } } catch { }
      if (($sumsStatus -eq 404) -or ($sumsStatus -eq 410)) {
        throw "Cannot fetch $sumsUrl (HTTP ${sumsStatus}: this source does not publish version $Version); re-run with `$env:PK_SKIP_VERIFY=1 (or -SkipVerify when running the script directly) only if you trust the source."
      }
      throw "Cannot fetch $sumsUrl (network/HTTP error: $sumsWhy); re-run with `$env:PK_SKIP_VERIFY=1 (or -SkipVerify when running the script directly) only if you trust the source."
    }

    # (1) 签名：默认 fail-closed —— 缺 .sig 或前提（ssh-keygen / 内置公钥）不满足就拒绝安装，
    # 只有显式 -SkipVerify 或 PK_SKIP_VERIFY=1 才跳过签名与 sha256 校验（不再校验任何完整性）。
    $sigUrl = "$sumsUrl.sig"
    $sigTmp = Join-Path $tmp.FullName 'checksums.txt.sig'
    $haveSig = $false
    $sigDlErr = $null
    $sigDlStatus = $null
    try { Download-File -url $sigUrl -out $sigTmp -rounds 1; $haveSig = $true } catch {
      $haveSig = $false
      $sigDlErr = $_.Exception.Message
      $sigDlStatus = if ($_.Exception.Data.Contains('HttpStatus')) { $_.Exception.Data['HttpStatus'] } else { $null }
    }
    if (-not $haveSig) {
      # 404/410 才当「发布物缺 .sig」；其余（网络错误/5xx/无状态码）按下载失败报，
      # 不拿异常消息（内嵌 URL，版本段可能含 404 子串）做子串匹配。
      if ($sigDlErr -and -not (($sigDlStatus -eq 404) -or ($sigDlStatus -eq 410))) {
        throw "Failed to download release signature $sigUrl (network/HTTP error: $sigDlErr); re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
      }
      throw "Missing release signature $sigUrl (fail-closed; re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source)."
    }
    $ssh = Find-SshKeygen
    if (-not $ssh -or -not $AllowedSigners) {
      throw "Release signature $sigUrl present but cannot be verified (no ssh-keygen or no built-in key); fail-closed -- install the OpenSSH Client, or re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
    }
    $signersTmp = Join-Path $tmp.FullName 'allowed_signers'
    $sumsFile = Join-Path $tmp.FullName 'checksums.txt'
    Set-Content -Path $signersTmp -Value $AllowedSigners -NoNewline
    Set-Content -Path $sumsFile -Value (($sums.TrimEnd()) + "`n") -NoNewline
    # 待验数据必须走**文件重定向**，不能用 PowerShell 管道：管道会给最后一行再补一个换行，
    # ssh-keygen 看到的字节就跟签名时不一致了 → 永远验不过（Windows CI 首跑就是这么全红的）。
    $sigOut = Join-Path $tmp.FullName 'sig.out'
    $sigErr = Join-Path $tmp.FullName 'sig.err'
    # Start-Process 把 ArgumentList 按空格拼接且不自动加引号：含空格路径必须手工内嵌引号（同 install-gui.ps1）。
    $proc = Start-Process -FilePath $ssh -NoNewWindow -Wait -PassThru `
      -ArgumentList @('-Y', 'verify', '-f', "`"$signersTmp`"", '-I', 'release@packnest.dev',
        '-n', 'pk-release', '-s', "`"$sigTmp`"") `
      -RedirectStandardInput $sumsFile -RedirectStandardOutput $sigOut -RedirectStandardError $sigErr
    if ($proc.ExitCode -ne 0) {
      $detail = ((Get-Content $sigErr -Raw -ErrorAction SilentlyContinue) +
        (Get-Content $sigOut -Raw -ErrorAction SilentlyContinue))
      if ($detail) { $detail = $detail.Trim() }
      throw "Signature verification failed for $sigUrl (artifact or checksums may be tampered with). $detail"
    }
    Write-Host '  verify: sshsig OK (release signature)'

    $want = $null
    foreach ($line in ($sums -split "`n")) {
      $l = $line.Trim()
      if (-not $l) { continue }
      $f = $l -split '\s+'
      if ($f.Count -lt 2) { continue }
      # 有的 sha256sum 是二进制模式：文件名前多一个 `*`（sha256sum -b / Git Bash）
      $fn = $f[$f.Count - 1].TrimStart('*')
      if ($fn -eq "${name}.zip") { $want = $f[0]; break }
    }
    if (-not $want) {
      throw "No sha256 for ${name}.zip in $sumsUrl. Re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
    }
    $got = (Get-FileHash -Path $zip -Algorithm SHA256).Hash
    if ($got -ne $want.ToUpper()) {
      throw "SHA256 mismatch (expected $want, got $got). The artifact may be tampered with or truncated."
    }
    Write-Host '  verify: sha256 OK (checksums.txt)'
  } else {
    Write-Host 'WARNING: signature and sha256 verification skipped (-SkipVerify / PK_SKIP_VERIFY=1); install only from a trusted source.'
  }

  # 解到独立子目录：zip 里的 packnest.exe 不能和 pk.zip 混在一层，
  # 否则下面的复制会和源文件同一路径（0.7.0 在 Windows 上就是这么炸的）。
  $extract = Join-Path $tmp.FullName 'unz'
  New-Item -ItemType Directory -Path $extract -Force | Out-Null
  Expand-Archive -Path $zip -DestinationPath $extract -Force
  $final = Join-Path $extract 'packnest.exe'
  if (-not (Test-Path $final)) { throw 'The zip does not contain packnest.exe' }

  New-Item -ItemType Directory -Path $Dir -Force | Out-Null
  Copy-Item $final (Join-Path $Dir 'packnest.exe') -Force
  # pk 与 packnest 指向同一个二进制（Windows 没有可靠的 symlink，直接复制一份）
  Copy-Item (Join-Path $Dir 'packnest.exe') (Join-Path $Dir 'pk.exe') -Force
  # v1.10.0 起归档同时带 pk-mcp.exe（MCP server）；老版本归档没有它（向后兼容）
  $mcp = Join-Path $extract 'pk-mcp.exe'
  if (Test-Path $mcp) { Copy-Item $mcp (Join-Path $Dir 'pk-mcp.exe') -Force }

  # record how pk itself was installed (used by `pk uninstall --all --self`)
  try {
    $root = if ($env:PK_ROOT) { $env:PK_ROOT } else { Join-Path $HOME '.packnest' }
    $stateDir = Join-Path $root 'state'
    New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
    $record = [ordered]@{ schema = 1; channel = 'script'; platform = "windows-$arch"; version = $Version; dir = $Dir }
    # 必须写**无 BOM** 的 UTF-8：Windows PowerShell 5.1（默认 `powershell -File`）的
    # `Set-Content -Encoding UTF8` 会带 0xEF 0xBB 0xBF 头，而 Go 端 LoadInstallInfo
    # （internal/store/store.go）直接 json.Unmarshal，遇 BOM 报错返回 nil——install.json
    # 看似写成功却让 `pk uninstall --all --self` 查不到这笔安装。
    $json = $record | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $stateDir 'install.json'), $json, [Text.UTF8Encoding]::new($false))
  } catch {
    # 记账失败不阻断安装，但必须显式告警：否则用户不知道 `pk uninstall --all --self` 查不到这笔安装。
    # 文案保持 ASCII：见文件头 NOTE（legacy GBK 控制台会把中文糊成乱码）
    $where = if ($stateDir) { $stateDir } else { '(state dir unresolved)' }
    Write-Warning "failed to record install.json ($where): 'pk uninstall --all --self' will not find this install -- $($_.Exception.Message)"
  }

  Write-Host "Installed: $(Join-Path $Dir 'pk.exe')"
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not (Test-UserPathHasDir -UserPath $userPath -Dir $Dir)) {
    $newPath = if ($userPath) { "$userPath;$Dir" } else { "$Dir" }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    Write-Host "Added $Dir to the user PATH (open a new terminal to pick it up)."
  }
  Write-Host 'Next: pk install node@22'
} finally {
  Remove-Item $tmp.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
