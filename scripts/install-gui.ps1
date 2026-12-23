# packnest desktop (GUI) installer for Windows -- the CLI must be installed first.
#
#   $f="$env:TEMP\pk-gui-"+[IO.Path]::GetRandomFileName()+".ps1";
#   iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install-gui.ps1 -UseB -OutFile $f;
#   $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw 'packnest install failed' }
#
# Options:
#   -Base URL          any static host base pointing at a gui-v<version> folder (highest priority)
#   -Version vX.Y.Z    GUI version (default: newest gui-v* release)
#   -Dir DIR           install dir (default: $env:LOCALAPPDATA\packnest\gui)
#   -Repo owner/name   gitee repo (default null_593_5354/packnest)
#   -SkipVerify        skip signature + sha256 check (not recommended); with the saved-file one-liner pass it after -File $f, in a piped (iwr|iex) session use $env:PK_SKIP_VERIFY=1
#   -DryRun            print the plan only
#
# Verification equals the CLI installer: verify the sshsig of checksums.txt first, then the
# artifact sha256. The GUI binary is unsigned (no code-signing cert), so SmartScreen may warn
# on first launch -- this script says so instead of pretending everything is fine.
#
# NOTE: every user-facing message is ASCII on purpose (the legacy `iwr | iex` path decodes
# with the console codepage; a UTF-8 body turns Chinese literals into mojibake). Comments stay Chinese.
param(
  [string]$Base = $env:PK_GUI_BASE,
  [string]$Version = '',
  [string]$Dir = '',
  [string]$Repo = '',
  [switch]$SkipVerify,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$GiteeRepo = if ($Repo) { $Repo } elseif ($env:PK_GITEE_REPO) { $env:PK_GITEE_REPO } else { 'null_593_5354/packnest' }
if (-not $Dir) {
  $Dir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'packnest\gui' } else { Join-Path $HOME '.packnest\gui' }
}
if ($null -ne $env:PK_SKIP_VERIFY) {
  $skipRaw = $env:PK_SKIP_VERIFY
  $skipEnv = $skipRaw.Trim().ToLowerInvariant()
  if ($skipEnv -in @('', '0', 'false', 'no')) { }
  elseif ($skipEnv -in @('1', 'true', 'yes')) { $SkipVerify = [switch]$true }
  else { throw "Invalid PK_SKIP_VERIFY value '$skipRaw': use 1/true/yes or 0/false/no." }
}

# 发布签名公钥（与 pk 内置、install.sh、install-gui.sh 同源；`make keys` 核对）
$AllowedSigners = 'release@packnest.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJEVfrMrDRIA2v/PHcPC6gzhU4q0cc+ak8KRr5idL/Xm pk-release-2026 pk-release-2026'

$arch = switch ($env:PROCESSOR_ARCHITECTURE) {
  'ARM64' { 'arm64' }
  'AMD64' { 'amd64' }
  default { throw "Unsupported architecture: $env:PROCESSOR_ARCHITECTURE" }
}

# 先装 CLI：GUI 只是 pk 的可视化壳。与 install-gui.sh 同构：
# 先查固定候选目录（install.ps1 默认装到 $env:LOCALAPPDATA\packnest\bin，pk 自己
# 的 ~/.packnest/bin），再退回 PATH —— 刚装完 CLI 还没重开终端（用户级 PATH 注册表
# 未生效）也能过，同时不把 PATH 命中当唯一判据。命中/解析到的绝对路径存入 $pkPath，
# 只接受非空普通文件，后续提示与行为都以这一个二进制为准。
# 候选与 PATH 命中同一口径：必须解析出绝对路径、是真实存在的非空普通文件。
function Test-PkFile([string]$p) {
  if (-not $p) { return $false }
  if (-not [System.IO.Path]::IsPathRooted($p)) { return $false }
  if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
  return ((Get-Item -LiteralPath $p).Length -gt 0)
}
# PATH 成员判定（与 install.ps1 的 Test-UserPathHasDir 同口径）：按 ';' 分段后大小写不敏感整段比较，
# 去空白/引号/尾分隔符并把分隔符统一成 '/'（手写 C:/x/.packnest/bin/ 与原生 C:\x\.packnest\bin\ 等价）。
function Test-UserPathHasDir {
  param([string]$UserPath, [string]$Dir)
  if (-not $Dir) { return $false }
  $want = $Dir.Trim().Trim('"').Replace('\', '/').TrimEnd('/')
  foreach ($seg in @($UserPath -split ';')) {
    if ($seg.Trim().Trim('"').Replace('\', '/').TrimEnd('/') -ieq $want) { return $true }
  }
  return $false
}
# 目录是否已在任一层的 PATH 上（当前进程 / 用户 / 系统）。候选目录命中时不能只看进程 PATH：
# install.ps1 默认把 $env:LOCALAPPDATA\packnest\bin 写进用户 PATH，只是当前终端尚未重载。
function Test-DirOnAnyPath([string]$Dir) {
  if (-not $Dir) { return $false }
  $lists = @($env:Path)
  foreach ($scope in @('User', 'Machine')) {
    try { $lists += [Environment]::GetEnvironmentVariable('Path', $scope) } catch { }
  }
  foreach ($l in $lists) {
    if ($l -and (Test-UserPathHasDir -UserPath $l -Dir $Dir)) { return $true }
  }
  return $false
}
$pkPath = $null
$pkCandidates = @()
if ($env:LOCALAPPDATA) { $pkCandidates += (Join-Path $env:LOCALAPPDATA 'packnest\bin\pk.exe') }
if ($HOME) { $pkCandidates += (Join-Path $HOME '.packnest\bin\pk.exe') }
foreach ($cand in $pkCandidates) {
  if (Test-PkFile $cand) { $pkPath = $cand; break }
}
if (-not $pkPath) {
  # 只认 Application（排除 profile 里能命中 Get-Command 的 pk 别名/函数/脚本），
  # 且 Source 必须过同样的绝对路径 + 非空普通文件校验；解析不到绝对路径就当作没装。
  $pkCmd = Get-Command pk -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($pkCmd -and (Test-PkFile $pkCmd.Source)) { $pkPath = $pkCmd.Source }
}
if (-not $pkPath) {
  throw 'Install the CLI first: $f="$env:TEMP\pk-"+[IO.Path]::GetRandomFileName()+".ps1"; iwr https://gitee.com/null_593_5354/packnest/raw/main/scripts/install.ps1 -UseB -OutFile $f; $ok=($? -and (Test-Path $f) -and (Get-Item $f).Length -gt 0); if ($ok) { $ok=$false; powershell -NoProfile -ExecutionPolicy Bypass -File $f; $ok=($? -and ($LASTEXITCODE -eq 0)) }; Remove-Item $f -ErrorAction SilentlyContinue; if (-not $ok) { throw ''packnest install failed'' }'
}
# 两个分支统一按“该目录是否已在任一层 PATH 上”判定，不凭“候选 / PATH 查找”分支猜状态。
$pkOnPath = Test-DirOnAnyPath (Split-Path -Parent $pkPath)

# Get-Text 把任意响应体转成去空白的字符串（与 install.ps1 同实现）：
# 无扩展名的 latest 在 python http.server 下 Content-Type 是 application/octet-stream，
# Invoke-WebRequest 的 .Content 会是 byte[]，直接 .Trim() 抛异常被 catch 后就会错误回退 gitee。
function Get-Text {
  param([Parameter(Mandatory)][string]$url, [int]$timeout = 15)
  $resp = Invoke-WebRequest -Uri $url -TimeoutSec $timeout -UseBasicParsing
  $raw = $resp.Content
  if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
  return ([string]$raw).Trim()
}

function Get-GuiVersion {
  if ($Base) {
    # -Base 是权威源（与 install.ps1 同口径）：读不到 latest 直接失败，绝不回退 gitee。
    # 失败原因要分清「网络拉不到」与「内容不是 X.Y.Z」，别把网络错误说成内容缺失。
    $why = 'no attempt reached the verifier'
    try {
      $v = (Get-Text -url "$($Base.TrimEnd('/'))/latest").TrimStart('v')
      if ($v -and $v -match '^[0-9]+\.[0-9]+\.[0-9]+\z') { return $v }
      if ($v) {
        # 回显远端内容前过一道字符白名单并截断（防控制字符/换行注入终端）
        $show = ($v -replace '[^0-9A-Za-z._-]', '?')
        if ($show.Length -gt 40) { $show = $show.Substring(0, 40) }
        $why = "content is not plain X.Y.Z (got '$show')"
      } else { $why = 'the file is empty' }
    } catch {
      $why = "fetch failed: $($_.Exception.Message)"
    }
    throw "Cannot read $($Base.TrimEnd('/'))/latest ($why); pass -Version explicitly (a -Base source is authoritative, gitee is never used as a fallback)."
  }
  # gitee 的 releases/latest 指向 CLI 的 v*，GUI 是 gui-v*，只能自己挑最大的
  $gwhy = 'no attempt reached the tag list'
  try {
    $list = Invoke-RestMethod -Uri "https://gitee.com/api/v5/repos/$GiteeRepo/releases?per_page=50&page=1" -TimeoutSec 20
    $tags = @($list | ForEach-Object { $_.tag_name } | Where-Object { $_ -match '^gui-v\d+\.\d+\.\d+\z' })
    if ($tags.Count -gt 0) {
      $best = $tags | Sort-Object { [version]($_ -replace '^gui-v', '') } | Select-Object -Last 1
      return ($best -replace '^gui-v', '')
    }
    $gwhy = if (@($list).Count -gt 0) { 'the release list has no gui-vX.Y.Z tag' } else { 'the release list is empty' }
  } catch {
    $gwhy = "gitee API request failed: $($_.Exception.Message)"
  }
  throw "Cannot detect the GUI version ($gwhy); pass -Version explicitly."
}

# 系统 OpenSSH 的 ssh-keygen：不采信任意 PATH 中的同名工具（工作区同名 exe 可被劫持）——
# Windows 只认 %SystemRoot%\System32\OpenSSH\ssh-keygen.exe；类 Unix 按安装脚本 sysbin 同款五目录白名单
# （/usr/bin、/bin、/sbin、/usr/sbin、/c/Windows/System32/OpenSSH）查找；
# PATH 一律不查，找不到返回 $null（fail-closed）。
function Find-SshKeygen {
  # SystemRoot 只采信盘符锚定的绝对路径（C:\... 或 C:/...，可含子目录）：拒相对路径、盘符相对（C:evil）、
  # UNC（\\server\share 与 //server/share）与含 '..' 子串的值；为空时回退系统默认根 C:\Windows。
  # 与 install.ps1 的 Find-SshKeygen 及 internal/env.TrustedWindowsRoot 保持同口径（均拒 '..' 任意子串；独立下载的脚本无法共享代码）。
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

function Download-File {
  param([string]$url, [string]$out, [int]$rounds = 3)
  $last = $null
  $lastStatus = $null
  # 粘性的确定性缺失状态码：404/410 重试不会变，一旦取到就记住，
  # 不被后续跳「无状态码的网络错误」抹掉（否则调用方的分流分支永不可达）；
  # 本轮剩余模式照跑（验证粘性跨跳），下一轮起不再重试。
  $missingStatus = $null
  for ($i = 1; $i -le $rounds -and -not $missingStatus; $i++) {
    foreach ($mode in @('webclient-noproxy', 'iwr')) {
      try {
        if (Test-Path $out) { Remove-Item $out -Force -ErrorAction SilentlyContinue }
        if ($mode -eq 'webclient-noproxy') {
          $wc = New-Object System.Net.WebClient
          $wc.Proxy = $null
          $wc.Headers.Add('User-Agent', 'packnest-gui-installer')
          $wc.DownloadFile($url, $out)
        } else {
          Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing -TimeoutSec 600
        }
        if ((Test-Path $out) -and ((Get-Item $out).Length -gt 0)) { return }
      } catch {
        $last = $_
        $st = $null
        # 取状态码要兼容两种包装：PS7 的 WebClient 异常外层是 MethodInvocationException
        #（真正的 WebException 在 InnerException）；IWR 异常自带 .Response / .StatusCode。
        foreach ($e in @($_.Exception, $(if ($_.Exception) { $_.Exception.InnerException } else { $null }))) {
          if ($null -eq $e) { continue }
          try {
            $resp = $e.Response
            if ($resp -and $resp.StatusCode) { $st = [int]$resp.StatusCode }
          } catch { }
          if (-not $st) {
            try { if ($e.StatusCode) { $st = [int]$e.StatusCode } } catch { }
          }
          if ($st) { break }
        }
        if ($st) { $lastStatus = $st }
        if (($st -eq 404) -or ($st -eq 410)) { $missingStatus = $st }
      }
    }
    if (-not $missingStatus) { Start-Sleep -Seconds $i }
  }
  $msg = if ($last) { $last.Exception.Message } else { 'no attempt succeeded' }
  $ex = New-Object System.Exception("Download failed: $url ($msg)")
  $finalStatus = if ($missingStatus) { $missingStatus } else { $lastStatus }
  if ($finalStatus) { $ex.Data['HttpStatus'] = $finalStatus }
  throw $ex
}

$ver = $Version.TrimStart('v')
if (-not $ver -and $env:PK_VERSION) { $ver = $env:PK_VERSION.TrimStart('v') }
if (-not $ver) { $ver = Get-GuiVersion }
if ($ver) { $ver = $ver.TrimStart('v') }
if (-not $ver -or $ver -notmatch '^[0-9]+\.[0-9]+\.[0-9]+\z') {
  throw "Invalid -Version '$ver' (must be plain X.Y.Z, e.g. 1.2.3); pass -Version explicitly or set PK_VERSION."
}

$name = "packnest-desktop_${ver}_windows_${arch}"
$file = "${name}.zip"
$baseUrl = if ($Base) {
  "$($Base.TrimEnd('/'))"
} else {
  "https://gitee.com/$GiteeRepo/releases/download/gui-v${ver}"
}
$url = "$baseUrl/$file"
$sumsUrl = "$baseUrl/checksums.txt"

Write-Host "Installing packnest desktop $ver (windows-$arch)"
Write-Host "  source: $url"
Write-Host "  target: $Dir"
if ($DryRun) { return }

$tmp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ("pk-gui-" + [guid]::NewGuid())) -Force
try {
  $zip = Join-Path $tmp.FullName 'gui.zip'
  try {
    Download-File -url $url -out $zip
  } catch {
    # 状态码分流：404/410 = 该源上没有这个版本/产物（确定性缺失，别让用户以为是网络抖动）；
    # 其余（无状态码/5xx/超时）才按网络失败给重试/自托管建议。与 install.ps1 同口径。
    $dlStatus = $null
    try { if ($_.Exception.Data.Contains('HttpStatus')) { $dlStatus = $_.Exception.Data['HttpStatus'] } } catch { }
    if (($dlStatus -eq 404) -or ($dlStatus -eq 410)) {
      throw "No packnest desktop artifact for version $ver at $url (HTTP $dlStatus): this source does not publish that version or that file. Pass an existing -Version, or omit it to use the source latest. ($($_.Exception.Message))"
    }
    throw "Download failed: $url -- retry once, fix the network, or self-host with -Base. ($($_.Exception.Message))"
  }

  if (-not $SkipVerify) {
    $sumsErr = $null
    $sums = try {
      $sumsTmp = Join-Path $tmp.FullName 'checksums.txt'
      Download-File -url $sumsUrl -out $sumsTmp -rounds 2
      Get-Content -Raw $sumsTmp
    } catch { $sumsErr = $_; '' }
    if (-not $sums) {
      # 清单同理分流：404/410 是「该源没发布这一版」，其余才是网络问题（异常原因不再被吞）
      $sumsStatus = $null
      try { if ($sumsErr -and $sumsErr.Exception.Data.Contains('HttpStatus')) { $sumsStatus = $sumsErr.Exception.Data['HttpStatus'] } } catch { }
      if (($sumsStatus -eq 404) -or ($sumsStatus -eq 410)) {
        throw "No checksums.txt for version $ver at $sumsUrl (HTTP $sumsStatus): this source does not publish that version. Pass an existing -Version; re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
      }
      $sumsWhy = if ($sumsErr) { $sumsErr.Exception.Message } else { 'empty response body' }
      throw "Cannot fetch $sumsUrl ($sumsWhy); re-run with `$env:PK_SKIP_VERIFY=1 (or -SkipVerify when running the script directly) only if you trust the source."
    }

    $sigTmp = Join-Path $tmp.FullName 'checksums.txt.sig'
    $haveSig = $false
    $sigDlErr = $null
    $sigDlStatus = $null
    try { Download-File -url "$sumsUrl.sig" -out $sigTmp -rounds 1; $haveSig = $true } catch {
      $haveSig = $false
      $sigDlErr = $_.Exception.Message
      $sigDlStatus = if ($_.Exception.Data.Contains('HttpStatus')) { $_.Exception.Data['HttpStatus'] } else { $null }
    }
    if (-not $haveSig) {
      # 404/410 才当「发布物缺 .sig」；其余（网络错误/5xx/无状态码）按下载失败报，
      # 不拿异常消息（内嵌 URL，版本段可能含 404 子串）做子串匹配。
      if ($sigDlErr -and -not (($sigDlStatus -eq 404) -or ($sigDlStatus -eq 410))) {
        throw "Failed to download release signature $sumsUrl.sig (network/HTTP error: $sigDlErr); re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
      }
      throw "Missing release signature $sumsUrl.sig (fail-closed; re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source)."
    }
    $ssh = Find-SshKeygen
    if (-not $ssh -or -not $AllowedSigners) {
      throw "Release signature $sumsUrl.sig present but cannot be verified (no ssh-keygen or no built-in key); fail-closed -- install the OpenSSH Client, or re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source."
    }
    $signersTmp = Join-Path $tmp.FullName 'allowed_signers'
    $sumsFile = Join-Path $tmp.FullName 'checksums.txt'
    Set-Content -Path $signersTmp -Value $AllowedSigners -NoNewline
    Set-Content -Path $sumsFile -Value (($sums.TrimEnd()) + "`n") -NoNewline
    # 待验数据必须走**文件重定向**，不能用 PowerShell 管道：管道会给最后一行再补一个换行，
    # ssh-keygen 看到的字节就跟签名时不一致了 → 永远验不过。
    $sigOut = Join-Path $tmp.FullName 'sig.out'
    $sigErr = Join-Path $tmp.FullName 'sig.err'
    # Start-Process 把 ArgumentList 按空格拼接且不自动加引号：含空格路径（用户名带空格）必须手工内嵌引号，
    # 否则 ssh-keygen 会把路径拆成两个参数 → 验签恒失败并误报被篡改。
    $proc = Start-Process -FilePath $ssh -NoNewWindow -Wait -PassThru `
      -ArgumentList @('-Y', 'verify', '-f', "`"$signersTmp`"", '-I', 'release@packnest.dev', '-n', 'pk-release', '-s', "`"$sigTmp`"") `
      -RedirectStandardInput $sumsFile -RedirectStandardOutput $sigOut -RedirectStandardError $sigErr
    if ($proc.ExitCode -ne 0) {
      $detail = ((Get-Content $sigErr -Raw -ErrorAction SilentlyContinue) + (Get-Content $sigOut -Raw -ErrorAction SilentlyContinue))
      if ($detail) { $detail = $detail.Trim() }
      throw "Signature verification failed for $sumsUrl.sig (manifest or artifact may be tampered with). $detail"
    }
    Write-Host '  verify: sshsig OK (release signature)'

    $want = $null
    foreach ($line in ($sums -split "`n")) {
      $f = $line.Trim() -split '\s+'
      if ($f.Count -lt 2) { continue }
      $fn = $f[$f.Count - 1].TrimStart('*')   # sha256sum -b 二进制模式的 `*文件名`
      if ($fn -eq $file) { $want = $f[0]; break }
    }
    if (-not $want) { throw "No sha256 for $file in $sumsUrl. Re-run with `$env:PK_SKIP_VERIFY=1 or -SkipVerify only if you trust the source." }
    $got = (Get-FileHash -Path $zip -Algorithm SHA256).Hash
    if ($got -ne $want.ToUpper()) {
      throw "SHA256 mismatch (expected $want, got $got). The artifact may be tampered with or truncated."
    }
    Write-Host '  verify: sha256 OK (checksums.txt)'
  } else {
    Write-Host 'WARNING: signature and sha256 verification skipped (-SkipVerify / PK_SKIP_VERIFY=1); install only from a trusted source.'
  }

  $extract = Join-Path $tmp.FullName 'unz'
  New-Item -ItemType Directory -Path $extract -Force | Out-Null
  Expand-Archive -Path $zip -DestinationPath $extract -Force
  $exe = Join-Path $extract 'pk-desktop.exe'
  if (-not (Test-Path $exe)) { throw 'The zip does not contain pk-desktop.exe' }
  New-Item -ItemType Directory -Path $Dir -Force | Out-Null
  Copy-Item $exe (Join-Path $Dir 'pk-desktop.exe') -Force

  # 开始菜单快捷方式（GUI 不进 PATH：它不是命令行工具）
  try {
    $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'packnest.lnk'
    $sh = New-Object -ComObject WScript.Shell
    $s = $sh.CreateShortcut($lnk)
    $s.TargetPath = (Join-Path $Dir 'pk-desktop.exe')
    $s.WorkingDirectory = $Dir
    $s.Description = 'packnest desktop'
    $s.Save()
    Write-Host ''
  } catch { }   # 建不出快捷方式不算失败

  Write-Host "Installed: $(Join-Path $Dir 'pk-desktop.exe')"
  Write-Host 'First launch: SmartScreen may warn about an unknown publisher (unsigned build).'
  $pkHint = if ($pkOnPath) { 'it is on PATH' } else { 'not on PATH yet -- add its directory to PATH if you want to call pk in a new terminal' }
  Write-Host "Next: open packnest from the Start Menu (pk CLI: $pkPath; $pkHint)."
} finally {
  Remove-Item $tmp.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
