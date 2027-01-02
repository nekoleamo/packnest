#!/bin/sh
# 安装脚本集成测试（完善路线 §E8b；R-GUI-1 加 GUI）：install.sh / install-gui.sh（macOS/Linux）与
# install.ps1 / install-gui.ps1（Windows/pwsh）的离线回归 —— 正常安装、产物/清单/签名被改、缺 .sig、
# --skip-verify、PATH 劫持（判别性：假工具放行必须被拒）、--dir 守卫、架构拒绝、旧归档兼容，
# 外加 gui-v* release 回收排序。
#
# 做法：**完全离线** —— 临时目录造 v<VERSION> 静态源（假产物 + checksums.txt + sshsig），
# 用 python 起本地 http.server 当 CDN，脚本副本里把内置公钥换成临时生成的公钥
# （仓库里的脚本一个字节都不改）。所以本机、CI、断网环境都能跑。
#
# 用法：
#   sh scripts/test-installers.sh            # 按当前平台自动选（macOS/Linux 跑 sh 全套，Windows 跑 ps1 全套）
#   PK_FORCE_SH=1 / PK_FORCE_PS1=1           # 强制只跑某一边（默认按 uname 判断）
#
# 依赖：sh、tar、curl、ssh-keygen（OpenSSH 8.2+ 支持 -Y sign）、python3（>=3.8；起 http.server 并造 zip）。
# 缺任一依赖直接 exit 1（不再跳过整轮假绿：没有它测不了签名这一半）。
#
# 注意：install.ps1 成功后会把自己追加进**用户 PATH**（脚本设计如此）。CI 是短命机无所谓，
# 本地在 Windows 上跑请自己清掉那条 `%TEMP%\pk-it-*` 路径。
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION="1.2.3"
GUI_ARCH="arm64"   # install-gui.sh 的 uname 垫片固定 Darwin/arm64 → 夹具永远出 darwin_arm64.app.zip
SIGNER="release@packnest.dev"
NS="pk-release"

say() { printf '%s\n' "$*"; }
ok() { PASS=$((PASS + 1)); say "  ✔ $*"; }
bad() { FAIL=$((FAIL + 1)); say "  ✘ $*"; }
# 显式跳过（不能静默跳过：PASS/FAIL 总数随执行者身份变化会掩盖覆盖缺口）
skip() { SKIP=$((SKIP + 1)); say "  ⊘ SKIP $*"; }
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# trap-overwrite-leak 静态扫描：函数内 `trap ... EXIT` 若用 `{ }` 定义会覆盖脚本顶层 EXIT trap。
# 命中输出 `文件: 函数名 L行号`；无命中输出空。识别缩进/顶格的 `name() {`、`function name() {`
# 与单行 `name() { trap ... EXIT; }`；子 shell 形式 `name() (` 是正解，不报。
# awk 自身报错时返回非 0（不静默吞成"干净"）。
scan_brace_trap_funcs() { # $1...=待扫脚本
  awk '
    function defname(s,   t) {
      t = s
      sub(/^[ \t]*/, "", t)
      if (t ~ /^function[ \t]+[A-Za-z_][A-Za-z0-9_]*/) {
        sub(/^function[ \t]+/, "", t)
        sub(/[^A-Za-z0-9_].*$/, "", t)
        return t
      }
      if (t ~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)/) {
        sub(/[^A-Za-z0-9_].*$/, "", t)
        return t
      }
      return ""
    }
    BEGIN { inb = 0; fname = "" }
    {
      if (FNR == 1) { inb = 0; fname = "" }
      dn = defname($0)
      if (dn != "") {
        rest = $0
        sub(/^[ \t]*(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*(\(\))?/, "", rest)
        sub(/^[ \t]*/, "", rest)
        if (rest ~ /^\{/) {
          if ($0 ~ /\}/) {
            if ($0 ~ /(^|[ \t;])trap[ \t]/) print FILENAME ": " dn " L" FNR
            inb = 0
          } else {
            inb = 1; fname = dn
          }
        } else {
          inb = 0
        }
        next
      }
      if (inb) {
        if ($0 ~ /^[ \t]*\}/) { inb = 0; next }
        if ($0 ~ /^[ \t]*trap[ \t]/) print FILENAME ": " fname " L" FNR
      }
    }
  ' "$@"
}

PASS=0
FAIL=0
SKIP=0

# 前置检查：缺什么就直接说清楚，别跑出"看起来通过"的假结果。
# 验签工具按安装脚本同款固定目录解析（不经 PATH 找；白名单不含用户可写前缀）；
# 只认 python3（>=3.8；不认 python2/裸 python 回退）：缺失或过旧都直接报错 exit 1
SYS_DIRS="/usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"
find_sysbin() { # $1=工具名；输出绝对路径，找不到返回 1（Windows 固定目录里的 .exe 也认）
  _rest=$SYS_DIRS
  while [ -n "$_rest" ]; do
    case "$_rest" in
      *" "*) d=${_rest%% *}; _rest=${_rest#* } ;;
      *) d=$_rest; _rest="" ;;
    esac
    [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
    [ -x "$d/$1.exe" ] && { printf '%s\n' "$d/$1.exe"; return 0; }
  done
  return 1
}
SSHKEYGEN=$(find_sysbin ssh-keygen || true)
PY=$(command -v python3 || true)
MISSING=""
for bin in curl tar; do
  command -v "$bin" >/dev/null 2>&1 || MISSING="$MISSING $bin"
done
[ -n "$SSHKEYGEN" ] || MISSING="$MISSING ssh-keygen(固定目录 /usr/bin 等)"
[ -n "$PY" ] || MISSING="$MISSING python3(>=3.8)"
if [ -n "$MISSING" ]; then
  say "✘ 缺必需依赖:${MISSING}（验签与本地源都要它们；不再静默 exit 0 假绿）"
  exit 1
fi
"$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' || {
  say "✘ 需要 python3 >= 3.8（当前：$("$PY" -V 2>&1 || true)）"
  exit 1
}

OS=$(uname -s | tr '[:upper:]' '[:lower:]')
ARCH=$(uname -m)
case "$ARCH" in
  arm64|aarch64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=amd64 ;;
esac

WANT_SH=0
WANT_PS1=0
case "$OS" in
  darwin|linux) WANT_SH=1 ;;
  mingw*|msys*|cygwin*) WANT_PS1=1 ;;
esac
[ "${PK_FORCE_SH:-0}" = "1" ] && WANT_SH=1
[ "${PK_FORCE_PS1:-0}" = "1" ] && WANT_PS1=1
if [ "$WANT_PS1" = "1" ] && ! command -v pwsh >/dev/null 2>&1; then
  # Windows 平台本来就该跑 ps1：缺 pwsh 直接红（否则整轮集成测试假绿、退出 0）。
  case "$OS" in
    mingw*|msys*|cygwin*) say "✘ Windows 平台缺 pwsh：ps1 用例不能跳过，直接失败"; exit 1 ;;
  esac
  # 强制指定却没装 pwsh：直接红（否则 CI 会"看起来跑了"，其实一条 ps1 用例都没测）
  [ "${PK_FORCE_PS1:-0}" = "1" ] && { say "✘ PK_FORCE_PS1=1 但本机没有 pwsh"; exit 1; }
  WANT_PS1=0
fi
if [ "$WANT_SH" = "0" ] && [ "$WANT_PS1" = "0" ]; then
  say "跳过：当前平台（${OS}）既跑不了 install.sh 也没有 pwsh 跑 install.ps1"
  exit 0
fi

WORK=$(mktemp -d 2>/dev/null || mktemp -d -t pk-it)
SRV="$WORK/srv"
VDIR="$SRV/v$VERSION"
mkdir -p "$VDIR"

# 运行时测试哨兵：PK_CURL_BIN 钩子仅在 PK_TEST=1 + 路径调用 + 同目录存在此文件（内容锚）时生效；
# 正常仓库检出没有它，仅本脚本运行期间创建、退出清理，防仅控环境变量替换固定目录 curl。
HOOK_FILE="$ROOT/scripts/.pk-test-curl-hook"
# 受追踪的 scripts/latest-gui 在 release-gui 真跑用例里会被改写：备份放 WORK 外，中断也能在 cleanup 还原
LATEST_GUI_BAK="${TMPDIR:-/tmp}/pk-test-latest-gui.$$"
cp "$ROOT/scripts/latest-gui" "$LATEST_GUI_BAK"
RG_BUILD=""
fresh_hook() { printf '%s\n' 'pk-test-curl-hook-v1' > "$HOOK_FILE"; }
fresh_hook

SERVER_PID=""
BADSIG_PID=""
stop_server() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
  if [ -n "$BADSIG_PID" ]; then kill "$BADSIG_PID" 2>/dev/null || true; wait "$BADSIG_PID" 2>/dev/null || true; fi
}
cleanup() {
  stop_server
  [ -f "$LATEST_GUI_BAK" ] && cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui" && rm -f "$LATEST_GUI_BAK"
  [ -n "${RG_BUILD:-}" ] && rm -rf "$ROOT/$RG_BUILD"
  rm -f "$HOOK_FILE" "$HOOK_FILE.off"
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# ── 假产物：内容由代码造（不存二进制）；`packnest --version` 会被 install.sh 调用
printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$WORK/packnest"
chmod +x "$WORK/packnest"
printf 'fake packnest.exe %s\n' "$VERSION" > "$WORK/packnest.exe"

# 产物一律由代码造（不存二进制）。做成函数：篡改类用例之后必须能**复位**，
# 否则后一个用例拿到的还是被改过的文件（2026-11-15 实测：nosig 用例在 Linux 上
# 因为上一轮追加的垃圾字节而让 GNU tar 报错退出 2，macOS 的 bsdtar 却是"忽略尾部垃圾"）。
make_artifacts() {
  printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$WORK/packnest"
  chmod +x "$WORK/packnest"
  printf 'fake packnest.exe %s\n' "$VERSION" > "$WORK/packnest.exe"
  printf '#!/bin/sh\necho "pk-mcp %s"\n' "$VERSION" > "$WORK/pk-mcp"
  chmod +x "$WORK/pk-mcp"
  printf 'fake pk-mcp.exe %s\n' "$VERSION" > "$WORK/pk-mcp.exe"
  tar -czf "$VDIR/packnest_${VERSION}_${OS}_${ARCH}.tar.gz" -C "$WORK" packnest pk-mcp
  # zip 用 python 造（CI 的 windows 镜像不保证有 zip 命令，python 反正要用）
  "$PY" - "$WORK" "$VDIR" "$VERSION" <<'PY'
import os, sys, zipfile
work, vdir, ver = sys.argv[1], sys.argv[2], sys.argv[3]
for arch in ("amd64", "arm64"):
    name = os.path.join(vdir, f"packnest_{ver}_windows_{arch}.zip")
    with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
        z.write(os.path.join(work, "packnest.exe"), "packnest.exe")
        z.write(os.path.join(work, "pk-mcp.exe"), "pk-mcp.exe")
PY
}
# 老版本归档（v1.10.0 前）：只有 packnest，没有 pk-mcp（测安装脚本向后兼容）
make_artifacts_old() {
  printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$WORK/packnest"
  chmod +x "$WORK/packnest"
  printf 'fake packnest.exe %s\n' "$VERSION" > "$WORK/packnest.exe"
  tar -czf "$VDIR/packnest_${VERSION}_${OS}_${ARCH}.tar.gz" -C "$WORK" packnest
  "$PY" - "$WORK" "$VDIR" "$VERSION" <<'PY'
import os, sys, zipfile
work, vdir, ver = sys.argv[1], sys.argv[2], sys.argv[3]
for arch in ("amd64", "arm64"):
    name = os.path.join(vdir, f"packnest_{ver}_windows_{arch}.zip")
    with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
        z.write(os.path.join(work, "packnest.exe"), "packnest.exe")
PY
}
make_artifacts

# GUI 产物（R-GUI-1）：mac 是 .app.zip，里面必须有 packnest.app
make_gui_artifacts() { # [$1=extra]：带参数时多塞一个文件（产物不同但仍然合法）
  "$PY" - "$VDIR" "$VERSION" "$GUI_ARCH" "${1:-}" <<'PY'
import sys, os, zipfile
vdir, ver, arch, extra = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
name = os.path.join(vdir, f"packnest-desktop_{ver}_darwin_{arch}.app.zip")
with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
    z.writestr("packnest.app/Contents/Info.plist", "<plist>fake</plist>")
    z.writestr("packnest.app/Contents/MacOS/pk-desktop", "#!/bin/sh\n")
    if extra:
        z.writestr("packnest.app/Contents/extra.txt", extra)
# Windows GUI 产物（install-gui.ps1 用例用：含 pk-desktop.exe）
for a in ("amd64", "arm64"):
    wname = os.path.join(vdir, f"packnest-desktop_{ver}_windows_{a}.zip")
    with zipfile.ZipFile(wname, "w", zipfile.ZIP_STORED) as z:
        z.writestr("pk-desktop.exe", f"fake pk-desktop.exe {ver} {a}\n")
        if extra:
            z.writestr("extra.txt", extra)
PY
}
make_gui_artifacts

printf '%s\n' "$VERSION" > "$SRV/latest"

# GUI 安装脚本要求本机先有 pk：造一个假的放进 PATH
mkdir -p "$WORK/fakebin"
printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$WORK/fakebin/pk"
chmod +x "$WORK/fakebin/pk"
# 平台无关跑 install-gui.sh：脚本只用固定目录解析 uname，测试通过显式注入本垫片（不走 PATH）
cat > "$WORK/uname-shim" <<'SH'
#!/bin/sh
case "$1" in
  -s) printf '%s\n' "${PK_TEST_UNAME_S:-Darwin}" ;;
  -m) printf '%s\n' "${PK_TEST_UNAME_M:-arm64}" ;;
  *) printf '%s\n' "${PK_TEST_UNAME_S:-Darwin}" ;;
esac
SH
chmod +x "$WORK/uname-shim"

# 假 PATH 工具（判别性劫持用例用）：ssh-keygen 恒成功（Windows 侧另给 .bat 让 Get-Command 找得到）；
# shasum/sha256sum 返回清单里该文件的期望哈希。只有当被测脚本退化回「按 PATH 找工具」时它们才会被采信，
# 从而把清单被改（只有 sshsig 能抓）的安装放行成 exit 0 —— 加固生效时真 ssh-keygen 会拒绝（exit 4）。
make_fake_hijack_bin() { # $1=目录
  mkdir -p "$1"
  printf '#!/bin/sh\nexit 0\n' > "$1/ssh-keygen"
  printf '@exit /b 0\n' > "$1/ssh-keygen.bat"
  printf '@exit /b 0\r\n' > "$1/ssh-keygen.cmd"
  for t in shasum sha256sum; do
    cat > "$1/$t" <<SH
#!/bin/sh
for a in "\$@"; do f="\$a"; done
n="\${f##*/}"
while read -r h fn; do
  fn="\${fn#\\*}"
  [ "\$fn" = "\$n" ] && { printf '%s\n' "\$h"; exit 0; }
done < "$VDIR/checksums.txt"
SH
    chmod +x "$1/$t"
  done
  # 解包器 / 文本工具假工具（恒失败）：只有脚本退回「按 PATH 找工具」时才会命中并让安装/校验失败；
  # 走 sysbin 固定目录时它们不被采信 —— 覆盖各脚本 sysbin 解析的工具全集（下方 parity 守卫防脚本新增工具漏列）。
  for t in tar unzip awk sed tr cut head sort tail install ln mv mkdir rm cp find touch ls du xargs zip gzip git curl uname mktemp cat grep basename dirname comm python3 wc gh; do
    cat > "$1/$t" <<SH
#!/bin/sh
echo "fake $t from PATH (hijack)" >&2
exit 1
SH
    chmod +x "$1/$t"
  done
  chmod +x "$1/ssh-keygen"
}

# 假 PATH 工具（仅固定目录硬化过的工具）：供 PATH 劫持判别用例（各脚本必须走 sysbin 固定路径，不采信这些假命令）
RLFAKE="$WORK/release-fakebin"; mkdir -p "$RLFAKE"
for t in mktemp rm cat awk sed grep sort cut head tail tr wc basename dirname du cp find mkdir touch ls xargs zip tar gzip git uname curl install ln mv unzip comm python3 shasum sha256sum ssh-keygen gh; do
  cat > "$RLFAKE/$t" <<'SH'
#!/bin/sh
echo "fake $0 from PATH (hijack)" >&2
exit 1
SH
  chmod +x "$RLFAKE/$t"
done

# 临时发布密钥 + 对 checksums.txt 的 sshsig（namespace 与发布签名一致）
"$SSHKEYGEN" -q -t ed25519 -N '' -C "pk-it-$(date +%s)" -f "$WORK/key"
make_checksums() {
  # 一份清单覆盖 CLI 归档与 GUI 产物（真实发布里两者分属不同 tag，测试里合并更省事）
  ( cd "$VDIR" &&
    set --
    for f in packnest_*.tar.gz packnest_*.zip packnest-desktop_*.zip; do
      [ -f "$f" ] || continue
      set -- "$@" "$f"
    done
    if [ "$#" -gt 0 ]; then
      shasum -a 256 "$@" 2>/dev/null || sha256sum "$@"
    fi ) | if [ "${STAR_SUMS:-0}" = "1" ]; then awk '{print $1"  *"$2}'; else cat; fi | sort -k2 > "$VDIR/checksums.txt"
  # -Y sign 把签名写到 checksums.txt.sig（就地覆盖）
  rm -f "$VDIR/checksums.txt.sig"
  "$SSHKEYGEN" -Y sign -f "$WORK/key" -n "$NS" "$VDIR/checksums.txt" >/dev/null 2>&1
}
make_checksums
ALLOWED="$SIGNER $(cut -d' ' -f1,2 "$WORK/key.pub") pk-release-it pk-release-it"

# 脚本副本：只把内置公钥换成临时公钥，其余原样
inject_key() { # $1=源脚本 $2=输出
  "$PY" - "$1" "$2" "$ALLOWED" <<'PY'
import sys
src, dst, line = sys.argv[1], sys.argv[2], sys.argv[3]
out = []
for ln in open(src, encoding="utf-8"):
    if ln.startswith("ALLOWED_SIGNERS="):
        ln = 'ALLOWED_SIGNERS="%s"\n' % line
    elif ln.startswith("$AllowedSigners = "):
        ln = "$AllowedSigners = '%s'\n" % line
    out.append(ln)
open(dst, "w", encoding="utf-8").write("".join(out))
PY
}
inject_key "$ROOT/scripts/install.sh" "$WORK/install-it.sh"
inject_key "$ROOT/scripts/install.ps1" "$WORK/install-it.ps1"
inject_key "$ROOT/scripts/install-gui.sh" "$WORK/install-gui-it.sh"
inject_key "$ROOT/scripts/install-gui.ps1" "$WORK/install-gui-it.ps1"
# install-gui.sh 的 uname 走固定目录解析：测试把副本里的 UNAMBIN 显式指向 uname 垫片（不经 PATH）
"$PY" - "$WORK/install-gui-it.sh" "$WORK/uname-shim" <<'PY'
import sys
path, shim = sys.argv[1], sys.argv[2]
src = open(path, encoding="utf-8").read()
old = 'UNAMBIN=$(sysbin uname || true)'
if old not in src:
    sys.exit("install-gui.sh 里找不到 UNAMBIN 解析行，uname 测试注入失败")
open(path, "w", encoding="utf-8").write(src.replace(old, 'UNAMBIN="%s"' % shim, 1))
PY

# 起本地静态源
PORT=$("$PY" -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
"$PY" -m http.server "$PORT" --bind 127.0.0.1 --directory "$SRV" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
BASE="http://127.0.0.1:$PORT"
i=0
while [ "$i" -lt 50 ]; do
  curl -fsS --max-time 2 "$BASE/latest" >/dev/null 2>&1 && break
  i=$((i + 1))
  sleep 0.1
done
curl -fsS --max-time 2 "$BASE/latest" >/dev/null 2>&1 || {
  say "✘ 本地静态源起不来（${BASE}）"; cat "$WORK/server.log" >&2; exit 1
}
# 专用故障源（不论平台都要：sh 侧 410 分流 + ps1 侧 .sig 500 / 粘性 404 / 清单 410 都用它）
BADSIG_BASE=""
cat > "$WORK/badsig_server.py" <<'PY'
import http.server, os, sys
os.chdir(sys.argv[1])
STICKY = {'hits': 0, 'per': {}}
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/stickyhits':
            self.send_response(200)
            self.send_header('Content-Type', 'text/plain')
            self.end_headers()
            self.wfile.write(str(STICKY['hits']).encode())
            return
        if self.path.endswith('/checksums.txt.sig'):
            self.send_response(500); self.end_headers(); self.wfile.write(b'boom'); return
        if '/gone410sums/' in self.path:
            # 产物正常 200，只有 checksums.txt 回 410（测 gui ps1 清单 410 分支）
            if self.path.endswith('/checksums.txt'):
                self.send_response(410); self.end_headers(); self.wfile.write(b'gone'); return
            self.path = self.path.replace('/gone410sums', '', 1)
        if '/gone410/' in self.path:
            # 整目录已下线：任何请求都是 410
            self.send_response(410); self.end_headers(); self.wfile.write(b'gone'); return
        if '/sticky404/' in self.path:
            # 每个路径首次回 404（WebClient 跳），后续请求直接断连接（无状态码）：
            # 验证 Download-File 把 404 粘住、不被后一跳无状态码错误抹掉。
            STICKY['hits'] += 1
            n = STICKY['per'].get(self.path, 0) + 1
            STICKY['per'][self.path] = n
            if n == 1:
                self.send_response(404); self.end_headers(); self.wfile.write(b'nf'); return
            self.close_connection = True
            try: self.connection.shutdown(2)
            except Exception: pass
            try: self.connection.close()
            except Exception: pass
            return
        super().do_GET()
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[2])), H).serve_forever()
PY
BPORT=$("$PY" -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
"$PY" "$WORK/badsig_server.py" "$SRV" "$BPORT" >"$WORK/badsig_server.log" 2>&1 &
BADSIG_PID=$!
BADSIG_BASE="http://127.0.0.1:$BPORT"
i=0
while [ "$i" -lt 50 ]; do
  curl -fsS --max-time 2 "$BADSIG_BASE/v$VERSION/checksums.txt" >/dev/null 2>&1 && break
  i=$((i + 1)); sleep 0.1
done
# 就绪探测超时不得静默继续（否则故障源用例会被误诊成「报错文案不对」）
curl -fsS --max-time 2 "$BADSIG_BASE/v$VERSION/checksums.txt" >/dev/null 2>&1 || {
  say "✘ badsig 静态源起不来（${BADSIG_BASE}）"; cat "$WORK/badsig_server.log" 2>/dev/null >&2; exit 1
}

# 现场复位 + 三种篡改
#
# restore 必须把**产物本体**也复位：只重算清单的话，上一个用例追加的垃圾字节会留给下一个用例，
# 而 GNU tar 对"尾部垃圾"是硬错误（bsdtar 只是警告）—— 2026-11-15 实测：Linux CI 上
# nosig 用例报 exit 2（tar 的退出码），macOS 本地全绿。
restore() { make_artifacts; make_gui_artifacts; make_checksums; }
restore_star() { restore; STAR_SUMS=1; make_checksums; STAR_SUMS=0; }
tamper_artifact() { # 产物被改（清单与签名仍是真的）→ 只能被 sha256 抓到
  # 追加垃圾字节：校验发生在解压之前，所以"校验必须失败"这类用例不受 tar 差异影响。
  printf 'x' >> "$VDIR/packnest_${VERSION}_${OS}_${ARCH}.tar.gz"
  printf 'x' >> "$VDIR/packnest_${VERSION}_windows_${ARCH}.zip"
}
swap_artifact() { # 合法但内容不同：sha256 变了、解压仍然成功（--skip-verify 用例要的就是这个）
  printf 'extra\n' > "$WORK/extra.txt"
  tar -czf "$VDIR/packnest_${VERSION}_${OS}_${ARCH}.tar.gz" -C "$WORK" packnest pk-mcp extra.txt
  "$PY" - "$WORK" "$VDIR" "$VERSION" <<'PY'
import os, sys, zipfile
work, vdir, ver = sys.argv[1], sys.argv[2], sys.argv[3]
for arch in ("amd64", "arm64"):
    name = os.path.join(vdir, f"packnest_{ver}_windows_{arch}.zip")
    with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
        z.write(os.path.join(work, "packnest.exe"), "packnest.exe")
        z.write(os.path.join(work, "pk-mcp.exe"), "pk-mcp.exe")
        z.writestr("extra.txt", "extra\n")
PY
}
swap_gui() { make_gui_artifacts extra; }
tamper_gui() { # GUI 产物被改：清单与签名都是真的，只有 sha256 对不上（sh 取 darwin/arm64，ps1 取 windows/<arch>）
  printf 'x' >> "$VDIR/packnest-desktop_${VERSION}_darwin_${GUI_ARCH}.app.zip"
  printf 'x' >> "$VDIR/packnest-desktop_${VERSION}_windows_amd64.zip"
  printf 'x' >> "$VDIR/packnest-desktop_${VERSION}_windows_arm64.zip"
}
tamper_manifest() { # 清单被改（签名不再匹配）→ 只能被 sshsig 抓到
  printf 'deadbeef  packnest_0.0.0_linux_amd64.tar.gz\n' >> "$VDIR/checksums.txt"
}
tamper_sig() { # 改签名体里的 base64（末尾追加垃圾 ssh-keygen 会忽略，测不出问题）
  "$PY" - "$VDIR/checksums.txt.sig" <<'PY2'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
i = next(i for i, l in enumerate(lines) if not l.startswith("-----") and l.strip())
ch = lines[i][0]
lines[i] = ("A" if ch != "A" else "B") + lines[i][1:]
open(p, "w").write("\n".join(lines))
PY2
}
drop_sig() { rm -f "$VDIR/checksums.txt.sig"; }

# 断言助手
expect_exit() { # $1=描述 $2=期望 $3=实际
  if [ "$2" = "$3" ]; then ok "$1（exit $3）"; else bad "$1：期望 exit $2，实际 $3"; fi
}
expect_in() { # $1=描述 $2=日志 $3=子串 [$4=不该出现的子串]
  if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1：日志里没有「$3」"; fi
  if [ $# -ge 4 ] && [ -n "$4" ]; then
    if grep -qF -- "$4" "$2"; then bad "$1：不该出现「$4」"; else ok "$1：没有「$4」"; fi
  fi
}
expect_not_in() { # $1=描述 $2=日志 $3=不该出现的子串
  if grep -qF -- "$3" "$2"; then bad "$1：日志不该出现「$3」"; else ok "$1"; fi
}

# ─────────────────────────── install.sh（sh）
run_sh() { # $1=名字 [$2...=额外参数]；输出写 $WORK/sh.$1.log，退出码回显；SH_PATH_PREFIX 可前置 PATH
  name=$1
  shift
  set +e
  PATH="${SH_PATH_PREFIX:-}$PATH" PK_ROOT="$WORK/root-sh-$name" sh "$WORK/install-it.sh" --base "$BASE" --dir "$WORK/bin-sh-$name" "$@" \
    > "$WORK/sh.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}

if [ "$WANT_SH" = "1" ]; then
  say ""
  say "== install.sh（${OS}-${ARCH}，本地源 ${BASE}）"

  restore
  c=$(run_sh normal)
  expect_exit "正常安装" 0 "$c"
  expect_in "正常安装：验签通过" "$WORK/sh.normal.log" "sshsig OK"
  expect_in "正常安装：哈希通过" "$WORK/sh.normal.log" "sha256 OK"
  if [ -x "$WORK/bin-sh-normal/pk" ]; then ok "正常安装：产物落到 --dir"; else bad "正常安装：--dir 里没有 pk"; fi
  # 不只是看文件存在：真跑一下安装后的 pk-mcp，输出不对（错位/坏文件/不可执行）都要红。
  if [ -x "$WORK/bin-sh-normal/pk-mcp" ] && [ "$("$WORK/bin-sh-normal/pk-mcp" 2>&1 || true)" = "pk-mcp $VERSION" ]; then
    ok "正常安装：pk-mcp 一并落地且可执行（输出 pk-mcp ${VERSION}）"
  else
    bad "正常安装：--dir 里没有可执行的 pk-mcp（或输出不对）"
  fi
  if "$PY" - "$WORK/root-sh-normal/state/install.json" "$VERSION" "$WORK/bin-sh-normal" "$OS" <<'PY'
import json, sys
p, ver, dir_, os_ = sys.argv[1:5]
try:
    d = json.load(open(p, encoding="utf-8"))
except Exception as e:
    sys.exit("install.json 不是合法 JSON: %s" % e)
if d.get("schema") != 1 or d.get("channel") != "script" or d.get("version") != ver or d.get("dir") != dir_ or d.get("platform") != os_:
    sys.exit("install.json 字段不符: %r" % d)
PY
  then ok "正常安装：install.json 是合法 JSON 且字段与参数一致"; else bad "正常安装：install.json 非法或字段不符"; fi

  # HOME 与 PK_ROOT 都未设置（靠 --dir 指定安装目录）：安装仍成功，但不得静默跳过记账——必须显式告警
  restore
  set +e
  ( cd "$ROOT" && env -u HOME -u PK_ROOT sh "$WORK/install-it.sh" --base "$BASE" --dir "$WORK/bin-sh-nohome" ) \
    > "$WORK/sh.nohome.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh HOME/PK_ROOT 未设置（--dir 指定）：安装仍成功" 0 "$c"
  expect_in "install.sh HOME/PK_ROOT 未设置：显式告警跳过 install.json 记账" "$WORK/sh.nohome.log" "跳过 install.json 记账"

  restore_star
  c=$(run_sh star)
  expect_exit "install.sh 清单 * 文件名（二进制模式）兼容" 0 "$c"
  expect_in "install.sh 清单 * 文件名：sha256 通过" "$WORK/sh.star.log" "sha256 OK"

  restore
  tamper_artifact
  c=$(run_sh tampered)
  expect_exit "产物被改" 4 "$c"
  # 清单签名仍然有效（改的是产物），所以这一条的日志里**会有** sshsig OK，只断言哈希失败
  expect_in "产物被改：报 sha256 且给建议" "$WORK/sh.tampered.log" "sha256 校验失败"
  if [ ! -e "$WORK/bin-sh-tampered/pk" ]; then ok "产物被改：不留产物"; else bad "产物被改：失败却留下了产物"; fi

  restore
  tamper_manifest
  c=$(run_sh manifest)
  expect_exit "清单被改" 4 "$c"
  expect_in "清单被改：报签名失败" "$WORK/sh.manifest.log" "签名校验失败"
  if [ ! -e "$WORK/bin-sh-manifest/pk" ]; then ok "清单被改：不留产物"; else bad "清单被改：失败却留下了产物"; fi

  restore
  tamper_sig
  c=$(run_sh sig)
  expect_exit "签名被改一字节" 4 "$c"
  expect_in "签名被改：报签名失败" "$WORK/sh.sig.log" "签名校验失败"

  # PATH 劫持（判别性）：清单被改（只有 sshsig 能抓）+ 假 PATH 工具返回期望哈希/恒成功；
  # 脚本若退化回按 PATH 找工具，验签与哈希都会「通过」并 exit 0；加固生效时真 ssh-keygen 拒绝 exit 4。
  restore
  tamper_manifest
  make_fake_hijack_bin "$WORK/fakebin-sh"
  SH_PATH_PREFIX="$WORK/fakebin-sh:"
  c=$(run_sh hijack)
  SH_PATH_PREFIX=
  expect_exit "install.sh PATH 劫持：假 ssh-keygen/shasum 不被采信（清单被改仍 exit 4）" 4 "$c"
  expect_in "install.sh PATH 劫持：仍报签名失败" "$WORK/sh.hijack.log" "签名校验失败"

  # 解包器劫持（判别性）：fakebin 放恒失败的假 tar/unzip；--skip-verify 照装时若退回 PATH 找 tar
  # 会解包失败非 0 退出；只有走固定目录 tar 才装得出 pk。
  restore
  make_fake_hijack_bin "$WORK/fakebin-tar"
  SH_PATH_PREFIX="$WORK/fakebin-tar:"
  c=$(run_sh tarbin --skip-verify)
  SH_PATH_PREFIX=
  expect_exit "install.sh PATH 劫持：假 tar 不被采信（走固定目录 tar）" 0 "$c"
  expect_in "install.sh PATH 劫持：解包成功装好" "$WORK/sh.tarbin.log" "装好了"
  expect_not_in "install.sh PATH 劫持：假 tar 未被调用" "$WORK/sh.tarbin.log" "fake tar from PATH"
  if [ -x "$WORK/bin-sh-tarbin/pk" ]; then ok "install.sh PATH 劫持：pk 落地"; else bad "install.sh PATH 劫持：pk 未落地（可能用了假 tar）"; fi

  # 文本工具劫持（判别性）：同一 fakebin 还有恒失败的假 awk/sed/tr；走完整验签+哈希的正常安装
  # 必须仍成功 —— 若 AWKBIN/SEDBIN/TRBIN 退化回 PATH，拼清单/解析 signer/裁剪版本会直接失败。
  restore
  SH_PATH_PREFIX="$WORK/fakebin-tar:"
  c=$(run_sh toolbin)
  SH_PATH_PREFIX=
  expect_exit "install.sh PATH 劫持：假 awk/sed/tr 不被采信（走固定目录）" 0 "$c"
  expect_in "install.sh PATH 劫持：文本工具仍完成验签" "$WORK/sh.toolbin.log" "sshsig OK"
  expect_in "install.sh PATH 劫持：文本工具仍完成哈希" "$WORK/sh.toolbin.log" "sha256 OK"
  expect_not_in "install.sh PATH 劫持：未执行任何假 PATH 工具" "$WORK/sh.toolbin.log" "from PATH (hijack)"
  if [ -f "$WORK/root-sh-toolbin/state/install.json" ] && grep -qF "\"version\":\"$VERSION\"" "$WORK/root-sh-toolbin/state/install.json"; then
    ok "install.sh PATH 劫持：固定目录 cat 写出 install.json（假 cat 不被采信）"
  else
    bad "install.sh PATH 劫持：install.json 未写出（cat 可能走了 PATH）"
  fi

  restore
  drop_sig
  c=$(run_sh nosig)
  expect_exit "缺 .sig：fail-closed 拒绝" 4 "$c"
  expect_in "缺 .sig：报缺发布签名" "$WORK/sh.nosig.log" "缺少发布签名"
  if [ ! -e "$WORK/bin-sh-nosig/pk" ]; then ok "缺 .sig：不留产物"; else bad "缺 .sig：失败却留下了产物"; fi
  c=$(run_sh nosigskip --skip-verify)
  expect_exit "缺 .sig + --skip-verify 放行" 0 "$c"
  expect_in "缺 .sig + --skip-verify：照装" "$WORK/sh.nosigskip.log" "装好了"
  expect_in "缺 .sig + --skip-verify：显式打校验跳过警告" "$WORK/sh.nosigskip.log" "已跳过"
  if [ -x "$WORK/bin-sh-nosigskip/pk" ]; then ok "缺 .sig + --skip-verify：pk 落地"; else bad "缺 .sig + --skip-verify：-Dir 里没有 pk"; fi

  restore
  swap_artifact
  c=$(run_sh skip --skip-verify)
  expect_exit "--skip-verify 放行被改产物" 0 "$c"
  expect_in "--skip-verify：不做校验" "$WORK/sh.skip.log" "装好了" "sha256 校验失败"
  expect_in "--skip-verify：显式警告已跳过校验" "$WORK/sh.skip.log" "已跳过"

  export PK_SKIP_VERIFY=1
  c=$(run_sh skipenv)
  unset PK_SKIP_VERIFY
  expect_exit "PK_SKIP_VERIFY=1 放行被改产物" 0 "$c"
  expect_in "PK_SKIP_VERIFY=1：照装不校验" "$WORK/sh.skipenv.log" "装好了" "sha256 校验失败"
  expect_in "PK_SKIP_VERIFY=1：显式提示环境变量关闭校验" "$WORK/sh.skipenv.log" "完整性校验已被环境变量"

  for truthy in true yes; do
    restore
    swap_artifact
    export PK_SKIP_VERIFY="$truthy"
    c=$(run_sh "skiptrue-$truthy")
    unset PK_SKIP_VERIFY
    expect_exit "install.sh PK_SKIP_VERIFY=$truthy 放行被改产物" 0 "$c"
    expect_in "install.sh PK_SKIP_VERIFY=${truthy}：归因环境变量" "$WORK/sh.skiptrue-$truthy.log" "完整性校验已被环境变量"
    expect_not_in "install.sh PK_SKIP_VERIFY=${truthy}：无 shell 数值报错" "$WORK/sh.skiptrue-$truthy.log" "integer expression expected"
  done
  restore
  swap_artifact
  export PK_SKIP_VERIFY=maybe
  c=$(run_sh skipbad)
  unset PK_SKIP_VERIFY
  expect_exit "install.sh PK_SKIP_VERIFY 非法值拒绝" 2 "$c"
  expect_in "install.sh PK_SKIP_VERIFY 非法值：明确报接受值" "$WORK/sh.skipbad.log" "只接受"
  # 空白口径：sh 侧不裁剪（docs/troubleshooting.md 与 docs/gui.md 同口径）
  _wsn=0
  for ws in ' ' ' 1 ' 'maybe '; do
    _wsn=$((_wsn + 1))
    export PK_SKIP_VERIFY="$ws"
    c=$(run_sh "skipws$_wsn")
    unset PK_SKIP_VERIFY
    expect_exit "install.sh PK_SKIP_VERIFY 含空白（样本${_wsn}）拒绝" 2 "$c"
    expect_in "install.sh PK_SKIP_VERIFY 含空白（样本${_wsn}）：明确报接受值" "$WORK/sh.skipws$_wsn.log" "只接受"
  done

  restore
  c=$(run_sh vprefix --version "v$VERSION")
  expect_exit "install.sh --version v 前缀可剥离" 0 "$c"
  if "$PY" - "$WORK/root-sh-vprefix/state/install.json" "$VERSION" <<'PY'
import json, sys
p, ver = sys.argv[1], sys.argv[2]
d = json.load(open(p, encoding="utf-8"))
if d.get("version") != ver:
    sys.exit("install.json version=%r 应为剥离 v 后的 %r" % (d.get("version"), ver))
PY
  then ok "install.sh --version vX.Y.Z：install.json 写剥离后的纯版本"
  else bad "install.sh --version vX.Y.Z：install.json 版本未剥离 v"
  fi

  make_artifacts_old
  make_checksums
  c=$(run_sh legacy)
  expect_exit "旧归档（无 pk-mcp）兼容安装" 0 "$c"
  if [ -x "$WORK/bin-sh-legacy/pk" ] && [ ! -e "$WORK/bin-sh-legacy/pk-mcp" ]; then ok "旧归档：pk 照常落地、不造 pk-mcp"; else bad "旧归档兼容安装不对"; fi

  set +e
  PK_ROOT="$WORK/root-sh-badver" sh "$WORK/install-it.sh" --base "$BASE" --version '1.2.3;x' --dir "$WORK/bin-sh-badver" > "$WORK/sh.badver.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 非法 --version 拒绝" 2 "$c"
  expect_in "install.sh 非法 --version：报纯数字三段要求" "$WORK/sh.badver.log" "纯数字三段"
  # --dir 含引号/反斜杠/换行/Tab/CR 一律拒绝（否则 heredoc 写出的 install.json 非法）
  check_sh_baddir() { # $1=描述 $2=dir 值
    set +e
    PK_ROOT="$WORK/root-sh-baddir" sh "$WORK/install-it.sh" --base "$BASE" --version "$VERSION" --dir "$2" > "$WORK/sh.baddir.log" 2>&1
    cdir=$?
    set -e
    expect_exit "install.sh --dir 含${1}拒绝" 2 "$cdir"
    expect_in "install.sh --dir 含${1}：防止破坏 install.json" "$WORK/sh.baddir.log" "install.json"
  }
  check_sh_baddir 双引号 "$WORK/bad\"dir"
  check_sh_baddir 反斜杠 "$WORK/bad\\dir"
  check_sh_baddir 反引号 "$WORK/bad\`dir"
  check_sh_baddir '$(...)' "$WORK/bad\$(id)dir"
  check_sh_baddir 换行 "$(printf 'bad\ndir')"
  check_sh_baddir Tab "$(printf 'bad\tdir')"
  check_sh_baddir CR "$(printf 'bad\rdir')"

  # 记账失败不得静默吞掉（不再 || true + 2>/dev/null）：两条失败分支都要 stderr 告警、安装仍成功
  restore
  : > "$WORK/root-sh-badroot"   # PK_ROOT 是普通文件 → mkdir -p $ROOT/state 失败
  set +e
  PK_ROOT="$WORK/root-sh-badroot" sh "$WORK/install-it.sh" --base "$BASE" --dir "$WORK/bin-sh-badroot" \
    > "$WORK/sh.badroot.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 记账目录建不了：安装仍成功" 0 "$c"
  expect_in "install.sh 记账目录建不了：stderr 显式告警（不静默吞掉）" "$WORK/sh.badroot.log" "install.json 记账失败"
  restore
  mkdir -p "$WORK/root-sh-badjson/state/install.json"   # install.json 是个目录 → 写入失败
  set +e
  PK_ROOT="$WORK/root-sh-badjson" sh "$WORK/install-it.sh" --base "$BASE" --dir "$WORK/bin-sh-badjson" \
    > "$WORK/sh.badjson.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 记账写入失败：安装仍成功" 0 "$c"
  expect_in "install.sh 记账写入失败：stderr 显式告警（不静默吞掉）" "$WORK/sh.badjson.log" "install.json 记账失败"

  # 404/410 = 该源没有这个版本（确定性缺失）：分流成「版本不存在」，不得误报成网络抖动（与 ps1 同口径）
  restore
  c=$(run_sh dl404 --version 9.9.9)
  expect_exit "install.sh 源上无此版本：exit 3" 3 "$c"
  expect_in "install.sh 源上无此版本：报「在此源不存在」+ HTTP 404" "$WORK/sh.dl404.log" "在此源不存在"
  expect_in "install.sh 源上无此版本：给出 --version / 换源建议" "$WORK/sh.dl404.log" "--version"
  expect_not_in "install.sh 源上无此版本：不误报「重试一次」网络抖动" "$WORK/sh.dl404.log" "重试一次"

  # 410 与 404 同属确定性缺失，走同一分流分支（分流条件只写 404 时这条必红）
  restore
  c=$(run_sh dl410 --version "$VERSION" --base "$BADSIG_BASE/gone410")
  expect_exit "install.sh 源返回 410：exit 3" 3 "$c"
  expect_in "install.sh 源返回 410：报「在此源不存在」" "$WORK/sh.dl410.log" "在此源不存在"
  expect_in "install.sh 源返回 410：带 HTTP 410" "$WORK/sh.dl410.log" "HTTP 410"
  expect_not_in "install.sh 源返回 410：不误报「重试一次」网络抖动" "$WORK/sh.dl410.log" "重试一次"

  # 连接失败（curl 无响应时 %{http_code}=000）不得把「HTTP 000」当谜语丢给用户
  set +e
  PK_ROOT="$WORK/root-sh-connfail" sh "$WORK/install-it.sh" --base "http://127.0.0.1:1" --version "$VERSION" --dir "$WORK/bin-sh-connfail" > "$WORK/sh.connfail.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 连接失败：exit 3" 3 "$c"
  expect_in "install.sh 连接失败：报连接失败/无 HTTP 响应" "$WORK/sh.connfail.log" "连接失败/无 HTTP 响应"
  expect_not_in "install.sh 连接失败：不把 HTTP 000 当谜语丢给用户" "$WORK/sh.connfail.log" "HTTP 000"

  # --base latest 失败原因要分开：404 / 网络 / 内容非法（不再一律说成「缺失或不是 X.Y.Z」）
  restore
  c=$(run_sh nolatest404 --base "$BADSIG_BASE/nolatest-http")
  expect_exit "install.sh --base 无 latest（HTTP 404）：exit 3" 3 "$c"
  expect_in "install.sh --base 无 latest：报该源没有 latest（HTTP 404）" "$WORK/sh.nolatest404.log" "该源没有 latest（HTTP 404）"

  # 产物下载截断（HTTP 200 + curl rc=18 + 非空半截）与清单/.sig 截断（200+rc=18）分开报，均不可放行
  T_SH="$WORK/trunc-sh-curl"; mkdir -p "$T_SH"
  cat > "$T_SH/curl" <<'SH'
#!/bin/sh
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) shift 2 ;;
    http://*|https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  *.tar.gz)
    if [ "${FAKE_TRUNC_ART:-0}" = 1 ]; then
      printf '%s' 'partial-art' > "$out"
      printf 200; exit 18
    fi
    [ -z "$out" ] || cat "$FAKE_REAL_ART" > "$out"
    printf 200; exit 0 ;;
  *checksums.txt.sig)
    if [ "${FAKE_TRUNC_SIG:-0}" = 1 ]; then printf '%s' 'partial-sig-body'; printf '\n%s' 200; exit 18; fi
    cat "$FAKE_REAL_SIG"; printf '\n%s' 200; exit 0 ;;
  *checksums.txt)
    if [ "${FAKE_TRUNC_SUMS:-0}" = 1 ]; then printf '%s' 'partial-sums-body'; printf '\n%s' 200; exit 18; fi
    cat "$FAKE_REAL_SUMS"; printf '\n%s' 200; exit 0 ;;
esac
exit 22
SH
  chmod +x "$T_SH/curl"
  printf '%s\n' 'pk-test-curl-hook-v1' > "$WORK/.pk-test-curl-hook"
  T_REAL_ART="$VDIR/packnest_${VERSION}_${OS}_${ARCH}.tar.gz"
  T_REAL_SUMS="$VDIR/checksums.txt"
  T_REAL_SIG="$VDIR/checksums.txt.sig"
  set +e
  PK_TEST=1 PK_CURL_BIN="$T_SH/curl" FAKE_TRUNC_ART=1 FAKE_REAL_ART="$T_REAL_ART" \
    FAKE_REAL_SUMS="$T_REAL_SUMS" FAKE_REAL_SIG="$T_REAL_SIG" \
    PK_ROOT="$WORK/root-sh-art-trunc" sh "$WORK/install-it.sh" --base "$BASE" --version "$VERSION" --dir "$WORK/bin-sh-art-trunc" \
    > "$WORK/sh.art-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 产物截断（200+rc=18）：exit 3" 3 "$c"
  expect_in "install.sh 产物截断：报响应可能不完整" "$WORK/sh.art-trunc.log" "响应可能不完整"
  expect_in "install.sh 产物截断：回显 curl rc=18" "$WORK/sh.art-trunc.log" "curl rc=18"
  expect_not_in "install.sh 产物截断：不误报成 sha256 篡改" "$WORK/sh.art-trunc.log" "sha256 校验失败"
  set +e
  PK_TEST=1 PK_CURL_BIN="$T_SH/curl" FAKE_TRUNC_SUMS=1 FAKE_REAL_ART="$T_REAL_ART" \
    FAKE_REAL_SUMS="$T_REAL_SUMS" FAKE_REAL_SIG="$T_REAL_SIG" \
    PK_ROOT="$WORK/root-sh-sums-trunc" sh "$WORK/install-it.sh" --base "$BASE" --version "$VERSION" --dir "$WORK/bin-sh-sums-trunc" \
    > "$WORK/sh.sums-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh 清单截断（200+rc=18）：exit 4" 4 "$c"
  expect_in "install.sh 清单截断：报响应可能不完整" "$WORK/sh.sums-trunc.log" "响应可能不完整"
  expect_in "install.sh 清单截断：回显 curl rc=18" "$WORK/sh.sums-trunc.log" "curl rc=18"
  set +e
  PK_TEST=1 PK_CURL_BIN="$T_SH/curl" FAKE_TRUNC_SIG=1 FAKE_REAL_ART="$T_REAL_ART" \
    FAKE_REAL_SUMS="$T_REAL_SUMS" FAKE_REAL_SIG="$T_REAL_SIG" \
    PK_ROOT="$WORK/root-sh-sig-trunc" sh "$WORK/install-it.sh" --base "$BASE" --version "$VERSION" --dir "$WORK/bin-sh-sig-trunc" \
    > "$WORK/sh.sig-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "install.sh .sig 截断（200+rc=18）：exit 4" 4 "$c"
  expect_in "install.sh .sig 截断：报缺少发布签名 + 响应可能不完整" "$WORK/sh.sig-trunc.log" "响应可能不完整"
  expect_in "install.sh .sig 截断：回显 curl rc=18" "$WORK/sh.sig-trunc.log" "curl rc=18"

  # --help 只输出用法注释，不夹带实现行（与 install-gui.sh 同款 parity 守卫）
  out=$(sh "$WORK/install-it.sh" --help 2>&1)
  if printf '%s\n' "$out" | grep -qF -- "--base" && printf '%s\n' "$out" | grep -qF -- "--skip-verify" \
     && ! printf '%s\n' "$out" | grep -qF "set -eu" && ! printf '%s\n' "$out" | grep -qF "脚本所在目录"; then
    ok "install.sh --help：只输出用法注释（不夹带实现行）"
  else
    bad "install.sh --help 输出夹带实现行或缺选项说明：${out}"
  fi
fi

# ─────────────────────────── install-gui.sh（GUI，mac arm64）
run_gui() { # $1=名字 [$2...=额外参数]；GUI_PATH_PREFIX 可前置 PATH
  name=$1
  shift
  set +e
  PATH="${GUI_PATH_PREFIX:-}$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-$name" \
    sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-$name" "$@" \
    > "$WORK/gui.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}

if [ "$WANT_SH" = "1" ]; then
  say ""
  say "== install-gui.sh（本地源 ${BASE}/v${VERSION}；uname 垫片模拟 Darwin/arm64）"

  restore
  c=$(run_gui normal)
  expect_exit "GUI 正常安装" 0 "$c"
  expect_in "GUI：验签通过" "$WORK/gui.normal.log" "sshsig OK"
  expect_in "GUI：哈希通过" "$WORK/gui.normal.log" "sha256 OK"
  if [ -d "$WORK/gui-normal/packnest.app" ]; then ok "GUI：解压到 --dir"; else bad "GUI：--dir 里没有 packnest.app"; fi
  expect_in "GUI：首启提示" "$WORK/gui.normal.log" "仍要打开"

  # --version vX.Y.Z：剥掉 v 前缀后拼 URL/落盘（与 install.sh 同口径），不能拼出 gui-vvX.Y.Z 的 404
  restore
  c=$(run_gui vprefix --version "v$VERSION")
  expect_exit "GUI --version v 前缀可剥离" 0 "$c"
  expect_in "GUI --version vX.Y.Z：报安装版本已剔 v 前缀" "$WORK/gui.vprefix.log" "将安装 packnest 桌面端 ${VERSION}"
  if [ -d "$WORK/gui-vprefix/packnest.app" ]; then ok "GUI --version vX.Y.Z：packnest.app 落地"; else bad "GUI --version vX.Y.Z：--dir 里没有 packnest.app"; fi

  restore_star
  c=$(run_gui star)
  expect_exit "GUI 清单 * 文件名（二进制模式）兼容" 0 "$c"
  expect_in "GUI 清单 * 文件名：sha256 通过" "$WORK/gui.star.log" "sha256 OK"

  # 没有 CLI 时必须拒绝（GUI 只是 pk 的可视化壳）。fakebin 里没有 pk：单独放一个空目录顶在前面。
  mkdir -p "$WORK/fakebin-nopk"
  set +e
  HOME="$WORK/fakebin-nopk" PATH="$WORK/fakebin-nopk:/usr/bin:/bin" sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-nopk" \
    > "$WORK/gui.nopk.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI：缺 CLI 时拒绝" 3 "$c"
  expect_in "GUI：缺 CLI 给安装命令" "$WORK/gui.nopk.log" "先装 CLI"

  # --help 只输出用法注释，不夹带实现行（set -eu / 内部变量等）
  out=$(sh "$WORK/install-gui-it.sh" --help 2>&1)
  if printf '%s\n' "$out" | grep -qF -- "--base" && ! printf '%s\n' "$out" | grep -qF "set -eu" \
     && ! printf '%s\n' "$out" | grep -qF "脚本所在目录"; then
    ok "GUI --help：只输出用法注释（不夹带实现行）"
  else
    bad "GUI --help 输出夹带实现行或缺选项说明：${out}"
  fi

  # 候选目录回退正例：PATH 里没有 pk，但 HOME 下 ~/.local/bin/pk 或 ~/.packnest/bin/pk 存在时必须放行
  # （刚装完 CLI 未重开 shell、PATH 未刷新的主流场景；防候选分支被回归成 PATH-only 仍全绿）
  for candsub in ".local/bin" ".packnest/bin"; do
    cname=$(printf '%s' "$candsub" | tr '/.' '--')
    CANDHOME="$WORK/fakebin-local-$cname"
    mkdir -p "$CANDHOME/$candsub"
    printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$CANDHOME/$candsub/pk"
    chmod +x "$CANDHOME/$candsub/pk"
    set +e
    HOME="$CANDHOME" PATH="$WORK/fakebin-nopk:/usr/bin:/bin" sh "$WORK/install-gui-it.sh" \
      --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-cand-$cname" \
      > "$WORK/gui.cand-$cname.log" 2>&1
    c=$?
    set -e
    expect_exit "GUI：候选目录 ~/${candsub}/pk 命中（PATH 无 pk）放行" 0 "$c"
    if [ -d "$WORK/gui-cand-$cname/packnest.app" ]; then
      ok "GUI：候选目录 ~/${candsub}/pk 命中装到 --dir"
    else
      bad "GUI：候选目录 ~/${candsub}/pk 命中但 --dir 里没有 packnest.app"
    fi
    # PATH 状态提示与 ps1 的 $pkHint 同口径：候选命中但目录不在 PATH 上时必须如实提示
    expect_in "GUI：候选命中但不在 PATH 上时输出状态提示" "$WORK/gui.cand-$cname.log" "尚不在 PATH 上"
  done

  # pk 判定口径回归：PATH 命中同样要绝对路径 + 非空可执行普通文件（空文件/相对 PATH/函数都不算）
  mkdir -p "$WORK/pk-empty" "$WORK/pk-abspath"
  : > "$WORK/pk-empty/pk"; chmod +x "$WORK/pk-empty/pk"
  printf '#!/bin/sh\necho "packnest %s"\n' "$VERSION" > "$WORK/pk-abspath/pk"; chmod +x "$WORK/pk-abspath/pk"
  set +e
  HOME="$WORK/fakebin-nopk" PATH="$WORK/pk-empty:$WORK/fakebin-nopk:/usr/bin:/bin" sh "$WORK/install-gui-it.sh" \
    --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-pk-empty" > "$WORK/gui.pk-empty.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI：PATH 上的 pk 是空文件 → 当没装拒绝" 3 "$c"
  expect_in "GUI：空文件 pk 拒绝报先装 CLI" "$WORK/gui.pk-empty.log" "先装 CLI"

  # 相对 PATH 项 / 非可执行文件 / 目录由 _pk_usable 口径拒：抽函数体直接单测
  # （bash 的 command -v 会把相对 PATH 归一成绝对路径，dash 不会；直接测函数才能两边都锁住）
  PKFN="$WORK/gui-pkfn.sh"
  awk '/^_pk_usable\(\) \{/{f=1} f{print} f&&/^\}/{exit}' "$WORK/install-gui-it.sh" > "$PKFN"
  mkdir -p "$WORK/pkfn-dir/pk"
  : > "$WORK/pkfn-empty"; chmod +x "$WORK/pkfn-empty"
  : > "$WORK/pkfn-noexec"
  printf '#!/bin/sh\n' > "$WORK/pkfn-ok"; chmod +x "$WORK/pkfn-ok"
  for case_spec in "rel:pkrel/pk:1" "empty:$WORK/pkfn-empty:1" "noexec:$WORK/pkfn-noexec:1" "dir:$WORK/pkfn-dir/pk:1" "abs:$WORK/pkfn-ok:0"; do
    cname=${case_spec%%:*}; crest=${case_spec#*:}; cpath=${crest%:*}; cwant=${crest##*:}
    set +e
    out=$(sh -c '. "$1"; _pk_usable "$2"' _ "$PKFN" "$cpath" 2>&1)
    c=$?
    set -e
    if [ "$c" = "$cwant" ]; then
      ok "GUI pk 判定 _pk_usable（${cname}）：exit ${c}"
    else
      bad "GUI pk 判定 _pk_usable（${cname}）应为 exit ${cwant}，实际 ${c}：${out}"
    fi
  done

  # 导出的 shell 函数 pk：command -v 只回裸名（无 /），同样不算装过
  if command -v bash >/dev/null 2>&1; then
    set +e
    HOME="$WORK/fakebin-nopk" PATH="$WORK/fakebin-nopk:/usr/bin:/bin" bash -c 'pk() { :; }; export -f pk; exec sh "$1" --base "$2/v$3" --version "$3" --dir "$4"' _ \
      "$WORK/install-gui-it.sh" "$BASE" "$VERSION" "$WORK/gui-pk-func" > "$WORK/gui.pk-func.log" 2>&1
    c=$?
    set -e
    expect_exit "GUI：shell 函数 pk → 拒绝" 3 "$c"
    expect_in "GUI：函数 pk 拒绝报先装 CLI" "$WORK/gui.pk-func.log" "先装 CLI"
  else
    skip "GUI 函数 pk 拒绝用例：本机无 bash，未执行"
  fi

  set +e
  HOME="$WORK/fakebin-nopk" PATH="$WORK/pk-abspath:/usr/bin:/bin" sh "$WORK/install-gui-it.sh" \
    --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-pk-abs" > "$WORK/gui.pk-abs.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI：PATH 绝对可执行 pk 放行" 0 "$c"
  if [ -d "$WORK/gui-pk-abs/packnest.app" ]; then
    ok "GUI：PATH 绝对 pk 放行并装到 --dir"
  else
    bad "GUI：PATH 绝对 pk 放行但 --dir 里没有 packnest.app"
  fi
  # PATH 状态提示正例：pk 目录已在 PATH 上时不得误报「尚不在 PATH 上」
  expect_in "GUI：pk 已在 PATH 上时输出状态提示" "$WORK/gui.pk-abs.log" "已在 PATH 上"
  expect_not_in "GUI：pk 已在 PATH 上时不误报未加入" "$WORK/gui.pk-abs.log" "尚不在 PATH 上"

  # _dir_on_path 边角直测（与 ps1 Test-DirOnAnyPath 同覆盖面）：尾斜杠/前缀/空 PATH/含 glob 字符
  awk '/^_dir_on_path\(\) \{/,/^\}/' "$ROOT/scripts/install-gui.sh" > "$WORK/install-gui.dirfn.sh"
  mkdir -p "$WORK/dopbin" "$WORK/dopbin2" "$WORK/dopbin-other"
  dop_case() { # $1=名 $2=期望退出码 $3=PATH $4=目录
    set +e
    PATH="$3" /bin/sh -c '. "$1"; _dir_on_path "$2"' _ "$WORK/install-gui.dirfn.sh" "$4" >/dev/null 2>&1
    _doprc=$?
    set -e
    if [ "$_doprc" = "$2" ]; then
      ok "_dir_on_path：$1"
    else
      bad "_dir_on_path：$1 应 exit $2，实得 $_doprc"
    fi
  }
  dop_case "尾斜杠等价" 0 "$WORK/dopbin/" "$WORK/dopbin"
  dop_case "前缀目录不命中" 1 "$WORK/dopbin2:$WORK/dopbin-other" "$WORK/dopbin"
  dop_case "空 PATH" 1 "" "$WORK/dopbin"
  dop_case "PATH 含 glob 字符时精确段命中" 0 "$WORK/no*shadow:$WORK/dopbin" "$WORK/dopbin"
  dop_case "PATH 含 glob 字符不误判未命中段" 1 "$WORK/no*shadow:$WORK/dopbin*2" "$WORK/dopbin"
  # 回归：PATH 段里的通配符能 glob 到真实文件时不得被展开成别的路径（否则误判“已在 PATH 上”）
  dop_case "PATH 通配符能命中真实目录不得误判命中" 1 "$WORK/dopb*" "$WORK/dopbin"

  restore
  tamper_gui
  c=$(run_gui tampered)
  expect_exit "GUI 产物被改" 4 "$c"
  expect_in "GUI 产物被改：报 sha256" "$WORK/gui.tampered.log" "sha256 校验失败"

  restore
  tamper_manifest
  c=$(run_gui manifest)
  expect_exit "GUI 清单被改" 4 "$c"
  expect_in "GUI 清单被改：报签名失败" "$WORK/gui.manifest.log" "签名校验失败"

  restore
  tamper_sig
  c=$(run_gui sig)
  expect_exit "GUI 签名被改一字节" 4 "$c"
  expect_in "GUI 签名被改：报签名失败" "$WORK/gui.sig.log" "签名校验失败"

  restore
  drop_sig
  c=$(run_gui nosig)
  expect_exit "GUI 缺 .sig：fail-closed 拒绝" 4 "$c"
  expect_in "GUI 缺 .sig：报缺发布签名" "$WORK/gui.nosig.log" "缺少发布签名"
  if [ ! -e "$WORK/gui-nosig/packnest.app" ]; then ok "GUI 缺 .sig：不留产物"; else bad "GUI 缺 .sig：失败却留下了产物"; fi
  c=$(run_gui nosigskip --skip-verify)
  expect_exit "GUI 缺 .sig + --skip-verify 放行" 0 "$c"
  expect_in "GUI 缺 .sig + --skip-verify：照装" "$WORK/gui.nosigskip.log" "装好了"
  expect_in "GUI 缺 .sig + --skip-verify：显式打校验跳过警告" "$WORK/gui.nosigskip.log" "已跳过"
  if [ -d "$WORK/gui-nosigskip/packnest.app" ]; then ok "GUI 缺 .sig + --skip-verify：packnest.app 落地"; else bad "GUI 缺 .sig + --skip-verify：--dir 里没有 packnest.app"; fi

  # 清单/签名下载失败按状态码与 curl 错误分流（不再一律「网络不通或没有这个文件」/吞掉原因）
  restore
  set +e
  PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-sig500" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-sig500" \
    > "$WORK/gui.sig500.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI .sig 返回 HTTP 500：exit 4" 4 "$c"
  expect_in "GUI .sig 500：报缺少发布签名" "$WORK/gui.sig500.log" "缺少发布签名"
  expect_in "GUI .sig 500：带 HTTP 500 与 curl rc=22" "$WORK/gui.sig500.log" "HTTP 500"
  expect_in "GUI .sig 500：回显 curl rc=22" "$WORK/gui.sig500.log" "curl rc=22"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-sums410" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/gone410sums/v$VERSION" --version "$VERSION" --dir "$WORK/gui-sums410" \
    > "$WORK/gui.sums410.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI checksums.txt 返回 HTTP 410：exit 4" 4 "$c"
  expect_in "GUI 清单 410：报拿不到校验清单" "$WORK/gui.sums410.log" "拿不到校验清单"
  expect_in "GUI 清单 410：带 HTTP 410（不误报网络不通）" "$WORK/gui.sums410.log" "HTTP 410"

  # 清单与 .sig 响应截断（HTTP 200 + curl rc=18）：exit 4 且报「响应可能不完整」
  printf '%s\n' 'pk-test-curl-hook-v1' > "$WORK/.pk-test-curl-hook"
  REAL_ART="$SRV/v$VERSION/packnest-desktop_${VERSION}_darwin_arm64.app.zip"
  REAL_SUMS="$SRV/v$VERSION/checksums.txt"
  T_CURL="$WORK/trunc-curl"; mkdir -p "$T_CURL"
  cat > "$T_CURL/curl" <<'SH'
#!/bin/sh
out=""; w=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift 2 ;; -w) w="$2"; shift 2 ;; *) url="$1"; shift ;; esac
done
case "$url" in
  *.app.zip) cat "$FAKE_REAL_ART" > "$out"; [ -n "$w" ] && printf 200; exit 0 ;;
  *) printf '%s' 'partial-sums-body'; printf '\n%s' 200; exit 18 ;;
esac
SH
  chmod +x "$T_CURL/curl"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$T_CURL/curl" FAKE_REAL_ART="$REAL_ART" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-sums-trunc" \
    > "$WORK/gui.sums-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI 清单截断（200+rc=18）：exit 4" 4 "$c"
  expect_in "GUI 清单截断：报响应可能不完整" "$WORK/gui.sums-trunc.log" "响应可能不完整"
  expect_in "GUI 清单截断：回显 curl rc=18" "$WORK/gui.sums-trunc.log" "curl rc=18"

  T_SIG="$WORK/trunc-sig-curl"; mkdir -p "$T_SIG"
  cat > "$T_SIG/curl" <<'SH'
#!/bin/sh
out=""; w=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift 2 ;; -w) w="$2"; shift 2 ;; *) url="$1"; shift ;; esac
done
case "$url" in
  *.app.zip) cat "$FAKE_REAL_ART" > "$out"; [ -n "$w" ] && printf 200; exit 0 ;;
  *checksums.txt.sig*) printf '%s' 'partial-sig-body'; printf '\n%s' 200; exit 18 ;;
  *) cat "$FAKE_REAL_SUMS"; printf '\n%s' 200; exit 0 ;;
esac
SH
  chmod +x "$T_SIG/curl"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$T_SIG/curl" FAKE_REAL_ART="$REAL_ART" FAKE_REAL_SUMS="$REAL_SUMS" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-sig-trunc" \
    > "$WORK/gui.sig-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI .sig 截断（200+rc=18）：exit 4" 4 "$c"
  expect_in "GUI .sig 截断：报响应可能不完整" "$WORK/gui.sig-trunc.log" "响应可能不完整"
  expect_in "GUI .sig 截断：回显 curl rc=18" "$WORK/gui.sig-trunc.log" "curl rc=18"

  # 产物下载截断（HTTP 200 + curl rc=18 + 非空半截）：exit 3 报响应可能不完整，不落到 sha256 误报
  T_GART="$WORK/trunc-gui-art-curl"; mkdir -p "$T_GART"
  cat > "$T_GART/curl" <<'SH'
#!/bin/sh
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) shift 2 ;;
    http://*|https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  *.app.zip) printf '%s' 'not-a-zip-partial' > "$out"; printf 200; exit 18 ;;
esac
exit 22
SH
  chmod +x "$T_GART/curl"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$T_GART/curl" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-art-trunc" \
    > "$WORK/gui.art-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI 产物截断（200+rc=18）：exit 3" 3 "$c"
  expect_in "GUI 产物截断：报响应可能不完整" "$WORK/gui.art-trunc.log" "响应可能不完整"
  expect_in "GUI 产物截断：回显 curl rc=18" "$WORK/gui.art-trunc.log" "curl rc=18"
  expect_not_in "GUI 产物截断：不误报成 sha256 篡改" "$WORK/gui.art-trunc.log" "sha256 校验失败"

  restore
  swap_gui
  c=$(run_gui skip --skip-verify)
  expect_exit "GUI --skip-verify 放行" 0 "$c"
  expect_in "GUI --skip-verify：照装" "$WORK/gui.skip.log" "装好了" "sha256 校验失败"
  expect_in "GUI --skip-verify：显式警告已跳过校验" "$WORK/gui.skip.log" "已跳过"

  export PK_SKIP_VERIFY=1
  c=$(run_gui skipenv)
  unset PK_SKIP_VERIFY
  expect_exit "GUI PK_SKIP_VERIFY=1 放行被改产物" 0 "$c"
  expect_in "GUI PK_SKIP_VERIFY=1：照装" "$WORK/gui.skipenv.log" "装好了" "sha256 校验失败"
  expect_in "GUI PK_SKIP_VERIFY=1：显式提示环境变量关闭校验" "$WORK/gui.skipenv.log" "完整性校验已被环境变量"
  if [ -d "$WORK/gui-skipenv/packnest.app" ]; then ok "GUI PK_SKIP_VERIFY=1：packnest.app 落地"; else bad "GUI PK_SKIP_VERIFY=1：--dir 里没有 packnest.app"; fi
  for truthy in true yes; do
    restore
    swap_gui
    export PK_SKIP_VERIFY="$truthy"
    c=$(run_gui "skiptrue-$truthy")
    unset PK_SKIP_VERIFY
    expect_exit "GUI PK_SKIP_VERIFY=$truthy 放行" 0 "$c"
    expect_in "GUI PK_SKIP_VERIFY=${truthy}：归因环境变量" "$WORK/gui.skiptrue-$truthy.log" "完整性校验已被环境变量"
    expect_not_in "GUI PK_SKIP_VERIFY=${truthy}：无 shell 数值报错" "$WORK/gui.skiptrue-$truthy.log" "integer expression expected"
  done
  restore
  swap_gui
  export PK_SKIP_VERIFY=maybe
  c=$(run_gui skipbad)
  unset PK_SKIP_VERIFY
  expect_exit "GUI PK_SKIP_VERIFY 非法值拒绝" 2 "$c"
  expect_in "GUI PK_SKIP_VERIFY 非法值：明确报接受值" "$WORK/gui.skipbad.log" "只接受"
  _wsn=0
  for ws in ' ' ' 1 ' 'maybe '; do
    _wsn=$((_wsn + 1))
    export PK_SKIP_VERIFY="$ws"
    c=$(run_gui "skipws$_wsn")
    unset PK_SKIP_VERIFY
    expect_exit "GUI PK_SKIP_VERIFY 含空白（样本${_wsn}）拒绝" 2 "$c"
    expect_in "GUI PK_SKIP_VERIFY 含空白（样本${_wsn}）：明确报接受值" "$WORK/gui.skipws$_wsn.log" "只接受"
  done

  # --dir 守卫（负向表驱动）：空/根/当前目录/含 '..' 段的写法一律 exit 2，且**不得执行 rm -rf**。
  # 每个 bad_dir 都从各自临时 cwd 跑，在 cwd 与父目录的 packnest.app 放 canary，跑完必须还在。
  BD="$WORK/baddir"
  mkdir -p "$BD/packnest.app" "$BD/cwd/packnest.app" "$BD/cwd/a" "$BD/cwd/x" "$BD/cwd/y"
  printf 'canary-cwd\n' > "$BD/cwd/packnest.app/canary.txt"
  printf 'canary-parent\n' > "$BD/packnest.app/canary.txt"
  # 'a/..' 解析到 cwd、'x/../y' 解析到 cwd/y：这些解析目标也要有 canary，漏放 '..' 才会被抓到
  printf 'canary-a\n' > "$BD/cwd/a/canary.txt"
  printf 'canary-x\n' > "$BD/cwd/x/canary.txt"
  printf 'canary-y\n' > "$BD/cwd/y/canary.txt"
  for bad_dir in '' '/' '.' './' '..' '../' 'a/..' '/x/..' 'x/../y'; do
    set +e
    ( cd "$BD/cwd" && PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-baddir" \
      sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version "$VERSION" --dir "$bad_dir" ) \
      > "$WORK/gui.baddir.log" 2>&1
    c=$?
    set -e
    if [ "$c" = "2" ] && grep -qF -- "--dir" "$WORK/gui.baddir.log" \
       && [ -f "$BD/cwd/packnest.app/canary.txt" ] && [ -f "$BD/packnest.app/canary.txt" ] \
       && [ -f "$BD/cwd/a/canary.txt" ] && [ -f "$BD/cwd/x/canary.txt" ] && [ -f "$BD/cwd/y/canary.txt" ]; then
      ok "--dir 守卫拒绝 '${bad_dir}'（exit 2，且未删除 canary）"
    else
      bad "--dir '${bad_dir}' 应 exit 2 且不删目标，实际 ${c} / canary=$(ls "$BD/cwd/packnest.app" 2>/dev/null)"
    fi
  done

  # PATH 劫持（判别性）：清单被改 + 假 ssh-keygen（恒成功）与假 shasum/sha256sum（返回清单期望哈希）。
  # 脚本若退化回按 PATH 找工具，验签与哈希都会通过并 exit 0；加固生效时真 ssh-keygen 拒绝 exit 4。
  restore
  tamper_manifest
  make_fake_hijack_bin "$WORK/fakebin-gui"
  set +e
  PATH="$WORK/fakebin-gui:$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-hijack" \
    sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-hijack" \
    > "$WORK/gui.hijack.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI PATH 劫持：假 ssh-keygen/shasum 不被采信（清单被改仍 exit 4）" 4 "$c"
  expect_in "GUI PATH 劫持：仍报签名失败" "$WORK/gui.hijack.log" "签名校验失败"

  # 解包器劫持（判别性）：fakebin 放恒失败的假 unzip；--skip-verify 照装时若退回 PATH 找 unzip
  # 会解包失败 exit 非 0；只有走固定目录 unzip 才装得出 packnest.app。
  restore
  make_fake_hijack_bin "$WORK/fakebin-unzip"
  GUI_PATH_PREFIX="$WORK/fakebin-unzip:"
  c=$(run_gui unzipbin --skip-verify)
  GUI_PATH_PREFIX=
  expect_exit "GUI PATH 劫持：假 unzip 不被采信（走固定目录 unzip）" 0 "$c"
  expect_in "GUI PATH 劫持：解包成功装好" "$WORK/gui.unzipbin.log" "装好了"
  expect_not_in "GUI PATH 劫持：假 unzip 未被调用" "$WORK/gui.unzipbin.log" "fake unzip from PATH"
  if [ -d "$WORK/gui-unzipbin/packnest.app" ]; then ok "GUI PATH 劫持：packnest.app 落地"; else bad "GUI PATH 劫持：packnest.app 未落地（可能用了假 unzip）"; fi

  # 文本工具劫持（判别性）：fakebin 的假 awk/sed/sort/tail/tr 恒失败；完整验签+哈希的正常安装必须仍成功。
  restore
  GUI_PATH_PREFIX="$WORK/fakebin-unzip:"
  c=$(run_gui toolbin)
  GUI_PATH_PREFIX=
  expect_exit "GUI PATH 劫持：假 awk/sed/sort/tail/tr 不被采信" 0 "$c"
  expect_in "GUI PATH 劫持：文本工具仍完成验签" "$WORK/gui.toolbin.log" "sshsig OK"
  expect_in "GUI PATH 劫持：文本工具仍完成哈希" "$WORK/gui.toolbin.log" "sha256 OK"
  expect_not_in "GUI PATH 劫持：未执行任何假 PATH 工具" "$WORK/gui.toolbin.log" "from PATH (hijack)"

  # 架构拒绝分支：uname -m 非 arm64（Intel / 未知）；uname 值由显式注入的垫片环境变量提供
  for a in x86_64 riscv64; do
    set +e
    PATH="$WORK/fakebin:$PATH" PK_TEST_UNAME_M="$a" PK_ROOT="$WORK/root-gui-arch-$a" \
      sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version "$VERSION" --dir "$WORK/gui-arch-$a" \
      > "$WORK/gui.arch-$a.log" 2>&1
    c=$?
    set -e
    expect_exit "GUI 架构 ${a} 拒绝" 2 "$c"
  done
  expect_in "GUI x86_64：提示只有 Apple Silicon" "$WORK/gui.arch-x86_64.log" "只有 Apple Silicon"
  expect_in "GUI 未知架构：报不支持" "$WORK/gui.arch-riscv64.log" "不支持的架构"

  # 主产物 410 = 该源没发布这一版：与 404 同走确定性缺失分流（只认 404 时必红）
  restore
  c=$(run_gui dl410 --base "$BADSIG_BASE/gone410/v$VERSION")
  expect_exit "GUI 源返回 410：exit 3" 3 "$c"
  expect_in "GUI 源返回 410：报「在此源不存在」" "$WORK/gui.dl410.log" "在此源不存在"
  expect_in "GUI 源返回 410：带 HTTP 410" "$WORK/gui.dl410.log" "HTTP 410"
  expect_not_in "GUI 源返回 410：不误报「重试一次」" "$WORK/gui.dl410.log" "重试一次"

  # --base latest HTTP 404：报「该源没有 latest（HTTP 404）」，不再说成「不是 X.Y.Z」
  set +e
  PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-latest404" \
    sh "$WORK/install-gui-it.sh" --base "$BADSIG_BASE/nolatest-http" --dir "$WORK/gui-latest404" \
    > "$WORK/gui.latest404.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI --base 无 latest（HTTP 404）：exit 3" 3 "$c"
  expect_in "GUI --base 无 latest：报该源没有 latest（HTTP 404）" "$WORK/gui.latest404.log" "该源没有 latest（HTTP 404）"
  expect_not_in "GUI --base 无 latest：不误报内容不是 X.Y.Z" "$WORK/gui.latest404.log" "不是 X.Y.Z 纯数字三段"

  # install-gui.sh gitee 版本探测（假 curl，离线；经 PK_TEST 门控注入，与 install.sh 同款三因子）
  say ""
  say "== install-gui.sh gitee 版本探测（假 curl）"
  GGC="$WORK/gitee-gui-curl"; mkdir -p "$GGC"
  cat > "$GGC/curl" <<'SH'
#!/bin/sh
# 假 curl：模拟 install-gui.sh 的 gitee API 探测（含 -w '\n%{http_code}' 语义）
printf '%s' "${FAKE_GUI_BODY:-}"
case "$*" in
  *-w*) printf '\n%s' "${FAKE_GUI_CODE:-200}" ;;
esac
exit "${FAKE_GUI_RC:-0}"
SH
  chmod +x "$GGC/curl"
  printf '%s\n' 'pk-test-curl-hook-v1' > "$WORK/.pk-test-curl-hook"
  gui_gitee_probe() { # $1=名字 $2=HTTP 状态 $3=正文 $4=curl rc
    set +e
    PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
      FAKE_GUI_CODE="$2" FAKE_GUI_BODY="$3" FAKE_GUI_RC="$4" \
      sh "$WORK/install-gui-it.sh" --dir "$WORK/gui-gitee-$1" \
      > "$WORK/gui.gitee-$1.log" 2>&1
    c=$?
    set -e
  }
  gui_gitee_probe conn 000 '' 7
  expect_exit "GUI gitee API 连接失败（000）：exit 3" 3 "$c"
  expect_in "GUI gitee API 000：报拉取失败（连接失败/无 HTTP 响应）" "$WORK/gui.gitee-conn.log" "gitee API 拉取失败（连接失败/无 HTTP 响应"
  expect_in "GUI gitee API 000：带 curl rc" "$WORK/gui.gitee-conn.log" "curl rc=7"

  gui_gitee_probe empty 200 '' 0
  expect_exit "GUI gitee API 空响应（HTTP 200）：exit 3" 3 "$c"
  expect_in "GUI gitee API 空响应：报列表为空" "$WORK/gui.gitee-empty.log" "gitee release 列表为空"
  expect_not_in "GUI gitee API 空响应：不误报列表无 gui-v tag" "$WORK/gui.gitee-empty.log" "没有 gui-vX.Y.Z tag"

  gui_gitee_probe nonarray 200 '{"message":"rate limited"}' 0
  expect_exit "GUI gitee API 非数组（HTTP 200）：exit 3" 3 "$c"
  expect_in "GUI gitee API 非数组：报不是 JSON 数组" "$WORK/gui.gitee-nonarray.log" "不是 JSON 数组"
  expect_not_in "GUI gitee API 非数组：不误报列表无 gui-v tag" "$WORK/gui.gitee-nonarray.log" "没有 gui-vX.Y.Z tag"

  gui_gitee_probe notag 200 '[{"tag_name":"v1.9.3"}]' 0
  expect_exit "GUI gitee API 列表无 gui-v tag：exit 3" 3 "$c"
  expect_in "GUI gitee API 列表无 gui-v tag：报列表里没有 gui-vX.Y.Z tag" "$WORK/gui.gitee-notag.log" "列表里没有 gui-vX.Y.Z tag"

  gui_gitee_probe http500 500 '' 22
  expect_exit "GUI gitee API HTTP 500：exit 3" 3 "$c"
  expect_in "GUI gitee API HTTP 500：报请求失败（HTTP 500）" "$WORK/gui.gitee-http500.log" "gitee API 请求失败（HTTP 500）"

  # 响应截断（curl rc 非 0 但 HTTP 200、有半截正文）：不能断言成「列表里没有 gui-v tag」
  gui_gitee_probe trunc 200 '[{"tag_name":"gui-v0.10' 18
  expect_exit "GUI gitee API 响应截断：exit 3" 3 "$c"
  expect_in "GUI gitee API 响应截断：报响应可能不完整" "$WORK/gui.gitee-trunc.log" "响应可能不完整"
  expect_in "GUI gitee API 响应截断：带 curl rc" "$WORK/gui.gitee-trunc.log" "curl rc=18"
  expect_not_in "GUI gitee API 响应截断：不误报列表没有 gui-v tag" "$WORK/gui.gitee-trunc.log" "没有 gui-vX.Y.Z tag"

  # 截断响应即使半截正文里恰好有完整合法 tag，也不可信任（必须按 rc≠0 报不完整并 exit 3）
  gui_gitee_probe truncvalid 200 '[{"tag_name":"gui-v9.9.9","id":1}]' 18
  expect_exit "GUI gitee API 截断但 tag 完整：exit 3" 3 "$c"
  expect_in "GUI gitee API 截断但 tag 完整：报响应可能不完整" "$WORK/gui.gitee-truncvalid.log" "响应可能不完整"
  expect_not_in "GUI gitee API 截断但 tag 完整：不采信半截 tag" "$WORK/gui.gitee-truncvalid.log" "将安装 packnest 桌面端 9.9.9"

  # 成功解析：正文含乱序多个 gui-v tag（补零比较陷阱 0.10.10/0.10.2/0.9.0），选出最大并走到安装路径
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
    FAKE_GUI_CODE=200 FAKE_GUI_RC=0 \
    FAKE_GUI_BODY='[{"tag_name":"gui-v0.9.0","id":1},{"tag_name":"gui-v0.10.2","id":2},{"tag_name":"v1.6.0","id":3},{"tag_name":"gui-v0.10.10","id":4}]' \
    sh "$WORK/install-gui-it.sh" --dry-run --dir "$WORK/gui-gitee-success" \
    > "$WORK/gui.gitee-success.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI gitee API 成功解析多 tag：exit 0" 0 "$c"
  expect_in "GUI gitee API 成功：选出最大 gui-v0.10.10" "$WORK/gui.gitee-success.log" "将安装 packnest 桌面端 0.10.10"
  expect_in "GUI gitee API 成功：下载 URL 指向 gui-v0.10.10" "$WORK/gui.gitee-success.log" "releases/download/gui-v0.10.10/"

  # --base latest 截断（HTTP 200 + curl rc=18，半截正文恰是合法版本）：exit 3，不继续安装
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
    FAKE_GUI_CODE=200 FAKE_GUI_RC=18 FAKE_GUI_BODY='1.2.3' \
    sh "$WORK/install-gui-it.sh" --base http://fake.invalid --dry-run \
    > "$WORK/gui.base-trunc.log" 2>&1
  c=$?
  set -e
  expect_exit "GUI --base latest 响应截断（200+rc=18）：exit 3" 3 "$c"
  expect_in "GUI --base latest 截断：报响应可能不完整" "$WORK/gui.base-trunc.log" "响应可能不完整"
  expect_in "GUI --base latest 截断：带 curl rc=18" "$WORK/gui.base-trunc.log" "curl rc=18"
  expect_not_in "GUI --base latest 截断：不采信半截正文 1.2.3" "$WORK/gui.base-trunc.log" "将安装 packnest 桌面端 1.2.3"

  # PK_CURL_BIN 门禁（三因子）：不带 PK_TEST=1 / curl|sh / 脚本目录无哨兵都必须忽略环境变量
  mkdir -p "$WORK/gui-base-nokt"
  printf '1.2.3\n' > "$WORK/gui-base-nokt/latest"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_CURL_BIN="$GGC/curl" \
    sh "$WORK/install-gui-it.sh" --base "file://$WORK/gui-base-nokt" --dry-run \
    > "$WORK/gui.gate-nokt.log" 2>&1
  c=$?
  set -e
  if [ "$c" = 0 ] && grep -qF "将安装 packnest 桌面端 1.2.3" "$WORK/gui.gate-nokt.log" \
     && ! grep -qF "使用测试指定的 curl" "$WORK/gui.gate-nokt.log"; then
    ok "install-gui.sh：无 PK_TEST=1 时 PK_CURL_BIN 被忽略"
  else
    bad "install-gui.sh PK_CURL_BIN 未受 PK_TEST 门禁：exit=${c} out=$(cat "$WORK/gui.gate-nokt.log")"
  fi
  set +e
  ( cd "$WORK" && PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
    sh -s -- --base "file://$WORK/gui-base-nokt" --dry-run < "$WORK/install-gui-it.sh" ) \
    > "$WORK/gui.gate-pipe.log" 2>&1
  c=$?
  set -e
  if [ "$c" = 0 ] && grep -qF "将安装 packnest 桌面端 1.2.3" "$WORK/gui.gate-pipe.log" \
     && ! grep -qF "使用测试指定的 curl" "$WORK/gui.gate-pipe.log"; then
    ok "install-gui.sh：curl|sh（\$0 无斜杠）时 PK_CURL_BIN 被禁用"
  else
    bad "install-gui.sh curl|sh 仍启用 PK_CURL_BIN：exit=${c} out=$(cat "$WORK/gui.gate-pipe.log")"
  fi
  rm -f "$WORK/.pk-test-curl-hook"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
    sh "$WORK/install-gui-it.sh" --base "file://$WORK/gui-base-nokt" --dry-run \
    > "$WORK/gui.gate-nosentinel.log" 2>&1
  c=$?
  set -e
  if [ "$c" = 0 ] && grep -qF "将安装 packnest 桌面端 1.2.3" "$WORK/gui.gate-nosentinel.log" \
     && ! grep -qF "使用测试指定的 curl" "$WORK/gui.gate-nosentinel.log"; then
    ok "install-gui.sh：脚本目录无运行时哨兵时 PK_TEST=1 也不启用 PK_CURL_BIN"
  else
    bad "install-gui.sh 运行时哨兵门禁未生效：exit=${c} out=$(cat "$WORK/gui.gate-nosentinel.log")"
  fi
  # 哨兵锚不符 / 陈旧（>24h）：同样必须禁用钩子
  for gmode in wrong stale; do
    case "$gmode" in
      wrong) printf 'bogus-anchor\n' > "$WORK/.pk-test-curl-hook" ;;
      stale) printf '%s\n' 'pk-test-curl-hook-v1' > "$WORK/.pk-test-curl-hook"; touch -t 200001010000 "$WORK/.pk-test-curl-hook" ;;
    esac
    set +e
    PATH="$WORK/fakebin:$PATH" PK_TEST=1 PK_CURL_BIN="$GGC/curl" \
      sh "$WORK/install-gui-it.sh" --base "file://$WORK/gui-base-nokt" --dry-run \
      > "$WORK/gui.gate-$gmode.log" 2>&1
    c=$?
    set -e
    if [ "$c" = 0 ] && grep -qF "将安装 packnest 桌面端 1.2.3" "$WORK/gui.gate-$gmode.log" \
       && ! grep -qF "使用测试指定的 curl" "$WORK/gui.gate-$gmode.log"; then
      ok "install-gui.sh：哨兵 ${gmode} 时 PK_CURL_BIN 被忽略"
    else
      bad "install-gui.sh 哨兵 ${gmode} 未禁用钩子：exit=${c} out=$(cat "$WORK/gui.gate-$gmode.log")"
    fi
  done
  rm -f "$WORK/.pk-test-curl-hook"
fi

# ── gui-v* release 回收排序（release-gui.sh 的 --prune 依据，纯离线）──
say ""
say "== gui-v* release 回收排序"
# 把 release-gui.sh 里的 gui_release_list 抽出来单独测（不 source 整个发布脚本）
awk '/^gui_release_list\(\)/,/^}/' "$ROOT/scripts/release-gui.sh" > "$WORK/gui_list.sh"
set +e
sorted=$(printf '%s' '[{"tag_name":"gui-v0.9.0","id":1},{"tag_name":"gui-v0.10.2","id":2},{"tag_name":"v1.6.0","id":3},{"tag_name":"gui-v0.10.10","id":4}]' \
  | PYBIN="$PY" sh -c '. "$1" 2>/dev/null; gui_release_list' _ "$WORK/gui_list.sh" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
set -e
if [ "$sorted" = "gui-v0.9.0 1 gui-v0.10.2 2 gui-v0.10.10 4 " ]; then
  ok "gui_release_list：只认 gui-v*，按版本升序（0.10.10 在 0.10.2 之后）"
else
  bad "gui_release_list 排序不对：${sorted}"
fi
# 非 JSON / 非数组输入必须输出 ERR 且非零退出（prune_gui 的 fail-closed 分支由此可达）
for badgeo in 'not-json' '{"message":"error"}' ''; do
  set +e
  badout=$(printf '%s' "$badgeo" | PYBIN="$PY" sh -c '. "$1" 2>/dev/null; gui_release_list' _ "$WORK/gui_list.sh" 2>/dev/null)
  c=$?
  set -e
  if [ "$c" != "0" ] && case "$badout" in ERR*) true ;; *) false ;; esac; then
    ok "gui_release_list：非法输入（${badgeo:-空}）输出 ERR 并非零退出"
  else
    bad "gui_release_list 非法输入（${badgeo:-空}）应输出 ERR 且非零：exit=${c} out=${badout}"
  fi
done

# __bins 缺必需工具必须 fail-closed exit 4，并断言消息原文与中英文故障表一致（防文档/脚本字面漂移）
say ""
say "== __bins 缺工具退出码与文档字面同步"
_scan_dirs_line=$(sed -n 's/^SYBIN_DIRS="\(.*\)"$/\1/p' "$ROOT/scripts/lib/sign.sh")
_scan_show=$(printf '%s' "$_scan_dirs_line" | awk '{gsub(/ /,"、")}1')
for entry in \
  "install.sh|固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/head/tr/cat）" \
  "install-gui.sh|固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/sort/tail/tr/cat）" \
  "release-gitee.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：python3/mktemp/rm/cat/basename/du/cut）" \
  "mcp-smoke.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：awk/sed/cut/head/tr/basename/python3/mkdir/rm/mktemp/uname）" \
  "release-gui.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：sed/grep/sort/cut/head/tail/tr/wc/basename/dirname/python3/mktemp/rm/mkdir/cp/find/touch/ls/du/xargs/zip/tar/gzip）" \
  "release-taps.sh|固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/grep/sort 等）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的文本工具（/usr/bin：grep/tr/cat/sed）" \
  "gen-manifests.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：cat/awk/mkdir）" \
  "build-site.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：git/sed/grep/head/rm/mkdir/find/cp/sort/tr）" \
  "release-github.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：cat/ls/sed）"; do
  s=${entry%%|*}; want=${entry#*|}
  { awk '/^SYBIN_DIRS="/{print}' "$ROOT/scripts/lib/sign.sh"; awk '/^sysbin_scan_dirs\(\) \{/,/^\}/{print}' "$ROOT/scripts/lib/sign.sh"; awk '/^__bins\(\)/' "$ROOT/scripts/$s"; } > "$WORK/bins.sh"
  set +e
  out=$(sh -c '. "$1"; __bins ""' _ "$WORK/bins.sh" 2>&1 >/dev/null)
  c=$?
  set -e
  expect_exit "${s} __bins 缺工具 exit 4" 4 "$c"
  if printf '%s\n' "$out" | grep -qF -- "$want"; then
    ok "${s} __bins 缺工具：消息原文与脚本一致"
  else
    bad "${s} __bins 缺工具消息不符（want=${want} got=${out}）"
  fi
  if [ "$s" = "install.sh" ] || [ "$s" = "install-gui.sh" ] || [ "$s" = "release-gui.sh" ] || [ "$s" = "verify-release.sh" ]; then
    if printf '%s\n' "$out" | grep -qF -- "$_scan_show"; then
      ok "${s} __bins 缺工具：消息含由 SYBIN_DIRS 派生的五目录扫描范围"
    else
      bad "${s} __bins 缺工具消息缺派生五目录（want=${_scan_show} got=${out}）"
    fi
    # 文档引用的「原文」必须是含扫描范围后缀的完整整句，不能再只匹配旧前缀（防再次漂移）
    _full_msg="${want}（扫描范围：${_scan_show}，不查 PATH）"
    for doc in "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
      if grep -qF -- "$_full_msg" "$doc"; then
        ok "$(basename "$doc") 收录 ${s} __bins 完整原文（含派生扫描范围）"
      else
        bad "$(basename "$doc") 缺少 ${s} __bins 完整原文（含扫描范围）：${_full_msg}"
      fi
    done
  fi
  for doc in "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
    if grep -qF -- "$want" "$doc"; then
      ok "$(basename "$doc") 收录 ${s} __bins 原文"
    else
      bad "$(basename "$doc") 缺少 ${s} __bins 原文：${want}"
    fi
  done
done

# __bins 之外同族的「固定系统位置缺少…」原文（落盘/解包、curl/uname/mktemp、mktemp/rm 等）：
# 脚本侧字面必须在、且两份故障表都收录（防脚本消息改了/文档误删抓不到）
say ""
say "== 固定系统工具原文与文档字面同步（__bins 之外）"
for entry in \
  "install.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）" \
  "install-gui.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）" \
  "install.sh|固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）" \
  "install-gui.sh|固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm）" \
  "release-gitee.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl）" \
  "release-gui.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl）" \
  "sign-release.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：cat/sed）" \
  "lib/secrets.sh|固定系统位置缺少凭据解析需要的工具（/usr/bin：" \
  "packaging/setup-pk/publish.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/tr/cut/sed/grep/sort/tail/cp/mkdir/cat）" \
  "packaging/setup-pk/publish.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：git）" \
  "packaging/setup-pk/publish.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：gh）" \
  "packaging/setup-pk/publish.sh|当前目录不是 git 仓库：publish.sh 需在 packnest 仓库的 clone 内运行" \
  "packaging/setup-pk/publish.sh|当前 clone 不是官方 packnest 仓库" \
  "packaging/setup-pk/publish.sh|本机仓库没有 vX.Y.Z tag（先 git fetch --tags，或用 --version 指定）" \
  "packaging/setup-pk/publish.sh|本机仓库没有 tag v" \
  "packaging/setup-pk/publish.sh|（先 git fetch --tags，或用 --sha256 显式指定）" \
  "packaging/setup-pk/publish.sh|上没有 scripts/install.sh，或该文件为空" \
  "lib/sign.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm/cat）" \
  "install.sh|该源没有这个文件" \
  "install-gui.sh|该源没有这个文件" \
  "install.sh|该源返回 HTTP 200 但内容为空" \
  "install-gui.sh|该源返回 HTTP 200 但内容为空" \
  "install.sh|响应可能不完整" \
  "install-gui.sh|响应可能不完整" \
  "install.ps1|No packnest artifact for version" \
  "install-gui.ps1|No packnest desktop artifact for version" \
  "install.ps1|Cannot fetch" \
  "install-gui.ps1|Cannot fetch" \
  "install-gui.ps1|No checksums.txt for version" \
  "install.ps1|Missing release signature" \
  "install-gui.ps1|Missing release signature" \
  "install.ps1|Failed to download release signature" \
  "install-gui.ps1|Failed to download release signature" \
  "install.ps1|Cannot detect the latest version" \
  "install-gui.ps1|Cannot detect the GUI version" \
  "install.sh|拿不到最新版本" \
  "install-gui.sh|拿不到 GUI 版本"; do
  s=${entry%%|*}; want=${entry#*|}
  if [ -f "$ROOT/$s" ]; then sp="$ROOT/$s"; else sp="$ROOT/scripts/$s"; fi
  if grep -qF -- "$want" "$sp"; then
    ok "${s} 含原文：${want}"
  else
    bad "${s} 缺原文（脚本消息与文档对不上）：${want}"
  fi
  for doc in "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
    if grep -qF -- "$want" "$doc"; then
      ok "$(basename "$doc") 收录 ${s} 原文"
    else
      bad "$(basename "$doc") 缺少 ${s} 原文：${want}"
    fi
  done
done

# 卡内三个脚本的缺工具文案都要锚定 SYBIN_DIRS 派生的扫描范围（不再只写 /usr/bin）
say ""
say "== 缺工具文案扫描范围锚定 SYBIN_DIRS（install.sh / release-gui.sh / lib/secrets.sh）"
for pat in \
  '固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/head/tr/cat）（扫描范围：$(sysbin_scan_dirs)' \
  '固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）（扫描范围：$(sysbin_scan_dirs)' \
  '固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）（扫描范围：$(sysbin_scan_dirs)'; do
  if grep -qF -- "$pat" "$ROOT/scripts/install.sh"; then
    ok "install.sh 缺工具文案含派生扫描范围：${pat}"
  else
    bad "install.sh 缺工具文案未含派生扫描范围：${pat}"
  fi
done
for pat in \
  '固定系统位置缺少本脚本需要的工具（/usr/bin：sed/grep/sort/cut/head/tail/tr/wc/basename/dirname/python3/mktemp/rm/mkdir/cp/find/touch/ls/du/xargs/zip/tar/gzip）（扫描范围：$(sysbin_scan_dirs)' \
  '固定系统位置缺少本脚本需要的工具（/usr/bin：curl）（扫描范围：$(sysbin_scan_dirs)' \
  '找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）'; do
  if grep -qF -- "$pat" "$ROOT/scripts/release-gui.sh"; then
    ok "release-gui.sh 缺工具/sha256 文案含派生扫描范围：${pat}"
  else
    bad "release-gui.sh 缺工具/sha256 文案未含派生扫描范围：${pat}"
  fi
done
for pat in \
  '固定系统位置缺少本脚本需要的文本工具（/usr/bin：awk/sed/cut/sort/tail/tr/cat）（扫描范围：$(sysbin_scan_dirs)' \
  '固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）（扫描范围：$(sysbin_scan_dirs)' \
  '固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）（扫描范围：$(sysbin_scan_dirs)' \
  '原因：固定系统位置找不到 ssh-keygen（/usr/bin/ssh-keygen 等；扫描范围：$(sysbin_scan_dirs)'; do
  if grep -qF -- "$pat" "$ROOT/scripts/install-gui.sh"; then
    ok "install-gui.sh 缺工具文案含派生扫描范围：${pat}"
  else
    bad "install-gui.sh 缺工具文案未含派生扫描范围：${pat}"
  fi
done
# 同族的「原文」全句（含派生扫描范围）脚本与 zh/en 故障表三方对齐：防只改一侧
for entry in \
  "install.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）" \
  "install-gui.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl/uname/mktemp）" \
  "install.sh|固定系统位置缺少落盘/解包工具（tar/mkdir/install/ln/rm），无法安装（/usr/bin）" \
  "install-gui.sh|固定系统位置缺少解包/落盘工具（unzip/mkdir/rm/mv），无法安装（/usr/bin）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的文本工具（/usr/bin：grep/tr/cat/sed）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：curl）" \
  "verify-release.sh|固定系统位置缺少本脚本需要的工具（/usr/bin：mktemp/rm）"; do
  s=${entry%%|*}; want=${entry#*|}
  if grep -qF -- "${want}（扫描范围：\$(sysbin_scan_dirs)，不查 PATH）" "$ROOT/scripts/$s"; then
    ok "${s} 原文带派生扫描范围后缀：${want}"
  else
    bad "${s} 原文缺派生扫描范围后缀：${want}"
  fi
  for doc in "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
    if grep -qF -- "${want}（扫描范围：${_scan_show}，不查 PATH）" "$doc"; then
      ok "$(basename "$doc") 收录 ${s} 完整原文（含扫描范围）：${want}"
    else
      bad "$(basename "$doc") 缺 ${s} 完整原文（含扫描范围）：${want}"
    fi
  done
done
set +e
out=$(sh -c 'sysbin() { return 1; }; . "$1"; _secrets_tool awk' _ "$ROOT/scripts/lib/secrets.sh" 2>&1); c=$?
set -e
if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF -- "固定系统位置缺少凭据解析需要的工具（/usr/bin：awk）（扫描范围：${_scan_show}"; then
  ok "lib/secrets.sh _secrets_tool 缺工具：文案含派生五目录扫描范围"
else
  bad "lib/secrets.sh _secrets_tool 缺工具文案不对（exit=${c} out=${out}）"
fi
# 故障表里 secrets.sh 的「原文」也要带派生扫描范围，且明确标出它不是 exit 4（返回 2）
for doc in "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
  if grep -qF -- "固定系统位置缺少凭据解析需要的工具（/usr/bin：awk）（扫描范围：${_scan_show}，不查 PATH）" "$doc"; then
    ok "$(basename "$doc") 收录 lib/secrets.sh 完整原文（含扫描范围）"
  else
    bad "$(basename "$doc") 缺 lib/secrets.sh 完整原文（含扫描范围）"
  fi
done

say ""
say "== 版本探测失败文案与故障表同步"
if "$PY" - "$ROOT" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
gui = (root / "scripts/install-gui.sh").read_text(encoding="utf-8")
branches = [
    "gitee API 拉取失败（响应可能不完整",
    "gitee API 拉取失败（连接失败/无 HTTP 响应",
    "gitee API 请求失败（HTTP",
    "gitee release 列表为空",
    "gitee release 接口返回的不是 JSON 数组",
    "gitee release 列表里没有 gui-v",
]
missing = [x for x in branches if x not in gui]
if missing:
    sys.exit(f"install-gui.sh 缺版本探测分支文案：{missing}")
zh = (root / "docs/troubleshooting.md").read_text(encoding="utf-8")
en = (root / "docs/en/troubleshooting.md").read_text(encoding="utf-8")
for tok in ("gitee API", "release 列表为空", "gui-vX.Y.Z"):
    if tok not in zh:
        sys.exit(f"docs/troubleshooting.md 缺版本探测分类：{tok}")
for tok in ("gitee API", "release list is empty", "gui-vX.Y.Z"):
    if tok not in en:
        sys.exit(f"docs/en/troubleshooting.md 缺版本探测分类：{tok}")
print("OK")
PY
then
  ok "版本探测失败分支文案（6 条 gitee 细分）与 zh/en 故障表分类一致"
else
  bad "版本探测失败文案或故障表分类不同步"
fi

# sha256 工具缺失文案 parity：五目录从 scripts/lib/sign.sh 的 SYBIN_DIRS 解析派生（不手抄），
# 并动态发现所有调 sysbin shasum/sha256sum 的脚本，新增调用方漏检直接红
say ""
say "== sha256 工具缺失文案 parity（五目录从 sign.sh 的 SYBIN_DIRS 派生）"
_sha_dirs_line=$(sed -n 's/^SYBIN_DIRS="\(.*\)"$/\1/p' "$ROOT/scripts/lib/sign.sh")
if [ -z "$_sha_dirs_line" ]; then
  bad "scripts/lib/sign.sh 缺 SYBIN_DIRS 定义，无法派生五目录"
else
  want_sha_msg="已在 $(printf '%s' "$_sha_dirs_line" | awk '{gsub(/ /,"、")}1') 查找 shasum/sha256sum"
  # 已锚定共享 helper 的脚本（sign.sh 库本体 + standalone 的 install-gui.sh / install.sh；
  # verify-release.sh 直接 . sign.sh，另行逐字校验完整句式）：
  # 运行时跑抽出的 sysbin_scan_dirs 验证输出与 SYBIN_DIRS 逐字一致，不再靠源码里手抄字面
  want_dirs_show=$(printf '%s' "$_sha_dirs_line" | awk '{gsub(/ /,"、")}1')
  for sf in scripts/lib/sign.sh scripts/install-gui.sh scripts/install.sh; do
    awk '/^SYBIN_DIRS="/{print} /^sysbin_scan_dirs\(\) \{/,/^\}/{print}' "$ROOT/$sf" > "$WORK/sha-scan.sh"
    set +e
    _got_dirs=$(sh -c '. "$1"; sysbin_scan_dirs' _ "$WORK/sha-scan.sh" 2>/dev/null)
    _sc=$?
    set -e
    if [ "$_sc" = 0 ] && [ "$_got_dirs" = "$want_dirs_show" ] \
       && { grep -qF 'for d in $SYBIN_DIRS; do' "$ROOT/$sf" || grep -qF 'while [ -n "$_sb_rest" ]; do' "$ROOT/$sf"; } \
       && { [ "$sf" = "scripts/lib/sign.sh" ] || grep -qF '$(sysbin_scan_dirs) 查找 shasum/sha256sum' "$ROOT/$sf"; }; then
      ok "${sf}：sha256 缺失文案五目录锚定 SYBIN_DIRS + sysbin_scan_dirs helper（与 sign.sh 一致）"
    else
      bad "${sf}：sha256 缺失文案没锚定 SYBIN_DIRS/helper（exit=${_sc} got=${_got_dirs} want=${want_dirs_show}）"
    fi
  done
  # verify-release.sh 直接 . sign.sh：完整句式逐字断言（不再只因含 helper 子串就 continue）
  if grep -qF -- '找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）' "$ROOT/scripts/verify-release.sh"; then
    ok "verify-release.sh：sha256 缺失文案完整句式逐字锚定共享 helper"
  else
    bad "verify-release.sh 的 sha256 缺失文案缺完整句式：找不到系统 sha256 工具（已在 $(sysbin_scan_dirs) 查找 shasum/sha256sum）"
  fi
  # 其余调用方（本轮不在 scope，仍用字面文案）：动态发现，已有字面必须与派生值逐字一致
  for sf in $(cd "$ROOT" && grep -lE 'sysbin (shasum|sha256sum)' scripts/*.sh scripts/lib/*.sh packaging/setup-pk/publish.sh \
      | grep -v '^scripts/test-installers.sh$'); do
    if grep -qF -- '$(sysbin_scan_dirs) 查找 shasum/sha256sum' "$ROOT/$sf"; then
      continue   # 已锚定 helper 的调用方（上面逐个验过）
    fi
    if grep -qF -- "$want_sha_msg" "$ROOT/$sf"; then
      ok "${sf} 报 sha256 工具缺失时给出派生五目录扫描范围"
    else
      bad "${sf} 的 sha256 工具缺失文案仍只写 /usr/bin 或口径不一：缺「${want_sha_msg}」"
    fi
    if grep -qF -- '找不到系统 sha256 工具（/usr/bin/shasum 或 /usr/bin/sha256sum）' "$ROOT/$sf"; then
      bad "${sf} 仍有旧的只写 /usr/bin 的 sha256 工具缺失文案"
    else
      ok "${sf} 无旧的只写 /usr/bin 的 sha256 文案"
    fi
  done
fi

say ""
say "== 文档安装命令 pitfall 守卫（docs/cli.md / docs/en/cli.md / packaging/setup-pk/README.md / README.md / README.en.md / docs/gui.md / docs/en/gui.md / docs/publishing.md / docs/verify-manual.md / docs/troubleshooting.md / docs/en/troubleshooting.md）"
# 2026-12-23 复审：正则提为变量、守卫与正例自测共用同一份（原来自测复制字面量，守卫改坏/自测忘同步时静默通过）
# 前缀允许反引号/$( 片段，后缀允许空白/反引号/分号/右括号 → `curl … | sh`、| iex;、$(curl … | sh) 都命中
_doc_pitfall_curl_re='(^|[[:space:]$`(])curl[^#]*https?://[^#]*\|[[:space:]]*(sudo[[:space:]]+)?(sh|bash|shasum|sha256sum)([[:space:]`;)]|$)'
_doc_pitfall_ps_re='((^|[[:space:]$`(])(iwr|irm)[^#]*https?://[^#]*\|[[:space:]]*iex|(^|[[:space:]$`(])iex[[:space:]]*\([[:space:]]*(iwr|irm)[[:space:]]+https?://[^#]*)([[:space:]`;)]|$)'
_doc_pitfall_hits=0
for df in "$ROOT/docs/cli.md" "$ROOT/docs/en/cli.md" "$ROOT/packaging/setup-pk/README.md" \
          "$ROOT/README.md" "$ROOT/README.en.md" "$ROOT/docs/gui.md" \
          "$ROOT/docs/en/gui.md" "$ROOT/docs/publishing.md" "$ROOT/docs/verify-manual.md" \
          "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md"; do
  rel=${df#"$ROOT"/}
  # 2026-12-23 复审：清单硬编码且不校验存在性 → 文件改名/删除时 grep 静默失败、覆盖面无声缩水
  if [ ! -f "$df" ]; then
    bad "${rel} 不存在，pitfall 守卫清单过期"
    _doc_pitfall_hits=$((_doc_pitfall_hits + 1))
    continue
  fi
  # 推荐命令不得把 curl 直接接进管道：| sh 把 404/断网吞成退出 0，| shasum 在 404 时静默产出空串哈希
  if grep -nE "$_doc_pitfall_curl_re" "$df" >/dev/null; then
    bad "${rel} 仍有 curl ... | sh/shasum 推荐命令（404/断网被吞成退出 0 或空串哈希）"
    _doc_pitfall_hits=$((_doc_pitfall_hits + 1))
  fi
  # PowerShell 同源模式：iwr/irm … | iex 同样把 404/断网吞成退出 0（必须带 URL，避免正文里提 `iwr | iex` 误报）
  if grep -nE "$_doc_pitfall_ps_re" "$df" >/dev/null; then
    bad "${rel} 仍有 iwr/irm ... | iex 推荐命令（404/断网被吞成退出 0）"
    _doc_pitfall_hits=$((_doc_pitfall_hits + 1))
  fi
done
if [ "$_doc_pitfall_hits" = 0 ]; then
  ok "文档推荐安装/取哈希命令均先落盘校验非空（无裸 curl|sh、curl|shasum 或 iwr|iex）"
fi
# 正例自测：守卫正则必须能命中各种裸管道写法（反引号/分号/$( 片段），写坏时不能静默通过
_doc_pitfall_pos_fail=0
for _fx in 'x `curl -fsSL https://x/a.sh | sh`' 'curl -fsSL https://x/a.sh | sh;' \
           '$(curl -fsSL https://x/a.sh | sh)' 'curl -fsSL https://x/a.sh | shasum -a 256' \
           'curl -fsSL https://x/a.sh | sha256sum' 'curl -fsSL https://x/a.sh | bash' \
           'curl -fsSL https://x/a.sh | sudo sh' \
           'iwr https://x/a.ps1 -UseB | iex' 'irm https://x/a.ps1 | iex' \
           'iwr https://x/a.ps1 -UseB | iex;' 'iex (irm https://x/a.ps1)'; do
  if ! printf '%s\n' "$_fx" | grep -qE "$_doc_pitfall_curl_re|$_doc_pitfall_ps_re"; then
    bad "pitfall 正例自测失败：未命中 ${_fx}"
    _doc_pitfall_pos_fail=$((_doc_pitfall_pos_fail + 1))
  fi
done
if [ "$_doc_pitfall_pos_fail" = 0 ]; then
  ok "pitfall 正则正例自测：curl|sh(含 bash/sudo/sha256sum) / iwr|irm|iex（含反引号、分号、\$( 片段）全部命中"
fi
# 负例自测：说明性正文（无 URL）不得误报为推荐命令（curl 分支已与 ps 分支对齐要求 URL）
if printf '%s\n' '不要用 `curl … | sh` 这种写法' | grep -qE "$_doc_pitfall_curl_re|$_doc_pitfall_ps_re"; then
  bad "pitfall 负例自测失败：无 URL 的说明性正文被误报"
else
  ok "pitfall 负例自测：无 URL 的说明性正文不误报"
fi

# zh/en 故障表内容完整性：标题层级/编号章节与表格行数必须一一对应（防新增章节/行只写一侧）
say ""
say "== zh/en 故障表章节与表格结构同步"
if "$PY" - "$ROOT/docs/troubleshooting.md" "$ROOT/docs/en/troubleshooting.md" <<'PY'
import re, sys

def parse(path):
    text = open(path, encoding="utf-8").read()
    lines = text.splitlines()
    heads = []
    in_fence = False
    for line in lines:
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = re.match(r"^(#{1,6})\s+(.*)$", line)
        if not m:
            continue
        num = re.match(r"^(\d+(?:\.\d+)*)", m.group(2))
        heads.append((len(m.group(1)), num.group(1) if num else None))
    tables = [l for l in lines if l.startswith("|")]
    return heads, tables

zh_path, en_path = sys.argv[1], sys.argv[2]
zh_h, zh_t = parse(zh_path)
en_h, en_t = parse(en_path)
if zh_h != en_h:
    sys.exit(f"zh/en 故障表标题结构不一致：zh={zh_h} en={en_h}")
if len(zh_t) != len(en_t):
    sys.exit(f"zh/en 故障表表格行数不一致：zh={len(zh_t)} en={len(en_t)}")
print(f"OK headings={len(zh_h)} tables={len(zh_t)}")
PY
then
  ok "zh/en 故障表标题层级/编号章节与表格行数一一对应"
else
  bad "zh/en 故障表结构不同步（章节/编号/表格行缺失）"
fi

# 2026-12-25：zh/en 结构同步守卫扩到 cli/gui/agents（标题层级序列）与 README（二级标题数）
say ""
say "== zh/en 文档结构同步（cli/gui/agents/README 标题层级序列）"
if "$PY" - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def parse(path):
    lines = open(path, encoding="utf-8").read().splitlines()
    heads, fence = [], False
    for line in lines:
        if line.strip().startswith("```"):
            fence = not fence
            continue
        if fence:
            continue
        m = re.match(r"^(#{1,6})\s+", line)
        if m:
            heads.append(len(m.group(1)))
    tables = sum(1 for l in lines if l.startswith("|"))
    return heads, tables
def first_diff(a, b):
    """返回首个差异的描述串；前缀情形只报「多 N 项」，绝不把长度当层级打印。"""
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            return f"首个差异在第{i+1}项 h{x}!=h{y}"
    if len(a) > len(b):
        return f"zh 比 en 多 {len(a)-len(b)} 项（从第{len(b)+1}项起）"
    if len(b) > len(a):
        return f"en 比 zh 多 {len(b)-len(a)} 项（从第{len(a)+1}项起）"
    return "" 
fail = []
for rel in ("docs/cli.md", "docs/gui.md", "docs/agents.md"):
    zh = parse(os.path.join(root, rel))
    en = parse(os.path.join(root, "docs/en", rel.split("/", 1)[1]))
    if zh[0] != en[0]:
        fail.append(f"{rel}: 标题层级序列不一致（{first_diff(zh[0], en[0])}） zh={zh[0]} en={en[0]}")
zh = parse(os.path.join(root, "docs/gui.md"))
en = parse(os.path.join(root, "docs/en/gui.md"))
if zh[1] != en[1]:
    fail.append(f"docs/gui.md: 表格行数不一致 zh={zh[1]} en={en[1]}")
zh = parse(os.path.join(root, "docs/agents.md"))
en = parse(os.path.join(root, "docs/en/agents.md"))
if zh[1] != en[1]:
    fail.append(f"docs/agents.md: 表格行数不一致 zh={zh[1]} en={en[1]}")
zh = parse(os.path.join(root, "README.md"))
en = parse(os.path.join(root, "README.en.md"))
if zh[0] != en[0]:
    fail.append(f"README.md: 标题层级序列不一致（{first_diff(zh[0], en[0])}） zh={zh[0]} en={en[0]}")
if fail:
    sys.exit("；".join(fail))
print("OK")
PY
then
  ok "zh/en 文档结构同步（cli/gui/agents/README 标题层级序列 + gui/agents 表格行数）"
else
  bad "zh/en 文档结构不同步（cli/gui/agents/README 标题层级序列 / 表格行数）"
fi

# PK_CURL_BIN 测试钩子：故障表列的脚本清单必须与真正实现 hook 的脚本一致（漏列 install*.sh 会漂移）
say ""
say "== PK_CURL_BIN 支持清单与故障表同步"
if "$PY" - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def doc_line(rel):
    for l in open(os.path.join(root, rel), encoding='utf-8'):
        if 'PK_CURL_BIN' in l:
            return l
    sys.exit(f'{rel} 没有 PK_CURL_BIN 说明')
# zh：清单写在 PK_CURL_BIN 前的「（…，仅」括号里
zh_line = doc_line('docs/troubleshooting.md')
m = re.search(r'（([^（）]*\.sh[^（）]*)，仅', zh_line.split('PK_CURL_BIN', 1)[0])
if not m:
    sys.exit('无法定位 docs/troubleshooting.md 里 PK_CURL_BIN 前的脚本支持清单')
listed_zh = set(re.findall(r'[A-Za-z0-9_-]+\.sh', m.group(1)))
# en：清单写在「supported by … )」里（同一行两语种都验，防英文侧漂移）
en_line = doc_line('docs/en/troubleshooting.md')
m = re.search(r'supported by ([^)]*)\)', en_line)
if not m:
    sys.exit('无法定位 docs/en/troubleshooting.md 里 PK_CURL_BIN 的 supported by 脚本清单')
listed_en = set(re.findall(r'[A-Za-z0-9_-]+\.sh', m.group(1)))
impl = set()
for n in ('install.sh', 'install-gui.sh', 'release-gitee.sh', 'release-gui.sh', 'verify-release.sh'):
    body = open(os.path.join(root, 'scripts', n), encoding='utf-8').read()
    if 'pk-test-curl-hook-v1' in body and 'PK_CURL_BIN' in body:
        impl.add(n)
if listed_zh != impl:
    sys.exit(f'zh 故障表 PK_CURL_BIN 清单={sorted(listed_zh)} 实际实现={sorted(impl)}')
if listed_en != impl:
    sys.exit(f'en 故障表 PK_CURL_BIN 清单={sorted(listed_en)} 实际实现={sorted(impl)}')
print('OK')
PY
then
  ok "故障表 PK_CURL_BIN 支持清单与 zh/en 实现脚本一致（含 install.sh/install-gui.sh）"
else
  bad "故障表 PK_CURL_BIN 支持清单与 zh/en 实现脚本不一致"
fi

# 哈希工具执行失败/空输出必须显式报「执行失败/输出为空」而非被管道末端 cut 掩盖成「哈希不符」
say ""
say "== 哈希工具失败判别（sha256_of）"
mkdir -p "$WORK/shabin"
printf '#!/bin/sh\nexit 1\n' > "$WORK/shabin/shasum-fail"
printf '#!/bin/sh\n:\n' > "$WORK/shabin/shasum-empty"
chmod +x "$WORK/shabin/shasum-fail" "$WORK/shabin/shasum-empty"
: > "$WORK/sha-target"
check_sha_fn() { # $1=标签（已抽到 $WORK/sha_fn.sh）
  sf=$1
  if [ ! -s "$WORK/sha_fn.sh" ] || ! grep -qE '^sha256_of\(\)' "$WORK/sha_fn.sh"; then
    bad "${sf} sha256_of 抽取失败或为空（函数未定义）"
    return
  fi
  for mode in fail empty; do
    set +e
    out=$(FAKE_SHASUM="$WORK/shabin/shasum-$mode" SHA256SUM="$WORK/shabin/shasum-$mode" SHASUM="" CUTBIN=/usr/bin/cut sh -c '
      sysbin() { if [ "$1" = shasum ]; then printf "%s\n" "$FAKE_SHASUM"; else return 1; fi; }
      . "$1"
      sha256_of "$2"
    ' _ "$WORK/sha_fn.sh" "$WORK/sha-target" 2>"$WORK/sha.$sf.$mode.err")
    c=$?
    set -e
    if [ "$c" != "0" ] && [ -z "$out" ] && [ -s "$WORK/sha.$sf.$mode.err" ] \
       && ! grep -qF "校验失败" "$WORK/sha.$sf.$mode.err"; then
      ok "${sf} sha256_of 工具${mode}：非零退出 + 明确报错（不误报哈希不符）"
    else
      bad "${sf} sha256_of 工具${mode} 报错不对：exit=${c} out=${out} err=$(cat "$WORK/sha.$sf.$mode.err")"
    fi
  done
}
for sf in install.sh install-gui.sh mcp-smoke.sh verify-release.sh; do
  awk '/^sha256_of\(\)/,/^}/' "$ROOT/scripts/$sf" > "$WORK/sha_fn.sh"
  check_sha_fn "$sf"
done
awk '/^sha256_of\(\)/,/^}/' "$ROOT/packaging/setup-pk/publish.sh" > "$WORK/sha_fn.sh"
check_sha_fn "publish.sh"
awk '/^[[:space:]]*sha256_of\(\)/,/^[[:space:]]*}/' "$ROOT/.github/workflows/smoke.yml" | sed 's/^          //' > "$WORK/sha_fn.sh"
check_sha_fn "smoke.yml"

# 版本格式闸（ci.yml 1 处 + smoke.yml 4 处手抄）：行为等价断言（合法保留/非法拒绝或清空）
# 另单独抽取 smoke.yml 的 v 前缀闸（case "$v" in v[0-9]*)）断言：v1.2.3→1.2.3、无 v 前缀→清空
say ""
say "== workflow 版本格式闸（5 处）行为等价 + v 前缀闸"
if "$PY" - "$ROOT/.github/workflows/ci.yml" "$ROOT/.github/workflows/smoke.yml" <<'PY'
import os, pathlib, re, subprocess, sys, tempfile
def run_block(body, var, sample, tail):
    script = f"set -eu\n{var}='{sample}'\n{body}\n{tail}\n"
    fd, p = tempfile.mkstemp(suffix=".sh"); os.write(fd, script.encode()); os.close(fd)
    r = subprocess.run(["sh", p], capture_output=True, text=True)
    os.unlink(p)
    return r
blocks = []
vstrip = []
shblocks = []
for path in sys.argv[1:]:
    lines = pathlib.Path(path).read_text(encoding="utf-8").splitlines()
    # ci.yml 的内联 valid_ver() 函数体（白名单手抄副本）：与 sh 脚本副本跑同一样本集
    for k, l in enumerate(lines):
        if re.match(r"^\s*valid_ver\(\)\s*\{\s*$", l):
            m = k + 1
            while m < len(lines) and lines[m].strip() != "}":
                m += 1
            if m >= len(lines):
                sys.exit(f"{path}:{k+1} valid_ver() 未闭合")
            indent = len(l) - len(l.lstrip())
            body = "\n".join(x[indent:] if len(x) >= indent else x for x in lines[k:m+1])
            shblocks.append((f"{path}:{k+1}", body))
    i = 0
    while i < len(lines):
        if lines[i].strip() == "v_ok=0":
            j = i
            while j < len(lines) and 'v_ok" = 0' not in lines[j]:
                j += 1
            if j >= len(lines):
                sys.exit(f"{path}:{i+1} 版本闸未闭合")
            raw = lines[i:j+1]
            indent = len(raw[0]) - len(raw[0].lstrip())
            body = "\n".join(l[indent:] if len(l) >= indent else l for l in raw)
            m = re.search(r'case "\$([A-Za-z_][A-Za-z0-9_]*)" in', body)
            if not m:
                sys.exit(f"{path}:{i+1} 找不到版本闸变量")
            blocks.append((f"{path}:{i+1}", m.group(1), body))
            i = j
        elif lines[i].strip() == 'case "$v" in':
            # v 前缀闸：块体含 v[0-9]*) v="${v#v}"（其余 case "$v" in 都嵌套在 v_ok 块内，已被上面跳掉）
            j = i
            while j < len(lines) and lines[j].strip() != "esac":
                j += 1
            raw = lines[i:j+1]
            if any('v[0-9]*) v="${v#v}"' in l for l in raw):
                indent = len(raw[0]) - len(raw[0].lstrip())
                body = "\n".join(l[indent:] if len(l) >= indent else l for l in raw)
                vstrip.append((f"{path}:{i+1}", body))
            i = j
        i += 1
if len(blocks) != 5:
    sys.exit(f"版本闸手抄数变了：期望 5，实得 {len(blocks)}")
if len(vstrip) != 1:
    sys.exit(f"v 前缀闸手抄数变了：期望 1，实得 {len(vstrip)}")
if len(shblocks) != 1:
    sys.exit(f"ci.yml 内联 valid_ver() 副本数变了：期望 1，实得 {len(shblocks)}")
valid = ["1.2.3", "0.0.0", "10.20.30"]
# v1.2.3 归 v 前缀闸管（剥 v 后保留），不再塞进格式闸的 invalid 清单
invalid = ["", "1.2", "1.2.3.4", "1.2.3;x", "1..2", ".1.2", "1.2.", "1.2.3-rc1", "1.2 .3", ".", "..", "1. 2.3"]
for name, var, body in blocks:
    for sample in valid:
        r = run_block(body, var, sample, 'printf \'%s\' "$' + var + '"')
        if r.returncode != 0 or r.stdout != sample:
            sys.exit(f"{name} {var}={sample!r} 应保留，实际 rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
    for sample in invalid:
        r = run_block(body, var, sample, 'printf \'%s\' "$' + var + '"')
        if r.returncode == 0 and r.stdout != "":
            sys.exit(f"{name} {var}={sample!r} 应被拒/清空，实际 rc=0 out={r.stdout!r}")
for name, body in vstrip:
    for sample, want in [("v1.2.3", "1.2.3"), ("v0.0.0", "0.0.0"), ("1.2.3", ""), ("gui-v1.2.3", ""), ("v", "")]:
        r = run_block(body, "v", sample, 'printf \'%s\' "$v"')
        if r.returncode != 0 or r.stdout != want:
            sys.exit(f"{name} v={sample!r} 应得 {want!r}，实际 rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
for name, body in shblocks:
    fd, p = tempfile.mkstemp(suffix=".sh"); os.write(fd, (body + "\n").encode()); os.close(fd)
    for sample, want in [(x, 0) for x in valid] + [(x, 1) for x in invalid]:
        r = subprocess.run(["sh", "-c", '. "$1"; valid_ver "$2"', "_", p, sample], capture_output=True, text=True)
        if r.returncode != want:
            sys.exit(f"{name} valid_ver({sample!r}) 应返回 {want}，实际 {r.returncode} err={r.stderr[:200]}")
    os.unlink(p)
print(f"OK {len(blocks)} 处 v_ok + {len(vstrip)} 处 v 前缀闸 + {len(shblocks)} 处 valid_ver()")
PY
then
  ok "workflow 版本格式闸 5 处手抄行为一致 + v 前缀闸（v1.2.3→1.2.3、无 v 前缀→清空）+ ci.yml valid_ver() 与 sh 副本同判"

else
  bad "workflow 版本格式闸或 v 前缀闸行为不一致/手抄数变了"
fi

# 管道 SIGPIPE 防护（pipefail 下超长 tag / 多行 grep 不得杀死步骤）
say ""
say "== workflow 管道 SIGPIPE 防护（pipefail）"
if "$PY" - "$ROOT/.github/workflows/smoke.yml" "$ROOT/.github/workflows/gui-build.yml" "$WORK" <<'PY'
import os, pathlib, subprocess, sys
smoke, gui, work = sys.argv[1:4]
lines = pathlib.Path(smoke).read_text(encoding="utf-8").splitlines()
cand = [l.strip() for l in lines if l.strip().startswith('raw_show=')]
if len(cand) != 1:
    sys.exit(f"smoke.yml 应只有 1 行 raw_show 赋值，实得 {len(cand)}")
script = ("set -euo pipefail\n"
          "raw=$(head -c 200000 /dev/zero | tr '\\0' a)\n"
          + cand[0] + "\nprintf '%s' \"$raw_show\"\n")
r = subprocess.run(["bash", "-c", script], capture_output=True, text=True)
if r.returncode != 0 or len(r.stdout) != 40 or set(r.stdout) != {"a"}:
    sys.exit(f"smoke.yml raw_show 超长 tag 应截 40 字符且不被 SIGPIPE 杀死：rc={r.returncode} len={len(r.stdout)} err={r.stderr[:200]}")
lines = pathlib.Path(gui).read_text(encoding="utf-8").splitlines()
cand = [l.strip() for l in lines if l.strip().startswith('V=$(')]
if len(cand) != 1 or '|| true' not in cand[0]:
    sys.exit(f"gui-build.yml 版本管道应带 || true：{cand}")
d = os.path.join(work, "gui-pipe")
os.makedirs(os.path.join(d, "cmd", "pk-desktop"), exist_ok=True)
pathlib.Path(d, "cmd", "pk-desktop", "main.go").write_text(
    ''.join('guiVersion = "1.2.3"\n' for _ in range(20000)), encoding="utf-8")
r = subprocess.run(["bash", "-c", "set -euo pipefail\n" + cand[0] + "\nprintf '%s' \"$V\""],
                   cwd=d, capture_output=True, text=True)
if r.returncode != 0 or r.stdout != "1.2.3":
    sys.exit(f"gui-build.yml 版本管道 pipefail 下应成功：rc={r.returncode} out={r.stdout!r} err={r.stderr[:200]}")
print("OK")
PY
then
  ok "smoke raw_show / gui-build 版本管道在 pipefail 下超长/多行输入不崩（|| true 生效）"
else
  bad "workflow 管道 SIGPIPE 防护失败"
fi

# 各 sh 脚本 valid_ver 副本（scripts/*.sh 动态 glob 11 份 + packaging/setup-pk/publish.sh = 12 份；
# ci.yml 内联 valid_ver 由上方 workflow 版本闸 parity 分支覆盖）与 ps1 正则 / action.yml bash 正则必须同一样本集判定一致
# （防手抄副本漂移；action.yml 用 bash [[ =~ ]] 白名单、ps1 用 -notmatch 白名单）。
say ""
say "== 版本白名单 parity（sh 副本 + ps1 正则 + action.yml 正则）"
if "$PY" - "$ROOT" <<'PY'
import os, pathlib, re, subprocess, sys, tempfile
root = pathlib.Path(sys.argv[1])
scripts = [
    "scripts/build-site.sh", "scripts/gen-manifests.sh", "scripts/install-gui.sh", "scripts/install.sh",
    "scripts/mcp-smoke.sh", "scripts/release-gitee.sh", "scripts/release-github.sh", "scripts/release-gui.sh",
    "scripts/release-taps.sh", "scripts/sign-release.sh", "scripts/verify-release.sh",
    "packaging/setup-pk/publish.sh",
]
expected_sh = set(scripts) - {"packaging/setup-pk/publish.sh"}
found_sh = {
    str(p.relative_to(root))
    for p in sorted((root / "scripts").glob("*.sh"))
    if any(re.match(r"^valid_ver\(\)\s*\{", l) for l in p.read_text(encoding="utf-8").splitlines())
}
if found_sh != expected_sh:
    sys.exit(f"scripts/*.sh 里定义 valid_ver() 的脚本集合变了：实际 {sorted(found_sh)} / 列表 {sorted(expected_sh)}")
if not any(re.match(r"^valid_ver\(\)\s*\{", l) for l in (root / "packaging/setup-pk/publish.sh").read_text(encoding="utf-8").splitlines()):
    sys.exit("packaging/setup-pk/publish.sh 不再定义 valid_ver()，parity 列表需同步")
valid = ["1.2.3", "0.0.0", "10.20.30"]
invalid = ["", "1.2", "1.2.3.4", "1.2.3;x", "1..2", ".1.2", "1.2.", "v1.2.3", "1.2.3-rc1", "1.2 .3", "1. 2.3", "../1.2.3", ".", ".."]
for s in scripts:
    lines = (root / s).read_text(encoding="utf-8").splitlines()
    i = next((k for k, l in enumerate(lines) if re.match(r"^valid_ver\(\)\s*\{", l)), None)
    if i is None:
        sys.exit(f"{s}: 找不到 valid_ver()")
    j = next((k for k in range(i, len(lines)) if lines[k].rstrip() == "}"), None)
    if j is None:
        sys.exit(f"{s}: valid_ver() 未闭合")
    fd, p = tempfile.mkstemp(suffix=".sh"); os.write(fd, ("\n".join(lines[i:j+1]) + "\n").encode()); os.close(fd)
    for sample, want in [(x, 0) for x in valid] + [(x, 1) for x in invalid]:
        r = subprocess.run(["sh", "-c", '. "$1"; valid_ver "$2"', "_", p, sample], capture_output=True, text=True)
        if r.returncode != want:
            sys.exit(f"{s} valid_ver({sample!r}) 应返回 {want}，实际 {r.returncode}")
    os.unlink(p)

# ps1 正则（install.ps1 / install-gui.ps1）：\z 严格锚定，改成 $ 会放过末尾换行绕过
ps1_files = ["scripts/install.ps1", "scripts/install-gui.ps1"]
ps1_samples = [(x, True) for x in valid] + [(x, False) for x in invalid] + [("1.2.3\n", False)]
for s in ps1_files:
    pats = re.findall(r"-notmatch '([^']+)'", (root / s).read_text(encoding="utf-8"))
    ver_pats = [p for p in pats if p.startswith("^[0-9]")]
    if len(ver_pats) != 1:
        sys.exit(f"{s}: 版本白名单正则应恰好 1 处，实得 {ver_pats}")
    pat = ver_pats[0].replace("\\z", "\\Z")
    for sample, want in ps1_samples:
        got = re.match(pat, sample) is not None
        if got != want:
            sys.exit(f"{s} 版本正则对 {sample!r} 应 {want}，实际 {got}（pattern={ver_pats[0]}）")

# action.yml bash 正则（paths / install 多处手抄均为同一 ^...$ 白名单）
act_files = [".github/actions/setup-pk/action.yml", "packaging/setup-pk/action.yml"]
for act_rel in act_files:
    act = (root / act_rel).read_text(encoding="utf-8")
    act_pats = set(re.findall(r'\[\[ "\$ver" =~ ([^ ]+) \]\]', act))
    if len(act_pats) != 1:
        sys.exit(f"{act_rel} 的 version 白名单正则应唯一，实得 {act_pats}")
    act_pat = act_pats.pop()
    for sample, want in [(x, True) for x in valid] + [(x, False) for x in invalid]:
        r = subprocess.run(["bash", "-c", '[[ "$1" =~ $2 ]]', "_", sample, act_pat], capture_output=True, text=True)
        got = r.returncode == 0
        if got != want:
            sys.exit(f"{act_rel} 正则对 {sample!r} 应 {want}，实际 {got}（pattern={act_pat}）")

print(f"OK {len(scripts)} sh + {len(ps1_files)} ps1 + {len(act_files)} action.yml")
PY
then
  ok "12 个 sh 副本 + 2 份 ps1 正则 + 2 份 setup-pk action.yml bash 正则对同一样本集判定一致"
else
  bad "版本白名单 parity 漂移（sh 副本 / ps1 正则 / action.yml 正则）"
fi

# 固定系统目录白名单是多处手抄副本（sign.sh / secrets.sh / install*.sh / test-installers / workflow）；
# 另假 PATH 工具清单必须覆盖所有脚本 sysbin 解析到的工具名 —— 两处 parity 防新增/修改后静默漂移。
say ""
say "== 固定系统目录白名单 / 假 PATH 工具清单 parity"
if "$PY" - "$ROOT" <<'PY'
import os, pathlib, re, sys
root = pathlib.Path(sys.argv[1])
def text(rel):
    return (root / rel).read_text(encoding="utf-8")
def one(rel, pat):
    m = re.search(pat, text(rel))
    if not m:
        sys.exit(f"{rel}: 找不到固定目录白名单（pattern={pat!r}）")
    return m.group(1).split()
def sysbin_dirs(rel):
    m = re.search(r'^SYBIN_DIRS="([^"]+)"$', text(rel), re.M)
    if not m:
        sys.exit(f"{rel}: 找不到 SYBIN_DIRS 定义")
    src = text(rel)
    if "for d in $SYBIN_DIRS; do" not in src and 'while [ -n "$_sb_rest" ]; do' not in src:
        sys.exit(f"{rel}: sysbin 未用 $SYBIN_DIRS 扫描")
    return m.group(1).split()
# 五目录基准从 sign.sh 的 SYBIN_DIRS 派生（唯一口径），不再在本测试里手抄
canon = sysbin_dirs("scripts/lib/sign.sh")
def ps_dirs(rel):
    m = re.search(r"foreach \(\$d in @\(([^)]*)\)", text(rel))
    if not m:
        sys.exit(f"{rel}: 找不到固定目录白名单")
    return re.findall(r"'([^']+)'", m.group(1))
def go_roots():
    rel = "cmd/pk-desktop/internal/update/apply.go"
    m = re.search(r"return \[\]string\{([^}]*)\}", text(rel))
    if not m:
        sys.exit(f"{rel}: 找不到 ssh-keygen 白名单")
    out = []
    for a, b in re.findall(r'"([^"]+)"|`([^`]+)`', m.group(1)):
        v = a or b
        if v.lower().startswith("c:\\windows\\system32\\openssh") or v.lower().startswith("c:\\windows\\sysnative\\openssh"):
            out.append("/c/Windows/System32/OpenSSH")
        else:
            out.append(os.path.dirname(v))
    return out
checks = {
    "scripts/lib/sign.sh": lambda: sysbin_dirs("scripts/lib/sign.sh"),
    "scripts/install-gui.sh": lambda: sysbin_dirs("scripts/install-gui.sh"),
    "scripts/lib/secrets.sh": lambda: sysbin_dirs("scripts/lib/secrets.sh"),
    "scripts/install.sh": lambda: sysbin_dirs("scripts/install.sh"),
    "scripts/install.ps1": lambda: ps_dirs("scripts/install.ps1"),
    "scripts/install-gui.ps1": lambda: ps_dirs("scripts/install-gui.ps1"),
    "scripts/test-installers.sh": lambda: text("scripts/test-installers.sh").split('SYS_DIRS="', 1)[1].split('"', 1)[0].split(),
    ".github/workflows/script-test.yml": lambda: one(".github/workflows/script-test.yml", r"for d in ([^;]+); do"),
}
for rel, fn in checks.items():
    got = fn()
    if got != canon:
        sys.exit(f"{rel}: 固定目录白名单 {got} != 共享五目录 {canon}")
go = go_roots()
if set(go) != set(canon):
    sys.exit(f"cmd/pk-desktop/internal/update/apply.go: ssh-keygen 白名单 {go} != 共享五目录 {canon}")
smoke = one(".github/workflows/smoke.yml", r"sysbin\(\) \{ for d in ([^;]+); do")
if smoke != ["/c/Windows/System32", "/c/Windows/System32/OpenSSH", "/usr/bin", "/bin", "/sbin", "/usr/sbin"]:
    sys.exit(f"smoke.yml sysbin 目录 {smoke} 与共享五目录 + System32 前置不一致")
used = set()
for p in list((root / "scripts").glob("*.sh")) + list((root / "scripts" / "lib").glob("*.sh")) + [root / "packaging" / "setup-pk" / "publish.sh"]:
    if p.name == "test-installers.sh":
        continue
    src = p.read_text(encoding="utf-8")
    for name in re.findall(r"sysbin\s+([A-Za-z][A-Za-z0-9_-]*)", src):
        used.add(name)
    # 动态调用（secrets.sh 的 _secrets_tool <名>）按字面实参计入，防新增工具漏列
    for name in re.findall(r"_secrets_tool\s+([A-Za-z][A-Za-z0-9_-]*)", src):
        used.add(name)
# workflow / composite action 里内嵌脚本的 sysbin 调用同样计入（smoke.yml 等直接调 sysbin 解析工具）；
# 含 workflows 下 *.yaml 与对外发布的 packaging/setup-pk/action.yml（防新调用绕过假 PATH 工具清单）
for p in (list((root / ".github" / "workflows").glob("*.yml")) + list((root / ".github" / "workflows").glob("*.yaml"))
          + list((root / ".github" / "actions").glob("*/action.yml")) + list((root / ".github" / "actions").glob("*/action.yaml"))
          + [root / "packaging" / "setup-pk" / "action.yml"]):
    src = p.read_text(encoding="utf-8")
    for name in re.findall(r"sysbin\s+([A-Za-z][A-Za-z0-9_-]*)", src):
        used.add(name)
ti = text("scripts/test-installers.sh")
def fake_list(anchor):
    if anchor not in ti:
        sys.exit(f"假 PATH 工具清单找不到锚点：{anchor!r}")
    m = re.search(r"for t in ([^;]+); do", ti[ti.index(anchor):])
    if not m:
        sys.exit(f"假 PATH 工具清单锚点后没有 for t in：{anchor!r}")
    return set(m.group(1).split())
# 两个假目录各自独立校验（不能互相兜底）：make_fake_hijack_bin 含 ssh-keygen 与两份哈希工具
hijack = fake_list("# 假 PATH 工具（判别性劫持用例用）") | fake_list("解包器 / 文本工具假工具") | {"ssh-keygen"}
rlfake = fake_list('RLFAKE="$WORK/release-fakebin"')
for label, got in (("make_fake_hijack_bin", hijack), ("RLFAKE", rlfake)):
    missing = sorted(used - got)
    if missing:
        sys.exit(f"{label} 假 PATH 工具清单漏了脚本 sysbin 会用到的工具：{missing}")
print("OK")
PY
then
  ok "固定系统目录白名单 9 处副本（含 ps1 两处 + Go apply.go）一致；假 PATH 工具清单覆盖全部脚本 sysbin 工具"
else
  bad "固定系统目录白名单或假 PATH 工具清单漂移"
fi

# script-test.yml 触发路径 / Windows Go 单测覆盖（防新用例被 paths 白名单静默跳过）
say ""
say "== script-test.yml 触发路径与 Windows Go 单测"
if "$PY" - "$ROOT/.github/workflows/script-test.yml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
required = {
    ".github/workflows/ci.yml", ".github/workflows/smoke.yml", ".github/workflows/script-test.yml",
    ".github/actions/setup-pk/action.yml", ".github/workflows/gui-build.yml",
    "cmd/pk/**", "cmd/pk-mcp/**",
    "cmd/pk-desktop/go.mod", "cmd/pk-desktop/go.sum", "cmd/pk-desktop/main.go",
    "cmd/pk-desktop/internal/autostart/**", "cmd/pk-desktop/internal/pkcli/**",
    "cmd/pk-desktop/internal/update/**",
    "go.mod", "go.sum", "internal/**",
    "docs/troubleshooting.md", "docs/en/troubleshooting.md",
    "packaging/setup-pk/action.yml", "packaging/setup-pk/publish.sh",
    "packaging/setup-pk/examples/self-test.yml", "packaging/setup-pk/README.md",
    "tools/keys-sync.sh",
    "scripts/build-site.sh", "scripts/gen-manifests.sh",
    "scripts/install-gui.ps1", "scripts/install-gui.sh", "scripts/install.ps1", "scripts/install.sh",
    "scripts/latest", "scripts/latest-gui",
    "scripts/lib/secrets.sh", "scripts/lib/sign.sh",
    "scripts/mcp-smoke.sh", "scripts/release-gitee.sh", "scripts/release-github.sh",
    "scripts/release-gui.sh", "scripts/release-taps.sh",
    "scripts/sign-release.sh", "scripts/test-installers.sh", "scripts/verify-release.sh",
}
for block in ("push", "pull_request"):
    m = re.search(r"^  " + block + r":\n(.*?)(?=^  [a-z_]+:|\Z)", text, re.S | re.M)
    if not m:
        sys.exit(f"找不到 {block} 块")
    pm = re.search(r"    paths:\n((?:      - .*\n)+)", m.group(1))
    if not pm:
        sys.exit(f"{block} 缺 paths")
    got = set(re.findall(r"- '([^']+)'", pm.group(1)))
    missing = sorted(required - got)
    if missing:
        sys.exit(f"{block}.paths 缺触发路径：{missing}")
sh = re.search(r"^  installers-sh:\n(.*?)(?=^  [a-z_]+:|\Z)", text, re.S | re.M)
if not sh or "sh scripts/test-installers.sh" not in sh.group(1) or "PK_FORCE_SH: '1'" not in sh.group(1):
    sys.exit("installers-sh job 未跑 sh scripts/test-installers.sh 或未设 PK_FORCE_SH=1")
win = re.search(r"^  installers-ps1:\n(.*?)(?=^  [a-z_]+:|\Z)", text, re.S | re.M)
if not win:
    sys.exit("找不到 installers-ps1 job")
win_body = win.group(1)
we = [pkg for pkg in ("./internal/env/...", "./internal/store/...", "./cmd/pk-mcp/...", "./cmd/pk/...",
                     "./internal/autostart/...", "./internal/pkcli/...", "./internal/update/...") if pkg not in win_body]
if we:
    sys.exit(f"installers-ps1 未跑全部 Windows Go 单测包：缺 {we}")
if "sh scripts/test-installers.sh" not in win_body or "PK_FORCE_PS1: '1'" not in win_body:
    sys.exit("installers-ps1 job 未跑 sh scripts/test-installers.sh 或未设 PK_FORCE_PS1=1")
print("OK")
PY
then
  ok "script-test.yml push/pull_request 触发路径含测试实读清单与 Go 源码；两个 job 均调用 test-installers.sh 且覆盖 7 个 Windows Go 包"
else
  bad "script-test.yml 触发路径或 job 守卫不全"
fi

# setup-pk action.yml：下游统一引用校验后的 outputs.version + 版本白名单负向
say ""
say "== setup-pk action.yml 版本输出链路"
if "$PY" - "$ROOT/packaging/setup-pk/action.yml" "$WORK" <<'PY'
import os, pathlib, subprocess, sys
path, work = sys.argv[1], sys.argv[2]
lines = pathlib.Path(path).read_text(encoding="utf-8").splitlines()
text = "\n".join(lines)
start_down = next(i for i, l in enumerate(lines) if l.strip() == "- name: 缓存 PK_CACHE")
down = "\n".join(lines[start_down:])
if text.count("inputs.version") != 1:
    sys.exit(f"原始 inputs.version 应只在解析步骤引用 1 次，实际 {text.count('inputs.version')}")
# 输出映射：pk-version 必须来自校验后的 steps.install.outputs.version（self-test install-dir-space 靠它）
if "pk-version:" not in text or "value: ${{ steps.install.outputs.version }}" not in text:
    sys.exit("packaging/setup-pk/action.yml 的 pk-version 输出未绑定 steps.install.outputs.version")
if "inputs.version" in down or "INPUT_VERSION" in down:
    sys.exit("下游仍在重读原始 inputs.version/INPUT_VERSION")
if down.count("steps.paths.outputs.version") < 4:
    sys.exit(f"下游引用 outputs.version 不足：{down.count('steps.paths.outputs.version')}")
def block_after(marker):
    i = next(i for i, l in enumerate(lines) if l.strip() == marker)
    j = next(j for j in range(i, len(lines)) if lines[j].strip() == "run: |")
    indent = len(lines[j]) - len(lines[j].lstrip())
    out = []
    for l in lines[j+1:]:
        if l.strip() and (len(l) - len(l.lstrip())) <= indent:
            break
        out.append(l[indent+2:] if len(l) >= indent+2 else "")
    return "\n".join(out) + "\n"
gate = os.path.join(work, "action_paths_gate.sh")
pathlib.Path(gate).write_text(block_after("id: paths"), encoding="utf-8")
gho = os.path.join(work, "action_gh_output")
rt = os.path.join(work, "rt"); os.makedirs(rt, exist_ok=True)
env = dict(os.environ, GITHUB_OUTPUT=gho,
           RUNNER_TOOL_CACHE=os.path.join(work, "rtc"), RUNNER_TEMP=rt)
for bad in ("1.2", "1.2.3-rc1", "1.2.3;x", ""):
    # 解析步骤脚本用 [[ =~ ]]（bash 语法）：必须用 bash 跑，dash 下会把任意输入都判成 exit 2
    r = subprocess.run(["bash", gate], env=dict(env, INPUT_VERSION=bad), capture_output=True, text=True)
    if r.returncode != 2 or "X.Y.Z" not in (r.stderr + r.stdout):
        sys.exit(f"version={bad!r} 应 exit 2 且报 X.Y.Z：rc={r.returncode} out={r.stderr}{r.stdout}")
# 区分「传了 v 剥完为空」与「没传且 latest 缺失」：前者不得报成后者
pathlib.Path(gho).write_text("", encoding="utf-8")
r = subprocess.run(["bash", gate], env=dict(env, INPUT_VERSION="v"), capture_output=True, text=True)
if r.returncode != 2 or "INPUT_VERSION" not in (r.stderr + r.stdout) or "不能为空" in (r.stderr + r.stdout):
    sys.exit(f"INPUT_VERSION=v 应单独报剥 v 后为空：rc={r.returncode} out={r.stderr}{r.stdout}")
# GITHUB_OUTPUT 注入防线：install-dir 含换行/控制字符必须 exit 2，不得写进输出
r = subprocess.run(["bash", gate], env=dict(env, INPUT_VERSION="1.2.3", INPUT_DIR="bad\ndir"), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout):
    sys.exit(f"install-dir 含换行应 exit 2 且报控制字符：rc={r.returncode} out={r.stderr}{r.stdout}")
r = subprocess.run(["bash", gate], env=dict(env, INPUT_VERSION="1.2.3", INPUT_CACHE_DIR="bad\ncache"), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout):
    sys.exit(f"INPUT_CACHE_DIR 含换行应 exit 2 且报控制字符：rc={r.returncode} out={r.stderr}{r.stdout}")
pathlib.Path(gho).write_text("", encoding="utf-8")
r = subprocess.run(["bash", gate], env=dict(env, INPUT_VERSION="v1.2.3"), capture_output=True, text=True)
if r.returncode != 0:
    sys.exit(f"合法 version exit={r.returncode} err={r.stderr}")
got = dict(l.split("=", 1) for l in pathlib.Path(gho).read_text(encoding="utf-8").splitlines() if "=" in l)
if got.get("version") != "1.2.3":
    sys.exit(f"GITHUB_OUTPUT version 不对：{got}")
# 下载校验步骤：installer-sha256 内部空白不得被 tr -d 洗成合法哈希；不匹配/大小写归一
fb = os.path.join(work, "act-fakebin"); os.makedirs(fb, exist_ok=True)
with open(os.path.join(fb, "curl"), "w", encoding="utf-8") as f:
    f.write("#!/bin/sh\nout=\"\"; while [ $# -gt 0 ]; do case \"$1\" in -o) out=\"$2\"; shift 2;; *) shift;; esac; done; printf 'fake-install\\n' > \"$out\"\n")
with open(os.path.join(fb, "shasum"), "w", encoding="utf-8") as f:
    f.write("#!/bin/sh\nprintf '%s  dummy\\n' '" + "a"*64 + "'\n")
for fn in ("curl", "shasum"):
    os.chmod(os.path.join(fb, fn), 0o755)
dl = os.path.join(work, "action_download_check.sh")
pathlib.Path(dl).write_text(block_after("- name: 下载并校验安装脚本"), encoding="utf-8")
env_dl = dict(env, PATH=fb + os.pathsep + env.get("PATH", ""), VER="1.2.3")
r = subprocess.run(["bash", dl], env=dict(env_dl, INPUT_SHA="A"*64), capture_output=True, text=True)
if r.returncode != 0:
    sys.exit(f"download 合法 sha（大写归一）应 exit 0：rc={r.returncode} out={r.stderr}{r.stdout}")
r = subprocess.run(["bash", dl], env=dict(env_dl, INPUT_SHA="a"*32 + " " + "a"*32), capture_output=True, text=True)
if r.returncode != 4 or "64 位十六进制" not in (r.stderr + r.stdout):
    sys.exit(f"installer-sha256 含内部空白应 exit 4 且报非法：rc={r.returncode} out={r.stderr}{r.stdout}")
r = subprocess.run(["bash", dl], env=dict(env_dl, INPUT_SHA="b"*64), capture_output=True, text=True)
if r.returncode != 4 or "sha256 不符" not in (r.stderr + r.stdout):
    sys.exit(f"installer-sha256 不匹配应 exit 4：rc={r.returncode} out={r.stderr}{r.stdout}")
# 下载 install.sh 的 404/410 与网络失败分支：假 curl 返回 404/500/连接失败，均 exit 3 且文案分流正确
for tag, body, rc, want in [
    ("404", "printf 404; exit 22", 22, "tag v1.2.3 上没有 scripts/install.sh（HTTP 404）"),
    ("500", "printf 500; exit 22", 22, "下载 scripts/install.sh 失败（网络/HTTP 500，curl rc=22）"),
    ("net", "exit 7", 7, "下载 scripts/install.sh 失败（网络/HTTP 000，curl rc=7）"),
]:
    fbn = os.path.join(work, f"act-fakebin-{tag}"); os.makedirs(fbn, exist_ok=True)
    with open(os.path.join(fbn, "curl"), "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\n" + body + "\n")
    os.chmod(os.path.join(fbn, "curl"), 0o755)
    r = subprocess.run(["bash", dl], env=dict(env_dl, PATH=fbn + os.pathsep + env.get("PATH", ""), INPUT_SHA="a"*64),
                       capture_output=True, text=True)
    msg = r.stderr + r.stdout
    if r.returncode != 3 or want not in msg or "sha256" in msg:
        sys.exit(f"下载 install.sh {tag} 应 exit 3 且报 {want!r}：rc={r.returncode} out={msg}")
# 安装步骤：含空格 install-dir 不得被拆参；pk --version 多行输出不得注入 GITHUB_OUTPUT
ist = os.path.join(work, "action_install_step.sh")
pathlib.Path(ist).write_text(block_after("id: install"), encoding="utf-8")
installer = os.path.join(rt, "pk-install.sh")
with open(installer, "w", encoding="utf-8") as f:
    f.write("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$RUNNER_TEMP/args.log\"\n")
bindir = os.path.join(work, "pk bin with spaces"); os.makedirs(bindir, exist_ok=True)
pk = os.path.join(bindir, "pk")
def write_pk(body):
    with open(pk, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(pk, 0o755)
write_pk("echo 'packnest v1.2.3 (go1.27.4, linux/amd64)'\n")
gpath = os.path.join(work, "act_gh_path"); gout = os.path.join(work, "act_gh_output2")
for p in (gpath, gout): pathlib.Path(p).write_text("", encoding="utf-8")
env_in = dict(env, GITHUB_PATH=gpath, GITHUB_OUTPUT=gout, VER="1.2.3", BIN=bindir, INPUT_SKIP_VERIFY="true")
r = subprocess.run(["bash", ist], env=env_in, capture_output=True, text=True)
if r.returncode != 0:
    sys.exit(f"安装步骤应 exit 0：rc={r.returncode} out={r.stderr}{r.stdout}")
args = pathlib.Path(os.path.join(rt, "args.log")).read_text(encoding="utf-8").splitlines()
if args != ["--version", "1.2.3", "--dir", bindir, "--skip-verify"]:
    sys.exit(f"含空格 install-dir 参数被拆分/顺序不对：{args}")
if pathlib.Path(gpath).read_text(encoding="utf-8").splitlines() != [bindir]:
    sys.exit("GITHUB_PATH 未单行写入含空格 BIN")
if pathlib.Path(gout).read_text(encoding="utf-8").splitlines() != ["version=1.2.3"]:
    sys.exit(f"GITHUB_OUTPUT version 不对：{pathlib.Path(gout).read_text(encoding='utf-8')!r}")
# skip-verify=false 时不得透传 --skip-verify
pathlib.Path(rt, "args.log").write_text("", encoding="utf-8")
r = subprocess.run(["bash", ist], env=dict(env_in, INPUT_SKIP_VERIFY="false"), capture_output=True, text=True)
args = pathlib.Path(os.path.join(rt, "args.log")).read_text(encoding="utf-8").splitlines()
if r.returncode != 0 or args != ["--version", "1.2.3", "--dir", bindir]:
    sys.exit(f"INPUT_SKIP_VERIFY=false 不应带 --skip-verify：rc={r.returncode} args={args} out={r.stderr}{r.stdout}")
write_pk("printf 'packnest v1.2.3 (go)\\nversion=evil\\n'\n")
pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", ist], env=env_in, capture_output=True, text=True)
if r.returncode == 0 or "version=evil" in pathlib.Path(gout).read_text(encoding="utf-8") or "多行" not in (r.stderr + r.stdout):
    sys.exit(f"pk --version 多行输出应拒绝且不得注入 GITHUB_OUTPUT：rc={r.returncode} out={r.stderr}{r.stdout} gout={pathlib.Path(gout).read_text(encoding='utf-8')!r}")
# 空输出/裸 vX.Y.Z/不可识别版本行分支
write_pk("echo v1.2.3\n")
pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", ist], env=env_in, capture_output=True, text=True)
if r.returncode != 0 or "version=1.2.3" not in pathlib.Path(gout).read_text(encoding="utf-8"):
    sys.exit(f"pk --version 裸 v1.2.3 分支失败：rc={r.returncode} gout={pathlib.Path(gout).read_text(encoding='utf-8')!r}")
write_pk("echo not-a-version\n")
pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", ist], env=env_in, capture_output=True, text=True)
if r.returncode != 3 or "X.Y.Z" not in (r.stderr + r.stdout) or pathlib.Path(gout).read_text(encoding="utf-8") != "":
    sys.exit(f"pk --version 不可识别应 exit 3 且不写输出：rc={r.returncode} out={r.stderr}{r.stdout}")
write_pk(":\n")
pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", ist], env=env_in, capture_output=True, text=True)
if r.returncode != 3 or "没有输出" not in (r.stderr + r.stdout):
    sys.exit(f"pk --version 空输出应单独报没有输出：rc={r.returncode} out={r.stderr}{r.stdout}")
# 按 pk.toml 装工具链步骤：pk.lock -> --frozen / 仅 pk.toml -> 无参数 / 都无 -> 跳过提示
tchain = os.path.join(work, "action_toolchain_step.sh")
pathlib.Path(tchain).write_text(block_after("- name: 按 pk.toml 装工具链"), encoding="utf-8")
fb2 = os.path.join(work, "act-fakebin2"); os.makedirs(fb2, exist_ok=True)
pklog = os.path.join(work, "tchain_args.log")
with open(os.path.join(fb2, "pk"), "w", encoding="utf-8") as f:
    f.write("#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$PKLOG\"\n")
os.chmod(os.path.join(fb2, "pk"), 0o755)
tc = os.path.join(work, "toolchain-cwd"); os.makedirs(tc, exist_ok=True)
env_tc = dict(env, PATH=fb2 + os.pathsep + env.get("PATH", ""), PKLOG=pklog)
pathlib.Path(tc, "pk.lock").write_text("", encoding="utf-8")
pathlib.Path(tc, "pk.toml").write_text("", encoding="utf-8")
r = subprocess.run(["bash", tchain], env=env_tc, cwd=tc, capture_output=True, text=True)
if r.returncode != 0 or pathlib.Path(pklog).read_text(encoding="utf-8").splitlines() != ["install --frozen"]:
    sys.exit(f"pk.lock 应走 pk install --frozen：rc={r.returncode} out={r.stderr}{r.stdout}")
os.remove(os.path.join(tc, "pk.lock")); pathlib.Path(pklog).write_text("", encoding="utf-8")
r = subprocess.run(["bash", tchain], env=env_tc, cwd=tc, capture_output=True, text=True)
if r.returncode != 0 or pathlib.Path(pklog).read_text(encoding="utf-8").splitlines() != ["install"]:
    sys.exit(f"仅 pk.toml 应走 pk install：rc={r.returncode} out={r.stderr}{r.stdout}")
os.remove(os.path.join(tc, "pk.toml")); pathlib.Path(pklog).write_text("", encoding="utf-8")
r = subprocess.run(["bash", tchain], env=env_tc, cwd=tc, capture_output=True, text=True)
if r.returncode != 0 or "跳过" not in (r.stderr + r.stdout) or pathlib.Path(pklog).read_text(encoding="utf-8") != "":
    sys.exit(f"无 pk.toml/pk.lock 应跳过：rc={r.returncode} out={r.stderr}{r.stdout}")
print("OK")
PY
then
  ok "setup-pk action.yml 下游统一用 outputs.version；版本/installer-sha256/含空格 install-dir/GITHUB_OUTPUT 注入均有回归"
else
  bad "setup-pk action.yml 校验/参数拼接/输出注入回归失败"
fi
if "$PY" - "$ROOT/packaging/setup-pk/examples/self-test.yml" "$ROOT/packaging/setup-pk/publish.sh" <<'PY'
import pathlib, re, sys
ym = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
pub = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
m = re.search(r"^jobs:\n(.*?)(?=^\S|\Z)", ym, re.S | re.M)
if not m:
    sys.exit("self-test.yml 找不到 jobs 块")
jobs = re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", m.group(1), re.M)
want = {"version-gate-negative", "cold", "warm", "sha256-gate-negative", "install-dir-space"}
if set(jobs) != want:
    sys.exit(f"self-test.yml job 集合不符：{sorted(jobs)}")
for j in sorted(want):
    if j not in pub:
        sys.exit(f"publish.sh 的 DoD 文案漏列 job：{j}")
if "五个 job" not in pub:
    sys.exit("publish.sh DoD 未写五个 job")
# 新增自测用例的接线不能漂：install-dir-space 读 pk-version 输出；version-gate-negative 正/负对照都在
if "steps.pk.outputs.pk-version" not in ym:
    sys.exit("self-test.yml install-dir-space 未引用 steps.pk.outputs.pk-version")
if "INPUT_VERSION=1.2 " not in ym or "INPUT_VERSION=v1.2.3" not in ym:
    sys.exit("self-test.yml version-gate-negative 缺少负向/正向对照")
print("OK")
PY
then
  ok "publish.sh DoD 与 self-test.yml 五个 job 名称一致"
else
  bad "publish.sh DoD / self-test.yml job 列表漂移"
fi

# .github/actions/setup-pk/action.yml：latest trim-only / GITHUB_OUTPUT/PATH 注入 / pk --version --json 多行过滤
say ""
say "== .github/actions/setup-pk/action.yml 输出注入与版本解析"
if "$PY" - "$ROOT/.github/actions/setup-pk/action.yml" "$WORK" <<'PY'
import os, pathlib, subprocess, sys
path, work = sys.argv[1], sys.argv[2]
lines = pathlib.Path(path).read_text(encoding="utf-8").splitlines()
def block_after(marker):
    i = next(i for i, l in enumerate(lines) if l.strip() == marker)
    j = next(j for j in range(i, len(lines)) if lines[j].strip() == "run: |")
    indent = len(lines[j]) - len(lines[j].lstrip())
    out = []
    for l in lines[j+1:]:
        if l.strip() and (len(l) - len(l.lstrip())) <= indent:
            break
        out.append(l[indent+2:] if len(l) >= indent+2 else "")
    return "\n".join(out) + "\n"
repo = os.path.join(work, "gha-repo")
act = os.path.join(repo, ".github", "actions", "setup-pk")
os.makedirs(os.path.join(repo, "scripts"), exist_ok=True)
os.makedirs(act, exist_ok=True)
paths = os.path.join(work, "gha_paths.sh")
pathlib.Path(paths).write_text(block_after("id: paths"), encoding="utf-8")
latest = os.path.join(repo, "scripts", "latest")
gho = os.path.join(work, "gha_out"); ghe = os.path.join(work, "gha_env")
rt = os.path.join(work, "gha_rt"); os.makedirs(rt, exist_ok=True)
env = dict(os.environ, GITHUB_ACTION_PATH=act, GITHUB_OUTPUT=gho, GITHUB_ENV=ghe,
           RUNNER_TEMP=rt, RUNNER_TOOL_CACHE=os.path.join(work, "rtc"))
# latest 含内部空白不得被删字符洗成合法版本
pathlib.Path(latest).write_text("1. 2.3\n", encoding="utf-8")
r = subprocess.run(["bash", paths], env=env, capture_output=True, text=True)
if r.returncode != 2 or "X.Y.Z" not in (r.stderr + r.stdout):
    sys.exit(f"setup-pk latest 含内部空白应 exit 2 且报 X.Y.Z：rc={r.returncode} out={r.stderr}{r.stdout}")
pathlib.Path(latest).write_text("", encoding="utf-8")
r = subprocess.run(["bash", paths], env=dict(env, INPUT_VERSION=""), capture_output=True, text=True)
if r.returncode != 2 or "scripts/latest 缺失或为空" not in (r.stderr + r.stdout):
    sys.exit(f"setup-pk 空 latest 应单独报 missing/empty：rc={r.returncode} out={r.stderr}{r.stdout}")
# INPUT_VERSION='v'：剥掉 v 前缀后为空，报错必须指向 INPUT_VERSION，不得误称「未传 INPUT_VERSION 且 scripts/latest...」
pathlib.Path(latest).write_text("1.2.3\n", encoding="utf-8")
r = subprocess.run(["bash", paths], env=dict(env, INPUT_VERSION="v"), capture_output=True, text=True)
_vmsg = r.stderr + r.stdout
if r.returncode != 2 or "INPUT_VERSION" not in _vmsg or "未传 INPUT_VERSION" in _vmsg or "scripts/latest" in _vmsg:
    sys.exit(f"setup-pk INPUT_VERSION=v 应单独报剥掉 v 前缀为空：rc={r.returncode} out={_vmsg}")
pathlib.Path(latest).write_text("1.2.3\nevil\n", encoding="utf-8")
r = subprocess.run(["bash", paths], env=dict(env, INPUT_VERSION=""), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout) or "evil" in (r.stderr + r.stdout):
    sys.exit(f"setup-pk version 含换行应拒绝且不回显原值：rc={r.returncode} out={r.stderr}{r.stdout}")
pathlib.Path(latest).write_text("1.2.3\n", encoding="utf-8")
pathlib.Path(gho).write_text("", encoding="utf-8"); pathlib.Path(ghe).write_text("", encoding="utf-8")
r = subprocess.run(["bash", paths], env=env, capture_output=True, text=True)
if r.returncode != 0 or "version=1.2.3" not in pathlib.Path(gho).read_text(encoding="utf-8"):
    sys.exit(f"setup-pk latest trim 正向失败：rc={r.returncode} out={r.stderr}{r.stdout} gho={pathlib.Path(gho).read_text(encoding='utf-8')!r}")
# install-dir / PK_ROOT 含换行：不得写入 GITHUB_OUTPUT/GITHUB_ENV
r = subprocess.run(["bash", paths], env=dict(env, INPUT_VERSION="1.2.3", INPUT_DIR="bad\ndir"), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout):
    sys.exit(f"setup-pk install-dir 含换行应 exit 2：rc={r.returncode} out={r.stderr}{r.stdout}")
r = subprocess.run(["bash", paths], env=dict(env, INPUT_VERSION="1.2.3", PK_ROOT="bad\nroot"), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout):
    sys.exit(f"setup-pk PK_ROOT 含换行应 exit 2：rc={r.returncode} out={r.stderr}{r.stdout}")
# install 步骤：BIN_DIR 注入拒绝 + pk --version --json 多行/非法版本不得写入 GITHUB_OUTPUT
inst = os.path.join(work, "gha_install.sh")
pathlib.Path(inst).write_text(block_after("id: install"), encoding="utf-8")
installer = os.path.join(repo, "scripts", "install.sh")
pathlib.Path(installer).write_text("#!/bin/sh\nexit 0\n", encoding="utf-8"); os.chmod(installer, 0o755)
bindir = os.path.join(work, "gha bin spaces"); os.makedirs(bindir, exist_ok=True)
pk = os.path.join(bindir, "pk")
def write_pk(json_body):
    body = "#!/bin/sh\ncase \"$*\" in *--json*) printf '%s' '" + json_body + "' ;; *) echo 'packnest v1.2.3 (go1.27.4, linux/amd64)' ;; esac\n"
    pathlib.Path(pk).write_text(body, encoding="utf-8"); os.chmod(pk, 0o755)
gpath = os.path.join(work, "gha_path"); gout = os.path.join(work, "gha_out2")
for p in (gpath, gout): pathlib.Path(p).write_text("", encoding="utf-8")
env_i = dict(env, GITHUB_PATH=gpath, GITHUB_OUTPUT=gout, BIN_DIR=bindir, BASE_URL="http://fake",
             REPO_DIR=repo, INPUT_VERSION="1.2.3")
r = subprocess.run(["bash", inst], env=dict(env_i, BIN_DIR="bad\ndir"), capture_output=True, text=True)
if r.returncode != 2 or "控制字符" not in (r.stderr + r.stdout):
    sys.exit(f"setup-pk BIN_DIR 含换行应 exit 2：rc={r.returncode} out={r.stderr}{r.stdout}")
write_pk('{"schema":1,"version":"1.2.3"}\n')
r = subprocess.run(["bash", inst], env=env_i, capture_output=True, text=True)
if r.returncode != 0 or "version=1.2.3" not in pathlib.Path(gout).read_text(encoding="utf-8"):
    sys.exit(f"setup-pk install 正向失败：rc={r.returncode} out={r.stderr}{r.stdout} gout={pathlib.Path(gout).read_text(encoding='utf-8')!r}")
if pathlib.Path(gpath).read_text(encoding="utf-8").splitlines() != [bindir]:
    sys.exit(f"setup-pk GITHUB_PATH 写入不对：{pathlib.Path(gpath).read_text(encoding='utf-8')!r}")
# 多行 JSON：sed 抓出多条 version，必须拒绝且不得把伪造行写进 GITHUB_OUTPUT
write_pk('{"version":"1.2.3"}\n{"version":"evil"}\n')
pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", inst], env=env_i, capture_output=True, text=True)
got = pathlib.Path(gout).read_text(encoding="utf-8")
if r.returncode == 0 or "evil" in got or ("多行" not in (r.stderr + r.stdout) and "控制字符" not in (r.stderr + r.stdout)):
    sys.exit(f"setup-pk 多行 version 应拒绝且不注入：rc={r.returncode} out={r.stderr}{r.stdout} gout={got!r}")
# 空/非 X.Y.Z 单行 JSON 分支
write_pk('{}\n'); pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", inst], env=env_i, capture_output=True, text=True)
if r.returncode != 3 or "没有可解析的 version" not in (r.stderr + r.stdout) or pathlib.Path(gout).read_text(encoding="utf-8") != "":
    sys.exit(f"空 version JSON 应 exit 3 且报没有可解析的 version：rc={r.returncode} out={r.stderr}{r.stdout}")
write_pk('{"version":"1.2"}\n'); pathlib.Path(gout).write_text("", encoding="utf-8")
r = subprocess.run(["bash", inst], env=env_i, capture_output=True, text=True)
if r.returncode != 3 or "X.Y.Z" not in (r.stderr + r.stdout) or pathlib.Path(gout).read_text(encoding="utf-8") != "":
    sys.exit(f"非 X.Y.Z version JSON 应 exit 3：rc={r.returncode} out={r.stderr}{r.stdout} gout={pathlib.Path(gout).read_text(encoding='utf-8')!r}")
print("OK")
PY
then
  ok ".github/actions/setup-pk：latest 内部空白拒绝、含空格 BIN 正确、多行/换行输出注入均被拦（exit 2/3）"
else
  bad ".github/actions/setup-pk action.yml 输出注入/版本解析回归失败"
fi

# install-gui.sh 的 --base 是权威源：缺 latest 直接 exit 3，绝不回退 gitee 的版本号
say ""
say "== install-gui.sh --base 权威源（缺 latest 拒绝）"
mkdir -p "$WORK/nolatest" "$SRV/latest-empty" "$SRV/latest-bad"
: > "$SRV/latest-empty/latest"
printf '1.2\n' > "$SRV/latest-bad/latest"
set +e
PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-nolatest" \
  sh "$WORK/install-gui-it.sh" --base "$BASE/no-such-latest-dir" --dir "$WORK/gui-nolatest" \
  > "$WORK/gui.nolatest.log" 2>&1
c=$?
set -e
expect_exit "GUI --base 缺 latest 拒绝" 3 "$c"
expect_in "GUI --base 缺 latest：明确报该源没有 latest（HTTP 404）" "$WORK/gui.nolatest.log" "该源没有 latest（HTTP 404）"
expect_not_in "GUI --base 缺 latest：不误报成内容非法" "$WORK/gui.nolatest.log" "内容不是 X.Y.Z"
set +e
PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-nolatest" \
  sh "$WORK/install-gui-it.sh" --base "$BASE/latest-empty" --dir "$WORK/gui-nolatest" \
  > "$WORK/gui.latestempty.log" 2>&1
c=$?
set -e
expect_exit "GUI --base latest 空内容拒绝" 3 "$c"
expect_in "GUI --base latest 空内容：报该源返回 HTTP 200 但内容为空" "$WORK/gui.latestempty.log" "该源返回 HTTP 200 但内容为空"
set +e
PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-nolatest" \
  sh "$WORK/install-gui-it.sh" --base "$BASE/latest-bad" --dir "$WORK/gui-nolatest" \
  > "$WORK/gui.latestbad.log" 2>&1
c=$?
set -e
expect_exit "GUI --base latest 内容非法拒绝" 3 "$c"
expect_in "GUI --base latest 内容非法：报内容不是 X.Y.Z 纯数字三段（1.2）" "$WORK/gui.latestbad.log" "内容不是 X.Y.Z 纯数字三段（1.2）"
expect_not_in "GUI --base latest 内容非法：不误报成缺文件" "$WORK/gui.latestbad.log" "该源没有 latest"
# file:// 离线源缺 latest：curl 无 HTTP 响应（000/file 读取失败）分支必须仍被覆盖
set +e
PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-nolatest" \
  sh "$WORK/install-gui-it.sh" --base "file://$WORK/nolatest" --dir "$WORK/gui-nolatest" \
  > "$WORK/gui.nolatestfile.log" 2>&1
c=$?
set -e
expect_exit "GUI --base file:// 缺 latest 拒绝" 3 "$c"
expect_in "GUI --base file:// 缺 latest：报拉取失败（连接失败/无 HTTP 响应）" "$WORK/gui.nolatestfile.log" "拉取失败（连接失败/无 HTTP 响应）"
expect_not_in "GUI --base file:// 缺 latest：不误报成 404" "$WORK/gui.nolatestfile.log" "该源没有 latest（HTTP 404）"

# verify-release.sh：sums 二进制模式（*文件名）+ file:// 离线 GUI 源完整核对（签名/哈希/成员/版本指针）
if [ "$WANT_SH" = "1" ]; then
  say ""
  say "== verify-release.sh 清单 * 文件名兼容（file:// 离线 GUI 源）"
  VRS_VER=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$ROOT/scripts/latest-gui")
  VRD="$WORK/vr-dist"; VRGUI="$VRD/gui"; mkdir -p "$VRGUI"
  set +e
  out=$(DIST= sh "$ROOT/scripts/verify-release.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "DIST"; then
    ok "verify-release.sh 环境变量 DIST 显式空串：exit 2（不静默回落 dist）"
  else
    bad "verify-release.sh DIST 空串应 exit 2：exit=${c} out=${out}"
  fi
  for _vrenv in "PK_GITEE_REPO=" "PK_GITEE_REPO=evil?x/y"; do
    set +e
    out=$(cd "$ROOT" && env "$_vrenv" sh scripts/verify-release.sh 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_GITEE_REPO"; then
      ok "verify-release.sh 环境变量（${_vrenv}）exit 2（不静默回落/不越权）"
    else
      bad "verify-release.sh ${_vrenv} 应 exit 2：exit=${c} out=${out}"
    fi
  done
  # 显式空串的 CLI 参数不得静默回落默认行为（与 env 口径一致）
  for _vrflag in "--base" "--version" "--tag" "--signers"; do
    set +e
    out=$(cd "$ROOT" && sh scripts/verify-release.sh "$_vrflag" '' 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "$_vrflag"; then
      ok "verify-release.sh 显式空串参数（${_vrflag} ''）exit 2（不静默回落默认）"
    else
      bad "verify-release.sh ${_vrflag} '' 应 exit 2：exit=${c} out=${out}"
    fi
  done
  printf '%s\n' "$VRS_VER" > "$VRGUI/latest"
  "$PY" - "$VRGUI" "$VRS_VER" <<'PY'
import os, sys, zipfile
d, ver = sys.argv[1], sys.argv[2]
name = os.path.join(d, f"packnest-desktop_{ver}_darwin_arm64.app.zip")
with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
    z.writestr("packnest.app/Contents/Info.plist", "<plist>fake</plist>")
    z.writestr("packnest.app/Contents/MacOS/pk-desktop", "#!/bin/sh\n")
PY
  ( cd "$VRGUI" && { shasum -a 256 "packnest-desktop_${VRS_VER}_darwin_arm64.app.zip" 2>/dev/null || sha256sum "packnest-desktop_${VRS_VER}_darwin_arm64.app.zip"; } ) | awk '{print $1"  *"$2}' > "$VRGUI/checksums.txt"
  rm -f "$VRGUI/checksums.txt.sig"
  "$SSHKEYGEN" -Y sign -f "$WORK/key" -n "$NS" "$VRGUI/checksums.txt" >/dev/null 2>&1
  printf '%s\n' "$ALLOWED" > "$WORK/vr-signers"
  set +e
  out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = "0" ] && printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release.sh：清单带 * 前缀仍能剥星号并完成 sha256/成员/签名核对（显式 --signers）"
  else
    bad "verify-release.sh 清单 * 前缀核对失败（exit ${c}）：${out}"
  fi
  # 生产环境变量不可覆盖信任根/下载工具：不带 PK_TEST=1 时 PK_SIGNERS_FILE 与 PK_CURL_BIN 均被忽略
  set +e
  out=$(DIST="$VRD" PK_SIGNERS_FILE="$WORK/vr-signers" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" 2>&1)
  c=$?
  set -e
  if [ "$c" != "0" ] && printf '%s\n' "$out" | grep -qF "签名：不符"; then
    ok "verify-release：无 PK_TEST=1 时 PK_SIGNERS_FILE 被忽略（环境变量不能替换信任根）"
  else
    bad "verify-release PK_SIGNERS_FILE 未受 PK_TEST 门禁：exit=${c} out=${out}"
  fi
  set +e
  out=$(DIST="$VRD" PK_CURL_BIN="$WORK/nonexistent-curl" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = "0" ] && printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release：无 PK_TEST=1 时 PK_CURL_BIN 被忽略（仍用固定目录 curl 完成核对）"
  else
    bad "verify-release PK_CURL_BIN 未受 PK_TEST 门禁：exit=${c} out=${out}"
  fi
  # 信任根文件缺失 vs 文件存在但无公钥：错误信息必须可区分（不把路径错报成「没有公钥」）
  set +e
  out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/no-such-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "签名信任根文件不存在"; then
    ok "verify-release：--signers 文件不存在时报「签名信任根文件不存在」"
  else
    bad "verify-release --signers 缺失应报文件不存在：exit=${c} out=${out}"
  fi
  printf 'not-a-signer-line\n' > "$WORK/vr-signers-nokey"
  set +e
  out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers-nokey" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "里没有 ssh-ed25519 公钥"; then
    ok "verify-release：--signers 存在但无公钥时报「里没有 ssh-ed25519 公钥」"
  else
    bad "verify-release --signers 无公钥报错不对：exit=${c} out=${out}"
  fi
  # 目录/不可读文件不得误报成「文件不存在」
  set +e
  out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是普通文件" && ! printf '%s\n' "$out" | grep -qF "文件不存在"; then
    ok "verify-release：--signers 为目录时报「不是普通文件」（不误报不存在）"
  else
    bad "verify-release --signers 目录报错不对：exit=${c} out=${out}"
  fi
  printf 'release@packnest.dev ssh-ed25519 x\n' > "$WORK/vr-signers-unreadable"
  chmod 000 "$WORK/vr-signers-unreadable"
  if [ ! -r "$WORK/vr-signers-unreadable" ]; then
    set +e
    out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers-unreadable" 2>&1)
    c=$?
    set -e
    if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不可读" && ! printf '%s\n' "$out" | grep -qF "文件不存在"; then
      ok "verify-release：--signers 不可读时报「不可读」（不误报不存在）"
    else
      bad "verify-release --signers 不可读报错不对：exit=${c} out=${out}"
    fi
  else
    skip "verify-release：当前用户可读 chmod 000 文件（root），不可读负例未执行"
  fi
  chmod 644 "$WORK/vr-signers-unreadable"
  # 多因子：PK_TEST=1 + 路径调用 + 运行时哨兵内容锚同时满足时 PK_CURL_BIN 才生效
  set +e
  out=$(DIST="$VRD" PK_TEST=1 PK_CURL_BIN="$(find_sysbin curl)" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "verify-release：PK_TEST=1 且存在运行时哨兵时 PK_CURL_BIN 生效"
  else
    bad "verify-release PK_CURL_BIN 正例未生效：exit=${c} out=${out}"
  fi
  # 哨兵内容错误/为空/陈旧（>24h）都必须禁用钩子（防内容锚退化或 kill -9 残留）
  for hmode in wrong empty stale; do
    case "$hmode" in
      wrong) printf 'bogus-anchor\n' > "$HOOK_FILE" ;;
      empty) : > "$HOOK_FILE" ;;
      stale) fresh_hook; touch -t 200001010000 "$HOOK_FILE" ;;
    esac
    set +e
    out=$(DIST="$VRD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
    c=$?
    set -e
    fresh_hook
    if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
      ok "verify-release：哨兵 ${hmode} 时钩子禁用"
    else
      bad "verify-release 哨兵 ${hmode} 未禁用钩子：exit=${c} out=${out}"
    fi
  done
  VRC="$WORK/vr-nomarker"; mkdir -p "$VRC/scripts/lib"
  cp "$ROOT/scripts/verify-release.sh" "$VRC/scripts/"
  cp "$ROOT/scripts/lib/sign.sh" "$VRC/scripts/lib/"
  set +e
  out=$(cd "$VRC" && PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh scripts/verify-release.sh --version bad 2>&1)
  c=$?
  set -e
  if [ "$c" = 2 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "verify-release：PK_TEST=1 但脚本目录无运行时哨兵时 PK_CURL_BIN 被忽略"
  else
    bad "verify-release PK_CURL_BIN 哨兵门禁未生效：exit=${c} out=${out}"
  fi
  # 与同族脚本口径统一：第二因子看 $_sd（脚本自身目录），不看 cwd 的 scripts/test-installers.sh
  rm -f "$HOOK_FILE"
  VRC2="$WORK/vr-cwdmarker"; mkdir -p "$VRC2/scripts" "$VRC2/scripts/lib"
  cp "$ROOT/scripts/verify-release.sh" "$VRC2/scripts/"
  cp "$ROOT/scripts/lib/sign.sh" "$VRC2/scripts/lib/"
  cp "$ROOT/scripts/test-installers.sh" "$VRC2/scripts/"
  cp "$ROOT/scripts/latest-gui" "$VRC2/scripts/"
  set +e
  out=$(cd "$VRC2" && DIST="$VRD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh scripts/verify-release.sh --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  fresh_hook
  if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "verify-release：cwd 有 scripts/test-installers.sh 但无运行时哨兵时不启用 PK_CURL_BIN"
  else
    bad "verify-release 第二因子仍可被 cwd 满足：exit=${c} out=${out}"
  fi
  # version 指针含内部空白不得被删字符洗成合法版本：只 trim 后必须 exit 2
  printf '1. 2.3\n' > "$VRGUI/latest"
  set +e
  out=$(DIST="$VRD" sh "$ROOT/scripts/verify-release.sh" --gui --base "file://$VRGUI" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "X.Y.Z"; then
    ok "verify-release：GUI latest 含内部空白拒绝（不删除空白洗成合法版本）"
  else
    bad "verify-release GUI latest 内部空白应 exit 2：exit=${c} out=${out}"
  fi
  printf '%s\n' "$VRS_VER" > "$VRGUI/latest"
  # .sig 拉取失败要区分 404（缺发布物）与网络/HTTP 错误，不能一律报「缺失」
  printf '#!/bin/sh\nprintf "404"\nexit 22\n' > "$WORK/vr-curl-404"; chmod +x "$WORK/vr-curl-404"
  printf '#!/bin/sh\nprintf "000"\nexit 7\n' > "$WORK/vr-curl-net"; chmod +x "$WORK/vr-curl-net"
  set +e
  out=$(DIST="$VRD" PK_TEST=1 PK_CURL_BIN="$WORK/vr-curl-404" sh "$ROOT/scripts/verify-release.sh" --gui --base "http://127.0.0.1:1" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "签名：缺失"; then
    ok "verify-release：.sig HTTP 404 报「签名：缺失」"
  else
    bad "verify-release .sig 404 归类不对：exit=${c} out=${out}"
  fi
  set +e
  out=$(DIST="$VRD" PK_TEST=1 PK_CURL_BIN="$WORK/vr-curl-net" sh "$ROOT/scripts/verify-release.sh" --gui --base "http://127.0.0.1:1" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "签名：拉取失败" && ! printf '%s\n' "$out" | grep -qF "签名：缺失"; then
    ok "verify-release：.sig 网络失败单独报「拉取失败」，不误报缺失"
  else
    bad "verify-release .sig 网络失败归类不对：exit=${c} out=${out}"
  fi

  # 最终失败摘要按实际命中的失败类别输出（指针过期/成员异常/下载失败/工具不可用不能被归因成「产物与清单不一致」）
  vr_mkcopy() { # $1=目标树 $2=GUI 产物/清单/签名源目录
    rm -rf "$1"; mkdir -p "$1/scripts/lib" "$1/dist"
    cp "$ROOT/scripts/verify-release.sh" "$1/scripts/"
    cp "$ROOT/scripts/lib/sign.sh" "$1/scripts/lib/"
    cp "$ROOT/scripts/latest-gui" "$1/scripts/"
    cp -R "$2" "$1/dist/gui"
  }
  VRGZIP="packnest-desktop_${VRS_VER}_darwin_arm64.app.zip"

  # ① 版本指针过期：只报指针，不提产物不一致/工具失败
  VRT="$WORK/vr-ptr"; vr_mkcopy "$VRT" "$VRGUI"
  printf '0.0.0\n' > "$VRT/scripts/latest-gui"
  set +e
  out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && printf '%s\n' "$out" | grep -qF "scripts/latest-gui" \
     && ! printf '%s\n' "$out" | grep -qF "产物与 checksums.txt 不一致" \
     && ! printf '%s\n' "$out" | grep -qF "sha256 工具不可用"; then
    ok "verify-release 摘要：指针过期只归因版本指针（不误报产物不一致/工具失败）"
  else
    bad "verify-release 指针过期摘要归因不对：exit=${c} out=${out}"
  fi

  # ①b CLI 版本指针双写点：scripts/latest 与 dist/latest 必须同步（--version 显式指定时也不能漏检）
  VRCL="$WORK/vr-cli"; rm -rf "$VRCL"; mkdir -p "$VRCL/scripts/lib" "$VRCL/dist/v$VRS_VER"
  cp "$ROOT/scripts/verify-release.sh" "$VRCL/scripts/"
  cp "$ROOT/scripts/lib/sign.sh" "$VRCL/scripts/lib/"
  printf '%s\n' "$VRS_VER" > "$VRCL/scripts/latest"
  printf '%s\n' "$VRS_VER" > "$VRCL/dist/latest"
  cp -R "$VRGUI/." "$VRCL/dist/v$VRS_VER/"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 0 ]; then
    ok "verify-release CLI：scripts/latest 与 dist/latest 同步时核对通过"
  else
    bad "verify-release CLI 同步指针应通过：exit=${c} out=${out}"
  fi
  printf '0.0.0\n' > "$VRCL/dist/latest"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --version "$VRS_VER" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "$VRCL/dist/latest = 0.0.0" \
     && printf '%s\n' "$out" | grep -qF "构建侧版本指针与本次核对版本不一致" \
     && ! printf '%s\n' "$out" | grep -qF "scripts/latest =" \
     && ! printf '%s\n' "$out" | grep -qF "安装脚本的兜底版本源过期" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）"; then
    ok "verify-release CLI：dist/latest 与核对版本不一致判指针过期（文案归因到本次核对版本）"
  else
    bad "verify-release CLI dist/latest 不一致应报指针过期：exit=${c} out=${out}"
  fi
  # scripts/latest 与 dist/latest 同值、但 --version 为旧版：不能归因成「与 scripts/latest 不同步」
  printf '%s\n' "$VRS_VER" > "$VRCL/scripts/latest"
  printf '%s\n' "$VRS_VER" > "$VRCL/dist/latest"
  rm -rf "$VRCL/dist/v0.0.1"; cp -R "$VRCL/dist/v$VRS_VER" "$VRCL/dist/v0.0.1"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --version 0.0.1 --base "file://$VRCL/dist/v0.0.1" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "$VRCL/dist/latest = ${VRS_VER}，但本次核对版本是 0.0.1" \
     && printf '%s\n' "$out" | grep -qF "构建侧版本指针与本次核对版本不一致" \
     && ! printf '%s\n' "$out" | grep -F "$VRCL/dist/latest =" | grep -qF "scripts/latest" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）"; then
    ok "verify-release CLI：双指针同值但 --version 旧版，归因到本次核对版本（不说成与 scripts/latest 不同步）"
  else
    bad "verify-release CLI 双指针同值+旧 --version 归因不对：exit=${c} out=${out}"
  fi
  rm -rf "$VRCL/dist/v0.0.1"
  rm -f "$VRCL/dist/latest"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --version "$VRS_VER" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "缺少 $VRCL/dist/latest" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && ! printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release CLI：dist/latest 缺失判指针过期（不静默报全部一致）"
  else
    bad "verify-release CLI dist/latest 缺失应判指针过期：exit=${c} out=${out}"
  fi
  printf '%s\n' "$VRS_VER" > "$VRCL/dist/latest"
  rm -f "$VRCL/scripts/latest"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --version "$VRS_VER" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "缺少 scripts/latest" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && ! printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release CLI：scripts/latest 缺失判指针过期（不静默报全部一致）"
  else
    bad "verify-release CLI scripts/latest 缺失应判指针过期：exit=${c} out=${out}"
  fi
  printf '0.0.0\n' > "$VRCL/scripts/latest"
  set +e
  out=$(DIST="$VRCL/dist" sh "$VRCL/scripts/verify-release.sh" --version "$VRS_VER" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "scripts/latest = 0.0.0，但发布版本是 $VRS_VER" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && ! printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release CLI：scripts/latest 过期（内容不符）判指针过期"
  else
    bad "verify-release CLI scripts/latest 过期应判指针过期：exit=${c} out=${out}"
  fi
  # PK_VERSION 环境变量白名单：非法值 exit 2（不静默回落 dist/latest）
  printf '%s\n' "$VRS_VER" > "$VRCL/scripts/latest"
  for pvbad in '1.2.3;x' 'v1..2' '1. 2.3' 'v' ''; do
    set +e
    out=$(cd "$ROOT" && DIST="$VRCL/dist" PK_VERSION="$pvbad" sh "$VRCL/scripts/verify-release.sh" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_VERSION 必须是纯数字三段 X.Y.Z"; then
      ok "verify-release PK_VERSION 非法（${pvbad}）exit 2"
    else
      bad "verify-release 非法 PK_VERSION 应 exit 2：exit=${c} out=${out}"
    fi
  done
  # PK_VERSION=vX.Y.Z 在 dist/latest 指向旧值时仍按 PK_VERSION 取版本（与回落 dist/latest 可区分）
  printf '0.0.0\n' > "$VRCL/dist/latest"
  set +e
  out=$(DIST="$VRCL/dist" PK_VERSION="v$VRS_VER" sh "$VRCL/scripts/verify-release.sh" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "dist/latest = 0.0.0，但本次核对版本是 $VRS_VER" \
     && ! printf '%s\n' "$out" | grep -qF "找不到 $VRCL/dist/v0.0.0/checksums.txt"; then
    ok "verify-release PK_VERSION=v${VRS_VER}：剥 v 前缀并优先于 dist/latest 回落"
  else
    bad "verify-release PK_VERSION 未生效：exit=${c} out=${out}"
  fi
  # 显式 --version 优先于 PK_VERSION
  printf '%s\n' "$VRS_VER" > "$VRCL/dist/latest"
  set +e
  out=$(DIST="$VRCL/dist" PK_VERSION="0.0.9" sh "$VRCL/scripts/verify-release.sh" --version "$VRS_VER" --base "file://$VRCL/dist/v$VRS_VER" --signers "$WORK/vr-signers" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ]; then
    ok "verify-release --version 优先于 PK_VERSION"
  else
    bad "verify-release --version 应优先于 PK_VERSION：exit=${c} out=${out}"
  fi
  VRT="$WORK/vr-nogui-latest"; vr_mkcopy "$VRT" "$VRGUI"
  rm -f "$VRT/scripts/latest-gui"
  set +e
  out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "缺少 scripts/latest-gui" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && ! printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release GUI：scripts/latest-gui 缺失判指针过期（不静默报全部一致）"
  else
    bad "verify-release GUI scripts/latest-gui 缺失应判指针过期：exit=${c} out=${out}"
  fi
  VRT="$WORK/vr-stale-gui"; vr_mkcopy "$VRT" "$VRGUI"
  printf '0.0.0\n' > "$VRT/scripts/latest-gui"
  set +e
  out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "scripts/latest-gui = 0.0.0，但核对的是 $VRS_VER" \
     && printf '%s\n' "$out" | grep -qF "核对未通过（版本指针过期/缺失）" \
     && ! printf '%s\n' "$out" | grep -qF "全部一致"; then
    ok "verify-release GUI：scripts/latest-gui 过期（内容不符）判指针过期"
  else
    bad "verify-release GUI scripts/latest-gui 过期应判指针过期：exit=${c} out=${out}"
  fi

  # ② 产物与清单不一致：只报不一致
  VRGM="$WORK/vr-mm-base"; rm -rf "$VRGM"; cp -R "$VRGUI" "$VRGM"
  printf 'tamper\n' >> "$VRGM/$VRGZIP"
  VRT="$WORK/vr-mm"; vr_mkcopy "$VRT" "$VRGM"
  set +e
  out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "核对未通过（产物与 checksums.txt 不一致）" \
     && printf '%s\n' "$out" | grep -qF "发布后又重跑了一次 make release" \
     && ! printf '%s\n' "$out" | grep -qF "sha256 工具不可用" \
     && ! printf '%s\n' "$out" | grep -qF "版本指针过期/缺失"; then
    ok "verify-release 摘要：哈希不符只归因产物不一致"
  else
    bad "verify-release 哈希不符摘要归因不对：exit=${c} out=${out}"
  fi

  # ③ 归档成员异常（sha 对得上但缺 packnest.app/Contents/MacOS/pk-desktop）：不得说成清单不一致
  VRGM2="$WORK/vr-mb-base"; rm -rf "$VRGM2"; mkdir -p "$VRGM2"
  printf '%s\n' "$VRS_VER" > "$VRGM2/latest"
  "$PY" - "$VRGM2" "$VRS_VER" <<'PY'
import os, sys, zipfile
d, ver = sys.argv[1], sys.argv[2]
name = os.path.join(d, f"packnest-desktop_{ver}_darwin_arm64.app.zip")
with zipfile.ZipFile(name, "w", zipfile.ZIP_STORED) as z:
    z.writestr("packnest.app/Contents/Info.plist", "<plist>fake</plist>")
PY
  ( cd "$VRGM2" && { shasum -a 256 "$VRGZIP" 2>/dev/null || sha256sum "$VRGZIP"; } ) > "$VRGM2/checksums.txt"
  rm -f "$VRGM2/checksums.txt.sig"
  "$SSHKEYGEN" -Y sign -f "$WORK/key" -n "$NS" "$VRGM2/checksums.txt" >/dev/null 2>&1
  VRT="$WORK/vr-mb"; vr_mkcopy "$VRT" "$VRGM2"
  set +e
  out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "核对未通过（归档成员异常）" \
     && ! printf '%s\n' "$out" | grep -qF "产物与 checksums.txt 不一致" \
     && ! printf '%s\n' "$out" | grep -qF "sha256 工具不可用"; then
    ok "verify-release 摘要：成员异常只归因归档成员（不说成清单不一致）"
  else
    bad "verify-release 成员异常摘要归因不对：exit=${c} out=${out}"
  fi

  # ③b 未知归档名/未知产物名也记 member_fail：摘要必须列出该成因并给全 sysbin 五目录排查范围
  for ucase in "mystery.tar.gz|未知归档名" "notes.txt|未知产物名"; do
    ufname=${ucase%%|*}; uwant=${ucase#*|}
    VRGU="$WORK/vr-unk-$ufname"; rm -rf "$VRGU"; mkdir -p "$VRGU"
    printf '%s\n' "$VRS_VER" > "$VRGU/latest"
    printf 'payload\n' > "$VRGU/$ufname"
    ( cd "$VRGU" && { shasum -a 256 "$ufname" 2>/dev/null || sha256sum "$ufname"; } ) > "$VRGU/checksums.txt"
    rm -f "$VRGU/checksums.txt.sig"
    "$SSHKEYGEN" -Y sign -f "$WORK/key" -n "$NS" "$VRGU/checksums.txt" >/dev/null 2>&1
    VRT="$WORK/vr-unk-run"; vr_mkcopy "$VRT" "$VRGU"
    set +e
    out=$(DIST="$VRT/dist" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
    c=$?
    set -e
    if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "核对未通过（归档成员异常）" \
       && printf '%s\n' "$out" | grep -qF "清单含未知归档/产物名" \
       && printf '%s\n' "$out" | grep -qF "$uwant" \
       && printf '%s\n' "$out" | grep -qF -- "$_scan_show" \
       && ! printf '%s\n' "$out" | grep -qF "产物与 checksums.txt 不一致"; then
      ok "verify-release 摘要：未知归档/产物名（${ufname}）归因归档成员异常并给全五目录排查范围"
    else
      bad "verify-release 未知名摘要不对（${ufname}）：exit=${c} out=${out}"
    fi
  done

  # ④ 工具类失败端到端：sha256 工具执行失败时只报工具块，且不误报清单不一致/指针过期
  printf '#!/bin/sh\nexit 1\n' > "$WORK/vr-sha-fail"; chmod +x "$WORK/vr-sha-fail"
  VRT="$WORK/vr-tool"; vr_mkcopy "$VRT" "$VRGUI"
  "$PY" - "$VRT/scripts/lib/sign.sh" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old = "sysbin() {\n"
assert old in src, "sign.sh 找不到 sysbin()"
add = old + '  if [ -n "${PK_TEST_FAKE_SHA:-}" ] && { [ "$1" = shasum ] || [ "$1" = sha256sum ]; }; then printf \'%s\\n\' "$PK_TEST_FAKE_SHA"; return 0; fi\n'
open(path, "w", encoding="utf-8").write(src.replace(old, add, 1))
PY
  set +e
  out=$(DIST="$VRT/dist" PK_TEST_FAKE_SHA="$WORK/vr-sha-fail" sh "$VRT/scripts/verify-release.sh" --gui --base "file://$VRT/dist/gui" --signers "$WORK/vr-signers" 2>&1)
  c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "核对未通过（sha256 工具不可用）" \
     && printf '%s\n' "$out" | grep -qF "固定系统目录" \
     && printf '%s\n' "$out" | grep -qF -- "$_scan_show" \
     && ! printf '%s\n' "$out" | grep -qF "产物与 checksums.txt 不一致" \
     && ! printf '%s\n' "$out" | grep -qF "版本指针过期/缺失"; then
    ok "verify-release 摘要：sha256 工具失败端到端只归因工具缺失"
  else
    bad "verify-release 工具失败端到端摘要归因不对：exit=${c} out=${out}"
  fi
fi

if [ "$WANT_SH" = "1" ]; then
  say ""
  say "== tools/keys-sync.sh 公钥同步 fail-closed"
  KS="$WORK/keys-sync"; rm -rf "$KS"
  mkdir -p "$KS/tools"
  cp "$ROOT/tools/keys-sync.sh" "$KS/tools/keys-sync.sh"
  kline='release@packnest.dev ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  kfiles='internal/verify/keys/allowed_signers
scripts/install.sh
scripts/install.ps1
scripts/install-gui.sh
scripts/install-gui.ps1
cmd/pk-desktop/internal/update/allowed_signers'
  printf '%s\n' "$kfiles" | while IFS= read -r kf; do
    [ -n "$kf" ] || continue
    mkdir -p "$KS/$(dirname "$kf")"
    printf '%s\n' "$kline" > "$KS/$kf"
  done
  set +e
  out=$(cd "$KS" && sh tools/keys-sync.sh 2>&1); c=$?
  set -e
  if [ "$c" = "0" ] && printf '%s\n' "$out" | grep -qF "六处一致"; then
    ok "keys-sync：六处公钥一致时 exit 0"
  else
    bad "keys-sync 正常夹具不对（exit ${c}）：${out}"
  fi
  # 不可读（chmod 000）必须 exit 1 报「不可读」，绝不能退成「没有公钥 → 源码构建跳过」
  chmod 000 "$KS/scripts/install-gui.ps1"
  if [ ! -r "$KS/scripts/install-gui.ps1" ]; then
    set +e
    out=$(cd "$KS" && sh tools/keys-sync.sh 2>&1); c=$?
    set -e
    if [ "$c" = "1" ] && printf '%s\n' "$out" | grep -qF "不可读" && ! printf '%s\n' "$out" | grep -qF "六处都没有公钥"; then
      ok "keys-sync：公钥文件不可读 exit 1（不当作源码构建跳过）"
    else
      bad "keys-sync 不可读应 exit 1 报不可读：exit=${c} out=${out}"
    fi
  fi
  chmod 644 "$KS/scripts/install-gui.ps1"
  # 缺失必须 exit 1 报「找不到公钥文件」
  rm -f "$KS/scripts/install.ps1"
  set +e
  out=$(cd "$KS" && sh tools/keys-sync.sh 2>&1); c=$?
  set -e
  if [ "$c" = "1" ] && printf '%s\n' "$out" | grep -qF "找不到公钥文件"; then
    ok "keys-sync：公钥文件缺失 exit 1"
  else
    bad "keys-sync 缺失应 exit 1：exit=${c} out=${out}"
  fi
  # 六处全空 → 源码构建场景跳过 exit 0
  printf '%s\n' "$kfiles" | while IFS= read -r kf; do
    [ -n "$kf" ] || continue
    : > "$KS/$kf"
  done
  set +e
  out=$(cd "$KS" && sh tools/keys-sync.sh 2>&1); c=$?
  set -e
  if [ "$c" = "0" ] && printf '%s\n' "$out" | grep -qF "源码构建"; then
    ok "keys-sync：六处均空（源码构建）跳过 exit 0"
  else
    bad "keys-sync 六处皆空应跳过 exit 0：exit=${c} out=${out}"
  fi
fi

if [ "$WANT_SH" = "1" ]; then
  say ""
  say "== 输入白名单 / 版本闸 / 告警文案（sh 脚本）"
  unset PK_VERSION || true

  # --base latest 内容非 X.Y.Z：install.sh 与 install-gui.sh 都必须 exit 3 且报「不是 X.Y.Z 纯数字三段」
  for bad in '1.2' '1.2.3;x' '1. 2.3' '1.2. 3'; do
    dname=$(printf '%s' "$bad" | tr -c 'A-Za-z0-9' '-')
    BD="$WORK/badlatest-$dname"; mkdir -p "$BD"; printf '%s\n' "$bad" > "$BD/latest"
    c=$(run_sh "badlatest-$dname" --base "file://$BD")
    expect_exit "install.sh --base latest 非 X.Y.Z（${bad}）拒绝" 3 "$c"
    expect_in "install.sh --base latest 非 X.Y.Z（${bad}）：报纯数字三段" "$WORK/sh.badlatest-$dname.log" "不是 X.Y.Z 纯数字三段"
    set +e
    PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-badlatest-$dname" \
      sh "$WORK/install-gui-it.sh" --base "file://$BD" --dir "$WORK/gui-badlatest-$dname" \
      > "$WORK/gui.badlatest-$dname.log" 2>&1
    c=$?
    set -e
    expect_exit "install-gui.sh --base latest 非 X.Y.Z（${bad}）拒绝" 3 "$c"
    expect_in "install-gui.sh --base latest 非 X.Y.Z（${bad}）：报纯数字三段" "$WORK/gui.badlatest-$dname.log" "不是 X.Y.Z 纯数字三段"
  done
  # install.sh gitee 版本探测（假 curl，离线）：API 成功 / API 失败回退 / gui-v 拒绝 / tag 非法 / latest 非法
  say ""
  say "== install.sh gitee 版本探测（假 curl）"
  GC="$WORK/gitee-curl"; mkdir -p "$GC"
  cat > "$GC/curl" <<'SH'
#!/bin/sh
# 假 curl：服务 install.sh 的 gitee 版本探测（releases/latest / raw/main/scripts/latest）与 --base latest；
# 仅在参数含 -w 时追加 '\n%{http_code}' 尾行，并返回 FAKE_*_RC 指定的 curl rc。
url=""; w=0
case "$*" in *-w*) w=1 ;; esac
for a in "$@"; do case "$a" in http://*|https://*) url="$a" ;; esac; done
body=""; code=200; rc=0
case "$url" in
  *releases/latest*)
    if [ "${FAKE_API_FAIL:-0}" = 1 ]; then rc=22; code=500; else body="${FAKE_API_BODY:-}"; code="${FAKE_API_CODE:-200}"; rc="${FAKE_API_RC:-0}"; fi ;;
  *raw/main/scripts/latest*)
    if [ "${FAKE_LATEST_FAIL:-0}" = 1 ]; then rc=22; code=500; else body="${FAKE_LATEST_BODY:-}"; code="${FAKE_LATEST_CODE:-200}"; rc="${FAKE_LATEST_RC:-0}"; fi ;;
  *latest*)
    body="${FAKE_BASE_BODY:-}"; code="${FAKE_BASE_CODE:-200}"; rc="${FAKE_BASE_RC:-0}" ;;
  *) rc=22; code=000 ;;
esac
printf '%s' "$body"
[ "$w" = 0 ] || printf '\n%s' "$code"
exit "$rc"
SH
  chmod +x "$GC/curl"
  gitee_probe() { # $1=API 响应体 $2=scripts/latest 响应体 $3=API 是否失败(1/0)；结果落 $out / $c
    set +e
    out=$(env FAKE_API_FAIL="${3:-0}" FAKE_API_BODY="$1" FAKE_LATEST_BODY="$2" \
      PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" sh "$ROOT/scripts/install.sh" --dry-run 2>&1)
    c=$?
    set -e
  }
  gitee_probe_latest() { # $1=scripts/latest 响应体 $2=HTTP 码 $3=curl rc；结果落 $out / $c
    set +e
    out=$(env FAKE_API_FAIL=1 FAKE_LATEST_BODY="$1" FAKE_LATEST_CODE="$2" FAKE_LATEST_RC="$3" \
      PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" sh "$ROOT/scripts/install.sh" --dry-run 2>&1)
    c=$?
    set -e
  }
  # 1) API 返回合法 vX.Y.Z：直接用它（不走回退）
  gitee_probe '{"tag_name":"v1.9.3"}' '' 0
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.9.3（" && ! printf '%s\n' "$out" | grep -qF "警告："; then
    ok "install.sh gitee API：tag v1.9.3 → 解析出 1.9.3（无回退警告）"
  else
    bad "install.sh gitee API v1.9.3 解析不对：exit=${c} out=${out}"
  fi
  # 2) API 失败（网络/限流）：回退 scripts/latest 并告警
  gitee_probe '' '2.3.4
' 1
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 2.3.4（" \
     && printf '%s\n' "$out" | grep -qF "gitee releases/latest 请求失败" \
     && printf '%s\n' "$out" | grep -qF "回退 scripts/latest=2.3.4"; then
    ok "install.sh gitee API 失败：回退 scripts/latest=2.3.4 并告警"
  else
    bad "install.sh gitee API 失败回退不对：exit=${c} out=${out}"
  fi
  # 3) API 返回 GUI 的独立 tag（gui-vX.Y.Z）：拒绝后回退 scripts/latest
  gitee_probe '{"tag_name":"gui-v0.10.4"}' '2.3.4
' 0
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 2.3.4（" \
     && printf '%s\n' "$out" | grep -qF "不是 vX.Y.Z（实得 gui-v0.10.4）"; then
    ok "install.sh gitee API：gui-v tag 拒绝（报不是 vX.Y.Z）→ 回退 scripts/latest"
  else
    bad "install.sh gitee gui-v tag 处理不对：exit=${c} out=${out}"
  fi
  # 4) API 返回无 v 前缀的 tag：同样拒绝（报不是 vX.Y.Z）
  gitee_probe '{"tag_name":"1.9.3"}' '2.3.4
' 0
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "不是 vX.Y.Z（实得 1.9.3）" && printf '%s\n' "$out" | grep -qF "回退 scripts/latest=2.3.4"; then
    ok "install.sh gitee API：无 v 前缀 tag 拒绝 → 回退 scripts/latest"
  else
    bad "install.sh gitee 无 v 前缀 tag 处理不对：exit=${c} out=${out}"
  fi
  # 5) API 返回 v 前缀但三段非法（v1.2）：报不是合法 vX.Y.Z，再回退
  gitee_probe '{"tag_name":"v1.2"}' '2.3.4
' 0
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "不是合法 vX.Y.Z（实得 v1.2）" && printf '%s\n' "$out" | grep -qF "回退 scripts/latest=2.3.4"; then
    ok "install.sh gitee API：v 前缀但格式非法（v1.2）拒绝 → 回退 scripts/latest"
  else
    bad "install.sh gitee 非法 vX.Y.Z 处理不对：exit=${c} out=${out}"
  fi
  # 6) API 失败 + scripts/latest 内容非法：exit 3，报拿不到最新版本
  gitee_probe '' '1.2.3;x
' 1
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "拿不到最新版本" && printf '%s\n' "$out" | grep -qF "scripts/latest 内容不是 X.Y.Z"; then
    ok "install.sh gitee 兜底都失败：exit 3 + 报拿不到最新版本"
  else
    bad "install.sh gitee 兜底失败应 exit 3：exit=${c} out=${out}"
  fi
  # 6a) 远端 tag / scripts/latest 内部空白必须拒绝（不能删字符洗成合法版本）
  gitee_probe '{"tag_name":"v1. 2.3"}' '2.3.4
' 0
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "不是合法 vX.Y.Z" && printf '%s\n' "$out" | grep -qF "回退 scripts/latest=2.3.4" \
     && ! printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3"; then
    ok "install.sh gitee API：tag 含内部空白拒绝（不删除空白洗成合法版本）"
  else
    bad "install.sh gitee API tag 含内部空白处理不对：exit=${c} out=${out}"
  fi
  gitee_probe '' '1. 2.3
' 1
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 内容不是 X.Y.Z"; then
    ok "install.sh gitee 回退 scripts/latest 含内部空白拒绝（不洗成 1.2.3）"
  else
    bad "install.sh gitee scripts/latest 内部空白应拒绝：exit=${c} out=${out}"
  fi
  # 6b) scripts/latest 带 v 前缀仍等价接受（与 --base latest 同口径）
  gitee_probe '' 'v2.3.4
' 1
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 2.3.4（"; then
    ok "install.sh gitee 回退 scripts/latest 带 v 前缀：剥掉后等价接受"
  else
    bad "install.sh gitee 回退 scripts/latest v 前缀处理不对：exit=${c} out=${out}"
  fi
  # 6c) scripts/latest 回退源的状态码 / 截断分流
  gitee_probe_latest '2.3.4
' 200 18
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "响应可能不完整" && printf '%s\n' "$out" | grep -qF "curl rc=18" \
     && ! printf '%s\n' "$out" | grep -qF "将要安装 packnest 2.3.4"; then
    ok "install.sh gitee 回退 scripts/latest 截断（200+rc=18）：exit 3 不采信半截正文"
  else
    bad "install.sh gitee 回退 scripts/latest 截断处理不对：exit=${c} out=${out}"
  fi
  for lcode in 404 410; do
    gitee_probe_latest '' "$lcode" 22
    if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 不存在（HTTP ${lcode}）"; then
      ok "install.sh gitee 回退 scripts/latest HTTP ${lcode}：报不存在（exit 3）"
    else
      bad "install.sh gitee 回退 scripts/latest HTTP ${lcode} 处理不对：exit=${c} out=${out}"
    fi
  done
  gitee_probe_latest '' 000 7
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "拉取失败（连接失败/无 HTTP 响应）" && printf '%s\n' "$out" | grep -qF "curl rc=7"; then
    ok "install.sh gitee 回退 scripts/latest 连接失败（000+rc=7）：exit 3 带原因"
  else
    bad "install.sh gitee 回退 scripts/latest 000 处理不对：exit=${c} out=${out}"
  fi
  gitee_probe_latest '' 200 0
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 为空（HTTP 200）"; then
    ok "install.sh gitee 回退 scripts/latest 200 空内容：exit 3 报为空"
  else
    bad "install.sh gitee 回退 scripts/latest 200 空内容处理不对：exit=${c} out=${out}"
  fi
  gitee_probe_latest 'whatever' 500 22
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 拉取失败（HTTP 500）"; then
    ok "install.sh gitee 回退 scripts/latest 其它非 200（500）：exit 3 带 HTTP 码"
  else
    bad "install.sh gitee 回退 scripts/latest HTTP 500 处理不对：exit=${c} out=${out}"
  fi
  # 7) 远端 tag / latest 里的控制字符（ESC ANSI）必须被清洗，不进 stderr/CI 日志
  esc=$(printf '\033')
  gitee_probe "$(printf '{"tag_name":"gui-%s[31mEVIL"}' "$esc")" '2.3.4
' 0
  if [ "$c" = 0 ] && ! printf '%s' "$out" | grep -qF "$esc" && printf '%s\n' "$out" | grep -qF "回退 scripts/latest=2.3.4"; then
    ok "install.sh gitee：远端 tag 含 ESC 控制字符被清洗（原样回显为零）"
  else
    bad "install.sh gitee 远端 tag 控制字符未清洗：exit=${c} out=$(printf '%s' "$out" | cat -v)"
  fi
  gitee_probe '' "$(printf '1.2%s[31mEVIL
' "$esc")" 1
  if [ "$c" = 3 ] && ! printf '%s' "$out" | grep -qF "$esc" && printf '%s\n' "$out" | grep -qF "拿不到最新版本"; then
    ok "install.sh gitee：scripts/latest 含 ESC 控制字符被清洗"
  else
    bad "install.sh gitee scripts/latest 控制字符未清洗：exit=${c} out=$(printf '%s' "$out" | cat -v)"
  fi
  # 8) PK_CURL_BIN 门禁：不带 PK_TEST=1 或脱离仓库检出（无 test-installers.sh）都必须忽略环境变量
  mkdir -p "$WORK/base-nokt"
  printf '1.2.3\n' > "$WORK/base-nokt/latest"
  set +e
  out=$(PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" \
    sh "$ROOT/scripts/install.sh" --base "file://$WORK/base-nokt" --dry-run 2>&1)
  c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3（" \
     && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "install.sh：无 PK_TEST=1 时 PK_CURL_BIN 被忽略（固定目录 curl 读 --base latest）"
  else
    bad "install.sh PK_CURL_BIN 未受 PK_TEST 门禁：exit=${c} out=${out}"
  fi
  NOM="$WORK/install-nomarker"; mkdir -p "$NOM"
  cp "$ROOT/scripts/install.sh" "$NOM/install.sh"
  set +e
  out=$(PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" \
    sh "$NOM/install.sh" --base "file://$WORK/base-nokt" --dry-run 2>&1)
  c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3（" \
     && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "install.sh：PK_TEST=1 但非仓库检出（无哨兵）时 PK_CURL_BIN 被忽略"
  else
    bad "install.sh PK_CURL_BIN 第二因子未生效：exit=${c} out=${out}"
  fi
  # 新门禁：仓库检出且哨兵存在时，curl|sh（$0 为 sh，不含 /）仍必须禁用钩子
  set +e
  out=$(cd "$ROOT/scripts" && PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" \
    sh -s -- --base "file://$WORK/base-nokt" --dry-run < "$ROOT/scripts/install.sh" 2>&1)
  c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3（" \
     && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "install.sh：curl|sh（\$0 无斜杠）时 PK_CURL_BIN 被禁用（即使 cwd 有哨兵）"
  else
    bad "install.sh curl|sh 仍启用 PK_CURL_BIN：exit=${c} out=${out}"
  fi
  # 仓库检出但无运行时哨兵：PK_TEST=1 也不得启用（哨兵仅测试运行期存在）
  rm -f "$HOOK_FILE"
  set +e
  out=$(PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" PK_ROOT="$WORK/root-gitee" \
    sh "$ROOT/scripts/install.sh" --base "file://$WORK/base-nokt" --dry-run 2>&1)
  c=$?
  set -e
  fresh_hook
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3（" \
     && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "install.sh：仓库检出无运行时哨兵时 PK_TEST=1 也不启用 PK_CURL_BIN"
  else
    bad "install.sh 运行时哨兵门禁未生效：exit=${c} out=${out}"
  fi
  # 哨兵内容错误/为空/陈旧（>24h）都必须禁用钩子
  for hmode in wrong empty stale; do
    case "$hmode" in
      wrong) printf 'bogus-anchor\n' > "$HOOK_FILE" ;;
      empty) : > "$HOOK_FILE" ;;
      stale) fresh_hook; touch -t 200001010000 "$HOOK_FILE" ;;
    esac
    set +e
    out=$(PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" PK_ROOT="$WORK/root-gitee" \
      sh "$ROOT/scripts/install.sh" --base "file://$WORK/base-nokt" --dry-run 2>&1)
    c=$?
    set -e
    fresh_hook
    if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3（" \
       && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
      ok "install.sh：哨兵 ${hmode} 时钩子禁用"
    else
      bad "install.sh 哨兵 ${hmode} 未禁用钩子：exit=${c} out=${out}"
    fi
  done
  # --base latest 截断（HTTP 200 + curl rc=18，半截正文恰是合法版本）：必须 exit 3，不采信半截正文
  set +e
  out=$(env FAKE_BASE_BODY='1.2.3' FAKE_BASE_CODE=200 FAKE_BASE_RC=18 \
    PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" sh "$ROOT/scripts/install.sh" --base http://fake.invalid --dry-run 2>&1)
  c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "响应可能不完整" && printf '%s\n' "$out" | grep -qF "curl rc=18" \
     && ! printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.2.3"; then
    ok "install.sh --base latest 截断（200+rc=18）：exit 3 报响应可能不完整，不采信 1.2.3"
  else
    bad "install.sh --base latest 截断处理不对：exit=${c} out=${out}"
  fi
  # gitee API 截断（HTTP 200 + curl rc=18，半截正文里 tag 完整）：必须 exit 3，不回退也不采信
  set +e
  out=$(env FAKE_API_BODY='{"tag_name":"v1.9.3"}' FAKE_API_CODE=200 FAKE_API_RC=18 \
    PK_TEST=1 PK_CURL_BIN="$GC/curl" PK_ROOT="$WORK/root-gitee" sh "$ROOT/scripts/install.sh" --dry-run 2>&1)
  c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "响应可能不完整" && printf '%s\n' "$out" | grep -qF "curl rc=18" \
     && ! printf '%s\n' "$out" | grep -qF "将要安装 packnest 1.9.3"; then
    ok "install.sh gitee API 截断（200+rc=18）：exit 3 报响应可能不完整，不采信 tag"
  else
    bad "install.sh gitee API 截断处理不对：exit=${c} out=${out}"
  fi
  mkdir -p "$WORK/sh-nolatest"
  c=$(run_sh shnolatest404 --base "$BASE/no-such-latest-dir")
  expect_exit "install.sh --base 缺 latest 拒绝" 3 "$c"
  expect_in "install.sh --base 缺 latest：明确报该源没有 latest（HTTP 404）" "$WORK/sh.shnolatest404.log" "该源没有 latest（HTTP 404）"
  expect_not_in "install.sh --base 缺 latest：不误报成内容非法" "$WORK/sh.shnolatest404.log" "内容不是 X.Y.Z"
  c=$(run_sh latestempty --base "$BASE/latest-empty")
  expect_exit "install.sh --base latest 空内容拒绝" 3 "$c"
  expect_in "install.sh --base latest 空内容：报该源返回 HTTP 200 但内容为空" "$WORK/sh.latestempty.log" "该源返回 HTTP 200 但内容为空"
  c=$(run_sh latestbad --base "$BASE/latest-bad")
  expect_exit "install.sh --base latest 内容非法拒绝" 3 "$c"
  expect_in "install.sh --base latest 内容非法：报内容不是 X.Y.Z 纯数字三段（1.2）" "$WORK/sh.latestbad.log" "内容不是 X.Y.Z 纯数字三段（1.2）"
  expect_not_in "install.sh --base latest 内容非法：不误报成缺文件" "$WORK/sh.latestbad.log" "该源没有 latest"
# file:// 离线源缺 latest：curl 无 HTTP 响应（000/file 读取失败）分支必须仍被覆盖
c=$(run_sh shnolatestfile --base "file://$WORK/nolatest")
expect_exit "install.sh --base file:// 缺 latest 拒绝" 3 "$c"
expect_in "install.sh --base file:// 缺 latest：报拉取失败（连接失败/无 HTTP 响应）" "$WORK/sh.shnolatestfile.log" "拉取失败（连接失败/无 HTTP 响应）"
expect_not_in "install.sh --base file:// 缺 latest：不误报成 404" "$WORK/sh.shnolatestfile.log" "该源没有 latest（HTTP 404）"
  set +e
  PATH="$WORK/fakebin:$PATH" PK_ROOT="$WORK/root-gui-badver" \
    sh "$WORK/install-gui-it.sh" --base "$BASE/v$VERSION" --version '1.2.3;x' --dir "$WORK/gui-badver" \
    > "$WORK/gui.badver.log" 2>&1
  c=$?
  set -e
  expect_exit "install-gui.sh 非法 --version 拒绝" 2 "$c"
  expect_in "install-gui.sh 非法 --version：报纯数字三段" "$WORK/gui.badver.log" "纯数字三段"

  # build-site.sh：显式 PK_VERSION 走白名单 + sed 转义；非法 latest 回退有告警
  BS="$WORK/bsite"; mkdir -p "$BS/scripts/lib" "$BS/site" "$BS/cmd/pk-desktop" "$BS/dist"
  cp "$ROOT/scripts/build-site.sh" "$BS/scripts/build-site.sh"
  cp "$ROOT/scripts/lib/sign.sh" "$BS/scripts/lib/sign.sh"
  printf '__PK_VERSION__ __GUI_VERSION__\n' > "$BS/site/index.html"
  printf '%s\n' "$VERSION" > "$BS/scripts/latest"
  printf 'const guiVersion = "%s"\n' "$VERSION" > "$BS/cmd/pk-desktop/main.go"
  for bad in '1.2' '1.2.3;x' '1.2.3&x' 'v' ''; do
    set +e
    out=$(PATH="$RLFAKE:$PATH" PK_VERSION="$bad" sh "$BS/scripts/build-site.sh" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_VERSION"; then
      ok "build-site.sh PK_VERSION 非法（${bad}）exit 2"
    else
      bad "build-site.sh PK_VERSION 非法（${bad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(PATH="$RLFAKE:$PATH" PK_VERSION="v$VERSION" sh "$BS/scripts/build-site.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && [ "$(cat "$BS/site/dist/index.html" 2>/dev/null)" = "$VERSION $VERSION" ] \
     && ! printf '%s\n' "$out" | grep -qF "from PATH (hijack)"; then
    ok "build-site.sh 合法 PK_VERSION（v${VERSION}）注入正确且不采信假 PATH 工具（RLFAKE）"
  else
    bad "build-site.sh 合法 PK_VERSION 注入不对：exit=${c} html=$(cat "$BS/site/dist/index.html" 2>/dev/null) out=${out}"
  fi
  printf '1.2.3;x\n' > "$BS/scripts/latest"
  rm -f "$BS/dist/latest"
  set +e
  out=$(sh "$BS/scripts/build-site.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 内容不是 X.Y.Z" && printf '%s\n' "$out" | grep -qF "站点版本落为 dev"; then
    ok "build-site.sh latest 非法：告警并落为 dev（不静默冒充 version）"
  else
    bad "build-site.sh latest 非法未告警：exit=${c} out=${out}"
  fi
  # scripts/latest / dist/latest 含内部空白不得被删字符洗成合法版本
  printf '1. 2.3\n' > "$BS/scripts/latest"
  printf '1.2. 3\n' > "$BS/dist/latest"
  set +e
  out=$(sh "$BS/scripts/build-site.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "scripts/latest 内容不是 X.Y.Z" \
     && printf '%s\n' "$out" | grep -qF "dist/latest 内容不是 X.Y.Z" && printf '%s\n' "$out" | grep -qF "站点版本落为 dev"; then
    ok "build-site.sh latest 含内部空白拒绝（不删除空白洗成 1.2.3）"
  else
    bad "build-site.sh latest 内部空白应拒绝：exit=${c} out=${out}"
  fi

  # release-gitee.sh
  RGD="$WORK/rg-dist"; mkdir -p "$RGD/v$VERSION"
  printf '%s\n' "$VERSION" > "$RGD/latest"
  : > "$RGD/v$VERSION/checksums.txt"
  for tagbad in 'v1.2.4' '1.2.3' 'v1.2' 'bad' 'v1..2' 'v.1.2' 'v1.2.' 'v1. 2.3'; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-gitee.sh --tag "$tagbad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag"; then
      ok "release-gitee.sh 非法/不一致 --tag（${tagbad}）exit 2"
    else
      bad "release-gitee.sh 非法 --tag（${tagbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  for repobad in 'evil?x/y' 'a/b/c' 'onlyowner' 'bad owner/name' '.' '..' './b' 'a/..' ''; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-gitee.sh --repo "$repobad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--repo"; then
      ok "release-gitee.sh 非法 --repo（${repobad}）exit 2"
    else
      bad "release-gitee.sh 非法 --repo（${repobad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-gitee.sh --tag '' --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag"; then
    ok "release-gitee.sh 显式 --tag '' exit 2（不静默回落默认 tag）"
  else
    bad "release-gitee.sh --tag '' 应 exit 2：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-gitee.sh --tag '' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-gitee.sh dist 缺失时显式 --tag '' 仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-gitee.sh dist 缺失 + --tag '' 应先报参数错误：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-gitee.sh --tag bad 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-gitee.sh dist 缺失时非法 --tag 格式仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-gitee.sh dist 缺失 + --tag bad 应先报参数错误：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-gitee.sh --repo bad 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--repo / PK_GITEE_REPO" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-gitee.sh dist 缺失时非法 --repo 仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-gitee.sh dist 缺失 + --repo bad 应先报参数错误：exit=${c} out=${out}"
  fi
  for keepbad in abc ''; do
    set +e
    out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" PK_GITEE_KEEP_RELEASES="$keepbad" sh scripts/release-gitee.sh 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_GITEE_KEEP_RELEASES" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
      ok "release-gitee.sh dist 缺失时非法 PK_GITEE_KEEP_RELEASES（${keepbad}）仍先报 exit 2（不被 dist 检查掩盖）"
    else
      bad "release-gitee.sh dist 缺失 + PK_GITEE_KEEP_RELEASES=${keepbad} 应先报参数错误：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && DIST="$RGD" PK_GITEE_REPO= sh scripts/release-gitee.sh --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_GITEE_REPO"; then
    ok "release-gitee.sh 环境变量 PK_GITEE_REPO 显式空串：exit 2（不静默回落默认仓）"
  else
    bad "release-gitee.sh PK_GITEE_REPO 空串应 exit 2：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST= sh scripts/release-gitee.sh --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "DIST"; then
    ok "release-gitee.sh 环境变量 DIST 显式空串：exit 2（不静默回落 dist）"
  else
    bad "release-gitee.sh DIST 空串应 exit 2：exit=${c} out=${out}"
  fi
  RGEH="$WORK/rg-ge-home"; rm -rf "$RGEH"; mkdir -p "$RGEH"
  set +e
  out=$(cd "$ROOT" && DIST="$RGD" GITEE_TOKEN= HOME="$RGEH" PK_SECRETS_FILE= sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF '凭据文件不存在：（PK_SECRETS_FILE 不能为空' && ! printf '%s\n' "$out" | grep -qF '.pi/agent'; then
    ok "release-gitee.sh 环境变量 PK_SECRETS_FILE 显式空串：exit 3 报明 PK_SECRETS_FILE 为空（不静默改读默认凭据文件）"
  else
    bad "release-gitee.sh PK_SECRETS_FILE 空串应 exit 3 报空路径：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && env -u HOME -u PK_SECRETS_FILE GITEE_TOKEN= DIST="$RGD" sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF 'HOME 与 PK_SECRETS_FILE 都未设置' && ! printf '%s\n' "$out" | grep -qF 'unbound variable'; then
    ok "release-gitee.sh HOME 未设且 PK_SECRETS_FILE 未设：exit 3 报明 HOME/PK_SECRETS_FILE 未设（不误报 PK_SECRETS_FILE 为空）"
  else
    bad "release-gitee.sh HOME 未设应 exit 3 报明成因：exit=${c} out=${out}"
  fi
  for keepbad in 'abc' '-1' '1.5' ' 2' '2x' '' '１'; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" PK_GITEE_KEEP_RELEASES="$keepbad" sh scripts/release-gitee.sh --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_GITEE_KEEP_RELEASES"; then
      ok "release-gitee.sh 非法 PK_GITEE_KEEP_RELEASES（${keepbad}）在 dry-run 下也 exit 2"
    else
      bad "release-gitee.sh 非法 PK_GITEE_KEEP_RELEASES（${keepbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && DIST="$RGD" PK_GITEE_KEEP_RELEASES=0 sh scripts/release-gitee.sh --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "dry-run：没有上传"; then
    ok "release-gitee.sh PK_GITEE_KEEP_RELEASES=0 在 dry-run 下仍 exit 0"
  else
    bad "release-gitee.sh PK_GITEE_KEEP_RELEASES=0 dry-run 应 exit 0：exit=${c} out=${out}"
  fi
  for badlatest in '1.2.3;x' '1. 2.3'; do
    printf '%s\n' "$badlatest" > "$RGD/latest"
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-gitee.sh 2>&1); c=$?
    set -e
    if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是合法版本号"; then
      ok "release-gitee.sh dist/latest 非法版本（${badlatest}）exit 1"
    else
      bad "release-gitee.sh dist/latest 非法版本（${badlatest}）应 exit 1：exit=${c} out=${out}"
    fi
  done
  printf '%s\n' "$VERSION" > "$RGD/latest"
  # dist/v<版本> 是普通文件（不是目录）时必须报「不是目录」，不能误报成找不到
  RGVF="$WORK/rg-verfile"; mkdir -p "$RGVF"; printf '%s\n' "$VERSION" > "$RGVF/latest"; printf 'x\n' > "$RGVF/v$VERSION"
  set +e
  out=$(cd "$ROOT" && DIST="$RGVF" PK_SECRETS_FILE="$WORK/no-such-secrets.env" sh scripts/release-gitee.sh --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是目录" && ! printf '%s\n' "$out" | grep -qF "找不到"; then
    ok "release-gitee dist/v<版本> 是文件：exit 1 报不是目录（不误报找不到）"
  else
    bad "release-gitee dist/v<版本> 是文件应报不是目录：exit=${c} out=${out}"
  fi

  # release-gui 凭据读入口径（与 release-gitee 一致）：缺失/目录 → exit 3 + 分类报错（不落成用法错误 exit 2）
  RGGD="$WORK/rg-gui-dist"; mkdir -p "$RGGD/gui" "$WORK/rg-creds-is-a-dir"
  set +e
  out=$(cd "$ROOT" && DIST="$RGGD" PK_SECRETS_FILE="$WORK/no-such-secrets.env" sh scripts/release-gui.sh --prune-only 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "凭据文件不存在" && ! printf '%s\n' "$out" | grep -qF "没有 GITEE_TOKEN"; then
    ok "release-gui 凭据文件缺失：exit 3 报文件不存在（不误报缺键）"
  else
    bad "release-gui 凭据文件缺失应 exit 3 报文件不存在：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$RGGD" PK_SECRETS_FILE="$WORK/rg-creds-is-a-dir" sh scripts/release-gui.sh --prune-only 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "不是普通文件" && ! printf '%s\n' "$out" | grep -qF "凭据文件不存在"; then
    ok "release-gui 凭据路径是目录：exit 3 报不是普通文件（不误报不存在）"
  else
    bad "release-gui 凭据路径是目录应 exit 3 报不是普通文件：exit=${c} out=${out}"
  fi
  # 显式空串/非法仓库环境变量不静默回落（silent-invalid-config-fallback / unvalidated-repo-env 回归）
  for _rgenv in "PK_GITEE_REPO=" "PK_GH_REPO=" "PK_GITEE_REPO=evil?x/y" "PK_GH_REPO=onlyowner"; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGGD" env "$_rgenv" sh scripts/release-gui.sh --dry-run 2>&1); c=$?
    set -e
    _v=${_rgenv%%=*}
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "$_v"; then
      ok "release-gui.sh 环境变量（${_rgenv}）exit 2（不静默回落/不越权）"
    else
      bad "release-gui.sh ${_rgenv} 应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && DIST= sh scripts/release-gui.sh --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "DIST"; then
    ok "release-gui.sh 环境变量 DIST 显式空串：exit 2（不静默回落 dist）"
  else
    bad "release-gui.sh DIST 空串应 exit 2：exit=${c} out=${out}"
  fi
  # 空 HOME + 空路径文案断言：把 PK_SECRETS_FILE 改回 :- 会回落 $HOME/.pi/agent/...，两条断言都会红
  RGGH="$WORK/rg-gui-home"; rm -rf "$RGGH"; mkdir -p "$RGGH"
  set +e
  out=$(cd "$ROOT" && DIST="$RGGD" GITEE_TOKEN= HOME="$RGGH" PK_SECRETS_FILE= sh scripts/release-gui.sh --prune-only 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF 'PK_SECRETS_FILE 显式为空' && ! printf '%s\n' "$out" | grep -qF '.pi/agent'; then
    ok "release-gui.sh 环境变量 PK_SECRETS_FILE 显式空串：exit 3 报明 PK_SECRETS_FILE 为空（不静默改读默认凭据文件）"
  else
    bad "release-gui.sh PK_SECRETS_FILE 空串应 exit 3 报空路径：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && env -u HOME -u PK_SECRETS_FILE GITEE_TOKEN= DIST="$RGGD" sh scripts/release-gui.sh --prune-only 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF 'HOME 与 PK_SECRETS_FILE 都未设置' && ! printf '%s\n' "$out" | grep -qF 'unbound variable'; then
    ok "release-gui.sh HOME 未设且 PK_SECRETS_FILE 未设：exit 3 报明 HOME/PK_SECRETS_FILE 未设（不误报 PK_SECRETS_FILE 为空）"
  else
    bad "release-gui.sh HOME 未设应 exit 3 报明成因：exit=${c} out=${out}"
  fi
  # 显式空串的 CLI 参数不得静默回落默认行为（与 env 口径一致）
  for _rgflag in "--version" "--from-dir" "--tag" "--prune"; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGGD" GITEE_TOKEN= HOME="$RGGH" sh scripts/release-gui.sh "$_rgflag" '' --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "$_rgflag"; then
      ok "release-gui.sh 显式空串参数（${_rgflag} ''）exit 2（不静默回落默认）"
    else
      bad "release-gui.sh ${_rgflag} '' 应 exit 2：exit=${c} out=${out}"
    fi
  done

  # release-gitee 缺 token：「查看键名」提示必须是粘贴即用、路径已展开引用的命令（换 cwd 也能跑）
  RGS="$WORK/rg secrets dir"; mkdir -p "$RGS"
  printf 'OTHER_KEY=SECRET_SENTINEL_VALUE\n' > "$RGS/secrets.env"
  set +e
  out=$(cd "$ROOT" && GITEE_TOKEN= PK_SECRETS_FILE="$RGS/secrets.env" DIST="$RGD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "查看键名：" \
     && ! printf '%s\n' "$out" | grep -qF "SECRET_SENTINEL_VALUE"; then
    ok "release-gitee 缺 token：exit 3 并提示查看键名（不泄漏值）"
  else
    bad "release-gitee 缺 token 提示不对：exit=${c} out=${out}"
  fi
  diag=$(printf '%s\n' "$out" | sed -n 's/^.*查看键名：//p' | sed -n '1p')
  if [ -n "$diag" ] && printf '%s\n' "$diag" | grep -qF "$ROOT/scripts"; then
    ok "release-gitee 查看键名命令已展开脚本绝对路径"
  else
    bad "release-gitee 查看键名命令缺绝对路径：${diag}"
  fi
  # 不再 eval 被测脚本输出：测试自己按已知值构造期望命令串，先逐字比对脚本打印的文本，
  # 再用自己构造的命令（位置参数直调 sh -c）执行——被测脚本输出只用于比对，不进 shell 求值。
  _want_sd=$(cd "$ROOT/scripts" && pwd)
  _want_diag="sh -c '. \"\$1/lib/secrets.sh\"; secret_diagnose \"\$2\"' _ '${_want_sd}' '${RGS}/secrets.env'"
  if [ "$diag" = "$_want_diag" ]; then
    ok "release-gitee 查看键名命令逐字匹配期望（sh -c + 绝对路径，无附加片段）"
  else
    bad "release-gitee 查看键名命令与期望不符：got=${diag} want=${_want_diag}"
  fi
  set +e
  diag_out=$(cd / && sh -c '. "$1/lib/secrets.sh"; secret_diagnose "$2"' _ "$_want_sd" "$RGS/secrets.env" 2>&1); dc=$?
  set -e
  if [ "$dc" = 0 ] && printf '%s\n' "$diag_out" | grep -qF "文件存在且可读" \
     && printf '%s\n' "$diag_out" | grep -qF "OTHER_KEY" \
     && ! printf '%s\n' "$diag_out" | grep -qF "SECRET_SENTINEL_VALUE"; then
    ok "release-gitee 查看键名命令从 / 直接可执行且只列键名"
  else
    bad "release-gitee 查看键名命令执行不对：exit=${dc} out=${diag_out} cmd=${diag}"
  fi

  # release-gitee 上传前自愈 + 配额清理（假 curl：Gitee 附件 API）
  RGC="$WORK/rg-curl"; mkdir -p "$RGC"
  cat > "$RGC/curl" <<'PYFC'
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
method, out, url = "GET", None, ""
i = 0
while i < len(args):
    a = args[i]
    if a == "-X": method = args[i+1]; i += 2; continue
    if a == "-o": out = args[i+1]; i += 2; continue
    if a == "-w": i += 2; continue
    if a == "--config": i += 2; continue
    if a == "-F": i += 2; continue
    if a.startswith("http"): url = a
    i += 1
sp = os.environ["FAKE_STATE"]
st = json.load(open(sp))
st.setdefault("log", []).append([method, url])
code, body = 200, ""
get_fail = os.environ.get("FAKE_GET_FAIL", "")
if get_fail == "1":
    get_fail = "all"
if method == "GET" and os.environ.get("FAKE_NETFAIL") == "1" and ("/attach_files" in url or "/releases?" in url):
    json.dump(st, open(sp, "w"))
    sys.exit(7)
if method == "GET" and (get_fail == "all"
                        or (get_fail == "attach" and url.endswith("/attach_files"))
                        or (get_fail == "releases" and "/releases?" in url)):
    code, body = 500, '{"message":"boom"}'
elif method == "POST" and url.endswith("/releases"):
    code, body = 400, '{"message":"exists"}'
elif method == "GET" and "/releases/tags/" in url:
    if os.environ.get("FAKE_UNICODE_REL_ID") == "1":
        body = '{"id":"\uff11\uff11"}'
    else:
        body = '{"id":"abc"}' if os.environ.get("FAKE_BAD_REL_ID") == "1" else '{"id": 999}'
elif method == "GET" and url.endswith("/attach_files"):
    rid = url.split("/releases/")[1].split("/")[0]
    atts = st["attachments"].get(rid, [])
    if os.environ.get("FAKE_BAD_ATT_ID") == "1":
        atts = [dict(a, id="x%s" % a.get("id")) for a in atts]
    elif os.environ.get("FAKE_UNICODE_ATT_ID") == "1":
        atts = [dict(a, id="\uff11\uff11") for a in atts]
    body = json.dumps(atts)
elif method == "DELETE" and "/attach_files/" in url:
    if os.environ.get("FAKE_DELETE_FAIL") == "1":
        code, body = 500, '{"message":"boom"}'
    elif os.environ.get("FAKE_DELETE_404") == "1":
        code, body = 404, '{"message":"not found"}'
    else:
        parts = url.split("/releases/")[1].split("/")
        st["attachments"][parts[0]] = [a for a in st["attachments"].get(parts[0], []) if str(a.get("id")) != parts[2]]
        code = 204
elif method == "POST" and url.endswith("/attach_files"):
    if os.environ.get("FAKE_QUOTA") == "1":
        code, body = 400, '{"message":"验证失败：文件大小已超出仓库附件配额：1 GB"}'
    else:
        code, body = 201, '{"id": 1000}'
else:
    if "/releases?" in url:
        # 按 URL 里的 page/per_page 切片返回（分页用例用；无 page 参数默认 page=1）
        from urllib.parse import urlparse, parse_qs
        q = parse_qs(urlparse(url).query)
        try:
            page = int((q.get("page") or ["1"])[0])
            per = int((q.get("per_page") or ["100"])[0])
        except (TypeError, ValueError):
            page, per = 1, 100
        body = json.dumps(st["releases"][(page - 1) * per: page * per])
    else:
        body = json.dumps(st["releases"])
json.dump(st, open(sp, "w"))
if out:
    open(out, "w").write(body)
else:
    sys.stdout.write(body)
# -w '%{http_code}'：调用方用它取 HTTP 状态码，回显在 stdout
if any("%{http_code}" in a for a in args):
    sys.stdout.write(str(code))
PYFC
  chmod +x "$RGC/curl"
  RGFD="$WORK/rg-quota-dist"; mkdir -p "$RGFD/v$VERSION"
  printf '%s\n' "$VERSION" > "$RGFD/latest"
  for f in "packnest_${VERSION}_darwin_amd64.tar.gz" provenance.json sbom.cdx.json checksums.txt checksums.txt.sig; do
    : > "$RGFD/v$VERSION/$f"
  done
  RGS2="$WORK/rg-quota-state.json"
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"},{"id":12,"name":"keepme.bin"}],
 "101":[{"id":21,"name":"a.tar.gz"}],"102":[{"id":22,"name":"b.tar.gz"}],"103":[{"id":23,"name":"c.tar.gz"}]},
 "releases":[{"id":999,"tag_name":"v${VERSION}"},{"id":101,"tag_name":"v1.2.2"},{"id":102,"tag_name":"v1.2.1"},{"id":103,"tag_name":"v1.2.0"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "清理本 Release 同名旧附件：checksums.txt" \
     && printf '%s\n' "$out" | grep -qF "清理旧版本附件：v1.2.1" && printf '%s\n' "$out" | grep -qF "清理旧版本附件：v1.2.0" \
     && ! printf '%s\n' "$out" | grep -qF "清理旧版本附件：v1.2.2"; then
    ok "release-gitee 上传前自愈同名附件 + 只留最近 2 个版本（旧版本 Release 页保留）"
  else
    bad "release-gitee 自愈/配额清理不对：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
a = st["attachments"]
assert [x["name"] for x in a["101"]] == ["a.tar.gz"], a["101"]
assert a["102"] == [] and a["103"] == [], (a["102"], a["103"])
assert [x["name"] for x in a["999"]] == ["keepme.bin"], a["999"]
PYCHK
  then ok "release-gitee 配额清理：保留版本附件不动、非同名附件不动"; else bad "release-gitee 配额清理后状态不对"; fi
  # 配额满：HTTP 400 且响应体不回显，只给固定提示 + exit 3
  cat > "$RGS2" <<JSON
{"attachments":{},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_QUOTA=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "Gitee 仓库附件配额已满" \
     && ! printf '%s\n' "$out" | grep -qF "验证失败"; then
    ok "release-gitee 配额满：exit 3 + 固定提示（不回显响应体）"
  else
    bad "release-gitee 配额满提示不对：exit=${c} out=${out}"
  fi
  # KEEP=0：不清理旧版本附件（本 Release 同名附件仍先删）
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}],
 "102":[{"id":22,"name":"b.tar.gz"}],"103":[{"id":23,"name":"c.tar.gz"}]},
 "releases":[{"id":999,"tag_name":"v${VERSION}"},{"id":102,"tag_name":"v1.2.1"},{"id":103,"tag_name":"v1.2.0"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" PK_GITEE_KEEP_RELEASES=0 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "清理旧版本附件" \
     && printf '%s\n' "$out" | grep -qF "清理本 Release 同名旧附件：checksums.txt"; then
    ok "release-gitee KEEP=0：只删本 Release 同名附件，不清理旧版本"
  else
    bad "release-gitee KEEP=0 行为不对：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
a = st["attachments"]
assert a["999"] == [], a["999"]
assert [x["name"] for x in a["102"]] == ["b.tar.gz"], a["102"]
assert [x["name"] for x in a["103"]] == ["c.tar.gz"], a["103"]
PYCHK
  then ok "release-gitee KEEP=0：旧版本附件保持不动"; else bad "release-gitee KEEP=0 后旧版本附件被动了"; fi
  # DELETE 非 2xx：exit 3、不报完成、失败后不再上传（有界重试 3 次）
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}]},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_DELETE_FAIL=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "删除附件失败（HTTP 500）" \
     && ! printf '%s\n' "$out" | grep -qF "完成：" \
     && ! printf '%s\n' "$out" | grep -qF "清理本 Release 同名旧附件"; then
    ok "release-gitee 删除附件非 2xx：exit 3、不打印清理/完成"
  else
    bad "release-gitee 删除附件失败应 exit 3 且不打印清理/完成：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "POST" and u.endswith("/attach_files") for m, u in log), log
assert sum(1 for m, u in log if m == "DELETE") == 3, log
PYCHK
  then ok "release-gitee 删除附件失败：重试 3 次后中止、未上传任何附件"; else bad "release-gitee 删除附件失败后的请求序列不对"; fi
  # DELETE 404（附件已被删）：幂等视为成功，继续上传并完成
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_DELETE_404=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "完成：https://gitee.com/"; then
    ok "release-gitee 删除附件 404：视为已删并继续完成"
  else
    bad "release-gitee 删除附件 404 应视为成功：exit=${c} out=${out}"
  fi
  # 列附件非 2xx（500）：重试 3 次后 exit 3、不上传、不报完成
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}]},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_GET_FAIL=attach GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "列附件失败（HTTP 500）" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 列附件非 2xx：exit 3、不打印完成"
  else
    bad "release-gitee 列附件非 2xx 应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "POST" and u.endswith("/attach_files") for m, u in log), log
assert sum(1 for m, u in log if m == "GET" and u.endswith("/attach_files")) == 3, log
PYCHK
  then ok "release-gitee 列附件非 2xx：重试 3 次后中止、未上传任何附件"; else bad "release-gitee 列附件非 2xx 后的请求序列不对"; fi
  # 列 release 非 2xx（500）：exit 3、不上传、不报完成
  cat > "$RGS2" <<JSON
{"attachments":{},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_GET_FAIL=releases GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "列 release 失败（HTTP 500）" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 列 release 非 2xx：exit 3、不打印完成"
  else
    bad "release-gitee 列 release 非 2xx 应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "POST" and u.endswith("/attach_files") for m, u in log), log
assert sum(1 for m, u in log if m == "GET" and "/releases?" in u) == 3, log
PYCHK
  then ok "release-gitee 列 release 非 2xx：重试 3 次后中止、未上传任何附件"; else bad "release-gitee 列 release 非 2xx 后的请求序列不对"; fi
  # 清理阶段 curl 网络失败（非 0 退出）：exit 3、不上传
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}]},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_NETFAIL=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "网络失败（curl 未能取到状态码）" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 清理阶段 curl 网络失败：exit 3、不报 HTTP 0、不打印完成"
  else
    bad "release-gitee 清理阶段网络失败应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "POST" and u.endswith("/attach_files") for m, u in log), log
assert sum(1 for m, u in log if m == "GET" and u.endswith("/attach_files")) == 3, log
PYCHK
  then ok "release-gitee 网络失败：重试 3 次后中止、未上传任何附件"; else bad "release-gitee 网络失败后的请求序列不对"; fi
  # API 返回非数字 release id：exit 3、不发任何 DELETE/POST
  cat > "$RGS2" <<JSON
{"attachments":{},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_BAD_REL_ID=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "建/查 release 返回的 id 非法（应为数字）" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 非数字 release id：exit 3（shell 守卫拒绝）"
  else
    bad "release-gitee 非数字 release id 应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "DELETE" or (m == "POST" and u.endswith("/attach_files")) for m, u in log), log
PYCHK
  then ok "release-gitee 非数字 release id：未发任何 DELETE/上传"; else bad "release-gitee 非数字 release id 后仍发了 DELETE/POST"; fi
  # API 返回非数字附件 id：exit 3、不发任何 DELETE/POST
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}]},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_BAD_ATT_ID=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "附件 id 非法" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 非数字附件 id：exit 3"
  else
    bad "release-gitee 非数字附件 id 应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "DELETE" or (m == "POST" and u.endswith("/attach_files")) for m, u in log), log
PYCHK
  then ok "release-gitee 非数字附件 id：未发任何 DELETE/上传"; else bad "release-gitee 非数字附件 id 后仍发了 DELETE/POST"; fi
  # 全角数字 release id 由 shell 守卫（case [0-9]）拦下：断言必须命中 shell 专属文案，
  # 不能只匹配与 Python「release id 非法」共有的 "id 非法"（否则退回 str.isdigit() 也照样绿）
  # 全角附件 id 走 Python as_id/ascii_digits（shell 不校验附件 id），真正覆盖 Unicode 数字分支
  cat > "$RGS2" <<JSON
{"attachments":{},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_UNICODE_REL_ID=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "建/查 release 返回的 id 非法（应为数字）" && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 全角数字 release id：exit 3（shell 守卫拒绝，未落 Python as_id）"
  else
    bad "release-gitee 全角数字 release id 应 exit 3：exit=${c} out=${out}"
  fi
  cat > "$RGS2" <<JSON
{"attachments":{"999":[{"id":11,"name":"checksums.txt"}]},"releases":[{"id":999,"tag_name":"v${VERSION}"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" FAKE_UNICODE_ATT_ID=1 GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "附件 id 非法" && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 全角数字附件 id：exit 3（ascii_digits 拒 Unicode 数字）"
  else
    bad "release-gitee 全角数字附件 id 应 exit 3：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
assert not any(m == "DELETE" or (m == "POST" and u.endswith("/attach_files")) for m, u in log), log
PYCHK
  then ok "release-gitee 全角数字附件 id：未发任何 DELETE/上传"; else bad "release-gitee 全角数字附件 id 后仍发了 DELETE/POST"; fi
  # 全角数字 tag（v１.0.0）不是合法版本号：vkey 必须跳过它，不能当旧版本清理
  cat > "$RGS2" <<JSON
{"attachments":{"999":[],"101":[{"id":21,"name":"a.tar.gz"}],"102":[{"id":22,"name":"b.tar.gz"}]},
 "releases":[{"id":999,"tag_name":"v${VERSION}"},{"id":101,"tag_name":"v１.0.0"},{"id":102,"tag_name":"v1.2.1"}]}
JSON
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGS2" GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "清理旧版本附件" \
     && printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 全角数字 tag（v１.0.0）不当版本号：跳过不清理"
  else
    bad "release-gitee 全角数字 tag 处理不对：exit=${c} out=${out}"
  fi
  if python3 - "$RGS2" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
a = st["attachments"]
assert [x["name"] for x in a["101"]] == ["a.tar.gz"], a["101"]
assert [x["name"] for x in a["102"]] == ["b.tar.gz"], a["102"]
PYCHK
  then ok "release-gitee 全角数字 tag：附件保持不动"; else bad "release-gitee 全角数字 tag 的附件被误清理"; fi
  # 分页：>100 条 release 必须跨页合并（fake curl 按 page 切片），第二页旧版本附件也要清理
  RGP="$WORK/rg-page-state.json"
  "$PY" - "$RGP" "$VERSION" <<'PY'
import json, sys
path, ver = sys.argv[1], sys.argv[2]
rels = [{"id": 999, "tag_name": "v%s" % ver}]
for i in range(105):
    rels.append({"id": 1000 + i, "tag_name": "v1.0.%d" % i})
atts = {"999": [{"id": 11, "name": "checksums.txt"}], "1102": [{"id": 11021, "name": "page2.bin"}]}
json.dump({"attachments": atts, "releases": rels}, open(path, "w"))
PY
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGP" GITEE_TOKEN=dummy PK_GITEE_KEEP_RELEASES=1 DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "清理旧版本附件：v1.0.102" \
     && printf '%s\n' "$out" | grep -qF "清理本 Release 同名旧附件：checksums.txt"; then
    ok "release-gitee 分页：跨页合并（>100 条 release）并清理第二页旧版本附件"
  else
    bad "release-gitee 分页跨页合并/清理不对：exit=${c} out=${out}"
  fi
  if python3 - "$RGP" <<'PYCHK'
import json, sys
st = json.load(open(sys.argv[1]))
log = st.get("log", [])
pages = [u for m, u in log if m == "GET" and "/releases?" in u]
assert any("page=2" in u for u in pages), pages
assert st["attachments"].get("1102") == [], st["attachments"].get("1102")
PYCHK
  then ok "release-gitee 分页：确实请求了 page=2 且第二页附件已删除"; else bad "release-gitee 分页未请求第二页或未删除第二页附件"; fi
  # 分页上限：每页都满 100 条（5000 条）→ 50 页后报错 exit 3（不无限循环）
  RGP2="$WORK/rg-page-cap.json"
  "$PY" - "$RGP2" <<'PY'
import json, sys
rels = [{"id": 3000 + i, "tag_name": "v1.0.%d" % i} for i in range(5000)]
json.dump({"attachments": {}, "releases": rels}, open(sys.argv[1], "w"))
PY
  fresh_hook
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$RGC/curl" FAKE_STATE="$RGP2" GITEE_TOKEN=dummy DIST="$RGFD" \
    sh scripts/release-gitee.sh 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && printf '%s\n' "$out" | grep -qF "列 release 分页超过 50 页" \
     && ! printf '%s\n' "$out" | grep -qF "完成："; then
    ok "release-gitee 分页：超过 50 页上限报错 exit 3（不死循环）"
  else
    bad "release-gitee 分页 50 页上限应 exit 3：exit=${c} out=${out}"
  fi


  # release-github.sh
  for tagbad in 'v1.2.4' '1.2.3' 'bad' 'v1..2' 'v.1.2' 'v1.2.' 'v1. 2.3'; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-github.sh --tag "$tagbad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag"; then
      ok "release-github.sh 非法/不一致 --tag（${tagbad}）exit 2"
    else
      bad "release-github.sh 非法 --tag（${tagbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  for repobad in 'a/b/c' 'evil?x/y' 'onlyowner' 'bad owner/name' '.' '..' './b' 'a/..' ''; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-github.sh --repo "$repobad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--repo"; then
      ok "release-github.sh 非法 --repo（${repobad}）exit 2"
    else
      bad "release-github.sh 非法 --repo（${repobad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  # 同类交叉用例（照 release-gitee 的写法）：dist 缺失（exit 1）不得掩盖参数校验（exit 2）
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-github.sh --tag '' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-github.sh dist 缺失时显式 --tag '' 仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-github.sh dist 缺失 + --tag '' 应先报参数错误：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-github.sh --tag bad 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-github.sh dist 缺失时非法 --tag 格式仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-github.sh dist 缺失 + --tag bad 应先报参数错误：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$WORK/rg-nodist" sh scripts/release-github.sh --repo bad 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--repo" && ! printf '%s\n' "$out" | grep -qF "先跑 make release"; then
    ok "release-github.sh dist 缺失时非法 --repo 仍先报 exit 2（不被 dist 检查掩盖）"
  else
    bad "release-github.sh dist 缺失 + --repo bad 应先报参数错误：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-github.sh --tag '' --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag"; then
    ok "release-github.sh 显式 --tag '' exit 2（不静默回落默认 tag）"
  else
    bad "release-github.sh --tag '' 应 exit 2：exit=${c} out=${out}"
  fi
  for _ghenv in "PK_GH_REPO=" "PK_GH_REPO=bad owner/name"; do
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" env "$_ghenv" sh scripts/release-github.sh 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_GH_REPO"; then
      ok "release-github.sh 环境变量（${_ghenv}）exit 2（不静默回落/不越权）"
    else
      bad "release-github.sh ${_ghenv} 应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && DIST= sh scripts/release-github.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "DIST"; then
    ok "release-github.sh 环境变量 DIST 显式空串：exit 2（不静默回落 dist）"
  else
    bad "release-github.sh DIST 空串应 exit 2：exit=${c} out=${out}"
  fi
  for badlatest in '1.2.3;x' '1. 2.3'; do
    printf '%s\n' "$badlatest" > "$RGD/latest"
    set +e
    out=$(cd "$ROOT" && DIST="$RGD" sh scripts/release-github.sh 2>&1); c=$?
    set -e
    if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是合法版本号"; then
      ok "release-github.sh dist/latest 非法版本（${badlatest}）exit 1"
    else
      bad "release-github.sh dist/latest 非法版本（${badlatest}）应 exit 1：exit=${c} out=${out}"
    fi
  done
  printf '%s\n' "$VERSION" > "$RGD/latest"
  # gh release view 鉴权/网络失败不得被当成 release 不存在而误入 create
  for f in "packnest_${VERSION}_darwin_arm64.tar.gz" provenance.json sbom.cdx.json; do
    printf 'x\n' > "$RGD/v$VERSION/$f"
  done
  GHF="$WORK/rg-ghfake"; mkdir -p "$GHF"
  cat > "$GHF/gh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
  "release view")
    case "${FAKE_GH_MODE:-authfail}" in
      authfail) echo 'HTTP 401: Bad credentials' >&2; exit 1 ;;
      notfound) echo 'HTTP 404: Not Found' >&2; exit 1 ;;
      cmdnotfound) echo 'gh: command not found' >&2; exit 1 ;;
    esac ;;
  "release create") exit 0 ;;
esac
exit 0
SH
  chmod +x "$GHF/gh"
  : > "$WORK/rg-ghfake.log"
  set +e
  out=$(cd "$ROOT" && PATH="$GHF:$PATH" FAKE_GH_MODE=authfail DIST="$RGD" FAKE_GH_LOG="$WORK/rg-ghfake.log" sh scripts/release-github.sh 2>&1); c=$?
  set -e
  if [ "$c" = "3" ] && printf '%s\n' "$out" | grep -qF "鉴权/网络" && ! grep -qF "release create" "$WORK/rg-ghfake.log"; then
    ok "release-github：gh release view 鉴权/网络失败 exit 3 且不误入 create"
  else
    bad "release-github gh release view 失败归类不对：exit=${c} out=${out} ghlog=$(cat "$WORK/rg-ghfake.log" 2>/dev/null || true)"
  fi
  # “command not found” 含 not found 子串，不得被裸通配吞进 create 路径
  : > "$WORK/rg-ghfake.log"
  set +e
  out=$(cd "$ROOT" && PATH="$GHF:$PATH" FAKE_GH_MODE=cmdnotfound DIST="$RGD" FAKE_GH_LOG="$WORK/rg-ghfake.log" sh scripts/release-github.sh 2>&1); c=$?
  set -e
  if [ "$c" = "3" ] && printf '%s\n' "$out" | grep -qF "鉴权/网络" && ! grep -qF "release create" "$WORK/rg-ghfake.log"; then
    ok "release-github：command not found 不被当 release 不存在（exit 3 不进 create）"
  else
    bad "release-github command not found 归类不对：exit=${c} out=${out} ghlog=$(cat "$WORK/rg-ghfake.log" 2>/dev/null || true)"
  fi
  # view 明确 404 → 必须走 create 正路径，并继续 edit/upload
  : > "$WORK/rg-ghfake.log"
  set +e
  out=$(cd "$ROOT" && PATH="$GHF:$PATH" FAKE_GH_MODE=notfound DIST="$RGD" FAKE_GH_LOG="$WORK/rg-ghfake.log" sh scripts/release-github.sh 2>&1); c=$?
  set -e
  if [ "$c" = "0" ] && grep -qF "release create" "$WORK/rg-ghfake.log" \
     && grep -qF "release edit" "$WORK/rg-ghfake.log" && grep -qF "release upload" "$WORK/rg-ghfake.log"; then
    ok "release-github：view 404 → create 正路径并继续 edit/upload"
  else
    bad "release-github 404→create 正路径不对：exit=${c} out=${out} ghlog=$(cat "$WORK/rg-ghfake.log" 2>/dev/null || true)"
  fi

  # verify-release.sh：--version / --tag / --base 白名单
  for vbad in '1.2' '1.2.3;x' '../x' '1..2' '.1.2' '1.2.' '1. 2.3' '.' '..'; do
    set +e
    out=$(cd "$ROOT" && sh scripts/verify-release.sh --version "$vbad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "X.Y.Z"; then
      ok "verify-release.sh 非法 --version（${vbad}）exit 2"
    else
      bad "verify-release.sh 非法 --version（${vbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$ROOT" && sh scripts/verify-release.sh --version "$VERSION" --tag 'bad' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag"; then
    ok "verify-release.sh 非法/不一致 --tag exit 2"
  else
    bad "verify-release.sh 非法 --tag 应 exit 2：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && sh scripts/verify-release.sh --version "$VERSION" --tag 'v1.2.3;x' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--tag 必须是 vX.Y.Z"; then
    ok "verify-release.sh --tag 格式白名单（v1.2.3;x）exit 2"
  else
    bad "verify-release.sh --tag 格式非法应 exit 2：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && sh scripts/verify-release.sh --base 'file://x y' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--base"; then
    ok "verify-release.sh 含空白的 --base exit 2"
  else
    bad "verify-release.sh 含空白的 --base 应 exit 2：exit=${c} out=${out}"
  fi

  # release-gui.sh --prune
  for pbad in '1+9' 'abc' '3x' '08' '007'; do
    set +e
    out=$(cd "$ROOT" && sh scripts/release-gui.sh --prune-only --prune "$pbad" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--prune"; then
      ok "release-gui.sh --prune 非数字/前导零（${pbad}）exit 2"
    else
      bad "release-gui.sh --prune 非数字/前导零（${pbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done

  # publish.sh：v 前缀与其余脚本同口径（剥 v 后校验）；下载 404 / 网络错误分流；gh repo view 失败不误建仓
  _p_sha=$("$PY" -c 'print("a"*64)')
  set +e
  out=$(cd "$WORK" && sh "$ROOT/packaging/setup-pk/publish.sh" --version v1.7.0 --sha256 "$_p_sha" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "版本 v1.7.0"; then
    ok "publish.sh：--version v1.7.0 剥 v 前缀后接受（与 install.sh 同口径）"
  else
    bad "publish.sh --version v 前缀处理不对（exit ${c}）：${out}"
  fi
  PUB_T="$WORK/pub-test"; mkdir -p "$PUB_T/packaging/setup-pk" "$PUB_T/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_T/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_T/packaging/setup-pk/publish.sh"
  cat > "$WORK/pub-fake-git-ok" <<'SH'
#!/bin/sh
for a in "$@"; do
  if [ "$a" = rev-parse ]; then printf '1111111111111111111111111111111111111111\n'; exit 0; fi
done
exit 0
SH
  chmod +x "$WORK/pub-fake-git-ok"
  cat > "$WORK/pub-fake-git-notag" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") printf 'git@github.com:nekoleamo/packnest.git\n'; exit 0 ;;
esac
case "$1" in
  rev-parse) exit 1 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-fake-git-notag"
  cat > "$WORK/pub-fake-git-empty" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") printf 'git@github.com:nekoleamo/packnest.git\n'; exit 0 ;;
esac
case "$1" in
  rev-parse) printf 'deadbeef\n'; exit 0 ;;
  show) exit 0 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-fake-git-empty"
  cat > "$WORK/pub-fake-git-fork" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") printf 'https://user:secret@github.com/someone/packnest-fork.git\n'; exit 0 ;;
esac
case "$1" in
  rev-parse) printf 'deadbeef\n'; exit 0 ;;
  show) printf 'fake-install-script\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-fake-git-fork"
  printf '#!/bin/sh\nexit 0\n' > "$WORK/pub-fake-gh-ok"; chmod +x "$WORK/pub-fake-gh-ok"
  "$PY" - "$PUB_T/packaging/setup-pk/publish.sh" "$WORK/pub-fake-git-notag" "$WORK/pub-fake-git-empty" "$WORK/pub-fake-git-norepo" "$WORK/pub-fake-git-ok" "$WORK/pub-fake-git-fork" "$WORK/pub-fake-gh-ok" <<'PY'
import sys
p, notag, empty, norepo, okfake, fork, ghok = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6], sys.argv[7]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = gh ]; then printf "%s\\n" "' + ghok + '"; return 0; fi; if [ "$1" = git ]; then case "${PUB_FAKE_GIT:-notag}" in '
      'notag) printf "%s\\n" "' + notag + '" ;; empty) printf "%s\\n" "' + empty + '" ;; norepo) printf "%s\\n" "' + norepo + '" ;; fork) printf "%s\\n" "' + fork + '" ;; ok) printf "%s\\n" "' + okfake + '" ;; esac; return 0; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(PUB_FAKE_GIT=notag sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --owner ok --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "本机仓库没有 tag v1.7.0"; then
    ok "publish.sh：本机缺 tag 报「没有 tag v1.7.0」exit 3"
  else
    bad "publish.sh 缺 tag 文案不对（exit ${c}）：${out}"
  fi
  cat > "$WORK/pub-fake-git-norepo" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'false\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-fake-git-norepo"
  set +e
  out=$(PUB_FAKE_GIT=norepo sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --owner ok --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "当前目录不是 git 仓库"; then
    ok "publish.sh：不在 git 仓库内报「不是 git 仓库」exit 3"
  else
    bad "publish.sh 非 git 仓库文案不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(PUB_FAKE_GIT=empty sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --owner ok --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "tag v1.7.0 上没有 scripts/install.sh"; then
    ok "publish.sh：tag 上缺 install.sh 或内容为空 exit 3"
  else
    bad "publish.sh tag 缺 install.sh 文案不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(PUB_FAKE_GIT=fork sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --owner ok --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "当前 clone 不是官方 packnest 仓库" \
     && contains "$out" "https://***@github.com/someone/packnest-fork.git" \
     && ! contains "$out" "user:secret"; then
    ok "publish.sh：现算 sha256 时 clone origin 非官方仓库 exit 3，且凭据已脱敏"
  else
    bad "publish.sh 非官方 clone（算 sha256 路径）文案不对（exit ${c}）：${out}"
  fi
  # 默认版本路径：tag --list 乱序 + gui-v* 排除 → 选最高三段版本
  PUB_VT="$WORK/pub-ver-test"; rm -rf "$PUB_VT"; mkdir -p "$PUB_VT/packaging/setup-pk" "$PUB_VT/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_VT/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$PUB_VT/packaging/setup-pk/"
  cp -R "$ROOT/packaging/setup-pk/examples" "$PUB_VT/packaging/setup-pk/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_VT/packaging/setup-pk/publish.sh"
  cat > "$WORK/pub-ver-git" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") printf 'git@github.com:nekoleamo/packnest.git\n'; exit 0 ;;
  "tag --list") printf 'v1.9.0\ngui-v9.9.9\nv1.10.0\nv0.2.3\n'; exit 0 ;;
esac
case "$1" in
  rev-parse) printf 'deadbeef\n'; exit 0 ;;
  show) printf 'fake-install-script\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-ver-git"
  "$PY" - "$PUB_VT/packaging/setup-pk/publish.sh" "$WORK/pub-ver-git" <<'PY'
import sys
p, git = sys.argv[1], sys.argv[2]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = git ]; then printf "%s\\n" "' + git + '"; return 0; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(sh "$PUB_VT/packaging/setup-pk/publish.sh" --dry-run --owner ok 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "版本 v1.10.0"; then
    ok "publish.sh：默认版本从 tag 列表选最高三段（v1.10.0 > v1.9.0，排除 gui-v9.9.9）"
  else
    bad "publish.sh 默认版本选择不对（exit ${c}）：${out}"
  fi
  # 默认版本路径：tag --list 为空（不带 --version）→ exit 3；origin 非官方仓库 → exit 3
  PUB_VTE="$WORK/pub-ver-empty-test"; rm -rf "$PUB_VTE"; mkdir -p "$PUB_VTE/packaging/setup-pk" "$PUB_VTE/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_VTE/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$PUB_VTE/packaging/setup-pk/"
  cp -R "$ROOT/packaging/setup-pk/examples" "$PUB_VTE/packaging/setup-pk/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_VTE/packaging/setup-pk/publish.sh"
  cat > "$WORK/pub-ver-empty-git" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") if [ "${PUB_VTE_FORK:-0}" = 1 ]; then printf 'https://github.com/someone/packnest-fork.git\n'; else printf 'git@gitee.com:null_593_5354/packnest.git\n'; fi; exit 0 ;;
  "tag --list") exit 0 ;;
esac
case "$1" in
  rev-parse) exit 1 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-ver-empty-git"
  "$PY" - "$PUB_VTE/packaging/setup-pk/publish.sh" "$WORK/pub-ver-empty-git" <<'PY'
import sys
p, git = sys.argv[1], sys.argv[2]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = git ]; then printf "%s\\n" "' + git + '"; return 0; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(sh "$PUB_VTE/packaging/setup-pk/publish.sh" --dry-run --owner ok 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "本机仓库没有 vX.Y.Z tag（先 git fetch --tags，或用 --version 指定）"; then
    ok "publish.sh：不带 --version 且 tag 列表为空报「没有 vX.Y.Z tag」exit 3"
  else
    bad "publish.sh 空 tag 列表文案不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(PUB_VTE_FORK=1 sh "$PUB_VTE/packaging/setup-pk/publish.sh" --dry-run --owner ok 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "当前 clone 不是官方 packnest 仓库"; then
    ok "publish.sh：默认版本路径 clone origin 非官方仓库 exit 3"
  else
    bad "publish.sh 非官方 clone（默认版本路径）文案不对（exit ${c}）：${out}"
  fi
  # publish.sh sha256_of 调用点端到端：哈希工具失败必须 exit 4 且清理临时文件
  PUB_SHAT="$WORK/pub-sha-test"; rm -rf "$PUB_SHAT"; mkdir -p "$PUB_SHAT/packaging/setup-pk" "$PUB_SHAT/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_SHAT/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_SHAT/packaging/setup-pk/publish.sh"
  cat > "$WORK/pub-sha-git" <<'SH'
#!/bin/sh
case "$1 $2" in
  "rev-parse --is-inside-work-tree") printf 'true\n'; exit 0 ;;
  "remote get-url") printf 'git@github.com:nekoleamo/packnest.git\n'; exit 0 ;;
esac
case "$1" in
  rev-parse) printf 'deadbeef\n'; exit 0 ;;
  show) printf 'fake-install-script\n'; exit 0 ;;
esac
exit 0
SH
  chmod +x "$WORK/pub-sha-git"
  cat > "$WORK/pub-sha-mktemp" <<'SH'
#!/bin/sh
p=$(/usr/bin/mktemp)
printf '%s\n' "$p" >> "$PUB_TMP_LOG"
printf '%s\n' "$p"
SH
  chmod +x "$WORK/pub-sha-mktemp"
  printf '#!/bin/sh\nexit 1\n' > "$WORK/pub-sha-fail"; chmod +x "$WORK/pub-sha-fail"
  "$PY" - "$PUB_SHAT/packaging/setup-pk/publish.sh" "$WORK/pub-sha-git" "$WORK/pub-sha-fail" "$WORK/pub-sha-mktemp" <<'PY'
import sys
p, git, shafail, mktemp = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = git ]; then printf "%s\\n" "' + git + '"; return 0; fi; '
      'if [ "$1" = shasum ]; then printf "%s\\n" "' + shafail + '"; return 0; fi; '
      'if [ "$1" = mktemp ]; then printf "%s\\n" "' + mktemp + '"; return 0; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(cd "$WORK" && PUB_TMP_LOG="$WORK/pub-sha-tmp.log" sh "$PUB_SHAT/packaging/setup-pk/publish.sh" --version 1.7.0 --dry-run 2>&1); c=$?
  set -e
  _tmppath=$(sed -n '1p' "$WORK/pub-sha-tmp.log" 2>/dev/null || true)
  if [ "$c" = 4 ] && printf '%s\n' "$out" | grep -qF "系统 shasum 执行失败" \
     && [ -n "$_tmppath" ] && [ ! -e "$_tmppath" ]; then
    ok "publish.sh：本地 tag 取出的 install.sh 走 sha256_of，工具失败 exit 4 且清理临时文件"
  else
    bad "publish.sh sha256_of 调用点失败处理不对（exit ${c}，tmp=${_tmppath}）：${out}"
  fi
  # sha256_of 各分支：sha256sum 回退 / 失败 / 空输出 / 解析失败
  SHAF_T="$WORK/shafile"; printf 'hello\n' > "$SHAF_T"
  SHAF_HELLO="2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"
  cat > "$WORK/pub-fake-sha256sum" <<'SH'
#!/bin/sh
case "${FAKE_SS:-ok}" in
  ok) printf '%s  %s\n' "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae" "$1"; exit 0 ;;
  fail) echo "boom" >&2; exit 1 ;;
  empty) exit 0 ;;
esac
SH
  chmod +x "$WORK/pub-fake-sha256sum"
  printf '#!/bin/sh\nexit 1\n' > "$WORK/pub-fake-cut-fail"; chmod +x "$WORK/pub-fake-cut-fail"
  mk_shaf() {
    {
      printf 'CUTBIN=%s\n' "${1:-$(command -v cut)}"
      printf 'sysbin() { if [ "$1" = shasum ]; then return 1; fi; if [ "$1" = sha256sum ]; then printf "%%s\\n" "%s"; return 0; fi; return 1; }\n' "$WORK/pub-fake-sha256sum"
      awk '/^sha256_of\(\)/,/^}/' "$ROOT/packaging/setup-pk/publish.sh"
    } > "$WORK/pub-shaf.sh"
  }
  mk_shaf
  set +e
  out=$(FAKE_SS=ok sh -c '. "$1"; sha256_of "$2"' _ "$WORK/pub-shaf.sh" "$SHAF_T" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && [ "$out" = "$SHAF_HELLO" ]; then
    ok "publish.sh：sha256_of 无 shasum 时回落 sha256sum 并输出哈希"
  else
    bad "publish.sh sha256_of sha256sum 分支不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(FAKE_SS=fail sh -c '. "$1"; sha256_of "$2"' _ "$WORK/pub-shaf.sh" "$SHAF_T" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && contains "$out" "系统 sha256sum 执行失败"; then
    ok "publish.sh：sha256_of sha256sum 失败 exit 1 并报错"
  else
    bad "publish.sh sha256_of sha256sum 失败分支不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(FAKE_SS=empty sh -c '. "$1"; sha256_of "$2"' _ "$WORK/pub-shaf.sh" "$SHAF_T" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && contains "$out" "系统 sha256 工具输出为空"; then
    ok "publish.sh：sha256_of 工具空输出 exit 1 并报输出为空"
  else
    bad "publish.sh sha256_of 空输出分支不对（exit ${c}）：${out}"
  fi
  mk_shaf "$WORK/pub-fake-cut-fail"
  set +e
  out=$(FAKE_SS=ok sh -c '. "$1"; sha256_of "$2"' _ "$WORK/pub-shaf.sh" "$SHAF_T" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && contains "$out" "解析 sha256 输出失败"; then
    ok "publish.sh：sha256_of 解析失败（cut 退出非 0）exit 1 并报解析失败"
  else
    bad "publish.sh sha256_of 解析失败分支不对（exit ${c}）：${out}"
  fi
  PUB_GHB="$WORK/pub-ghbin"; mkdir -p "$PUB_GHB"
  printf '#!/bin/sh\ncase "$1 $2" in\n  "repo view") echo "HTTP 401: Bad credentials" >&2; exit 1 ;;\n  "repo create") echo "should not create" >&2; exit 99 ;;\nesac\nexit 0\n' > "$PUB_GHB/gh"; chmod +x "$PUB_GHB/gh"
  set +e
  out=$(cd "$WORK" && PK_GH_BIN="$PUB_GHB/gh" sh "$ROOT/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner okowner --repo setup-pk 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "查询仓库 okowner/setup-pk 失败（鉴权/网络）" && ! contains "$out" "创建 okowner/setup-pk"; then
    ok "publish.sh：gh repo view 失败 exit 3，不误当仓库不存在而建仓"
  else
    bad "publish.sh gh repo view 失败分类不对（exit ${c}）：${out}"
  fi
  # publish.sh：白名单提醒分支（OWNER_LC/REPO_LC 大小写归一）真实路径覆盖（fake gh/git 全绿路径）
  cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$PUB_T/packaging/setup-pk/"
  cp -R "$ROOT/packaging/setup-pk/examples" "$PUB_T/packaging/setup-pk/"
  PUB_RB="$WORK/pub-runbin"; mkdir -p "$PUB_RB"
  printf '#!/bin/sh\nexit 0\n' > "$PUB_RB/gh"
  printf '#!/bin/sh\nfor a in "$@"; do\n  if [ "$a" = rev-parse ]; then printf "%%s\\n" 1111111111111111111111111111111111111111; exit 0; fi\ndone\nexit 0\n' > "$PUB_RB/git"
  chmod +x "$PUB_RB/gh" "$PUB_RB/git"
  set +e
  out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner Nekoleamo --repo Setup-PK 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "⚠ 必做" && contains "$out" "更新为 1111111111111111111111111111111111111111" && ! contains "$out" "不涉及"; then
    ok "publish.sh：--owner Nekoleamo --repo Setup-PK 大小写归一后命中「必做」白名单提醒"
  else
    bad "publish.sh 大写 owner/repo 提醒分支不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "⚠ 必做" && ! contains "$out" "不涉及"; then
    ok "publish.sh：默认 owner/repo（nekoleamo/setup-pk）命中「必做」白名单提醒"
  else
    bad "publish.sh 默认 owner/repo 提醒分支不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner okowner 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "不涉及" && ! contains "$out" "必做"; then
    ok "publish.sh：非 nekoleamo/setup-pk 仓库命中「不涉及」提醒"
  else
    bad "publish.sh 其它仓库提醒分支不对（exit ${c}）：${out}"
  fi
  # 显式空串/非法 owner/repo 环境变量不静默回落（silent-invalid-config-fallback / unvalidated-repo-env 回归）
  for _pubenv in "PK_GH_OWNER=" "PK_SETUP_REPO=" "PK_GH_OWNER=bad owner" "PK_SETUP_REPO=a/b"; do
    set +e
    out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO "$_pubenv" PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
    set -e
    _v=${_pubenv%%=*}
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "$_v"; then
      ok "publish.sh 环境变量（${_pubenv}）exit 2（不静默回落/不越权）"
    else
      bad "publish.sh ${_pubenv} 应 exit 2：exit=${c} out=${out}"
    fi
  done
  set +e
  out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner '' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--owner/--repo"; then
    ok "publish.sh 显式 --owner '' exit 2（不静默回落默认 owner）"
  else
    bad "publish.sh --owner '' 应 exit 2：exit=${c} out=${out}"
  fi
  # PK_GITEE_REPO 与 GitHub 发布无关（脚本从不读取）：设空/非法也不得阻断
  set +e
  out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO PK_GITEE_REPO= PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "dry-run"; then
    ok "publish.sh PK_GITEE_REPO= 不再阻断发布（未使用的配置变量已删除）"
  else
    bad "publish.sh PK_GITEE_REPO= 不应阻断：exit=${c} out=${out}"
  fi
  # 显式空串的 CLI 参数不得静默回落自动推导
  for _pubflag in "--version" "--sha256"; do
    set +e
    out=$(cd "$WORK" && env -u PK_GH_OWNER -u PK_SETUP_REPO -u PK_GITEE_REPO PUB_FAKE_GIT=ok PATH="$PUB_RB:$PATH" sh "$PUB_T/packaging/setup-pk/publish.sh" "$_pubflag" '' --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "$_pubflag"; then
      ok "publish.sh 显式空串参数（${_pubflag} ''）exit 2（不静默回落自动推导）"
    else
      bad "publish.sh ${_pubflag} '' 应 exit 2：exit=${c} out=${out}"
    fi
  done

  # publish.sh 固定 gh 解析口径：缺 gh exit 4，且不采信 PATH 里的同名 gh
  PUB_NOGH="$WORK/pub-nogh"; rm -rf "$PUB_NOGH"; mkdir -p "$PUB_NOGH/packaging/setup-pk" "$PUB_NOGH/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_NOGH/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_NOGH/packaging/setup-pk/publish.sh"
  cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$PUB_NOGH/packaging/setup-pk/"
  cp -R "$ROOT/packaging/setup-pk/examples" "$PUB_NOGH/packaging/setup-pk/"
  mkdir -p "$WORK/pub-nogh-bin"
  printf '#!/bin/sh\nexit 0\n' > "$WORK/pub-nogh-bin/gh"; chmod +x "$WORK/pub-nogh-bin/gh"
  "$PY" - "$PUB_NOGH/packaging/setup-pk/publish.sh" <<'PY'
import sys
p = sys.argv[1]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = gh ]; then return 1; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
txt = txt.replace('for _gd in /usr/local/bin /opt/homebrew/bin; do',
                  'for _gd in /nonexistent-pk-gh-a /nonexistent-pk-gh-b; do')
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(cd "$WORK" && PATH="$WORK/pub-nogh-bin:$PATH" sh "$PUB_NOGH/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && contains "$out" "固定系统位置缺少本脚本需要的工具（/usr/bin：gh）" && contains "$out" "PK_GH_BIN" && contains "$out" "不查 PATH"; then
    ok "publish.sh：固定口径找不到 gh 时 exit 4，文案给出 PK_GH_BIN/固定目录，且不采信 PATH 里的假 gh"
  else
    bad "publish.sh 缺 gh 处理不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(cd "$WORK" && PK_GH_BIN="$WORK/no-such-bin/gh" sh "$PUB_NOGH/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && contains "$out" "PK_GH_BIN 指向的 gh 不存在/不可执行"; then
    ok "publish.sh：PK_GH_BIN 指向不存在/非可执行文件 exit 4 并报原因"
  else
    bad "publish.sh 非法 PK_GH_BIN 处理不对（exit ${c}）：${out}"
  fi
  # 形如 /*/gh 且文件存在但不可执行：同走「不存在/不可执行」分支（覆盖 [ -x ] 腿）
  mkdir -p "$WORK/pub-nonexec-gh"
  : > "$WORK/pub-nonexec-gh/gh"; chmod -x "$WORK/pub-nonexec-gh/gh"
  set +e
  out=$(cd "$WORK" && PK_GH_BIN="$WORK/pub-nonexec-gh/gh" sh "$PUB_NOGH/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && contains "$out" "PK_GH_BIN 指向的 gh 不存在/不可执行"; then
    ok "publish.sh：PK_GH_BIN 存在但不可执行 → exit 4 并报 不存在/不可执行"
  else
    bad "publish.sh 不可执行 PK_GH_BIN 未被正确拒绝（exit ${c}）：${out}"
  fi
  cp "$WORK/pub-fake-gh-ok" "$WORK/pub-not-gh"
  grep -qF "gh version" "$WORK/pub-not-gh" 2>/dev/null || printf '#!/bin/sh\necho "gh version 0.0.0"\nexit 0\n' > "$WORK/pub-not-gh"
  chmod +x "$WORK/pub-not-gh"
  set +e
  out=$(cd "$WORK" && PK_GH_BIN="$WORK/pub-not-gh" sh "$PUB_NOGH/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && contains "$out" "PK_GH_BIN 未通过校验（须为以 gh 结尾的绝对路径）"; then
    ok "publish.sh：PK_GH_BIN 存在且可执行但基名不是 gh → exit 4（反回归）"
  else
    bad "publish.sh 非 gh 基名的 PK_GH_BIN 未被拒（exit ${c}）：${out}"
  fi
  set +e
  out=$(cd "$WORK" && PK_GH_BIN="gh" sh "$PUB_NOGH/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && contains "$out" "PK_GH_BIN 未通过校验（须为以 gh 结尾的绝对路径）"; then
    ok "publish.sh：PK_GH_BIN 相对路径被拒 exit 4（须绝对路径）"
  else
    bad "publish.sh 相对路径 PK_GH_BIN 未被拒（exit ${c}）：${out}"
  fi
  # publish.sh --help parity：只输出头注释（不夹带实现行），且覆盖关键选项
  out=$(sh "$ROOT/packaging/setup-pk/publish.sh" --help 2>&1)
  if printf '%s\n' "$out" | grep -qF -- "--version" && printf '%s\n' "$out" | grep -qF -- "--sha256" \
     && printf '%s\n' "$out" | grep -qF -- "PK_GH_BIN" \
     && ! printf '%s\n' "$out" | grep -qF "set -eu" && ! printf '%s\n' "$out" | grep -qF "_sd="; then
    ok "publish.sh --help：只输出用法注释（不夹带实现行）"
  else
    bad "publish.sh --help 输出夹带实现行或缺选项说明：${out}"
  fi
  # cd 进脚本目录用相对路径调 --help（cd 之后 $0 相对打不开 → 必须用绝对路径 _self）
  set +e
  out=$(cd "$ROOT/packaging/setup-pk" && sh publish.sh --help 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "--version"; then
    ok "publish.sh：在脚本目录内用相对路径 --help 仍可读自身（_self 绝对路径）"
  else
    bad "publish.sh 相对路径 --help 失败（exit ${c}）：${out}"
  fi

  # _gh_bin 回落目录正例：sysbin 找不到 gh 时，固定回落目录（此处替成临时目录）里的 gh 必须被采信
  PUB_GHFB="$WORK/pub-ghfb"; rm -rf "$PUB_GHFB"; mkdir -p "$PUB_GHFB/packaging/setup-pk" "$PUB_GHFB/scripts/lib"
  cp "$ROOT/scripts/lib/sign.sh" "$PUB_GHFB/scripts/lib/"
  cp "$ROOT/packaging/setup-pk/publish.sh" "$PUB_GHFB/packaging/setup-pk/publish.sh"
  cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$PUB_GHFB/packaging/setup-pk/"
  cp -R "$ROOT/packaging/setup-pk/examples" "$PUB_GHFB/packaging/setup-pk/"
  mkdir -p "$WORK/pub-ghfb-bin"
  printf '#!/bin/sh\ncase "$1 $2" in\n  "repo view") echo "HTTP 401: Bad credentials" >&2; exit 1 ;;\nesac\nexit 0\n' > "$WORK/pub-ghfb-bin/gh"
  chmod +x "$WORK/pub-ghfb-bin/gh"
  "$PY" - "$PUB_GHFB/packaging/setup-pk/publish.sh" "$WORK/pub-ghfb-bin" <<'PY'
import sys
p, d = sys.argv[1], sys.argv[2]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = gh ]; then return 1; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
txt = txt.replace('for _gd in /usr/local/bin /opt/homebrew/bin; do',
                  'for _gd in ' + d + '; do')
open(p, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(cd "$WORK" && sh "$PUB_GHFB/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner okowner --repo setup-pk 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "查询仓库 okowner/setup-pk 失败（鉴权/网络）"; then
    ok "publish.sh：_gh_bin 回落目录（/usr/local/bin、/opt/homebrew/bin 替身）找到可执行 gh 并调用"
  else
    bad "publish.sh _gh_bin 回落目录正例不对（exit ${c}）：${out}"
  fi
  # examples/ci.yml 回填后自检（反回归）：模板里 version / installer-sha256 任一行重复 → 生成两份 pin 行
  # 必须 exit 1，且在 git init/push 之前就拦住（假 gh 只让 repo view 成功；假 git 记录是否被调用并返回 1，
  # 既断言「git 未被调到」，也避免回归路径真的发起 git push）。
  PUB_GHOK="$WORK/pub-gh-ok"; mkdir -p "$PUB_GHOK"
  printf '#!/bin/sh\nexit 0\n' > "$PUB_GHOK/gh"; chmod +x "$PUB_GHOK/gh"
  _pub_dup_case() { # $1=字段名（version|installer-sha256） 追加同名重复行到模板，验证回填后自检拦住
    _pd="$WORK/pub-dup-$1"; _pd_git="$WORK/pub-dup-$1.git-called"
    rm -rf "$_pd" "$_pd_git"; mkdir -p "$_pd/packaging/setup-pk" "$_pd/scripts/lib"
    cp "$ROOT/scripts/lib/sign.sh" "$_pd/scripts/lib/"
    cp "$ROOT/packaging/setup-pk/publish.sh" "$_pd/packaging/setup-pk/publish.sh"
    cp "$ROOT/packaging/setup-pk/action.yml" "$ROOT/packaging/setup-pk/README.md" "$_pd/packaging/setup-pk/"
    cp -R "$ROOT/packaging/setup-pk/examples" "$_pd/packaging/setup-pk/"
    printf '          %s: 9.9.9\n' "$1" >> "$_pd/packaging/setup-pk/examples/ci.yml"
    # 假 git：被调用就把参数记进 $_pd_git 并返回 1（挡掉真实 git init/push）
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "$_pd_git" > "$_pd/fakegit"
    chmod +x "$_pd/fakegit"
    # 覆盖 sysbin：git 固定指向假 git，其余工具仍走系统五目录
    "$PY" - "$_pd/packaging/setup-pk/publish.sh" "$_pd/fakegit" <<'PY'
import sys
p, g = sys.argv[1], sys.argv[2]
txt = open(p, encoding="utf-8").read()
old = '. scripts/lib/sign.sh'
if old not in txt:
    sys.exit('publish.sh 找不到 sign.sh source 行')
ov = ('sysbin() { if [ "$1" = git ]; then printf "%s\\n" ' + g + '; return 0; fi; '
      'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
      '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }')
txt = txt.replace(old, old + '\n' + ov, 1)
open(p, 'w', encoding="utf-8").write(txt)
PY
    set +e
    out=$(cd "$WORK" && PK_GH_BIN="$PUB_GHOK/gh" sh "$_pd/packaging/setup-pk/publish.sh" --version 1.7.0 --sha256 "$_p_sha" --owner okowner --repo setup-pk 2>&1); c=$?
    set -e
    if [ "$c" = 1 ] && contains "$out" "回填校验失败" && [ ! -e "$_pd_git" ]; then
      ok "publish.sh examples/ci.yml 回填后自检：$1 行重复（生成两份）→ exit 1（git 未被调用，进 git 流程前拦住）"
    else
      bad "publish.sh 回填后自检未拦住重复 $1 行或已调到 git（exit ${c}，git 调用记录 $( [ -e "$_pd_git" ] && cat "$_pd_git" || echo 无 )）：${out}"
    fi
  }
  _pub_dup_case version
  _pub_dup_case installer-sha256
  # publish.sh _redact_url / _official_origin 矩阵（URL 脱敏边界 + origin 锚定匹配）
  PUB_FN="$WORK/pub-fn.sh"
  {
    printf 'SEDBIN=%s\nTRBIN=%s\n' "$(command -v sed)" "$(command -v tr)"
    awk '/^_redact_url\(\)/,/^}/' "$ROOT/packaging/setup-pk/publish.sh"
    awk '/^_official_origin\(\)/,/^}/' "$ROOT/packaging/setup-pk/publish.sh"
  } > "$PUB_FN"
  _red_fail=0
  while IFS='|' read -r _rin _rwant; do
    [ -n "$_rin" ] || continue
    _rgot=$(sh -c '. "$1"; _redact_url "$2"' _ "$PUB_FN" "$_rin" 2>/dev/null)
    if [ "$_rgot" != "$_rwant" ]; then
      bad "publish.sh _redact_url 不符：in=${_rin} got=${_rgot} want=${_rwant}"
      _red_fail=$((_red_fail + 1))
    fi
  done <<'EOF'
https://user:secret@github.com/x|https://***@github.com/x
https://user:p@ss@github.com/x|https://***@github.com/x
https://user:p/ss@github.com/x|https://***@github.com/x
https://user:p@//ss@github.com/x|https://***@github.com/x
//user:secret@host/x|//***@host/x
//user:p@ss@host/x|//***@host/x
user:pass@host:path|user:***@host:path
user:p@ss@host:path|user:***@host:path
git@github.com:nekoleamo/packnest.git|git@github.com:nekoleamo/packnest.git
https://github.com/nekoleamo/packnest|https://github.com/nekoleamo/packnest
EOF
  if [ "$_red_fail" = 0 ]; then
    ok "publish.sh _redact_url：口令含 @ / /、scp 形 user:pass@host:path 均整段脱敏，无凭据 URL 不变"
  fi
  _orig_fail=0
  for _ou in \
    'https://github.com/nekoleamo/packnest' \
    'https://github.com/nekoleamo/packnest.git' \
    'https://github.com/nekoleamo/packnest/' \
    'https://GitHub.COM/Nekoleamo/PackNest' \
    'https://github.com:443/nekoleamo/packnest' \
    'https://user:pass@github.com/nekoleamo/packnest' \
    'git@github.com:nekoleamo/packnest.git' \
    'https://gitee.com/null_593_5354/packnest' \
    'git@gitee.com:null_593_5354/packnest'; do
    if ! sh -c '. "$1"; _official_origin "$2"' _ "$PUB_FN" "$_ou" >/dev/null 2>&1; then
      bad "publish.sh _official_origin 应接受官方 origin：${_ou}"
      _orig_fail=$((_orig_fail + 1))
    fi
  done
  for _ou in \
    'https://evil.com/github.com/nekoleamo/packnest.git' \
    'https://github.com.evil.com/nekoleamo/packnest' \
    'https://evilgithub.com/nekoleamo/packnest' \
    'https://github.com/nekoleamo/packnest-fork' \
    'https://github.com/someone/packnest' \
    'https://github.com/nekoleamo/packnest/extra' \
    'git@github.com:someone/packnest-fork.git' \
    'git@evil.com:nekoleamo/packnest.git' \
    '' \
    'not-a-url'; do
    if sh -c '. "$1"; _official_origin "$2"' _ "$PUB_FN" "$_ou" >/dev/null 2>&1; then
      bad "publish.sh _official_origin 应拒绝非官方 origin：${_ou:-<空>}"
      _orig_fail=$((_orig_fail + 1))
    fi
  done
  if [ "$_orig_fail" = 0 ]; then
    ok "publish.sh _official_origin：官方接受（大写/端口/userinfo/scp/.git/尾斜杠），非官方拒绝（子串 host/路径中段/fork/extra/空）"
  fi

  # release-taps.sh --owner
  set +e
  out=$(cd "$ROOT" && sh scripts/release-taps.sh --owner 'bad/name' 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--owner"; then
    ok "release-taps.sh 非法 --owner exit 2"
  else
    bad "release-taps.sh 非法 --owner 应 exit 2：exit=${c} out=${out}"
  fi
  # 显式空串参数（2026-12-31 收口 leftover）：不得静默回落默认，一律 exit 2
  for _spec in \
    "scripts/install.sh|--base|--base 不能为空" \
    "scripts/install.sh|--from|--from 不能为空" \
    "scripts/install.sh|--repo|--repo 不能为空" \
    "scripts/install.sh|--version|--version 不能为空" \
    "scripts/install.sh|--dir|--dir 不能为空" \
    "scripts/install.sh|--mirror|--mirror 不能为空" \
    "scripts/install-gui.sh|--base|--base 不能为空" \
    "scripts/install-gui.sh|--version|--version 不能为空" \
    "scripts/install-gui.sh|--repo|--repo 不能为空" \
    "scripts/install-gui.sh|--dir|--dir 不能为空" \
    "scripts/release-taps.sh|--owner|--owner 不能为空" \
    "scripts/release-gui.sh|--version|--version 不能为空" \
    "scripts/release-gui.sh|--from-dir|--from-dir 不能为空" \
    "scripts/release-gui.sh|--tag|--tag 不能为空" \
    "scripts/release-github.sh|--tag|--tag 不能为空" \
    "scripts/release-github.sh|--repo|--repo" \
    "scripts/release-gitee.sh|--tag|--tag 不能为空" \
    "scripts/release-gitee.sh|--repo|--repo" \
    "scripts/verify-release.sh|--base|--base 不能为空" \
    "scripts/verify-release.sh|--version|--version 不能为空" \
    "scripts/verify-release.sh|--tag|--tag 不能为空" \
    "scripts/verify-release.sh|--signers|--signers 不能为空" \
    "scripts/lib/sign.sh|--dir|--dir" \
    "packaging/setup-pk/publish.sh|--owner|--owner/--repo" \
    "packaging/setup-pk/publish.sh|--repo|--owner/--repo" \
    "packaging/setup-pk/publish.sh|--version|--version 不能为空" \
    "packaging/setup-pk/publish.sh|--sha256|--sha256 不能为空"; do
    _f=${_spec%%|*}; _rest=${_spec#*|}; _flag=${_rest%%|*}; _want=${_rest#*|}
    # 两种形态都要 exit 2：显式空串 / flag 为最后一个参数（缺值时不得在 set -eu 下 shift 2 越界静默退出 rc=1）
    for _form in empty missing; do
      set +e
      if [ "$_form" = empty ]; then out=$(cd "$ROOT" && sh "$_f" "$_flag" '' 2>&1); c=$?
      else out=$(cd "$ROOT" && sh "$_f" "$_flag" 2>&1); c=$?; fi
      set -e
      if [ "$_form" = empty ]; then _lbl="''"; else _lbl='为最后一个参数（缺值）'; fi
      if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "$_want"; then
        ok "${_f} 显式 ${_flag} ${_lbl} exit 2（不静默回落默认）"
      else
        bad "${_f} 显式 ${_flag} ${_lbl} 应 exit 2（${_want}）：exit=${c} out=${out}"
      fi
    done
  done
  # --mirror 只接受 cn|default，任意值不能静默当 default（与 --from 枚举校验同口径）
  for _mv in bogus CN ' cn'; do
    set +e
    out=$(cd "$ROOT" && sh scripts/install.sh --mirror "$_mv" --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "未知 --mirror 值"; then
      ok "install.sh 非法 --mirror 值 '${_mv}' exit 2"
    else
      bad "install.sh 非法 --mirror 值 '${_mv}' 应 exit 2：exit=${c} out=${out}"
    fi
  done
  # HOME 未设置：不再在 set -eu 下崩在 shell 层（明确报错 exit 2）
  for _f in scripts/install.sh scripts/install-gui.sh; do
    set +e
    out=$(cd "$ROOT" && env -u HOME sh "$_f" --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "HOME 未设置"; then
      ok "${_f} HOME 未设置：明确报错 exit 2"
    else
      bad "${_f} HOME 未设置应明确报错 exit 2：exit=${c} out=${out}"
    fi
  done
  # release-taps.sh：dist/latest 内容非法必须 exit 1（不能把非法版本号推给下游）；用临时工作目录里的 dist/latest
  # PATH 前置假 gh：该用例不得依赖宿主机碰巧装了 gh
  RTW="$WORK/rt-work"; mkdir -p "$RTW/dist" "$WORK/ghonly"
  printf '#!/bin/sh\nexit 0\n' > "$WORK/ghonly/gh"; chmod +x "$WORK/ghonly/gh"
  ln -sfn "$ROOT/scripts" "$RTW/scripts"
  printf '1.2.3;x\n' > "$RTW/dist/latest"
  set +e
  out=$(cd "$RTW" && PATH="$WORK/ghonly:$PATH" sh scripts/release-taps.sh --owner okowner 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是合法版本号"; then
    ok "release-taps.sh dist/latest 非法版本 exit 1（不依赖宿主 gh）"
  else
    bad "release-taps.sh dist/latest 非法版本应 exit 1：exit=${c} out=${out}"
  fi
  # 内部空白不得被删字符洗成合法版本
  printf '1. 2.3\n' > "$RTW/dist/latest"
  set +e
  out=$(cd "$RTW" && PATH="$WORK/ghonly:$PATH" sh scripts/release-taps.sh --owner okowner 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "不是合法版本号"; then
    ok "release-taps.sh dist/latest 含内部空白拒绝"
  else
    bad "release-taps.sh dist/latest 内部空白应 exit 1：exit=${c} out=${out}"
  fi
  # 固定目录工具 PATH 劫持（判别性）：dry-run 用 RLFAKE 假 cp/find/mkdir/cat/rm；走 sysbin 才能成功
  RTH="$WORK/rt-hijack"; mkdir -p "$RTH/dist/v$VERSION" "$RTH/packaging/brew" "$RTH/packaging/scoop" "$RTH/stage"
  ln -sfn "$ROOT/scripts" "$RTH/scripts"
  printf '%s\n' "$VERSION" > "$RTH/dist/latest"
  printf x > "$RTH/stage/packnest"; printf y > "$RTH/stage/pk-mcp"
  ( cd "$RTH/stage" && tar -czf "$RTH/dist/v$VERSION/packnest_${VERSION}_linux_amd64.tar.gz" packnest pk-mcp )
  _rth=$("$PY" -c 'print("a"*64)')
  printf '%s  packnest_%s_linux_amd64.tar.gz\n' "$_rth" "$VERSION" > "$RTH/dist/v$VERSION/checksums.txt"
  printf 'sha256 "%s"\n' "$_rth" > "$RTH/packaging/brew/packnest.rb"
  printf '{"version":"%s"}\n' "$VERSION" > "$RTH/packaging/scoop/packnest.json"
  set +e
  out=$(cd "$RTH" && PATH="$WORK/ghonly:$RLFAKE:$PATH" sh scripts/release-taps.sh --owner okowner --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "dry-run" && ! printf '%s\n' "$out" | grep -qF "from PATH (hijack)"; then
    ok "release-taps.sh PATH 劫持：假 cp/find/mkdir/rm 不被采信（dry-run 用固定目录工具）"
  else
    bad "release-taps.sh PATH 劫持失败（exit ${c}）：$out"
  fi
  # awk/grep 工具失败必须显式报工具错误（不得被 sort 掩盖成「清单不一致」）
  RT_HELP="$WORK/rt_helpers.sh"
  awk '/^awk_sorted\(\)/,/^}/' "$ROOT/scripts/release-taps.sh" > "$RT_HELP"
  awk '/^grep_hashes_sorted\(\)/,/^}/' "$ROOT/scripts/release-taps.sh" >> "$RT_HELP"
  printf '#!/bin/sh\necho fake-awk-fail >&2\nexit 1\n' > "$WORK/rt-fail-awk"; chmod +x "$WORK/rt-fail-awk"
  printf '#!/bin/sh\necho fake-grep-fail >&2\nexit 2\n' > "$WORK/rt-fail-grep"; chmod +x "$WORK/rt-fail-grep"
  printf '#!/bin/sh\nexit 1\n' > "$WORK/rt-nomatch-grep"; chmod +x "$WORK/rt-nomatch-grep"
  SORT_REAL=$(command -v sort)
  set +e
  out=$(AWKBIN="$WORK/rt-fail-awk" SORTBIN="$SORT_REAL" GREPBIN="$(command -v grep)" sh -c '. "$1"; awk_sorted "x" /dev/null' _ "$RT_HELP" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && printf '%s\n' "$out" | grep -qF "awk 读取" && ! printf '%s\n' "$out" | grep -qF "清单与"; then
    ok "release-taps awk_sorted：awk 失败返回 4 并报工具错误（不误报清单不一致）"
  else
    bad "release-taps awk_sorted 失败归类不对（exit ${c}）：$out"
  fi
  set +e
  out=$(AWKBIN="$(command -v awk)" SORTBIN="$SORT_REAL" GREPBIN="$WORK/rt-fail-grep" sh -c '. "$1"; grep_hashes_sorted "测试" /dev/null' _ "$RT_HELP" 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && printf '%s\n' "$out" | grep -qF "grep 执行失败"; then
    ok "release-taps grep_hashes_sorted：grep 退出码 2 显式报工具失败"
  else
    bad "release-taps grep_hashes_sorted 退出码 2 处理不对（exit ${c}）：$out"
  fi
  set +e
  out=$(AWKBIN="$(command -v awk)" SORTBIN="$SORT_REAL" GREPBIN="$WORK/rt-nomatch-grep" sh -c '. "$1"; grep_hashes_sorted "测试" /dev/null' _ "$RT_HELP" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && [ -z "$out" ]; then
    ok "release-taps grep_hashes_sorted：grep 退出码 1（无匹配）当空集合"
  else
    bad "release-taps grep_hashes_sorted 退出码 1 处理不对（exit ${c} out=${out}）"
  fi
  # clone 失败要独立报「无法 clone 远端仓库（网络/权限）」，不得混同「清单不一致」
  RT_CLONE="$WORK/rt_clone_helpers.sh"
  : > "$RT_CLONE"
  for fn in grep_hashes_sorted remote_hashes verify_pushed_gui verify_pushed; do
    # 函数可能以 } 或 )（子 shell 形式）收尾；只取到所在函数结束行，防把顶层代码抽进来
    awk "/^${fn}\(\)/,/^[})]/" "$ROOT/scripts/release-taps.sh" >> "$RT_CLONE"
  done
  printf '%s\n' "$_rth" > "$WORK/rt-gui.json"
  set +e
  out=$(OWNER=okowner GUI_JSON="$WORK/rt-gui.json" ARCHIVES="$_rth" MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" GREPBIN="$(command -v grep)" SORTBIN="$(command -v sort)" SEDBIN="$(command -v sed)" \
    sh -c 'sleep() { :; }; git() { return 1; }; . "$1"; remote_hashes' _ "$RT_CLONE" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ]; then
    ok "release-taps remote_hashes：clone 失败返回独立码 2"
  else
    bad "release-taps remote_hashes clone 失败应返回 2（实际 ${c}）：${out}"
  fi
  set +e
  out=$(OWNER=okowner GUI_JSON="$WORK/rt-gui.json" ARCHIVES="$_rth" MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" GREPBIN="$(command -v grep)" SORTBIN="$(command -v sort)" SEDBIN="$(command -v sed)" \
    sh -c 'sleep() { :; }; git() { return 1; }; . "$1"; verify_pushed' _ "$RT_CLONE" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && contains "$out" "无法 clone 远端仓库" && ! contains "$out" "清单与本地不一致"; then
    ok "release-taps verify_pushed：clone 失败单独报无法 clone（不误报清单不一致）"
  else
    bad "release-taps verify_pushed clone 失败分类不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(OWNER=okowner GUI_JSON="$WORK/rt-gui.json" ARCHIVES="$_rth" MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" GREPBIN="$(command -v grep)" SORTBIN="$(command -v sort)" SEDBIN="$(command -v sed)" \
    sh -c 'sleep() { :; }; git() { return 1; }; . "$1"; verify_pushed_gui' _ "$RT_CLONE" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && contains "$out" "无法 clone 远端仓库" && ! contains "$out" "清单与本地不一致"; then
    ok "release-taps verify_pushed_gui：clone 失败单独报无法 clone（不误报清单不一致）"
  else
    bad "release-taps verify_pushed_gui clone 失败分类不对（exit ${c}）：${out}"
  fi

  # repo_view_state 分类（404 vs DNS/网络）+ ensure_repo 不误建 + require_members / push_dir 失败路径
  RT_CORE="$WORK/rt_core_helpers.sh"; : > "$RT_CORE"
  for fn in members_have require_members repo_view_state ensure_repo push_dir; do
    # 函数可能以 } 或 )（push_dir 用子 shell 形式定义）收尾；只取到所在函数结束行，防把顶层代码抽进来
    awk "/^${fn}\(\\)/,/^[})]/" "$ROOT/scripts/release-taps.sh" >> "$RT_CORE"
  done
  RT_GHBIN="$WORK/rt-ghbin"; mkdir -p "$RT_GHBIN"
  cat > "$RT_GHBIN/gh" <<'SH'
#!/bin/sh
case "$1 $2" in
  "repo view")
    case "${RT_GH_MODE:-ok}" in
      ok) exit 0 ;;
      http404) echo 'HTTP 404: Not Found (https://api.github.com/repos/okowner/probe)' >&2; exit 1 ;;
      graphql404) echo "GraphQL: Could not resolve to a Repository with the name 'okowner/probe'." >&2; exit 1 ;;
      dns) echo 'error connecting to api.github.com: dial tcp: lookup api.github.com: no such host' >&2; exit 1 ;;
      netresolve) echo 'could not resolve host: api.github.com' >&2; exit 1 ;;
      auth) echo 'HTTP 401: Bad credentials' >&2; exit 1 ;;
    esac ;;
  "repo create")
    printf '%s\n' "$*" >> "${RT_GH_LOG:-/dev/null}"; exit 0 ;;
  "api user") echo 'HTTP 401: Bad credentials' >&2; exit 1 ;;
  "release view") echo 'HTTP 500' >&2; exit 1 ;;
  "release delete") echo 'HTTP 500' >&2; exit 1 ;;
esac
exit 0
SH
  chmod +x "$RT_GHBIN/gh"
  _rt_rv() {
    PATH="$RT_GHBIN:$PATH" RT_GH_MODE="$1" OWNER=okowner MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" \
      CATBIN="$(command -v cat)" GREPBIN="$(command -v grep)" \
      sh -c '. "$1"; repo_view_state "$2"' _ "$RT_CORE" probe 2>&1
  }
  for spec in "ok 0" "http404 1" "graphql404 1" "dns 3" "netresolve 3" "auth 3"; do
    mode=${spec% *}; want=${spec#* }
    set +e; out=$(_rt_rv "$mode"); c=$?; set -e
    if [ "$c" = "$want" ]; then
      ok "release-taps repo_view_state ${mode} → ${want}"
    else
      bad "release-taps repo_view_state ${mode} 应返回 ${want}（实际 ${c}）：${out}"
    fi
    case "$mode" in
      dns|netresolve|auth)
        if printf '%s\n' "$out" | grep -qF "查询仓库 okowner/probe 失败（鉴权/网络）"; then
          ok "release-taps repo_view_state ${mode}：报查询失败（鉴权/网络）"
        else
          bad "release-taps repo_view_state ${mode} 错误信息不对：${out}"
        fi ;;
    esac
  done
  _rt_ensure() { # $1=mode
    PATH="$RT_GHBIN:$PATH" RT_GH_MODE="$1" RT_GH_LOG="$WORK/rt-create.log" OWNER=okowner DRY=0 \
      MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" CATBIN="$(command -v cat)" GREPBIN="$(command -v grep)" \
      sh -c '. "$1"; ensure_repo probe "测试用"' _ "$RT_CORE" 2>&1
  }
  : > "$WORK/rt-create.log"
  set +e; out=$(_rt_ensure http404); c=$?; set -e
  if [ "$c" = 0 ] && contains "$out" "创建 okowner/probe" && grep -qF "repo create okowner/probe" "$WORK/rt-create.log"; then
    ok "release-taps ensure_repo：404 才创建仓库"
  else
    bad "release-taps ensure_repo 404 分支不对（exit ${c}）：${out} log=$(cat "$WORK/rt-create.log" 2>/dev/null)"
  fi
  : > "$WORK/rt-create.log"
  set +e; out=$(_rt_ensure dns); c=$?; set -e
  if [ "$c" = 3 ] && contains "$out" "查询仓库 okowner/probe 失败" && [ ! -s "$WORK/rt-create.log" ]; then
    ok "release-taps ensure_repo：DNS/网络失败 exit 3 且不误建仓库"
  else
    bad "release-taps ensure_repo DNS 分支不对（exit ${c}）：${out} log=$(cat "$WORK/rt-create.log" 2>/dev/null)"
  fi
  _members=$(printf 'file1\nfile2\n')
  set +e
  out=$(PATH="$RT_GHBIN:$PATH" sh -c '. "$1"; require_members "a.tar.gz" "$2" "file1" "file3"' _ "$RT_CORE" "$_members" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && contains "$out" "缺成员 file3" && contains "$out" "a.tar.gz"; then
    ok "release-taps require_members：缺成员报错 return 1"
  else
    bad "release-taps require_members 缺成员处理不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(PATH="$RT_GHBIN:$PATH" sh -c '. "$1"; require_members "a.tar.gz" "$2" "file1" "file2"' _ "$RT_CORE" "$_members" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && [ -z "$out" ]; then
    ok "release-taps require_members：成员齐全通过"
  else
    bad "release-taps require_members 正向失败（exit ${c}）：${out}"
  fi
  RT_GITFAIL="$WORK/rt-gitfail"; mkdir -p "$RT_GITFAIL"
  printf '#!/bin/sh\nexit 1\n' > "$RT_GITFAIL/git"; chmod +x "$RT_GITFAIL/git"
  set +e
  out=$(PATH="$RT_GITFAIL:$RT_GHBIN:$PATH" RT_GH_MODE=ok OWNER=okowner VER=9.9.9 \
    MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" CATBIN="$(command -v cat)" GREPBIN="$(command -v grep)" \
    MKDIRBIN="$(command -v mkdir)" CPBIN="$(command -v cp)" \
    sh -c '. "$1"; push_dir probe /tmp/no-such-src-dir' _ "$RT_CORE" 2>&1); c=$?
  set -e
  if [ "$c" = 1 ] && contains "$out" "无法 clone 远端仓库"; then
    ok "release-taps push_dir：clone 失败报错并 return 1"
  else
    bad "release-taps push_dir clone 失败分类不对（exit ${c}）：${out}"
  fi
  set +e
  out=$(cd "$RTW" && PATH="$RT_GHBIN:$PATH" RT_GH_MODE=auth sh "$ROOT/scripts/release-taps.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 3 ] && contains "$out" "解析 gh 登录用户名失败（鉴权/网络）"; then
    ok "release-taps.sh：gh api user 失败 exit 3 并报鉴权/网络"
  else
    bad "release-taps.sh gh api user 失败分类不对（exit ${c}）：${out}"
  fi

  # [class=trap-overwrite-leak] 函数内 `trap ... EXIT` 若用 `{ }` 定义会覆盖脚本顶层 EXIT trap（顶层临时目录不再被清）。
  # 这类函数必须用子 shell 形式 `() (` 定义；静态扫全仓脚本（scripts 含 lib、tools、packaging、
  # cmd/pk-desktop/packaging；构建生成的 dist/ 不在其列），命中即失败；扫描器自身报错也判失败。
  # 夹具用 printf 逐行拼（不写成 heredoc 正文，否则本文件自己会被扫中）
  RT_FIX="$WORK/trap-scan-fixtures"; rm -rf "$RT_FIX"; mkdir -p "$RT_FIX"
  printf '%s\n' 'if true; then' '  foo() {' "    trap 'echo tmp' EXIT" '    echo body' '  }' 'fi' > "$RT_FIX/indent.sh"
  printf '%s\n' "bar() { trap 'echo tmp' EXIT; }" > "$RT_FIX/oneline.sh"
  printf '%s\n' 'function baz() {' "  trap 'echo tmp' EXIT" '}' > "$RT_FIX/funcform.sh"
  printf '%s\n' 'good() (' "  trap 'echo tmp' EXIT" ')' 'plain() {' '  echo body' '}' > "$RT_FIX/subshell.sh"
  # 正向对照：扫描器规则写错/漏形式时必须红（不能恒打印 ok）
  set +e
  _hits=$(scan_brace_trap_funcs "$RT_FIX/indent.sh" "$RT_FIX/oneline.sh" "$RT_FIX/funcform.sh" 2>&1); _rc=$?
  set -e
  if [ "$_rc" = 0 ] && contains "$_hits" "indent.sh: foo L3" \
     && contains "$_hits" "oneline.sh: bar L1" && contains "$_hits" "funcform.sh: baz L2"; then
    ok "trap-overwrite-leak 扫描器正向对照：缩进多行/单行/function 形式函数内 trap 全部命中"
  else
    bad "trap-overwrite-leak 扫描器漏报（缩进/单行/function 形式）：exit=${_rc} hits=${_hits}"
  fi
  # 负向对照：子 shell 形式与无 trap 的函数不得误报
  set +e
  _hits=$(scan_brace_trap_funcs "$RT_FIX/subshell.sh" 2>&1); _rc=$?
  set -e
  if [ "$_rc" = 0 ] && [ -z "$_hits" ]; then
    ok "trap-overwrite-leak 扫描器负向对照：子 shell () ( 形式与无 trap 函数不误报"
  else
    bad "trap-overwrite-leak 扫描器误报子 shell/无 trap 函数：exit=${_rc} hits=${_hits}"
  fi
  RT_TRAP_HITS=""
  RT_TRAP_ERR=""
  for _f in "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh "$ROOT"/tools/*.sh \
            "$ROOT"/packaging/*/*.sh "$ROOT"/cmd/pk-desktop/packaging/*.sh; do
    [ -f "$_f" ] || continue
    set +e
    _hits=$(scan_brace_trap_funcs "$_f" 2>&1); _rc=$?
    set -e
    if [ "$_rc" != 0 ]; then
      RT_TRAP_ERR="${RT_TRAP_ERR}${_f} (exit ${_rc}): ${_hits}
"
      continue
    fi
    [ -z "$_hits" ] || RT_TRAP_HITS="${RT_TRAP_HITS}${_hits}
"
  done
  if [ -n "$RT_TRAP_ERR" ]; then
    bad "trap-overwrite-leak 扫描器自身失败（不静默当通过）：$(printf '%s' "$RT_TRAP_ERR" | tr '\n' ' ')"
  elif [ -z "$RT_TRAP_HITS" ]; then
    ok "trap-overwrite-leak：脚本函数内 trap 均为子 shell 形式（不覆盖顶层 EXIT trap）"
  else
    bad "trap-overwrite-leak：以下函数内 trap 未用子 shell 定义，会覆盖顶层 EXIT trap：$(printf '%s' "$RT_TRAP_HITS" | tr '\n' ' ')"
  fi

  # mcp-smoke.sh：PK_VERSION 白名单 + 半套环境变量文案
  MS="$WORK/mcp-smoke-repo"; mkdir -p "$MS/scripts/lib"
  cp "$ROOT/scripts/mcp-smoke.sh" "$MS/scripts/"; cp "$ROOT/scripts/lib/sign.sh" "$MS/scripts/lib/"
  printf '%s\n' "$VERSION" > "$MS/scripts/latest"
  for pvbad in '1.2.3;x' 'v' ''; do
    set +e
    out=$(PK_VERSION="$pvbad" sh "$MS/scripts/mcp-smoke.sh" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "PK_VERSION"; then
      ok "mcp-smoke.sh 非法 PK_VERSION（${pvbad}）exit 2"
    else
      bad "mcp-smoke.sh 非法 PK_VERSION（${pvbad}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  printf '1. 2.3\n' > "$MS/scripts/latest"
  set +e
  out=$(cd "$MS" && env -u PK_VERSION sh scripts/mcp-smoke.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "不是纯数字三段"; then
    ok "mcp-smoke.sh scripts/latest 含内部空白拒绝（不删除空白洗成 1.2.3）"
  else
    bad "mcp-smoke.sh scripts/latest 内部空白应 exit 2：exit=${c} out=${out}"
  fi
  printf '%s\n' "$VERSION" > "$MS/scripts/latest"
  set +e
  out=$(cd "$MS" && env -u PK_BIN PK_MCP_BIN=/bin/true PK_VERSION="$VERSION" sh scripts/mcp-smoke.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "必须同时提供"; then
    ok "mcp-smoke.sh 只设 PK_MCP_BIN：报必须同时提供（不误报未找到归档）"
  else
    bad "mcp-smoke.sh 只设 PK_MCP_BIN 报错不对：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$MS" && env -u PK_MCP_BIN PK_BIN=/bin/true PK_VERSION="$VERSION" sh scripts/mcp-smoke.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "必须同时提供" && ! printf '%s\n' "$out" | grep -qF "未找到"; then
    ok "mcp-smoke.sh 只设 PK_BIN：报必须同时提供且不混淆归档缺失"
  else
    bad "mcp-smoke.sh 只设 PK_BIN 报错不对：exit=${c} out=${out}"
  fi
  # 归档存在时半套 env 同样必须被拒：校验不依赖归档是否存在（不能被归档分支静默忽略）
  mkdir -p "$MS/dist/v$VERSION"
  _ms_os=$(uname -s | tr 'A-Z' 'a-z')
  case "$(uname -m)" in
    x86_64|amd64) _ms_arch=amd64 ;;
    arm64|aarch64) _ms_arch=arm64 ;;
    *) _ms_arch=unknown ;;
  esac
  : > "$MS/dist/v$VERSION/packnest_${VERSION}_${_ms_os}_${_ms_arch}.tar.gz"
  set +e
  out=$(cd "$MS" && env -u PK_BIN PK_MCP_BIN=/bin/true PK_VERSION="$VERSION" sh scripts/mcp-smoke.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s
' "$out" | grep -qF "必须同时提供" && ! printf '%s
' "$out" | grep -qF "sha256"; then
    ok "mcp-smoke.sh 归档存在 + 只设 PK_MCP_BIN：仍报必须同时提供（半套 env 不被静默忽略）"
  else
    bad "mcp-smoke.sh 归档存在 + 半套 env 应 exit 2：exit=${c} out=${out}"
  fi
  rm -rf "$MS/dist"

  # packaging/setup-pk/publish.sh --version / --sha256
  for badv in '1.2' '1.2.3-rc1' 'v1.2.3;x'; do
    set +e
    out=$(sh "$ROOT/packaging/setup-pk/publish.sh" --version "$badv" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--version"; then
      ok "publish.sh 非法 --version（${badv}）exit 2"
    else
      bad "publish.sh 非法 --version（${badv}）应 exit 2：exit=${c} out=${out}"
    fi
  done
  # 与 install.sh / action.yml / build-site.sh 同口径：v 前缀先剥掉再校验（v1.2.3 等价 1.2.3）
  ok64=$("$PY" -c 'print("a" * 64)')
  set +e
  out=$(sh "$ROOT/packaging/setup-pk/publish.sh" --version v1.2.3 --sha256 "$ok64" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s
' "$out" | grep -qF "版本 v1.2.3"; then
    ok "publish.sh --version v1.2.3 剥 v 前缀后等价接受（dry-run）"
  else
    bad "publish.sh --version v1.2.3 应剥 v 前缀后接受：exit=${c} out=${out}"
  fi
  # dry-run 不得依赖宿主机装没装 gh/git：PATH 只留 dirname，显式 --version/--sha256 必须成功
  PD="$WORK/publish-minpath"; mkdir -p "$PD"; ln -sf "$(command -v dirname)" "$PD/dirname"
  set +e
  out=$(env PATH="$PD" /bin/sh "$ROOT/packaging/setup-pk/publish.sh" --version v1.2.3 --sha256 "$ok64" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "版本 v1.2.3"; then
    ok "publish.sh dry-run 不依赖宿主 gh/git（最小 PATH 下仍成功）"
  else
    bad "publish.sh dry-run 依赖了 gh/git：exit=${c} out=${out}"
  fi
  badsha64=$(printf 'z%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64)
  spsha64=$("$PY" -c 'print("a" * 32 + " " + "a" * 32)')
  for bads in 'deadbeef' "$badsha64" "$spsha64"; do
    set +e
    out=$(sh "$ROOT/packaging/setup-pk/publish.sh" --sha256 "$bads" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF -- "--sha256"; then
      ok "publish.sh 非法 --sha256（${#bads} 字符）exit 2"
    else
      bad "publish.sh 非法 --sha256 应 exit 2：exit=${c} out=${out}"
    fi
  done
fi

# gen-manifests：清单带 * 前缀解析 + 版本/哈希白名单 + 生成的 JSON 合法
say ""
say "== gen-manifests 清单 * 前缀 / 版本与哈希白名单"
GM="$WORK/genm"; mkdir -p "$GM/dist/v$VERSION" "$GM/dist/gui" "$GM/packaging/brew" "$GM/packaging/scoop"
printf '%s\n' "$VERSION" > "$GM/dist/latest"
h1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
h2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
for p in darwin_arm64 darwin_amd64 linux_arm64 linux_amd64; do
  printf '%s  *packnest_%s_%s.tar.gz\n' "$h1" "$VERSION" "$p" >> "$GM/dist/v$VERSION/checksums.txt"
done
for p in windows_amd64 windows_arm64; do
  printf '%s  *packnest_%s_%s.zip\n' "$h1" "$VERSION" "$p" >> "$GM/dist/v$VERSION/checksums.txt"
done
printf '%s  *packnest-desktop_%s_windows_amd64.zip\n' "$h2" "$VERSION" > "$GM/dist/gui/checksums.txt"
set +e
out=$( cd "$GM" && PATH="$RLFAKE:$PATH" DIST="$GM/dist" sh "$ROOT/scripts/gen-manifests.sh" 2>&1 )
c=$?
set -e
if [ "$c" = "0" ] && grep -qF "$h1" "$GM/packaging/brew/packnest.rb" && grep -qF "$h2" "$GM/packaging/scoop/packnest-desktop.json" \
   && ! printf '%s\n' "$out" | grep -qF "from PATH (hijack)" \
   && "$PY" -c 'import json,sys; json.load(open(sys.argv[1])); json.load(open(sys.argv[2]))' "$GM/packaging/scoop/packnest.json" "$GM/packaging/scoop/packnest-desktop.json"; then
  ok "gen-manifests：带 * 前缀的 CLI/GUI 清单解析正确、JSON 合法且不采信假 PATH 工具（RLFAKE）"
else
  bad "gen-manifests 清单 * 前缀/JSON/PATH 劫持校验失败（exit ${c}）：$out"
fi
if grep -qF '"64bit"' "$GM/packaging/scoop/packnest-desktop.json" && ! grep -qF '"arm64"' "$GM/packaging/scoop/packnest-desktop.json"; then
  ok "gen-manifests：GUI 清单只含 amd64 条目时只生成 64bit 段"
else
  bad "gen-manifests：GUI 清单只含 amd64 时不应生成 arm64 段"
fi
# CLI 清单的 autoupdate.hash 段必须指向 v$version/checksums.txt（不是 gui-v$version）、mode=extract
# 且 regex 与 GUI 清单同口径（缺 regex 时 scoop 拿不到提取规则，升版会回退成整包现算哈希）
if "$PY" -c 'import json,sys
h=json.load(open(sys.argv[1]))["autoupdate"]["hash"]
want="https://gitee.com/null_593_5354/packnest/releases/download/v$version/checksums.txt"
assert h.get("url")==want, h
assert h.get("mode")=="extract", h
assert h.get("regex")=="$sha256\\s+$basename", h' "$GM/packaging/scoop/packnest.json"; then
  ok "gen-manifests：CLI 清单 autoupdate.hash 段指向 v\$version/checksums.txt、mode=extract 且 regex 同口径"
else
  bad "gen-manifests：CLI 清单 autoupdate.hash 段不对（应为 v\$version/checksums.txt + mode extract + regex）"
fi
# GUI 清单的 autoupdate.hash 段必须指向 gui-v$version/checksums.txt（不是 CLI 的 v$version）、mode=extract
# 且 regex 与 CLI 清单同口径（缺 regex 时 scoop 拿不到提取规则，升版会回退成整包现算哈希）
if "$PY" -c 'import json,sys
h=json.load(open(sys.argv[1]))["autoupdate"]["hash"]
want="https://gitee.com/null_593_5354/packnest/releases/download/gui-v$version/checksums.txt"
assert h.get("url")==want, h
assert h.get("mode")=="extract", h
assert h.get("regex")=="$sha256\\s+$basename", h' "$GM/packaging/scoop/packnest-desktop.json"; then
  ok "gen-manifests：GUI 清单 autoupdate.hash 段指向 gui-v\$version/checksums.txt、mode=extract 且 regex 与 CLI 同口径"
else
  bad "gen-manifests：GUI 清单 autoupdate.hash 段不对（应为 gui-v\$version/checksums.txt + mode extract + regex）"
fi
# GUI 产物含 arm64 时：architecture 两条都要有、hash 各自对应，autoupdate 也两条（amd64/arm64 分支回归）
GM_ARM="$WORK/genm-arm"; mkdir -p "$GM_ARM/dist/v$VERSION" "$GM_ARM/dist/gui" "$GM_ARM/packaging/brew" "$GM_ARM/packaging/scoop"
printf '%s\n' "$VERSION" > "$GM_ARM/dist/latest"
for p in darwin_arm64 darwin_amd64 linux_arm64 linux_amd64; do
  printf '%s  *packnest_%s_%s.tar.gz\n' "$h1" "$VERSION" "$p" >> "$GM_ARM/dist/v$VERSION/checksums.txt"
done
for p in windows_amd64 windows_arm64; do
  printf '%s  *packnest_%s_%s.zip\n' "$h1" "$VERSION" "$p" >> "$GM_ARM/dist/v$VERSION/checksums.txt"
done
h3=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
printf '%s  *packnest-desktop_%s_windows_amd64.zip\n' "$h2" "$VERSION" > "$GM_ARM/dist/gui/checksums.txt"
printf '%s  *packnest-desktop_%s_windows_arm64.zip\n' "$h3" "$VERSION" >> "$GM_ARM/dist/gui/checksums.txt"
set +e
out=$( cd "$GM_ARM" && DIST="$GM_ARM/dist" sh "$ROOT/scripts/gen-manifests.sh" 2>&1 )
c=$?
set -e
if [ "$c" = "0" ] && "$PY" -c 'import json,sys
d=json.load(open(sys.argv[1]))
a=d["architecture"]
assert a["64bit"]["hash"]==sys.argv[2], a
assert a["arm64"]["hash"]==sys.argv[3], a
au=d["autoupdate"]["architecture"]
assert au["64bit"]["url"].endswith("gui-v$version/packnest-desktop_$version_windows_amd64.zip"), au
assert au["arm64"]["url"].endswith("gui-v$version/packnest-desktop_$version_windows_arm64.zip"), au' "$GM_ARM/packaging/scoop/packnest-desktop.json" "$h2" "$h3"; then
  ok "gen-manifests：GUI 清单含 arm64 产物时 64bit/arm64 两条都生成且 hash/autoupdate 各自对应"
else
  bad "gen-manifests：GUI 清单 arm64 分支不对（exit ${c}）：$out"
fi
for badlatest in '1.2.3;x' '1. 2.3'; do
  printf '%s\n' "$badlatest" > "$GM/dist/latest"
  set +e
  out=$( cd "$GM" && DIST="$GM/dist" sh "$ROOT/scripts/gen-manifests.sh" 2>&1 )
  c=$?
  set -e
  if [ "$c" != "0" ] && printf '%s\n' "$out" | grep -qF "不是合法版本号"; then
    ok "gen-manifests：非法版本号（${badlatest}）拒绝"
  else
    bad "gen-manifests 非法版本号（${badlatest}）应拒绝：exit=$c out=$out"
  fi
done
# 63 位非法 sha256 必须拒绝（valid_sha 分支回归）
GM_BAD="$WORK/genm-badsha"; mkdir -p "$GM_BAD/dist/v$VERSION" "$GM_BAD/packaging/brew" "$GM_BAD/packaging/scoop"
printf '%s\n' "$VERSION" > "$GM_BAD/dist/latest"
h63=$("$PY" -c 'print("a" * 63)')
for p in darwin_arm64 darwin_amd64 linux_arm64 linux_amd64; do
  h=$h1; [ "$p" = darwin_arm64 ] && h=$h63
  printf '%s  packnest_%s_%s.tar.gz\n' "$h" "$VERSION" "$p" >> "$GM_BAD/dist/v$VERSION/checksums.txt"
done
for p in windows_amd64 windows_arm64; do
  printf '%s  packnest_%s_%s.zip\n' "$h1" "$VERSION" "$p" >> "$GM_BAD/dist/v$VERSION/checksums.txt"
done
set +e
out=$( cd "$GM_BAD" && DIST="$GM_BAD/dist" sh "$ROOT/scripts/gen-manifests.sh" 2>&1 )
c=$?
set -e
if [ "$c" != "0" ] && printf '%s\n' "$out" | grep -qF "sha256"; then
  ok "gen-manifests：63 位非法 sha256 拒绝"
else
  bad "gen-manifests 63 位非法 sha256 应拒绝：exit=$c out=$out"
fi

# sign-release.sh：PK_VERSION / dist/latest 必须是纯数字三段 X.Y.Z（白名单，先校验再动签名）
say ""
say "== sign-release.sh 版本白名单"
SRD="$WORK/sign-dist"; mkdir -p "$SRD"
for vbad in '1.2.3;x' '1.2' '../1.2.3' '1. 2.3' 'v' ''; do
  set +e
  out=$(cd "$ROOT" && DIST="$SRD" PK_VERSION="$vbad" sh scripts/sign-release.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "X.Y.Z"; then
    ok "sign-release.sh 非法 PK_VERSION（${vbad}）exit 2"
  else
    bad "sign-release.sh 非法 PK_VERSION（${vbad}）应 exit 2：exit=${c} out=${out}"
  fi
done
for badlatest in '1.2.3;x' '1. 2.3'; do
  printf '%s\n' "$badlatest" > "$SRD/latest"
  set +e
  out=$(cd "$ROOT" && DIST="$SRD" sh scripts/sign-release.sh 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "X.Y.Z"; then
    ok "sign-release.sh dist/latest 非法版本（${badlatest}）exit 2"
  else
    bad "sign-release.sh dist/latest 非法版本（${badlatest}）应 exit 2：exit=${c} out=${out}"
  fi
done

# sign-release.sh 读 dist/latest 走固定目录 cat/tr（PATH 上的假 cat/tr 不得被采信）
# 用独立变量名：不能叫 SRV——那是本地 http.server 的根目录，改名之前这里把它覆盖了，
# 后面的 ps-/gui- badlatest、nolatest、guibase 夹具全建到了错的目录（测试假绿/误报）
SGN_DIST="$WORK/sign-dist-valid"; mkdir -p "$SGN_DIST"; printf '1.2.3\n' > "$SGN_DIST/latest"
set +e
out=$(cd "$ROOT" && PATH="$RLFAKE:$PATH" DIST="$SGN_DIST" PK_SIGNING_KEY= sh scripts/sign-release.sh 2>&1); c=$?
set -e
if [ "$c" = 4 ] && printf '%s\n' "$out" | grep -qF "需要 PK_SIGNING_KEY"; then
  ok "sign-release.sh PATH 劫持：假 cat/tr 不被采信（仍读到 dist/latest，后续才因缺私钥 exit 4）"
else
  bad "sign-release.sh PATH 劫持：读版本回退了 PATH（exit ${c}）：${out}"
fi

# scripts/lib/secrets.sh：凭据解析/诊断全走固定目录工具（PATH 上的假 awk/grep/wc/tr/sort 不被采信）
printf 'GITEE_TOKEN="edge-token-1"\nexport PK_TEST_KEY=yes\n' > "$WORK/secrets.env"
set +e
out=$(PATH="$RLFAKE:$PATH" sh -c '. "$1"; secret_from_file "$2" GITEE_TOKEN' _ "$ROOT/scripts/lib/secrets.sh" "$WORK/secrets.env" 2>&1); c=$?
set -e
if [ "$c" = 0 ] && [ "$out" = "edge-token-1" ]; then
  ok "secrets.sh PATH 劫持：secret_from_file 用固定目录 awk 读出凭据值"
else
  bad "secrets.sh PATH 劫持：secret_from_file 不对（exit ${c} out=${out}）"
fi
set +e
keys=$(PATH="$RLFAKE:$PATH" sh -c '. "$1"; secret_keys "$2"' _ "$ROOT/scripts/lib/secrets.sh" "$WORK/secrets.env" 2>&1); kc=$?
set -e
keys=$(printf '%s' "$keys" | tr '\n' ' ')
if [ "$kc" = 0 ] && printf '%s' "$keys" | grep -qF "GITEE_TOKEN" && printf '%s' "$keys" | grep -qF "PK_TEST_KEY"; then
  ok "secrets.sh PATH 劫持：secret_keys 用固定目录 awk/sort 列出键名"
else
  bad "secrets.sh PATH 劫持：secret_keys 不对（exit ${kc} out=${keys}）"
fi
set +e
out=$(PATH="$RLFAKE:$PATH" sh -c '. "$1"; secret_diagnose "$2"' _ "$ROOT/scripts/lib/secrets.sh" "$WORK/secrets.env" 2>&1); c=$?
set -e
if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "键名" && printf '%s\n' "$out" | grep -qF "GITEE_TOKEN"; then
  ok "secrets.sh PATH 劫持：secret_diagnose 用固定目录工具输出诊断"
else
  bad "secrets.sh PATH 劫持：secret_diagnose 不对（exit ${c} out=${out}）"
fi

# secrets.sh 错误契约：文件缺失/目录/不可读一律报错 + return 2（secret_from_file / secret_keys /
# secret_diagnose 同口径），存在但缺键时 secret_from_file 仍 0 + 空串（不误报文件问题）
SECN="$WORK/no-such-secrets.env"
SECDI="$WORK/secrets-is-a-dir"; mkdir -p "$SECDI"
SECNO="$WORK/secrets-without-key.env"; printf 'OTHER_KEY=1\n' > "$SECNO"
for sc_entry in \
  "secret_from_file|$SECN|凭据文件不存在" \
  "secret_from_file|$SECDI|不是普通文件" \
  "secret_keys|$SECN|凭据文件不存在" \
  "secret_keys|$SECDI|不是普通文件" \
  "secret_diagnose|$SECN|文件不存在" \
  "secret_diagnose|$SECDI|不是普通文件"; do
  sc_fn=${sc_entry%%|*}; sc_rest=${sc_entry#*|}; sc_file=${sc_rest%%|*}; sc_want=${sc_rest#*|}
  set +e
  out=$(sh -c '. "$1"; "$2" "$3"' _ "$ROOT/scripts/lib/secrets.sh" "$sc_fn" "$sc_file" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "$sc_want"; then
    ok "secrets.sh ${sc_fn}：$(basename "$sc_file") 报【${sc_want}】+ exit 2"
  else
    bad "secrets.sh ${sc_fn} 对 $(basename "$sc_file") 应 exit 2 报【${sc_want}】：exit=${c} out=${out}"
  fi
done
set +e
out=$(sh -c '. "$1"; secret_from_file "$2" GITEE_TOKEN' _ "$ROOT/scripts/lib/secrets.sh" "$SECNO" 2>&1); c=$?
set -e
if [ "$c" = 0 ] && [ -z "$out" ]; then
  ok "secrets.sh secret_from_file：文件存在但缺键回 0 + 空串（不误报文件错误）"
else
  bad "secrets.sh secret_from_file 缺键应回 0 + 空串：exit=${c} out=${out}"
fi
# 不可读文件：root 下 chmod 000 仍可读，只在确实不可读时断言；逐函数校验各自完整文案（不按单字「读」放过）
SECUR="$WORK/secrets-unreadable.env"; printf 'GITEE_TOKEN=x\n' > "$SECUR"; chmod 000 "$SECUR"
if [ ! -r "$SECUR" ]; then
  for sc_entry in \
    "secret_from_file|凭据文件存在但当前用户读不了" \
    "secret_keys|凭据文件存在但当前用户读不了" \
    "secret_diagnose|文件存在但当前用户读不了"; do
    sc_fn=${sc_entry%%|*}; sc_want=${sc_entry#*|}
    set +e
    out=$(sh -c '. "$1"; "$2" "$3" GITEE_TOKEN' _ "$ROOT/scripts/lib/secrets.sh" "$sc_fn" "$SECUR" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "$sc_want"; then
      ok "secrets.sh ${sc_fn}：不可读文件 exit 2 + 文案「${sc_want}」"
    else
      bad "secrets.sh ${sc_fn} 对不可读文件应 exit 2 报「${sc_want}」：exit=${c} out=${out}"
    fi
  done
fi
chmod 644 "$SECUR" 2>/dev/null || true

# totp_code 缺固定目录 python3：与同库其余函数同口径 return 2（不退化 1）
set +e
out=$(sh -c 'sysbin() { return 1; }; . "$1"; totp_code JBSWY3DPEHPK3PXP' _ "$ROOT/scripts/lib/secrets.sh" 2>&1); c=$?
set -e
if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "totp_code 需要固定系统目录里的 python3"; then
  ok "secrets.sh totp_code：缺固定目录 python3 返回 2 并说明原因"
else
  bad "secrets.sh totp_code 缺 python3 应返回 2 并说明原因：exit=${c} out=${out}"
fi
# totp_code 正常路径：密钥经 stdin 不走 argv，Python 调用带 -I 隔离 sys.path
TOTP_FAKE="$WORK/totp-fake-py"
cat > "$TOTP_FAKE" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_ARGV_OUT"
cat > "$FAKE_STDIN_OUT"
printf '123456\n'
SH
chmod +x "$TOTP_FAKE"
rm -f "$WORK/totp-stdin.txt"
set +e
out=$(FAKE_PY="$TOTP_FAKE" FAKE_ARGV_OUT="$WORK/totp-argv.txt" FAKE_STDIN_OUT="$WORK/totp-stdin.txt" sh -c '. "$1"; sysbin() { printf "%s\n" "$FAKE_PY"; }; totp_code JBSWY3DPEHPK3PXP' _ "$ROOT/scripts/lib/secrets.sh" 2>&1); c=$?
set -e
if [ "$c" = 0 ] && [ "$out" = "123456" ] && ! grep -qF "JBSWY3DPEHPK3PXP" "$WORK/totp-argv.txt" \
   && grep -qF -- "-I" "$WORK/totp-argv.txt" \
   && [ "$(cat "$WORK/totp-stdin.txt" 2>/dev/null)" = "JBSWY3DPEHPK3PXP" ]; then
  ok "secrets.sh totp_code：密钥经 stdin（不走 argv）且 Python 带 -I"
else
  bad "secrets.sh totp_code 传参方式不对：exit=${c} out=${out} argv=$(tr '\n' ' ' < "$WORK/totp-argv.txt" 2>/dev/null) stdin=$(cat "$WORK/totp-stdin.txt" 2>/dev/null)"
fi
# totp_code 正常路径走真 python3：输出 6 位数字，且落在 RFC 6238 独立算出的当前/相邻窗口值里（跨 30s 边界不抖）
set +e
out=$(PY_REAL="$PY" sh -c '. "$1"; sysbin() { printf "%s\n" "$PY_REAL"; }; totp_code JBSWY3DPEHPK3PXP' _ "$ROOT/scripts/lib/secrets.sh" 2>&1); c=$?
exp=$("$PY" - <<'PY'
import base64, hashlib, hmac, struct, time
key = base64.b32decode("JBSWY3DPEHPK3PXP")
c0 = int(time.time()) // 30
vals = []
for c in (c0 - 1, c0, c0 + 1):
    d = hmac.new(key, struct.pack(">Q", c), hashlib.sha1).digest()
    o = d[-1] & 0x0F
    vals.append("%06d" % ((struct.unpack(">I", d[o:o + 4])[0] & 0x7FFFFFFF) % 1000000))
print(" ".join(vals))
PY
)
set -e
if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -Eq '^[0-9]{6}$' \
   && printf '%s\n' "$exp" | grep -qF -- "$out"; then
  ok "secrets.sh totp_code：真 python3 算出 6 位数字且与 RFC 6238 独立计算吻合"
else
  bad "secrets.sh totp_code 真 python3 结果不对：exit=${c} out=${out} 期望窗口=${exp}"
fi

# scripts/lib/sign.sh --help 用 shell 内置 read（不经 PATH sed）
set +e
out=$(PATH="$RLFAKE:$PATH" sh "$ROOT/scripts/lib/sign.sh" --help 2>&1); c=$?
set -e
if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF -- "--dir" \
   && ! printf '%s\n' "$out" | grep -qF "set -eu" && ! printf '%s\n' "$out" | grep -qF "_sd="; then
  ok "sign.sh --help PATH 劫持：内置 read 只输出头注释块（不夹带 set -eu / 实现行）"
else
  bad "sign.sh --help PATH 劫持失败（exit ${c}）：${out}"
fi

# scripts/lib/sign.sh 失败路径：读不到私钥/路径不对/签名失败都要回显原因并返回非 0
SF_DIR="$WORK/sign-fail"; mkdir -p "$SF_DIR"; printf 'x  x\n' > "$SF_DIR/checksums.txt"
set +e
out=$(PK_SIGNING_KEY="$SF_DIR/nope" sh "$ROOT/scripts/lib/sign.sh" --dir "$SF_DIR" 2>&1); c=$?
set -e
if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "私钥不存在"; then
  ok "sign.sh 私钥不存在：exit 2 报私钥不存在"
else
  bad "sign.sh 私钥不存在处理不对：exit=${c} out=${out}"
fi
set +e
out=$(PK_SIGNING_KEY="$SF_DIR" sh "$ROOT/scripts/lib/sign.sh" --dir "$SF_DIR" 2>&1); c=$?
set -e
if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "私钥路径不是普通文件"; then
  ok "sign.sh 私钥是目录：exit 2 报路径不是普通文件"
else
  bad "sign.sh 私钥是目录处理不对：exit=${c} out=${out}"
fi
SF_KEYRO="$WORK/sign-fail-keyro"; printf 'not-a-key' > "$SF_KEYRO"; chmod 000 "$SF_KEYRO"
if [ "$(id -u)" != "0" ]; then
  set +e
  out=$(PK_SIGNING_KEY="$SF_KEYRO" sh "$ROOT/scripts/lib/sign.sh" --dir "$SF_DIR" 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "私钥存在但当前用户读不了"; then
    ok "sign.sh 私钥存在但不可读：exit 2 报读不了"
  else
    bad "sign.sh 私钥不可读处理不对：exit=${c} out=${out}"
  fi
else
  skip "sign.sh 私钥不可读用例：当前用户为 root（chmod 000 仍可读），未执行"
fi
chmod 644 "$SF_KEYRO"
case "$OS" in
  darwin|linux)
    SF_KEY="$WORK/sign-fail-key"; mkdir -p "$SF_KEY"
    "$SSHKEYGEN" -t ed25519 -N '' -f "$SF_KEY/key" -q
    SF_RO="$WORK/sign-fail-ro"; mkdir -p "$SF_RO"; printf 'x  x\n' > "$SF_RO/checksums.txt"; chmod 000 "$SF_RO/checksums.txt"
    if [ "$(id -u)" != "0" ]; then
      set +e
      out=$(PK_SIGNING_KEY="$SF_KEY/key" sh "$ROOT/scripts/lib/sign.sh" --dir "$SF_RO" 2>&1); c=$?
      set -e
      if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "ssh-keygen 签名失败" && [ -n "$(printf '%s\n' "$out" | sed -n '1p' | cut -d'：' -f2-)" ]; then
        ok "sign.sh 签名失败：exit 1 回显 ssh-keygen 真实 stderr"
      else
        bad "sign.sh 签名失败处理不对：exit=${c} out=${out}"
      fi
    else
      skip "sign.sh 签名失败用例：当前用户为 root（chmod 000 仍可读），未执行"
    fi
    chmod 644 "$SF_RO/checksums.txt"
    SF_ENC="$WORK/sign-fail-enc"; mkdir -p "$SF_ENC"; printf 'x  x\n' > "$SF_ENC/checksums.txt"
    "$SSHKEYGEN" -t ed25519 -N 'passphrase' -f "$SF_ENC/key" -q
    set +e
    out=$(SSH_ASKPASS=/bin/false SSH_ASKPASS_REQUIRE=force PK_SIGNING_KEY="$SF_ENC/key" sh "$ROOT/scripts/lib/sign.sh" --dir "$SF_ENC" 2>&1); c=$?
    set -e
    if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "读不出私钥" && printf '%s\n' "$out" | grep -qF "常见原因"; then
      ok "sign.sh 读不出私钥：exit 2 回显原因并给常见原因提示"
    else
      bad "sign.sh 读不出私钥处理不对：exit=${c} out=${out}"
    fi
    ;;
esac

# sign.sh 「未生成 .sig」「自验失败」分支：假 ssh-keygen 放 SYBIN_DIRS 首位
SF_FB="$WORK/sign-fakebin"; mkdir -p "$SF_FB"
cat > "$SF_FB/ssh-keygen" <<'SH'
#!/bin/sh
case "$1" in
  -y) printf 'ssh-ed25519 AAAA fake\n'; exit 0 ;;
  -Y)
    case "$2" in
      sign)
        [ "${FAKE_SIGN_MODE:-ok}" = nosig ] && exit 0
        for a in "$@"; do _last="$a"; done
        : > "$_last.sig"; exit 0 ;;
      verify)
        [ "${FAKE_SIGN_MODE:-ok}" = badverify ] && exit 1
        exit 0 ;;
    esac ;;
esac
exit 1
SH
chmod +x "$SF_FB/ssh-keygen"
mkdir -p "$WORK/signfake"
"$PY" - "$ROOT/scripts/lib/sign.sh" "$WORK/signfake/sign.sh" "$SF_FB" <<'PY'
import sys
src, dst, fb = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(src, encoding="utf-8").read().splitlines(True)
out = []
for l in lines:
    if l.startswith('SYBIN_DIRS='):
        out.append('SYBIN_DIRS="' + fb + ' /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH"\n')
    else:
        out.append(l)
open(dst, "w", encoding="utf-8").write("".join(out))
PY
SF_FDIR="$WORK/sign-fake-dir"; mkdir -p "$SF_FDIR"; printf 'x  x\n' > "$SF_FDIR/checksums.txt"
printf 'fake-key\n' > "$WORK/sign-fake-key"
set +e
out=$(FAKE_SIGN_MODE=nosig PK_SIGNING_KEY="$WORK/sign-fake-key" sh "$WORK/signfake/sign.sh" --dir "$SF_FDIR" 2>&1); c=$?
set -e
if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "成功退出但没有生成"; then
  ok "sign.sh ssh-keygen 成功但未生成 .sig：exit 1 并报错"
else
  bad "sign.sh 未生成 .sig 分支不对：exit=${c} out=${out}"
fi
set +e
out=$(FAKE_SIGN_MODE=badverify PK_SIGNING_KEY="$WORK/sign-fake-key" sh "$WORK/signfake/sign.sh" --dir "$SF_FDIR" 2>&1); c=$?
set -e
if [ "$c" = 1 ] && printf '%s\n' "$out" | grep -qF "自验失败"; then
  ok "sign.sh 自验失败：exit 1 并报自验失败"
else
  bad "sign.sh 自验失败分支不对：exit=${c} out=${out}"
fi

# ── release-gui.sh 路径规范化（符号链接别名 / 归一分支，纯离线）──
say ""
say "== release-gui.sh 路径规范化"
# 版本白名单：非法 --version 必须在任何构建/写指针之前 exit 2
for vbad in '1.2' '1.2.3;x' '../1.2.3' '1..2' '.1.2' '1.2.' '1. 2.3' '.' '..'; do
  set +e
  out=$(cd "$ROOT" && sh scripts/release-gui.sh --version "$vbad" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 2 ] && printf '%s\n' "$out" | grep -qF "X.Y.Z"; then
    ok "release-gui.sh 非法 --version（${vbad}）exit 2"
  else
    bad "release-gui.sh 非法 --version（${vbad}）应 exit 2：exit=${c} out=${out}"
  fi
done
RG_VER=$(awk -F'"' '/^[[:space:]]*const[[:space:]]*guiVersion[[:space:]]*=/{print $2; exit}' "$ROOT/cmd/pk-desktop/main.go")
if [ -z "$RG_VER" ]; then
  bad "release-gui 路径用例：拿不到 cmd/pk-desktop/main.go 的 guiVersion"
else
  RG_DIST="$WORK/rg-dist"
  mkdir -p "$RG_DIST/gui"
  for f in "darwin_arm64.app.zip" "windows_amd64.zip" "windows_arm64.zip" "linux_amd64.tar.gz" "linux_arm64.tar.gz"; do
    printf 'fake-gui-%s\n' "$f" > "$RG_DIST/gui/packnest-desktop_${RG_VER}_${f}"
  done
  ln -sfn "$RG_DIST/gui" "$WORK/rg-alias"
  set +e
  ( cd "$ROOT" && PK_SIGNING_KEY= DIST="$RG_DIST" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$WORK/rg-alias" --dry-run ) \
    > "$WORK/rg.alias.log" 2>&1
  c=$?
  set -e
  if [ "$c" = "0" ] && grep -qF "跳过拷贝与构建" "$WORK/rg.alias.log" \
     && [ -s "$RG_DIST/gui/packnest-desktop_${RG_VER}_darwin_arm64.app.zip" ]; then
    ok "release-gui：符号链接别名与 DIST/gui 视为同一目录（跳过拷贝，不删产物）"
  else
    bad "release-gui 路径规范化不对（exit ${c}）：$(tail -2 "$WORK/rg.alias.log" | tr '\n' ' ')"
  fi
  # cwd 不在仓库根时也须能读 guiVersion（main.go 路径锚到 $_sd/../；旧版 cwd 相对会 exit 2）
  set +e
  ( cd "$WORK" && PK_SIGNING_KEY= DIST="$RG_DIST" sh "$ROOT/scripts/release-gui.sh" --from-dir "$WORK/rg-alias" --dry-run ) \
    > "$WORK/rg.cwd.log" 2>&1
  c=$?
  set -e
  if [ "$c" = "0" ] && grep -qF "跳过拷贝与构建" "$WORK/rg.cwd.log" \
     && grep -qF '"$_sd/../scripts/latest-gui"' "$ROOT/scripts/release-gui.sh" \
     && ! grep -qF '> scripts/latest-gui' "$ROOT/scripts/release-gui.sh"; then
    ok "release-gui：非仓库根 cwd 也能解析 guiVersion，版本指针写入锚到 \$_sd/../scripts/latest-gui"
  else
    bad "release-gui cwd 无关路径口径不对（exit ${c}）：$(tail -2 "$WORK/rg.cwd.log" | tr '\n' ' ')"
  fi
  # PATH 劫持（判别性）：from-dir 拷贝/打包链路走 RLFAKE 假 cp/ls/xargs 等；只有全走固定目录工具才能成功
  RG_SRC="$WORK/rg-src"; mkdir -p "$RG_SRC"
  for f in "darwin_arm64.app.zip" "windows_amd64.zip" "windows_arm64.zip" "linux_amd64.tar.gz" "linux_arm64.tar.gz"; do
    printf 'fake-gui-src-%s\n' "$f" > "$RG_SRC/packnest-desktop_${RG_VER}_${f}"
  done
  set +e
  ( cd "$ROOT" && PATH="$RLFAKE:$PATH" PK_SIGNING_KEY= DIST="$RG_DIST" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SRC" --dry-run ) \
    > "$WORK/rg.hijack.log" 2>&1
  c=$?
  set -e
  if [ "$c" = "0" ] && grep -qF "已生成" "$WORK/rg.hijack.log" && ! grep -qF "from PATH (hijack)" "$WORK/rg.hijack.log"; then
    ok "release-gui PATH 劫持：假 cp/ls/xargs/sort 等不被采信（from-dir+校验链路走固定目录工具）"
  else
    bad "release-gui PATH 劫持失败（exit ${c}）：$(tail -4 "$WORK/rg.hijack.log" | tr '\n' ' ')"
  fi
  # 哈希工具执行失败不得被管道末端 sort 掩盖成「校验和行数不对」（解错误信息误导）
  RGSH="$WORK/rg-fake-shasum"
  printf '#!/bin/sh\nexit 1\n' > "$RGSH"; chmod +x "$RGSH"
  RGDIR="$WORK/rg-fail-repo/scripts"; mkdir -p "$RGDIR/lib" "$WORK/rg-fail-repo/cmd/pk-desktop"
  cp "$ROOT/scripts/lib/sign.sh" "$RGDIR/lib/"
  cp "$ROOT/scripts/lib/secrets.sh" "$RGDIR/lib/"
  cp "$ROOT/cmd/pk-desktop/main.go" "$WORK/rg-fail-repo/cmd/pk-desktop/main.go"
  RGF="$RGDIR/release-gui.sh"
  "$PY" - "$ROOT/scripts/release-gui.sh" "$RGF" "$RGSH" <<'PY'
import sys
src, dst, fake = sys.argv[1], sys.argv[2], sys.argv[3]
txt = open(src, encoding='utf-8').read()
old = '. "$_sd/lib/sign.sh"'
if old not in txt:
    sys.exit('release-gui.sh 找不到 sign.sh source 行，无法注入失败哈希工具')
override = ('sysbin() { if [ "$1" = shasum ]; then printf "%s\\n" "FAKE_SHASUM"; return 0; fi; '
            'for d in /usr/bin /bin /sbin /usr/sbin /c/Windows/System32/OpenSSH; do '
            '[ -x "$d/$1" ] && { printf "%s\\n" "$d/$1"; return 0; }; done; return 1; }').replace('FAKE_SHASUM', fake)
txt = txt.replace(old, old + '\n' + override, 1)
open(dst, 'w', encoding='utf-8').write(txt)
PY
  set +e
  out=$(cd "$ROOT" && PK_SIGNING_KEY= DIST="$RG_DIST" sh "$RGF" --version "$RG_VER" --from-dir "$RG_SRC" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 4 ] && printf '%s\n' "$out" | grep -qF "系统 shasum 执行失败" && ! printf '%s\n' "$out" | grep -qF "校验和行数不对"; then
    ok "release-gui checksum 生成：shasum 失败显式报工具执行失败（不被 sort 掩盖成行数不对）"
  else
    bad "release-gui shasum 失败归类不对（exit ${c}）：$out"
  fi
  # sign_checksums 的 2/1 失败原因分别映射为 exit 4/6（不再被 || 一律压成 exit 6）
  RGSIG="$WORK/rg-sig-repo"; rm -rf "$RGSIG"; mkdir -p "$RGSIG/scripts/lib" "$RGSIG/cmd/pk-desktop"
  cp "$ROOT/scripts/lib/sign.sh" "$ROOT/scripts/lib/secrets.sh" "$RGSIG/scripts/lib/"
  cp "$ROOT/cmd/pk-desktop/main.go" "$RGSIG/cmd/pk-desktop/main.go"
  "$PY" - "$ROOT/scripts/release-gui.sh" "$RGSIG/scripts/release-gui.sh" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
txt = open(src, encoding='utf-8').read()
old = '. "$_sd/lib/sign.sh"'
if old not in txt:
    sys.exit('release-gui.sh 找不到 sign.sh source 行，无法注入 sign_checksums 失败桩')
stub = '\nsign_checksums() { return "${FAKE_SIGN_RC:-0}"; }\n'
open(dst, 'w', encoding='utf-8').write(txt.replace(old, old + stub, 1))
PY
  RGSIGDIST="$WORK/rg-sig-dist"; rm -rf "$RGSIGDIST"; mkdir -p "$RGSIGDIST/gui"
  for pair in "2:4" "1:6"; do
    src_rc=${pair%%:*}; want_rc=${pair#*:}
    set +e
    out=$(cd "$ROOT" && PK_SIGNING_KEY="$WORK/key" FAKE_SIGN_RC="$src_rc" DIST="$RGSIGDIST" \
      sh "$RGSIG/scripts/release-gui.sh" --version "$RG_VER" --from-dir "$RG_SRC" --dry-run 2>&1); c=$?
    set -e
    if [ "$c" = "$want_rc" ] && printf '%s\n' "$out" | grep -qF "sign_checksums 返回 ${src_rc}"; then
      ok "release-gui：sign_checksums 返回 ${src_rc} → exit ${want_rc}（按原因映射）"
    else
      bad "release-gui：sign_checksums 返回 ${src_rc} 应映射 exit ${want_rc}：exit=${c} out=${out}"
    fi
  done
  # build_gui=1 分支（DIST 指到临时相对目录）：.app 应被搬到 $DIST/gui，仓库 dist/gui/packnest.app 清走
  # （仅 macOS arm64 跑：要走 build-macos.sh 的 cgo 构建）
  if [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" = "arm64" ]; then
    RG_BUILD="build/test-rg-$$"
    rm -rf "$ROOT/$RG_BUILD"
    set +e
    ( cd "$ROOT" && PK_SIGNING_KEY= DIST="$RG_BUILD" sh scripts/release-gui.sh --version "$RG_VER" --dry-run ) \
      > "$WORK/rg.build.log" 2>&1
    c=$?
    set -e
    if [ "$c" = "0" ] && [ -d "$ROOT/$RG_BUILD/gui/packnest.app" ] && [ ! -e "$ROOT/dist/gui/packnest.app" ]; then
      ok "release-gui：build_gui=1 时 .app 搬到 DIST/gui（仓库 dist/gui/packnest.app 已清走）"
    else
      bad "release-gui build 路径不对（exit ${c}）：$(tail -3 "$WORK/rg.build.log" | tr '\n' ' ')"
    fi
    rm -rf "$ROOT/$RG_BUILD"
  fi
fi

# ── HTTP 错误不吞（release-gui / release-gitee）+ 解析失败显式报错（假 curl 夹具）──
say ""
say "== 发布脚本 HTTP 错误 / 解析失败判别（假 curl）"
mkdir -p "$WORK/fakecurl"
cat > "$WORK/fakecurl/curl" <<'SH'
#!/bin/sh
# 凭据不得出现在 argv（只能经 --config stdin 传入）；命中 access_token/Authorization 直接判失败
for a in "$@"; do
  case "$a" in
    *access_token*|*Authorization*) echo "fake curl: credential leaked in argv" >&2; exit 97 ;;
  esac
done
out=""; w=""; method=GET; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -w) w="$2"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    --config) shift 2 ;;
    -H|-d|-F|--data-urlencode|--max-time|--retry|--retry-delay|--retry-connrefused|-u|-A) shift 2 ;;
    -*) shift ;;
    http://*|https://*|file://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
mode="${FAKE_CURL_MODE:-ok}"
code=200; body=""
case "$mode" in
  delete500) code=500; body='{"message":"boom access_token=SECRET_SENTINEL"}' ;;
  post500) code=500; body='{"message":"boom access_token=SECRET_SENTINEL"}' ;;
  postbadjson) code=200; body='not-json access_token=SECRET_SENTINEL' ;;
  list500) code=500; body='{"message":"boom access_token=SECRET_SENTINEL"}' ;;
  get500) code=500; body='{"message":"boom access_token=SECRET_SENTINEL"}' ;;
  *)
    case "$method:$url" in
      GET:*releases\?*) body='[{"tag_name":"gui-v1.0.0","id":1},{"tag_name":"gui-v1.0.1","id":2},{"tag_name":"gui-v1.0.2","id":3}]' ;;
      *) body='{"id":42,"assets":[]}' ;;
    esac
    ;;
esac
if [ -n "$out" ] && [ "$out" != "/dev/null" ]; then printf '%s' "$body" > "$out"; fi
if [ -n "$w" ]; then
  case "$w" in
    *'%{http_code}'*)
      pre=${w%%\%\{http_code\}*}
      rest=${w#*\%\{http_code\}}
      printf '%s%s%s' "$pre" "$code" "$rest" ;;
    *) printf '%s' "$w" ;;
  esac
elif [ -z "$out" ]; then
  printf '%s' "$body"
fi
exit 0
SH
chmod +x "$WORK/fakecurl/curl"

# release-gui prune_gui：DELETE 返回 500 必须非 0 退出、不打印「已删」、不假装成功
awk '/^gitee_curl\(\)/,/^}/' "$ROOT/scripts/release-gui.sh" > "$WORK/rg_prune.sh"
awk '/^gui_release_list\(\)/,/^}/' "$ROOT/scripts/release-gui.sh" >> "$WORK/rg_prune.sh"
awk '/^print_api_err\(\)/,/^}/' "$ROOT/scripts/release-gui.sh" >> "$WORK/rg_prune.sh"
awk '/^prune_gui\(\)/,/^}/' "$ROOT/scripts/release-gui.sh" >> "$WORK/rg_prune.sh"
set +e
out=$(PATH="$RLFAKE:$PATH" CURLBIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=delete500 PYBIN="$PY" HEADBIN=head MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" api=http://fake TOKEN=t TAG=gui-v9.9.9 GH_REPO=o/r DRY=0 sh -c '. "$1"; prune_gui 1' _ "$WORK/rg_prune.sh" 2>&1)
c=$?
set -e
if [ "$c" = "3" ] && ! contains "$out" "已删" && ! contains "$out" "完成" && ! contains "$out" "SECRET_SENTINEL"; then
  ok "release-gui prune_gui：DELETE 500 exit 3、不打印已删/完成、不回显响应体"
else
  bad "release-gui prune_gui DELETE 500 处理不对：exit=${c} out=${out}"
fi
# 列 release HTTP 500 也不得继续当「不需要回收」
set +e
out=$(PATH="$RLFAKE:$PATH" CURLBIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=list500 PYBIN="$PY" HEADBIN="$(command -v head)" MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" api=http://fake TOKEN=t TAG=gui-v9.9.9 GH_REPO=o/r DRY=0 sh -c '. "$1"; prune_gui 1' _ "$WORK/rg_prune.sh" 2>&1)
c=$?
set -e
if [ "$c" = "3" ] && ! contains "$out" "不需要回收" && ! contains "$out" "SECRET_SENTINEL"; then
  ok "release-gui prune_gui：列 release HTTP 500 exit 3（不当作不需要回收、不回显响应体）"
else
  bad "release-gui prune_gui 列 release 500 处理不对：exit=${c} out=${out}"
fi

# release-gitee：POST 500 / 200 非 JSON 都必须 exit 3、不打印「完成」、解析失败给出明确报错
GD="$WORK/gitee-dist"
mkdir -p "$GD/v$VERSION"
printf '%s\n' "$VERSION" > "$GD/latest"
printf 'x\n' > "$GD/v$VERSION/checksums.txt"
printf 'x\n' > "$GD/v$VERSION/packnest_${VERSION}_darwin_arm64.tar.gz"
for mode in post500 postbadjson; do
  set +e
  out=$(PATH="$RLFAKE:$PATH" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" FAKE_CURL_MODE="$mode" DIST="$GD" GITEE_TOKEN=dummy PK_SECRETS_FILE="$WORK/nonexistent" \
    sh "$ROOT/scripts/release-gitee.sh" 2>&1)
  c=$?
  set -e
  if [ "$c" = "3" ] && ! contains "$out" "完成：" \
     && { contains "$out" "HTTP 500" || contains "$out" "解析失败"; } \
     && ! contains "$out" "SECRET_SENTINEL"; then
    ok "release-gitee ${mode}：exit 3、明确报错、不打印完成、不回显响应体"
  else
    bad "release-gitee ${mode} 处理不对：exit=${c} out=${out}"
  fi
done
# release-gitee PK_CURL_BIN 门禁：仅 PK_TEST=1 且仓库检出时生效（dry-run 也能观察钩子提示行）
set +e
out=$(DIST="$GD" PK_CURL_BIN="$WORK/fakecurl/curl" sh "$ROOT/scripts/release-gitee.sh" --dry-run 2>&1)
c=$?
set -e
if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
  ok "release-gitee：无 PK_TEST=1 时 PK_CURL_BIN 被忽略（无测试钩子提示）"
else
  bad "release-gitee PK_CURL_BIN 未受 PK_TEST 门禁：exit=${c} out=${out}"
fi
set +e
out=$(DIST="$GD" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" sh "$ROOT/scripts/release-gitee.sh" --dry-run 2>&1)
c=$?
set -e
if [ "$c" = 0 ] && printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
  ok "release-gitee：PK_TEST=1 且存在运行时哨兵时 PK_CURL_BIN 生效（钩子提示）"
else
  bad "release-gitee PK_CURL_BIN 正例未生效：exit=${c} out=${out}"
fi
# 哨兵内容错误/为空/陈旧（>24h）都必须禁用钩子
for hmode in wrong empty stale; do
  case "$hmode" in
    wrong) printf 'bogus-anchor\n' > "$HOOK_FILE" ;;
    empty) : > "$HOOK_FILE" ;;
    stale) fresh_hook; touch -t 200001010000 "$HOOK_FILE" ;;
  esac
  set +e
  out=$(DIST="$GD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh "$ROOT/scripts/release-gitee.sh" --dry-run 2>&1)
  c=$?
  set -e
  fresh_hook
  if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
    ok "release-gitee：哨兵 ${hmode} 时钩子禁用"
  else
    bad "release-gitee 哨兵 ${hmode} 未禁用钩子：exit=${c} out=${out}"
  fi
done
# curl|sh（$0 无斜杠）时即使 cwd 有哨兵也必须禁用钩子
set +e
out=$(cd "$ROOT/scripts" && DIST="$GD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh -s -- --dry-run < "$ROOT/scripts/release-gitee.sh" 2>&1)
c=$?
set -e
if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
  ok "release-gitee：curl|sh（\$0 无斜杠）时 PK_CURL_BIN 被禁用（即使 cwd 有哨兵）"
else
  bad "release-gitee curl|sh 仍启用 PK_CURL_BIN：exit=${c} out=${out}"
fi
RG_NOM="$WORK/rg-nomarker"; mkdir -p "$RG_NOM/scripts/lib"
cp "$ROOT/scripts/release-gitee.sh" "$RG_NOM/scripts/"
cp "$ROOT/scripts/lib/sign.sh" "$ROOT/scripts/lib/secrets.sh" "$RG_NOM/scripts/lib/"
set +e
out=$(DIST="$GD" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" sh "$RG_NOM/scripts/release-gitee.sh" --dry-run 2>&1)
c=$?
set -e
if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
  ok "release-gitee：PK_TEST=1 但脚本目录无运行时哨兵时 PK_CURL_BIN 被忽略"
else
  bad "release-gitee PK_CURL_BIN 哨兵门禁未生效：exit=${c} out=${out}"
fi
# 正常仓库检出（有 test-installers.sh）但无运行时哨兵：PK_TEST=1 不得退化为单因子
rm -f "$HOOK_FILE"
set +e
out=$(DIST="$GD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh "$ROOT/scripts/release-gitee.sh" --dry-run 2>&1)
c=$?
set -e
fresh_hook
if [ "$c" = 0 ] && ! printf '%s\n' "$out" | grep -qF "使用测试指定的 curl"; then
  ok "release-gitee：仓库检出无哨兵时 PK_TEST=1 也不启用 PK_CURL_BIN"
else
  bad "release-gitee 仓库检出无哨兵仍启用钩子：exit=${c} out=${out}"
fi

# release-gui：查询/重建 release 的 HTTP 500 路径也不外泄响应体（哨兵串）
if [ -n "$RG_VER" ]; then
  RG_SD="$WORK/rg-sentinel-dist"; mkdir -p "$RG_SD/gui"
  for f in "darwin_arm64.app.zip" "windows_amd64.zip" "windows_arm64.zip" "linux_amd64.tar.gz" "linux_arm64.tar.gz"; do
    printf 'fake-gui-%s\n' "$f" > "$RG_SD/gui/packnest-desktop_${RG_VER}_${f}"
  done
  for mode_extra in query republish; do
    set +e
    if [ "$mode_extra" = republish ]; then
      out=$(cd "$ROOT" && PATH="$RLFAKE:$PATH" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=get500 PK_SIGNING_KEY="$WORK/key" \
        DIST="$RG_SD" GITEE_TOKEN=dummy PK_SECRETS_FILE="$WORK/nonexistent" \
        sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" --republish 2>&1)
    else
      out=$(cd "$ROOT" && PATH="$RLFAKE:$PATH" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=get500 PK_SIGNING_KEY="$WORK/key" \
        DIST="$RG_SD" GITEE_TOKEN=dummy PK_SECRETS_FILE="$WORK/nonexistent" \
        sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" 2>&1)
    fi
    c=$?
    set -e
    if [ "$c" = "3" ] && printf '%s' "$out" | grep -qF "HTTP 500" && ! printf '%s' "$out" | grep -qF "SECRET_SENTINEL"; then
      ok "release-gui ${mode_extra} 查询失败：exit 3、报 HTTP 500、不回显响应体"
    else
      bad "release-gui ${mode_extra} 查询失败处理不对：exit=${c} out=${out}"
    fi
  done
  # PK_CURL_BIN 门禁负例：不带 PK_TEST=1 时忽略测试钩子
  set +e
  out=$(cd "$ROOT" && PK_CURL_BIN="$WORK/fakecurl/curl" DIST="$RG_SD" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && ! contains "$out" "使用测试指定的 curl"; then
    ok "release-gui：无 PK_TEST=1 时 PK_CURL_BIN 被忽略（无测试钩子提示）"
  else
    bad "release-gui PK_CURL_BIN 未受 PK_TEST 门禁：exit=${c} out=${out}"
  fi
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" DIST="$RG_SD" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" --dry-run 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "使用测试指定的 curl"; then
    ok "release-gui：PK_TEST=1 且存在运行时哨兵时 PK_CURL_BIN 生效（测试钩子提示）"
  else
    bad "release-gui PK_CURL_BIN 正例未生效：exit=${c} out=${out}"
  fi
  # 哨兵内容错误/为空/陈旧（>24h）都必须禁用钩子
  for hmode in wrong empty stale; do
    case "$hmode" in
      wrong) printf 'bogus-anchor\n' > "$HOOK_FILE" ;;
      empty) : > "$HOOK_FILE" ;;
      stale) fresh_hook; touch -t 200001010000 "$HOOK_FILE" ;;
    esac
    set +e
    out=$(cd "$ROOT" && DIST="$RG_SD" PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" --dry-run 2>&1); c=$?
    set -e
    fresh_hook
    if [ "$c" = 0 ] && ! contains "$out" "使用测试指定的 curl"; then
      ok "release-gui：哨兵 ${hmode} 时钩子禁用"
    else
      bad "release-gui 哨兵 ${hmode} 未禁用钩子（exit ${c}）：${out}"
    fi
  done
  rm -f "$HOOK_FILE"
  set +e
  out=$(cd "$ROOT" && PK_TEST=1 PK_CURL_BIN="$WORK/nonexistent-curl" DIST="$RG_SD" sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" --dry-run 2>&1); c=$?
  set -e
  fresh_hook
  if [ "$c" = 0 ] && ! contains "$out" "使用测试指定的 curl"; then
    ok "release-gui：仓库检出无运行时哨兵时 PK_TEST=1 也不启用 PK_CURL_BIN"
  else
    bad "release-gui 仓库检出无哨兵仍启用钩子：exit=${c} out=${out}"
  fi
  # GitHub 上传文件集回归：只传 _<VER>_* 五件套，相邻版本残件不得被宽 glob 带出去
  RG_UP="$WORK/rg-upload-dist"; mkdir -p "$RG_UP/gui" "$WORK/rg-ghbin"
  for f in "darwin_arm64.app.zip" "windows_amd64.zip" "windows_arm64.zip" "linux_amd64.tar.gz" "linux_arm64.tar.gz"; do
    printf 'upload-%s\n' "$f" > "$RG_UP/gui/packnest-desktop_${RG_VER}_${f}"
  done
  printf 'stale\n' > "$RG_UP/gui/packnest-desktop_${RG_VER}0_windows_amd64.zip"
  cat > "$WORK/rg-ghbin/gh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
exit 0
SH
  chmod +x "$WORK/rg-ghbin/gh"
  : > "$WORK/rg-gh.log"
  cp "$ROOT/scripts/latest-gui" "$LATEST_GUI_BAK"; cp "$LATEST_GUI_BAK" "$WORK/rg-latest-gui.save"
  set +e
  out=$(cd "$ROOT" && PATH="$WORK/rg-ghbin:$PATH" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=ok \
    PK_SIGNING_KEY="$WORK/key" FAKE_GH_LOG="$WORK/rg-gh.log" DIST="$RG_UP" \
    GITEE_TOKEN=dummy PK_SECRETS_FILE="$WORK/nonexistent" \
    sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_UP/gui" 2>&1); c=$?
  cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui"
  set -e
  _ghlog=$(cat "$WORK/rg-gh.log" 2>/dev/null || true)
  if [ "$c" = 0 ] && contains "$_ghlog" "packnest-desktop_${RG_VER}_windows_amd64.zip" \
     && ! contains "$_ghlog" "packnest-desktop_${RG_VER}0_windows_amd64.zip"; then
    ok "release-gui GitHub 上传只含 _<VER>_* 五件套（相邻版本残件不泄漏）"
  else
    bad "release-gui 上传对象不净或流程失败（exit ${c}）：${out} ghlog=${_ghlog}"
  fi
  # --republish / GitHub 建查重试失败分支（假 gh + 假 sleep；不写 scripts/latest-gui）
  RG_GHBAD="$WORK/rg-ghbad"; mkdir -p "$RG_GHBAD"
  cat > "$RG_GHBAD/gh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
case "${FAKE_GH_MODE:-ok}" in
  viewfail_deletefail|retryfail) echo 'HTTP 401: Bad credentials' >&2; exit 1 ;;
  viewok_deletefail)
    if [ "$1 $2" = "release view" ]; then exit 0; fi
    if [ "$1 $2" = "release delete" ]; then echo 'HTTP 500: boom' >&2; exit 1; fi
    exit 0 ;;
  view404_allok)
    if [ "$1 $2" = "release view" ]; then echo 'HTTP 404: Not Found' >&2; exit 1; fi
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$RG_GHBAD/gh"
  RG_SLEEP="$WORK/rg-sleepbin"; mkdir -p "$RG_SLEEP"
  printf '#!/bin/sh\nexit 0\n' > "$RG_SLEEP/sleep"; chmod +x "$RG_SLEEP/sleep"
  cp "$ROOT/scripts/latest-gui" "$LATEST_GUI_BAK"; cp "$LATEST_GUI_BAK" "$WORK/rg-latest-gui.save"
  _rg_run() { # $1=mode $2=extra args（republish/空）
    : > "$WORK/rg-ghbad.log"
    cd "$ROOT" && PATH="$RG_GHBAD:$RG_SLEEP:$PATH" PK_TEST=1 PK_CURL_BIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=ok \
      FAKE_GH_MODE="$1" FAKE_GH_LOG="$WORK/rg-ghbad.log" PK_SIGNING_KEY="$WORK/key" DIST="$RG_SD" \
      GITEE_TOKEN=dummy PK_SECRETS_FILE="$WORK/nonexistent" \
      sh scripts/release-gui.sh --version "$RG_VER" --from-dir "$RG_SD/gui" $2 2>&1
  }
  set +e; out=$(_rg_run viewfail_deletefail --republish); c=$?; set -e
  cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui"
  if [ "$c" = 3 ] && contains "$out" "拒绝继续 --republish" && ! contains "$out" "已上传 GitHub"; then
    ok "release-gui --republish：gh view/delete 均失败 exit 3 拒绝上传（不退化成 --clobber）"
  else
    bad "release-gui --republish view/delete 失败处理不对（exit ${c}）：${out}"
  fi
  set +e; out=$(_rg_run viewok_deletefail --republish); c=$?; set -e
  cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui"
  if [ "$c" = 3 ] && contains "$out" "删除旧 GitHub release" && contains "$out" "拒绝继续 --republish"; then
    ok "release-gui --republish：删除旧 GitHub release 失败 exit 3"
  else
    bad "release-gui --republish 删除失败处理不对（exit ${c}）：${out}"
  fi
  set +e; out=$(_rg_run view404_allok ""); c=$?; set -e
  cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui"
  _badlog=$(cat "$WORK/rg-ghbad.log" 2>/dev/null || true)
  if [ "$c" = 0 ] && contains "$_badlog" "release create" && ! contains "$_badlog" "release delete"; then
    ok "release-gui --republish 不存在旧 release：view 404 跳过删除并继续建"
  else
    bad "release-gui view 404 分类不对（exit ${c}）：${out} ghlog=${_badlog}"
  fi
  set +e; out=$(_rg_run retryfail ""); c=$?; set -e
  cp "$LATEST_GUI_BAK" "$ROOT/scripts/latest-gui"
  if [ "$c" = 3 ] && contains "$out" "GitHub 建/查 release" && contains "$out" "重试 5 次"; then
    ok "release-gui：GitHub 建/查 release 重试 5 次失败 exit 3"
  else
    bad "release-gui 建/查 release 失败分支不对（exit ${c}）：${out}"
  fi
  # prune_gui：gh 查询失败时不能静默当作 release 不存在漏删（必须告警）
  set +e
  out=$(PATH="$RG_GHBAD:$PATH" FAKE_GH_MODE=viewfail_deletefail FAKE_GH_LOG="$WORK/rg-ghbad.log" \
    CURLBIN="$WORK/fakecurl/curl" FAKE_CURL_MODE=ok PYBIN="$PY" HEADBIN="$(command -v head)" \
    MKTEMPBIN="$(command -v mktemp)" RMBIN="$(command -v rm)" GREPBIN="$(command -v grep)" \
    SEDBIN="$(command -v sed)" WCBIN="$(command -v wc)" TRBIN="$(command -v tr)" \
    TAILBIN="$(command -v tail)" CUTBIN="$(command -v cut)" \
    api=http://fake TOKEN=t TAG=gui-v9.9.9 GH_REPO=o/r DRY=0 \
    sh -c '. "$1"; prune_gui 1' _ "$WORK/rg_prune.sh" 2>&1); c=$?
  set -e
  if [ "$c" = 0 ] && contains "$out" "已删 gui-v1.0.0（gitee" && contains "$out" "删除 gui-v1.0.0 失败（github"; then
    ok "release-gui prune_gui：gh 查询/删除失败告警（不静默漏删）"
  else
    bad "release-gui prune_gui gh 失败处理不对（exit ${c}）：${out}"
  fi
fi

# ─────────────────────────── install.ps1（pwsh）
W() { # Git Bash 路径 → Windows 路径（pwsh 不认 /tmp/...）
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}
run_ps() { # $1=名字 [$2...=额外参数]；PS_PATH_PREFIX 前置 PATH，PS_ARCH 覆盖 PROCESSOR_ARCHITECTURE
  name=$1
  shift
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-ps-$name")" pwsh -NoProfile -NonInteractive \
    -File "$(W "$WORK/install-it.ps1")" -Base "$BASE" -Dir "$(W "$WORK/bin-ps-$name")" "$@" \
    > "$WORK/ps.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}

run_ps_baseonly() { # $1=名字 $2=baseURL（不传 -Version，验证 -Base latest 权威源）
  name=$1; pbase=$2
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-ps-$name")" \
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/install-it.ps1")" \
    -Base "$pbase" -Dir "$(W "$WORK/bin-ps-$name")" \
    > "$WORK/ps.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}

# run_ps_gui：跑 install-gui.ps1 的注入密钥副本（同样支持 PS_PATH_PREFIX / PS_ARCH）
run_ps_gui() { # $1=名字 [$2...=额外参数]
  name=$1
  shift
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-psgui-$name")" \
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/install-gui-it.ps1")" \
    -Base "${PS_GUI_BASE:-$BASE/v$VERSION}" -Version "$VERSION" -Dir "$(W "$WORK/gui-ps-$name")" "$@" \
    > "$WORK/psgui.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}
run_ps_gui_ver() { # $1=名字 $2=显式 Version（测非法值）
  name=$1; gver=$2
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-psgui-$name")" \
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/install-gui-it.ps1")" \
    -Base "$BASE/v$VERSION" -Version "$gver" -Dir "$(W "$WORK/gui-ps-$name")" \
    > "$WORK/psgui.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}
run_ps_gui_cand() { # $1=名字 $2=LOCALAPPDATA $3=HOME/USERPROFILE（候选目录模式：PATH 无 pk）
  name=$1; glocal=$2; ghome=$3
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" \
    PATH="$(W "$WORK/psempty")" LOCALAPPDATA="$(W "$glocal")" HOME="$(W "$ghome")" USERPROFILE="$(W "$ghome")" \
    "$(command -v pwsh)" -NoProfile -NonInteractive -File "$(W "$WORK/install-gui-it.ps1")" \
    -Base "$BASE/v$VERSION" -Version "$VERSION" -Dir "$(W "$WORK/gui-ps-$name")" \
    > "$WORK/psgui.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}
run_ps_gui_baseonly() { # $1=名字 $2=baseURL（不传 -Version，验证 latest 读取 / 权威源）
  name=$1; gbase=$2
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-psgui-$name")" \
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/install-gui-it.ps1")" \
    -Base "$gbase" -Dir "$(W "$WORK/gui-ps-$name")" \
    > "$WORK/psgui.$name.log" 2>&1
  code=$?
  set -e
  printf '%s' "$code"
}
make_gui_base() { # GUI -Base 根目录静态源：无扩展名 latest（http.server 下发 byte[]）+ 根目录 zip/checksums/.sig
  GB="$SRV/guibase"; mkdir -p "$GB"
  printf '%s\n' "$VERSION" > "$GB/latest"
  cp "$VDIR/packnest-desktop_${VERSION}_windows_amd64.zip" "$GB/"
  ( cd "$GB" && { shasum -a 256 "packnest-desktop_${VERSION}_windows_amd64.zip" 2>/dev/null || sha256sum "packnest-desktop_${VERSION}_windows_amd64.zip"; } ) > "$GB/checksums.txt"
  rm -f "$GB/checksums.txt.sig"
  "$SSHKEYGEN" -Y sign -f "$WORK/key" -n "$NS" "$GB/checksums.txt" >/dev/null 2>&1
}

if [ "$WANT_PS1" = "1" ]; then
  say ""
  say "== install.ps1（${OS}-${ARCH}，本地源 ${BASE}，pwsh $(pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'))"

  # ssh-keygen 现在是硬依赖（fail-closed）：缺了脚本顶部就 exit 1，
  # 不再有“缺 ssh-keygen 就跳过验签断言/跳过篡改断言”的降级分支。

  # 退出码只在 Windows 上断言：install.ps1 成功后会写「用户 PATH」，
  # 这一步在非 Windows 的 pwsh 上不支持（PlatformNotSupported），会让 exit 变成非 0。
  # 所以正向用例一律按**日志证据 + 产物落盘**判定，退出码只对负向用例（必须失败）断言。
  ON_WINDOWS=0
  case "$OS" in mingw*|msys*|cygwin*) ON_WINDOWS=1 ;; esac

  restore
  c=$(run_ps normal)
  expect_in "正常安装：哈希通过" "$WORK/ps.normal.log" "verify: sha256 OK"
  expect_in "正常安装：验签通过" "$WORK/ps.normal.log" "sshsig OK"
  if [ -f "$WORK/bin-ps-normal/pk.exe" ]; then ok "正常安装：产物落到 -Dir"; else bad "正常安装：-Dir 里没有 pk.exe"; fi
  # 夹具的 pk-mcp.exe 是内容带版本标记的假二进制（非 Windows 不能执行）：
  # 至少断言非空且内容是本版的那个，空文件/错文件/拿错归档都要红。
  if [ -s "$WORK/bin-ps-normal/pk-mcp.exe" ] && grep -qF -- "pk-mcp.exe $VERSION" "$WORK/bin-ps-normal/pk-mcp.exe"; then
    ok "正常安装：pk-mcp.exe 一并落地且内容为本版"
  else
    bad "正常安装：-Dir 里没有 pk-mcp.exe 或内容不是本版"
  fi
  if [ "$ON_WINDOWS" = "1" ]; then expect_exit "正常安装" 0 "$c"; fi

  restore
  tamper_artifact
  c=$(run_ps tampered)
  if [ "$c" = "0" ]; then bad "产物被改：应该失败，实际 exit 0"; else ok "产物被改（exit ${c}）"; fi
  expect_in "产物被改：报 mismatch" "$WORK/ps.tampered.log" "SHA256 mismatch"

  restore
  tamper_sig
  c=$(run_ps sig)
  if [ "$c" = "0" ]; then bad "签名被改一字节：应该失败，实际 exit 0"; else ok "签名被改一字节（exit ${c}）"; fi
  expect_in "签名被改：报签名失败" "$WORK/ps.sig.log" "Signature verification failed"

  restore_star
  c=$(run_ps star)
  expect_in "ps1 清单 * 文件名（二进制模式）兼容：哈希通过" "$WORK/ps.star.log" "verify: sha256 OK"
  if [ -f "$WORK/bin-ps-star/pk.exe" ]; then ok "ps1 清单 * 文件名：pk.exe 落地"; else bad "ps1 清单 * 文件名：pk.exe 未落地"; fi

  restore
  drop_sig
  c=$(run_ps nosig)
  expect_in "缺 .sig：fail-closed 报缺签名" "$WORK/ps.nosig.log" "Missing release signature"
  expect_in "缺 .sig：错误文案含字面 \$env:PK_SKIP_VERIFY" "$WORK/ps.nosig.log" '$env:PK_SKIP_VERIFY'
  if [ "$c" = "0" ]; then bad "缺 .sig：应失败，实际 exit 0"; else ok "缺 .sig 拒绝安装（exit ${c}）"; fi
  c=$(run_ps nosigskip -SkipVerify)
  expect_in "缺 .sig + -SkipVerify：照装" "$WORK/ps.nosigskip.log" "Installed:"
  expect_in "缺 .sig + -SkipVerify：显式警告已跳过校验" "$WORK/ps.nosigskip.log" "verification skipped"
  if [ -f "$WORK/bin-ps-nosigskip/pk.exe" ]; then ok "缺 .sig + -SkipVerify：pk.exe 落地"; else bad "缺 .sig + -SkipVerify：-Dir 里没有 pk.exe"; fi
  if [ "$ON_WINDOWS" = "1" ]; then expect_exit "缺 .sig + -SkipVerify 放行" 0 "$c"; fi

  # .sig 下载 500 ≠ 404：必须报下载失败，不得误报 Missing release signature
  restore
  c=$(run_ps_baseonly badsig "$BADSIG_BASE")
  expect_in "ps1 .sig HTTP 500：报 Failed to download" "$WORK/ps.badsig.log" "Failed to download release signature"
  expect_not_in "ps1 .sig HTTP 500：不误报 Missing release signature" "$WORK/ps.badsig.log" "Missing release signature"
  if [ "$c" = "0" ]; then bad "ps1 .sig HTTP 500 应失败"; else ok "ps1 .sig HTTP 500 拒绝安装（exit ${c}）"; fi

  # PATH 劫持（判别性）：清单被改（只有 sshsig 能抓）+ PATH 最前假 ssh-keygen（恒成功；
  # 同时给 .bat/.cmd 让 Windows 的 Get-Command/PATHEXT 真能命中）。若 Find-SshKeygen 退化回查 PATH，
  # 验签会「通过」且哈希匹配（清单里产物哈希未变）→ 安装成功 exit 0；加固生效时退出非 0 且报签名失败。
  make_fake_hijack_bin "$WORK/psfakebin"
  restore
  tamper_manifest
  PS_PATH_PREFIX="$WORK/psfakebin:"
  c=$(run_ps sig-hijack)
  PS_PATH_PREFIX=
  if [ "$c" = "0" ]; then bad "PATH 上的假 ssh-keygen 被采信（清单被改却 exit 0）"; else ok "PATH 劫持：假 ssh-keygen 不被采信（exit ${c}）"; fi
  expect_in "PATH 劫持：仍报签名失败" "$WORK/ps.sig-hijack.log" "Signature verification failed"

  # 架构分支：PROCESSOR_ARCHITECTURE 表驱动（ARM64 用 windows_arm64.zip 夹具；未知值抛错）
  restore
  PS_ARCH=ARM64 c=$(run_ps arm64)
  PS_ARCH=
  expect_in "ARM64：验签与哈希通过" "$WORK/ps.arm64.log" "verify: sha256 OK"
  if [ -f "$WORK/bin-ps-arm64/pk.exe" ]; then ok "ARM64：pk.exe 落地（取 windows_arm64.zip）"; else bad "ARM64：-Dir 里没有 pk.exe"; fi
  restore
  PS_ARCH=riscv64 c=$(run_ps badarch)
  PS_ARCH=
  if [ "$c" = "0" ]; then bad "未知架构应失败，实际 exit 0"; else ok "未知架构拒绝（exit ${c}）"; fi
  expect_in "未知架构：报 Unsupported architecture" "$WORK/ps.badarch.log" "Unsupported architecture"

  # SystemRoot 门禁：盘符相对路径（C:evil）与缺 System32\\OpenSSH 的绝对路径都必须 fail-closed
  mkdir -p "$WORK/nosysroot"
  restore
  PS_SYSROOT='C:evil'
  c=$(run_ps sysroot-rel)
  PS_SYSROOT=
  if [ "$c" = "0" ]; then bad "SystemRoot=C:evil 应被拒，实际 exit 0"; else ok "SystemRoot=C:evil 被拒（exit ${c}）"; fi
  expect_in "SystemRoot=C:evil：报无法验签" "$WORK/ps.sysroot-rel.log" "cannot be verified"
  for unc in '//server/share' '\\server\share'; do
    restore
    PS_SYSROOT="$unc"
    c=$(run_ps sysroot-unc)
    PS_SYSROOT=
    if [ "$c" = "0" ]; then bad "SystemRoot=${unc} 应被拒，实际 exit 0"; else ok "SystemRoot=${unc} 被拒（exit ${c}）"; fi
    expect_in "SystemRoot=${unc}：报无法验签" "$WORK/ps.sysroot-unc.log" "cannot be verified"
  done
  for evil in 'C:\Windows\..\evil' 'C:/Windows/../evil' 'C:\foo..bar'; do
    restore
    PS_SYSROOT="$evil"
    c=$(run_ps sysroot-dotdot)
    PS_SYSROOT=
    if [ "$c" = "0" ]; then bad "SystemRoot=${evil} 应被拒，实际 exit 0"; else ok "SystemRoot=${evil} 被拒（exit ${c}）"; fi
    expect_in "SystemRoot=${evil}：报无法验签" "$WORK/ps.sysroot-dotdot.log" "cannot be verified"
  done
  restore
  PS_SYSROOT="$(W "$WORK/nosysroot")"
  c=$(run_ps sysroot-none)
  PS_SYSROOT=
  if [ "$c" = "0" ]; then bad "SystemRoot 缺 OpenSSH 应被拒，实际 exit 0"; else ok "SystemRoot 缺 OpenSSH 被拒（exit ${c}）"; fi
  expect_in "SystemRoot 缺 OpenSSH：报无法验签" "$WORK/ps.sysroot-none.log" "cannot be verified"

  # 清单拉不到：应报 Cannot fetch（而不是继续走验签误报 Missing release signature / Signature failed）
  restore
  mv "$VDIR/checksums.txt" "$WORK/checksums.saved"
  c=$(run_ps nomanifest)
  mv "$WORK/checksums.saved" "$VDIR/checksums.txt"
  expect_in "清单拉不到：报 Cannot fetch" "$WORK/ps.nomanifest.log" "Cannot fetch"
  if grep -qF "Signature verification failed" "$WORK/ps.nomanifest.log"; then bad "清单拉不到：不该误报签名失败"; else ok "清单拉不到：不误报签名失败"; fi
  if [ "$c" = "0" ]; then bad "清单拉不到：应失败"; else ok "清单拉不到：拒绝安装（exit ${c}）"; fi

  restore
  swap_artifact
  c=$(run_ps skip -SkipVerify)
  expect_in "-SkipVerify：照装不校验" "$WORK/ps.skip.log" "Installed:" "SHA256 mismatch"
  expect_in "-SkipVerify：显式警告已跳过校验" "$WORK/ps.skip.log" "verification skipped"
  if [ "$ON_WINDOWS" = "1" ]; then expect_exit "-SkipVerify 放行被改产物" 0 "$c"; fi

  export PK_SKIP_VERIFY=1
  c=$(run_ps skipenv)
  unset PK_SKIP_VERIFY
  expect_in "PK_SKIP_VERIFY=1：照装不校验" "$WORK/ps.skipenv.log" "Installed:" "SHA256 mismatch"
  expect_in "PK_SKIP_VERIFY=1：显式警告已跳过校验" "$WORK/ps.skipenv.log" "verification skipped"
  if [ -f "$WORK/bin-ps-skipenv/pk.exe" ]; then ok "PK_SKIP_VERIFY=1：pk.exe 落地"; else bad "PK_SKIP_VERIFY=1：-Dir 里没有 pk.exe"; fi
  if [ "$ON_WINDOWS" = "1" ]; then expect_exit "PK_SKIP_VERIFY=1 放行被改产物" 0 "$c"; fi

  restore
  swap_artifact
  export PK_SKIP_VERIFY=true
  c=$(run_ps skiptrue)
  unset PK_SKIP_VERIFY
  expect_in "ps1 PK_SKIP_VERIFY=true：照装不校验" "$WORK/ps.skiptrue.log" "Installed:" "SHA256 mismatch"
  expect_in "ps1 PK_SKIP_VERIFY=true：显式警告已跳过校验" "$WORK/ps.skiptrue.log" "verification skipped"
  if [ -f "$WORK/bin-ps-skiptrue/pk.exe" ]; then ok "ps1 PK_SKIP_VERIFY=true：pk.exe 落地"; else bad "ps1 PK_SKIP_VERIFY=true：-Dir 里没有 pk.exe"; fi
  # 空白归一：" 1 " → 开启跳过；" " → 等同空（走正常校验）
  restore
  swap_artifact
  export PK_SKIP_VERIFY=' 1 '
  c=$(run_ps skipws1)
  unset PK_SKIP_VERIFY
  expect_in "ps1 PK_SKIP_VERIFY=' 1 '：照装不校验" "$WORK/ps.skipws1.log" "Installed:" "SHA256 mismatch"
  expect_in "ps1 PK_SKIP_VERIFY=' 1 '：显式警告已跳过校验" "$WORK/ps.skipws1.log" "verification skipped"
  restore
  export PK_SKIP_VERIFY=' '
  c=$(run_ps skipwsempty)
  unset PK_SKIP_VERIFY
  expect_in "ps1 PK_SKIP_VERIFY=' '：走正常校验" "$WORK/ps.skipwsempty.log" "verify: sha256 OK"
  expect_not_in "ps1 PK_SKIP_VERIFY=' '：不当作开启跳过" "$WORK/ps.skipwsempty.log" "verification skipped"
  restore
  swap_artifact
  export PK_SKIP_VERIFY=maybe
  c=$(run_ps skipbad)
  unset PK_SKIP_VERIFY
  if [ "$c" = "0" ]; then bad "ps1 非法 PK_SKIP_VERIFY 应失败，实际 exit 0"; else ok "ps1 非法 PK_SKIP_VERIFY 拒绝（exit ${c}）"; fi
  expect_in "ps1 非法 PK_SKIP_VERIFY：报使用方式" "$WORK/ps.skipbad.log" "Invalid PK_SKIP_VERIFY"

  make_artifacts_old
  make_checksums
  c=$(run_ps legacy)
  expect_in "旧归档（无 pk-mcp）兼容：哈希通过" "$WORK/ps.legacy.log" "verify: sha256 OK"
  if [ -f "$WORK/bin-ps-legacy/pk.exe" ] && [ ! -f "$WORK/bin-ps-legacy/pk-mcp.exe" ]; then ok "旧归档：pk.exe 落地、不造 pk-mcp.exe"; else bad "旧归档兼容安装不对"; fi
  if [ "$ON_WINDOWS" = "1" ]; then expect_exit "旧归档正常安装" 0 "$c"; fi

  # -Version / PK_VERSION / -Base latest 白名单
  c=$(run_ps badver -Version '1.2.3;x')
  if [ "$c" = "0" ]; then bad "ps1 非法 -Version 应失败，实际 exit 0"; else ok "ps1 非法 -Version 拒绝（exit ${c}）"; fi
  expect_in "ps1 非法 -Version：报 plain X.Y.Z" "$WORK/ps.badver.log" "plain X.Y.Z"
  # 末尾换行不得绕过白名单（.NET 正则 $ 会放过末尾换行，必须用 \z）
  # 必须写**字面换行**：`$(printf '\n')` 的命令替换会剥掉末尾换行，夹具退化成合法 1.2.3（假绿/必红）
  badnl='1.2.3
'
  c=$(run_ps badver-nl -Version "$badnl")
  if [ "$c" = "0" ]; then bad "ps1 带末尾换行的 -Version 应失败，实际 exit 0"; else ok "ps1 带末尾换行的 -Version 拒绝（exit ${c}）"; fi
  expect_in "ps1 带末尾换行的 -Version：报 plain X.Y.Z" "$WORK/ps.badver-nl.log" "plain X.Y.Z"
  export PK_VERSION="$badnl"
  c=$(run_ps badenv-nl)
  unset PK_VERSION
  if [ "$c" = "0" ]; then bad "ps1 带末尾换行的 PK_VERSION 应失败，实际 exit 0"; else ok "ps1 带末尾换行的 PK_VERSION 拒绝（exit ${c}）"; fi
  expect_in "ps1 带末尾换行的 PK_VERSION：报 plain X.Y.Z" "$WORK/ps.badenv-nl.log" "plain X.Y.Z"
  export PK_VERSION='1.2'
  c=$(run_ps badenv)
  unset PK_VERSION
  if [ "$c" = "0" ]; then bad "ps1 非法 PK_VERSION 应失败，实际 exit 0"; else ok "ps1 非法 PK_VERSION 拒绝（exit ${c}）"; fi
  expect_in "ps1 非法 PK_VERSION：报 plain X.Y.Z" "$WORK/ps.badenv.log" "plain X.Y.Z"
  for bad in '1.2' '1.2.3;x'; do
    bn=$(printf '%s' "$bad" | tr -c 'A-Za-z0-9' '-')
    mkdir -p "$SRV/ps-badlatest-$bn"
    printf '%s\n' "$bad" > "$SRV/ps-badlatest-$bn/latest"
    c=$(run_ps_baseonly "badlatest-$bn" "$BASE/ps-badlatest-$bn")
    if [ "$c" = "0" ]; then bad "ps1 -Base latest 非 X.Y.Z（${bad}）应失败"; else ok "ps1 -Base latest 非 X.Y.Z（${bad}）拒绝（exit ${c}）"; fi
    expect_in "ps1 -Base latest 非 X.Y.Z：报 X.Y.Z" "$WORK/ps.badlatest-$bn.log" "X.Y.Z"
  done
  mkdir -p "$SRV/ps-nolatest"
  c=$(run_ps_baseonly ps-nolatest "$BASE/ps-nolatest")
  if [ "$c" = "0" ]; then bad "ps1 -Base 缺 latest 应失败"; else ok "ps1 -Base 缺 latest 拒绝（exit ${c}）"; fi
  expect_in "ps1 -Base 缺 latest：报 Cannot read" "$WORK/ps.ps-nolatest.log" "Cannot read"

  # 404 = 该源上没有这个产物：报「artifact for version」确定性缺失，不得误报「retry once」网络抖动
  restore
  c=$(run_ps dl404 -Version 9.9.9)
  if [ "$c" = "0" ]; then bad "ps1 源上无此版本应失败"; else ok "ps1 源上无此版本拒绝（exit ${c}）"; fi
  expect_in "ps1 源上无此版本：报 No packnest artifact for version" "$WORK/ps.dl404.log" "No packnest artifact for version"
  expect_not_in "ps1 源上无此版本：不误报通用网络失败" "$WORK/ps.dl404.log" "retry once"

  # 410 与 404 同属确定性缺失（分流条件只写 404 时这条必红）
  set +e
  PROCESSOR_ARCHITECTURE="${PS_ARCH:-AMD64}" SystemRoot="${PS_SYSROOT:-${SystemRoot:-}}" PATH="${PS_PATH_PREFIX:-}$PATH" PK_ROOT="$(W "$WORK/root-ps-dl410")" \
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/install-it.ps1")" -Base "$BADSIG_BASE/gone410" -Version "$VERSION" -Dir "$(W "$WORK/bin-ps-dl410")" \
    > "$WORK/ps.dl410.log" 2>&1
  c=$?
  set -e
  if [ "$c" = "0" ]; then bad "ps1 源返回 410 应失败"; else ok "ps1 源返回 410 拒绝（exit ${c}）"; fi
  expect_in "ps1 源返回 410：报 No packnest artifact for version" "$WORK/ps.dl410.log" "No packnest artifact for version"
  expect_in "ps1 源返回 410：带 HTTP 410" "$WORK/ps.dl410.log" "HTTP 410"

  # PATH 成员判定：按 ';' 分段整段比较（不是子串），前缀相似的其它目录不误判为已在 PATH；
  # install-gui.ps1 有一份手抄副本 → 先断言两份逐字一致（防漂移），再对两副本各跑一遍用例
  awk '/^function Test-UserPathHasDir \{/,/^\}/' "$ROOT/scripts/install.ps1" > "$WORK/ps.pathfn-install.txt"
  awk '/^function Test-UserPathHasDir \{/,/^\}/' "$ROOT/scripts/install-gui.ps1" > "$WORK/ps.pathfn-gui.txt"
  if [ -s "$WORK/ps.pathfn-install.txt" ] && [ -s "$WORK/ps.pathfn-gui.txt" ] \
     && [ "$(cat "$WORK/ps.pathfn-install.txt")" = "$(cat "$WORK/ps.pathfn-gui.txt")" ]; then
    ok "install.ps1 与 install-gui.ps1 的 Test-UserPathHasDir 副本逐字一致（防手抄漂移）"
  else
    bad "install.ps1 与 install-gui.ps1 的 Test-UserPathHasDir 副本不一致或抽取失败"
  fi
  for fncopy in install install-gui; do
    { cat "$WORK/ps.pathfn-$fncopy.txt"
      cat <<'PS'
$cases = @(
  @('C:\x\.packnest\bin-x', 'C:\x\.packnest\bin', $false),
  @('C:\x\.packnest\bin;C:\y', 'C:\x\.packnest\bin', $true),
  @('c:\X\.PACKNEST\BIN', 'C:\x\.packnest\bin', $true),
  @('"C:\x\.packnest\bin\";C:\y', 'C:\x\.packnest\bin', $true),
  @('', 'C:\x\.packnest\bin', $false),
  @('C:\x\.packnest\bin-x;C:\x\.packnest\bin', 'C:\x\.packnest\bin', $true),
  # 正斜杠等价（本次 Replace('\','/') 归一的场景）：段用正斜杠/含尾分隔符，仍须命中
  @('C:/x/.packnest/bin;C:\y', 'C:\x\.packnest\bin', $true),
  @('C:\x\.packnest\bin', 'C:/x/.packnest/bin', $true),
  @('C:/x/.packnest/bin/;C:\y', 'C:\x\.packnest\bin\', $true),
  @('C:/x/.packnest/bin-x', 'C:\x\.packnest\bin', $false)
)
foreach ($c in $cases) {
  $got = Test-UserPathHasDir -UserPath $c[0] -Dir $c[1]
  if ($got -ne $c[2]) { Write-Error "PATH segment mismatch userPath=$($c[0]) dir=$($c[1]) want=$($c[2]) got=$got"; exit 1 }
}
PS
    } > "$WORK/ps.pathfn.ps1"
    set +e
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/ps.pathfn.ps1")" > "$WORK/ps.pathfn-$fncopy.log" 2>&1
    c=$?
    set -e
    if [ "$c" = 0 ]; then
      ok "${fncopy} PATH 成员判定按 ; 分段整段比较（前缀目录不误判）"
    else
      bad "${fncopy} PATH 成员判定不对（exit ${c}）：$(tail -2 "$WORK/ps.pathfn-$fncopy.log" | tr '\n' ' ')"
    fi
  done

  # Test-DirOnAnyPath：$env:Path 设值后直接调（正例分支与空/前缀负例），覆盖「已在 PATH 上」判定
  { cat "$WORK/ps.pathfn-gui.txt"
    awk '/^function Test-DirOnAnyPath\(\[string\]\$Dir\) \{/,/^\}/' "$ROOT/scripts/install-gui.ps1"
    cat <<'PS'
$env:Path = 'C:\x\.packnest\bin;C:\y'
if (-not (Test-DirOnAnyPath 'C:\x\.packnest\bin')) { Write-Error 'Test-DirOnAnyPath 正例（$env:Path 命中）应为 true'; exit 1 }
if (-not (Test-DirOnAnyPath 'C:/x/.packnest/bin/')) { Write-Error 'Test-DirOnAnyPath 正斜杠/尾分隔符等价应为 true'; exit 1 }
$env:Path = 'C:\x\.packnest\bin-x;C:\y'
if (Test-DirOnAnyPath 'C:\x\.packnest\bin') { Write-Error 'Test-DirOnAnyPath 前缀目录不误判为已在 PATH'; exit 1 }
if (Test-DirOnAnyPath '') { Write-Error 'Test-DirOnAnyPath 空目录应为 false'; exit 1 }
PS
  } > "$WORK/ps.dirany.ps1"
  set +e
  pwsh -NoProfile -NonInteractive -File "$(W "$WORK/ps.dirany.ps1")" > "$WORK/ps.dirany.log" 2>&1
  c=$?
  set -e
  if [ "$c" = 0 ]; then
    ok "install-gui.ps1 Test-DirOnAnyPath：$env:Path 命中为 true，前缀/空目录为 false"
  else
    bad "install-gui.ps1 Test-DirOnAnyPath 判定不对（exit ${c}）：$(tail -2 "$WORK/ps.dirany.log" | tr '\n' ' ')"
  fi
fi

if [ "$WANT_PS1" = "1" ]; then
  say ""
  say "== install-gui.ps1（Windows GUI 安装脚本，本地源 ${BASE}/v${VERSION}）"
  # 与 install.ps1 段同构：验签通过 / 产物被改 / 缺 .sig / -SkipVerify
  restore
  c=$(run_ps_gui normal)
  expect_in "GUI ps1：验签通过" "$WORK/psgui.normal.log" "verify: sshsig OK"
  expect_in "GUI ps1：哈希通过" "$WORK/psgui.normal.log" "verify: sha256 OK"
  if [ -f "$WORK/gui-ps-normal/pk-desktop.exe" ]; then ok "GUI ps1：pk-desktop.exe 落地"; else bad "GUI ps1：-Dir 里没有 pk-desktop.exe"; fi
  if [ "$ON_WINDOWS" = "1" ]; then
    expect_exit "GUI ps1 正常安装" 0 "$c"
  else
    if [ "$c" = "0" ]; then ok "GUI ps1 正常安装（exit 0）"; else bad "GUI ps1 正常安装失败（exit ${c}）"; fi
  fi

  # PATH 命中正例：pk 目录已在 PATH 上时，$pkHint 必须报 'it is on PATH'（不只测 not on PATH yet）
  mkdir -p "$WORK/ps-pathbin"
  printf 'fake' > "$WORK/ps-pathbin/pk"; printf 'fake' > "$WORK/ps-pathbin/pk.exe"; chmod +x "$WORK/ps-pathbin/pk"
  restore
  PS_PATH_PREFIX="$WORK/ps-pathbin:"
  c=$(run_ps_gui pathhit)
  PS_PATH_PREFIX=
  expect_in "GUI ps1：pk 在 PATH 上时输出 it is on PATH" "$WORK/psgui.pathhit.log" "it is on PATH"
  expect_not_in "GUI ps1：pk 在 PATH 上时不误报 not on PATH yet" "$WORK/psgui.pathhit.log" "not on PATH yet"
  if [ -f "$WORK/gui-ps-pathhit/pk-desktop.exe" ]; then
    ok "GUI ps1 PATH 命中：pk-desktop.exe 落地"
  else
    bad "GUI ps1 PATH 命中：pk-desktop.exe 未落地"
  fi

  # 候选目录回退正例（与 install-gui.sh 同构）：PATH 无 pk，但 $env:LOCALAPPDATA\packnest\bin\pk.exe
  # 或 $HOME\.packnest\bin\pk.exe 存在时必须放行（刚装完 CLI 未重开终端、PATH 未刷新的主流场景）
  mkdir -p "$WORK/psempty"
  for candmode in localappdata home; do
    if [ "$candmode" = localappdata ]; then ctag=loc; else ctag=home; fi
    CANDHOST="$WORK/ps-cand-$ctag"; rm -rf "$CANDHOST"; mkdir -p "$CANDHOST"
    "$PY" - "$CANDHOST" <<'PY'
import os, sys
base = sys.argv[1]
if os.name == 'nt':
    d = os.path.join(base, 'packnest', 'bin')
    os.makedirs(d, exist_ok=True)
    open(os.path.join(d, 'pk.exe'), 'w').write('fake')
else:
    # PowerShell Join-Path 用 Windows 分隔符（脚本只面向 Windows）；非 Windows pwsh 测试按字面文件名造命中
    open(os.path.join(base, 'packnest\\bin\\pk.exe'), 'w').write('fake')
PY
    if [ "$candmode" = localappdata ]; then
      c=$(run_ps_gui_cand "cand-$ctag" "$CANDHOST" "$WORK/psempty")
    else
      c=$(run_ps_gui_cand "cand-$ctag" "$WORK/psempty" "$CANDHOST")
    fi
    clog="$WORK/psgui.cand-$ctag.log"
    if [ "$c" = "0" ] && grep -qF "verify: sha256 OK" "$clog" 2>/dev/null \
       && grep -qF "pk CLI:" "$clog" 2>/dev/null && grep -qF "pk.exe" "$clog" 2>/dev/null \
       && grep -qF "not on PATH yet" "$clog" 2>/dev/null \
       && ! grep -qF "it is on PATH" "$clog" 2>/dev/null \
       && [ -f "$WORK/gui-ps-cand-$ctag/pk-desktop.exe" ]; then
      ok "GUI ps1 候选目录（${candmode}）命中（PATH 无 pk）：验签通过且产物落地"
    else
      bad "GUI ps1 候选目录（${candmode}）未命中或未落地（exit ${c}）：$(tail -2 "$clog" 2>/dev/null | tr '\n' ' ')"
    fi
  done

  # 负例：两个候选目录都为空且 PATH 无 pk，必须拒绝（防候选判空逻辑回归成恒放行）
  CANDEMPTY="$WORK/ps-cand-empty"; rm -rf "$CANDEMPTY"; mkdir -p "$CANDEMPTY"
  c=$(run_ps_gui_cand cand-empty "$CANDEMPTY" "$WORK/psempty")
  if [ "$c" != "0" ] && grep -qF "Install the CLI first" "$WORK/psgui.cand-empty.log" 2>/dev/null; then
    ok "GUI ps1 无候选目录且 PATH 无 pk：拒绝安装（exit ${c}）"
  else
    bad "GUI ps1 无候选必须拒绝且报 Install the CLI first（exit ${c}）：$(tail -2 "$WORK/psgui.cand-empty.log" 2>/dev/null | tr '\n' ' ')"
  fi

  # 负例：候选文件存在但为空（不可执行文件），不得仅凭 Test-Path 放行
  CANDZERO="$WORK/ps-cand-zero"; rm -rf "$CANDZERO"; mkdir -p "$CANDZERO"
  "$PY" - "$CANDZERO" <<'PY'
import os, sys
base = sys.argv[1]
p = os.path.join(base, 'packnest', 'bin', 'pk.exe') if os.name == 'nt' else os.path.join(base, 'packnest\\bin\\pk.exe')
os.makedirs(os.path.dirname(p), exist_ok=True)
open(p, 'w').close()
PY
  c=$(run_ps_gui_cand cand-zero "$CANDZERO" "$WORK/psempty")
  if [ "$c" != "0" ] && grep -qF "Install the CLI first" "$WORK/psgui.cand-zero.log" 2>/dev/null; then
    ok "GUI ps1 候选文件为空（不可执行）：拒绝安装（exit ${c}）"
  else
    bad "GUI ps1 空候选文件必须拒绝且报 Install the CLI first（exit ${c}）：$(tail -2 "$WORK/psgui.cand-zero.log" 2>/dev/null | tr '\n' ' ')"
  fi

  restore
  tamper_gui
  c=$(run_ps_gui tampered)
  expect_in "GUI ps1 产物被改：报 mismatch" "$WORK/psgui.tampered.log" "SHA256 mismatch"
  if [ "$c" = "0" ]; then bad "GUI ps1 产物被改：应该失败"; else ok "GUI ps1 产物被改（exit ${c}）"; fi

  restore
  drop_sig
  c=$(run_ps_gui nosig)
  expect_in "GUI ps1 缺 .sig：fail-closed 报缺签名" "$WORK/psgui.nosig.log" "Missing release signature"
  if [ "$c" = "0" ]; then bad "GUI ps1 缺 .sig：应该失败"; else ok "GUI ps1 缺 .sig 拒绝安装（exit ${c}）"; fi
  expect_in "GUI ps1 缺 .sig：错误文案含字面 \$env:PK_SKIP_VERIFY" "$WORK/psgui.nosig.log" '$env:PK_SKIP_VERIFY'

  # .sig 下载 500 ≠ 404：必须报下载失败，不得误报 Missing release signature
  restore
  PS_GUI_BASE="$BADSIG_BASE/v$VERSION" c=$(run_ps_gui badsig)
  PS_GUI_BASE=
  expect_in "GUI ps1 .sig HTTP 500：报 Failed to download" "$WORK/psgui.badsig.log" "Failed to download release signature"
  expect_not_in "GUI ps1 .sig HTTP 500：不误报 Missing release signature" "$WORK/psgui.badsig.log" "Missing release signature"
  if [ "$c" = "0" ]; then bad "GUI ps1 .sig HTTP 500 应失败"; else ok "GUI ps1 .sig HTTP 500 拒绝安装（exit ${c}）"; fi

  # Download-File 粘性 404（install-gui.ps1 与 install.ps1 两份实现同测）：
  # 首跳（WebClient）回 404，后续跳（WebClient/IWR）无状态码直接断连接 —— 抛出的 HttpStatus
  # 仍必须是 404（后续无状态码错误不得抹掉它）；同时断言真的跑了第二跳（hops>=2），
  # 不只测到单跳解包；也覆盖 PS7 的 WebException 嵌在 InnerException.Response 的包装差异。
  for dlfn_spec in "install-gui.ps1:gui.zip" "install.ps1:ps1.zip"; do
    dlfn_file=${dlfn_spec%%:*}
    dlfn_res=${dlfn_spec#*:}
    { cat <<'PS'
param([string]$url, [string]$out)
PS
      awk '/^function Download-File \{/,/^\}/' "$ROOT/scripts/$dlfn_file"
      cat <<'PS'
try {
  Download-File -url $url -out $out -rounds 1
  Write-Output 'NO-THROW'
  exit 1
} catch {
  $st = if ($_.Exception.Data.Contains('HttpStatus')) { $_.Exception.Data['HttpStatus'] } else { 'NONE' }
  Write-Output "STATUS=$st"
  if ($st -ne 404) { exit 1 }
}
PS
    } > "$WORK/ps.dlfn.ps1"
    before_hits=$(curl -fsS --max-time 2 "$BADSIG_BASE/stickyhits" || echo 0)
    set +e
    pwsh -NoProfile -NonInteractive -File "$(W "$WORK/ps.dlfn.ps1")" -url "$BADSIG_BASE/sticky404/$dlfn_res" -out "$(W "$WORK/dlfn-$dlfn_res.out")" > "$WORK/ps.dlfn-$dlfn_res.log" 2>&1
    c=$?
    set -e
    after_hits=$(curl -fsS --max-time 2 "$BADSIG_BASE/stickyhits" || echo 0)
    hops=$((after_hits - before_hits))
    if [ "$c" = "0" ] && grep -qF "STATUS=404" "$WORK/ps.dlfn-$dlfn_res.log" && [ "$hops" -ge 2 ]; then
      ok "$dlfn_file Download-File 粘性 404：首跳 404 后无状态码断连跳（共 ${hops} 跳）仍报 HttpStatus=404"
    else
      bad "$dlfn_file Download-File 粘性 404 不对（exit ${c}，hops=${hops}）：$(tail -2 "$WORK/ps.dlfn-$dlfn_res.log" | tr '\n' ' ')"
    fi
  done

  # 主产物 404 = 该源没发布这一版：分流成确定性缺失，不得误报网络抖动
  restore
  PS_GUI_BASE="$BASE/v9.9.9" c=$(run_ps_gui dl404)
  PS_GUI_BASE=
  if [ "$c" = "0" ]; then bad "GUI ps1 源上无此版本应失败"; else ok "GUI ps1 源上无此版本拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 源上无此版本：报 No packnest desktop artifact for version" "$WORK/psgui.dl404.log" "No packnest desktop artifact for version"
  expect_not_in "GUI ps1 源上无此版本：不误报通用网络失败" "$WORK/psgui.dl404.log" "retry once"

  # 主产物 410：与 404 同走确定性缺失分流
  restore
  PS_GUI_BASE="$BADSIG_BASE/gone410/v$VERSION" c=$(run_ps_gui dl410)
  PS_GUI_BASE=
  if [ "$c" = "0" ]; then bad "GUI ps1 源返回 410 应失败"; else ok "GUI ps1 源返回 410 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 源返回 410：报 No packnest desktop artifact for version" "$WORK/psgui.dl410.log" "No packnest desktop artifact for version"
  expect_in "GUI ps1 源返回 410：带 HTTP 410" "$WORK/psgui.dl410.log" "HTTP 410"

  # 清单 410（产物正常）：报 No checksums.txt for version + HTTP 410，不得误报成缺签名
  restore
  PS_GUI_BASE="$BADSIG_BASE/gone410sums/v$VERSION" c=$(run_ps_gui sums410)
  PS_GUI_BASE=
  if [ "$c" = "0" ]; then bad "GUI ps1 清单 410 应失败"; else ok "GUI ps1 清单 410 拒绝安装（exit ${c}）"; fi
  expect_in "GUI ps1 清单 410：报 No checksums.txt for version" "$WORK/psgui.sums410.log" "No checksums.txt for version"
  expect_in "GUI ps1 清单 410：带 HTTP 410" "$WORK/psgui.sums410.log" "HTTP 410"
  expect_not_in "GUI ps1 清单 410：不误报 Missing release signature" "$WORK/psgui.sums410.log" "Missing release signature"

  # 清单 404：同样分流成「该源没发布这一版」，不得误报成「缺签名」或通用 Cannot fetch
  restore
  mv "$VDIR/checksums.txt" "$WORK/checksums.saved"
  c=$(run_ps_gui nomani)
  mv "$WORK/checksums.saved" "$VDIR/checksums.txt"
  if [ "$c" = "0" ]; then bad "GUI ps1 清单 404 应失败"; else ok "GUI ps1 清单 404 拒绝安装（exit ${c}）"; fi
  expect_in "GUI ps1 清单 404：报 No checksums.txt for version" "$WORK/psgui.nomani.log" "No checksums.txt for version"
  expect_not_in "GUI ps1 清单 404：不误报 Missing release signature" "$WORK/psgui.nomani.log" "Missing release signature"

  restore_star
  c=$(run_ps_gui star)
  expect_in "GUI ps1 清单 * 文件名兼容：哈希通过" "$WORK/psgui.star.log" "verify: sha256 OK"
  if [ -f "$WORK/gui-ps-star/pk-desktop.exe" ]; then ok "GUI ps1 清单 * 文件名：pk-desktop.exe 落地"; else bad "GUI ps1 清单 * 文件名：pk-desktop.exe 未落地"; fi

  restore
  make_gui_base
  c=$(run_ps_gui_baseonly baseonly "$BASE/guibase")
  expect_in "GUI ps1 -Base 仅给 latest（无扩展名 byte[]）：读到版本" "$WORK/psgui.baseonly.log" "Installing packnest desktop ${VERSION}"
  expect_in "GUI ps1 -Base 仅给 latest：验签与哈希通过" "$WORK/psgui.baseonly.log" "verify: sha256 OK"
  if [ -f "$WORK/gui-ps-baseonly/pk-desktop.exe" ]; then ok "GUI ps1 -Base 仅给 latest：pk-desktop.exe 落地"; else bad "GUI ps1 -Base 仅给 latest：pk-desktop.exe 未落地"; fi
  mkdir -p "$SRV/nolatest"
  c=$(run_ps_gui_baseonly nolatest "$BASE/nolatest")
  expect_in "GUI ps1 -Base 缺 latest：报 Cannot read" "$WORK/psgui.nolatest.log" "Cannot read"
  expect_in "GUI ps1 -Base 缺 latest：提示显式 -Version" "$WORK/psgui.nolatest.log" "pass -Version explicitly"
  expect_not_in "GUI ps1 -Base 缺 latest：不回退 gitee API" "$WORK/psgui.nolatest.log" "gitee.com/api/v5"
  expect_in "GUI ps1 -Base 缺 latest：报拉取失败原因（不说成内容非法）" "$WORK/psgui.nolatest.log" "fetch failed"
  expect_not_in "GUI ps1 -Base 缺 latest：不误报内容非法" "$WORK/psgui.nolatest.log" "content is not plain X.Y.Z"
  if [ "$c" = "0" ]; then bad "GUI ps1 -Base 缺 latest 应失败，实际 exit 0"; else ok "GUI ps1 -Base 缺 latest 拒绝（exit ${c}）"; fi
  if [ -f "$WORK/gui-ps-nolatest/pk-desktop.exe" ]; then bad "GUI ps1 -Base 缺 latest：不该落地产物"; else ok "GUI ps1 -Base 缺 latest：无产物落地"; fi

  restore
  tamper_manifest
  c=$(run_ps_gui manifest)
  if [ "$c" = "0" ]; then bad "GUI ps1 清单被改：应该失败，实际 exit 0"; else ok "GUI ps1 清单被改（exit ${c}）"; fi
  expect_in "GUI ps1 清单被改：报签名失败" "$WORK/psgui.manifest.log" "Signature verification failed"

  restore
  tamper_sig
  c=$(run_ps_gui sig)
  if [ "$c" = "0" ]; then bad "GUI ps1 签名被改：应该失败，实际 exit 0"; else ok "GUI ps1 签名被改（exit ${c}）"; fi
  expect_in "GUI ps1 签名被改：报签名失败" "$WORK/psgui.sig.log" "Signature verification failed"

  # PATH 劫持（判别性）：清单被改 + PATH 假 ssh-keygen（含 .bat/.cmd）→ 若 Find-SshKeygen 退化回 PATH 则成功
  restore
  tamper_manifest
  PS_PATH_PREFIX="$WORK/psfakebin:"
  c=$(run_ps_gui sig-hijack)
  PS_PATH_PREFIX=
  if [ "$c" = "0" ]; then bad "GUI ps1：PATH 上的假 ssh-keygen 被采信（清单被改却 exit 0）"; else ok "GUI ps1 PATH 劫持：假 ssh-keygen 不被采信（exit ${c}）"; fi
  expect_in "GUI ps1 PATH 劫持：仍报签名失败" "$WORK/psgui.sig-hijack.log" "Signature verification failed"

  restore
  swap_gui
  c=$(run_ps_gui skip -SkipVerify)
  expect_in "GUI ps1 -SkipVerify：照装" "$WORK/psgui.skip.log" "Installed:" "SHA256 mismatch"
  expect_in "GUI ps1 -SkipVerify：显式警告已跳过校验" "$WORK/psgui.skip.log" "verification skipped"
  if [ -f "$WORK/gui-ps-skip/pk-desktop.exe" ]; then ok "GUI ps1 -SkipVerify：pk-desktop.exe 落地"; else bad "GUI ps1 -SkipVerify：-Dir 里没有 pk-desktop.exe"; fi

  export PK_SKIP_VERIFY=1
  c=$(run_ps_gui skipenv)
  unset PK_SKIP_VERIFY
  expect_in "GUI ps1 PK_SKIP_VERIFY=1：照装" "$WORK/psgui.skipenv.log" "Installed:" "SHA256 mismatch"
  expect_in "GUI ps1 PK_SKIP_VERIFY=1：显式警告已跳过校验" "$WORK/psgui.skipenv.log" "verification skipped"
  if [ -f "$WORK/gui-ps-skipenv/pk-desktop.exe" ]; then ok "GUI ps1 PK_SKIP_VERIFY=1：pk-desktop.exe 落地"; else bad "GUI ps1 PK_SKIP_VERIFY=1：-Dir 里没有 pk-desktop.exe"; fi
  restore
  swap_gui
  export PK_SKIP_VERIFY=true
  c=$(run_ps_gui skiptrue)
  unset PK_SKIP_VERIFY
  expect_in "GUI ps1 PK_SKIP_VERIFY=true：照装" "$WORK/psgui.skiptrue.log" "Installed:" "SHA256 mismatch"
  expect_in "GUI ps1 PK_SKIP_VERIFY=true：显式警告已跳过校验" "$WORK/psgui.skiptrue.log" "verification skipped"
  # 空白归一：" 1 " → 开启跳过；" " → 等同空（走正常校验）
  restore
  swap_gui
  export PK_SKIP_VERIFY=' 1 '
  c=$(run_ps_gui skipws1)
  unset PK_SKIP_VERIFY
  expect_in "GUI ps1 PK_SKIP_VERIFY=' 1 '：照装" "$WORK/psgui.skipws1.log" "Installed:" "SHA256 mismatch"
  expect_in "GUI ps1 PK_SKIP_VERIFY=' 1 '：显式警告已跳过校验" "$WORK/psgui.skipws1.log" "verification skipped"
  restore
  export PK_SKIP_VERIFY=' '
  c=$(run_ps_gui skipwsempty)
  unset PK_SKIP_VERIFY
  expect_in "GUI ps1 PK_SKIP_VERIFY=' '：走正常校验" "$WORK/psgui.skipwsempty.log" "verify: sha256 OK"
  expect_not_in "GUI ps1 PK_SKIP_VERIFY=' '：不当作开启跳过" "$WORK/psgui.skipwsempty.log" "verification skipped"
  restore
  swap_gui
  export PK_SKIP_VERIFY=maybe
  c=$(run_ps_gui skipbad)
  unset PK_SKIP_VERIFY
  if [ "$c" = "0" ]; then bad "GUI ps1 非法 PK_SKIP_VERIFY 应失败，实际 exit 0"; else ok "GUI ps1 非法 PK_SKIP_VERIFY 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 非法 PK_SKIP_VERIFY：报使用方式" "$WORK/psgui.skipbad.log" "Invalid PK_SKIP_VERIFY"

  # 架构分支：ARM64 取 windows_arm64.zip；未知值抛错
  restore
  PS_ARCH=ARM64 c=$(run_ps_gui arm64)
  PS_ARCH=
  expect_in "GUI ps1 ARM64：哈希通过" "$WORK/psgui.arm64.log" "verify: sha256 OK"
  if [ -f "$WORK/gui-ps-arm64/pk-desktop.exe" ]; then ok "GUI ps1 ARM64：pk-desktop.exe 落地"; else bad "GUI ps1 ARM64：-Dir 里没有 pk-desktop.exe"; fi
  restore
  PS_ARCH=riscv64 c=$(run_ps_gui badarch)
  PS_ARCH=
  if [ "$c" = "0" ]; then bad "GUI ps1 未知架构应失败，实际 exit 0"; else ok "GUI ps1 未知架构拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 未知架构：报 Unsupported architecture" "$WORK/psgui.badarch.log" "Unsupported architecture"

  # SystemRoot 门禁（GUI ps1）：相对盘符路径必须 fail-closed
  restore
  PS_SYSROOT='C:evil'
  c=$(run_ps_gui sysroot-rel)
  PS_SYSROOT=
  if [ "$c" = "0" ]; then bad "GUI ps1 SystemRoot=C:evil 应被拒，实际 exit 0"; else ok "GUI ps1 SystemRoot=C:evil 被拒（exit ${c}）"; fi
  expect_in "GUI ps1 SystemRoot=C:evil：报无法验签" "$WORK/psgui.sysroot-rel.log" "cannot be verified"
  for unc in '//server/share' '\\server\share'; do
    restore
    PS_SYSROOT="$unc"
    c=$(run_ps_gui sysroot-unc)
    PS_SYSROOT=
    if [ "$c" = "0" ]; then bad "GUI ps1 SystemRoot=${unc} 应被拒，实际 exit 0"; else ok "GUI ps1 SystemRoot=${unc} 被拒（exit ${c}）"; fi
    expect_in "GUI ps1 SystemRoot=${unc}：报无法验签" "$WORK/psgui.sysroot-unc.log" "cannot be verified"
  done
  for evil in 'C:\Windows\..\evil' 'C:/Windows/../evil' 'C:\foo..bar'; do
    restore
    PS_SYSROOT="$evil"
    c=$(run_ps_gui sysroot-dotdot)
    PS_SYSROOT=
    if [ "$c" = "0" ]; then bad "GUI ps1 SystemRoot=${evil} 应被拒，实际 exit 0"; else ok "GUI ps1 SystemRoot=${evil} 被拒（exit ${c}）"; fi
    expect_in "GUI ps1 SystemRoot=${evil}：报无法验签" "$WORK/psgui.sysroot-dotdot.log" "cannot be verified"
  done

  # -Version / PK_VERSION / -Base latest 白名单
  c=$(run_ps_gui_ver badver '1.2.3;x')
  if [ "$c" = "0" ]; then bad "GUI ps1 非法 -Version 应失败，实际 exit 0"; else ok "GUI ps1 非法 -Version 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 非法 -Version：报 plain X.Y.Z" "$WORK/psgui.badver.log" "plain X.Y.Z"
  # 同 CLI 段：带末尾换行的版本夹具用字面换行（命令替换会吃掉末尾换行 → 退化成合法值）
  badnl='1.2.3
'
  c=$(run_ps_gui_ver badver-nl "$badnl")
  if [ "$c" = "0" ]; then bad "GUI ps1 带末尾换行的 -Version 应失败，实际 exit 0"; else ok "GUI ps1 带末尾换行的 -Version 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 带末尾换行的 -Version：报 plain X.Y.Z" "$WORK/psgui.badver-nl.log" "plain X.Y.Z"
  export PK_VERSION="$badnl"
  c=$(run_ps_gui_baseonly badenv-nl "$BASE/v$VERSION")
  unset PK_VERSION
  if [ "$c" = "0" ]; then bad "GUI ps1 带末尾换行的 PK_VERSION 应失败，实际 exit 0"; else ok "GUI ps1 带末尾换行的 PK_VERSION 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 带末尾换行的 PK_VERSION：报 plain X.Y.Z" "$WORK/psgui.badenv-nl.log" "plain X.Y.Z"
  export PK_VERSION='1.2'
  c=$(run_ps_gui_baseonly badenv "$BASE/v$VERSION")
  unset PK_VERSION
  if [ "$c" = "0" ]; then bad "GUI ps1 非法 PK_VERSION 应失败，实际 exit 0"; else ok "GUI ps1 非法 PK_VERSION 拒绝（exit ${c}）"; fi
  expect_in "GUI ps1 非法 PK_VERSION：报 plain X.Y.Z" "$WORK/psgui.badenv.log" "plain X.Y.Z"
  for bad in '1.2' '1.2.3;x'; do
    bn=$(printf '%s' "$bad" | tr -c 'A-Za-z0-9' '-')
    mkdir -p "$SRV/gui-badlatest-$bn"
    printf '%s\n' "$bad" > "$SRV/gui-badlatest-$bn/latest"
    c=$(run_ps_gui_baseonly "badlatest-$bn" "$BASE/gui-badlatest-$bn")
    if [ "$c" = "0" ]; then bad "GUI ps1 -Base latest 非 X.Y.Z（${bad}）应失败"; else ok "GUI ps1 -Base latest 非 X.Y.Z（${bad}）拒绝（exit ${c}）"; fi
    expect_in "GUI ps1 -Base latest 非 X.Y.Z：报 Cannot read + X.Y.Z" "$WORK/psgui.badlatest-$bn.log" "X.Y.Z"
    expect_in "GUI ps1 -Base latest 非 X.Y.Z：报 Cannot read" "$WORK/psgui.badlatest-$bn.log" "Cannot read"
  done
fi

say ""
if [ "$FAIL" = "0" ]; then
  say "安装脚本集成测试通过：${PASS} 条断言（跳过 ${SKIP} 条；本地离线，源 ${BASE}）"
  exit 0
fi
say "✘ 安装脚本集成测试失败：${FAIL} 条不通过 / 共 $((PASS + FAIL)) 条（跳过 ${SKIP} 条）"
say ""
say "── 现场（失败的几次运行日志尾）"
for f in "$WORK"/*.log; do
  case "$f" in *server.log) continue ;; esac
  say "── $(basename "$f")"
  tail -n 8 "$f"
done
exit 1
