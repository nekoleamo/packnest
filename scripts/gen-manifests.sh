#!/bin/sh
# 从 dist/v<版本>/checksums.txt 生成 brew / scoop 两份渠道清单（不含任何机密）。
# 有 GUI 产物时（dist/gui/checksums.txt）再生成 GUI 的 scoop 清单（packnest-desktop.json）。
set -eu
# 固定目录工具解析复用 scripts/lib/sign.sh 的共享 sysbin（固定 5 目录，不经 PATH，防同名命令劫持）
_sd=${0%/*}; [ "$_sd" = "$0" ] && _sd=.
. "$_sd/lib/sign.sh"
__bins() { for _b in "$@"; do [ -n "$_b" ] || { echo "固定系统位置缺少本脚本需要的工具（/usr/bin：cat/awk/mkdir）（扫描范围：$(sysbin_scan_dirs)，不查 PATH），拒绝继续" >&2; exit 4; }; done; }
CATBIN=$(sysbin cat || true); AWKBIN=$(sysbin awk || true); MKDIRBIN=$(sysbin mkdir || true)
__bins "$CATBIN" "$AWKBIN" "$MKDIRBIN"
DIST="${DIST:-dist}"
VER=$("$CATBIN" "$DIST/latest")
valid_ver() { # 与安装脚本 / setup-pk 同口径：纯数字三段 X.Y.Z
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*.*) ;; *) return 1 ;; esac
  _vv=${1#*.}; _vv=${_vv#*.}
  case "$_vv" in ''|*.*) return 1 ;; esac
  return 0
}
valid_sha() { [ ${#1} -eq 64 ] || return 1; case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
valid_ver "$VER" || { echo "$DIST/latest 不是合法版本号（需 X.Y.Z）：$VER" >&2; exit 1; }
DIR="$DIST/v$VER"
SUMS="$DIR/checksums.txt"
[ -f "$SUMS" ] || { echo "先跑 make release" >&2; exit 1; }
# 清单字段只允许受控字符：版本收紧为 X.Y.Z、sha256 为 64 位小写 hex；
# 同时剥掉 sha256sum -b 二进制模式的 `*文件名` 前缀。REPO 是常量，其余描述为静态文本。
sha() {
  _h=$("$AWKBIN" -v f="$1" '{ n=$2; sub(/^\*/, "", n); if (n==f) { print $1; exit } }' "$SUMS")
  valid_sha "$_h" || { echo "${SUMS} 里缺少或非法：${1} 的 sha256（${_h}）" >&2; return 1; }
  printf '%s\n' "$_h"
}
REPO="null_593_5354/packnest"
BASE="https://gitee.com/$REPO/releases/download/v$VER"
darwin_arm=$(sha "packnest_${VER}_darwin_arm64.tar.gz")
darwin_amd=$(sha "packnest_${VER}_darwin_amd64.tar.gz")
linux_arm=$(sha "packnest_${VER}_linux_arm64.tar.gz")
linux_amd=$(sha "packnest_${VER}_linux_amd64.tar.gz")
win_amd=$(sha "packnest_${VER}_windows_amd64.zip")
win_arm=$(sha "packnest_${VER}_windows_arm64.zip")

"$MKDIRBIN" -p packaging/brew packaging/scoop
"$CATBIN" > packaging/brew/packnest.rb <<RB
# packnest 的 Homebrew formula（自有 tap：brew install nekoleamo/packnest/packnest）
#
# formula 名是 packnest，装出来的命令是 pk（brew 允许两者不同名，先例 ripgrep→rg）。
# 由 scripts/gen-manifests.sh 生成，别手改。
class Packnest < Formula
  desc "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）"
  homepage "https://gitee.com/$REPO"
  version "$VER"
  license "MIT"

  on_macos do
    on_arm do
      url "$BASE/packnest_${VER}_darwin_arm64.tar.gz"
      sha256 "$darwin_arm"
    end
    on_intel do
      url "$BASE/packnest_${VER}_darwin_amd64.tar.gz"
      sha256 "$darwin_amd"
    end
  end

  on_linux do
    on_arm do
      url "$BASE/packnest_${VER}_linux_arm64.tar.gz"
      sha256 "$linux_arm"
    end
    on_intel do
      url "$BASE/packnest_${VER}_linux_amd64.tar.gz"
      sha256 "$linux_amd"
    end
  end

  def install
    bin.install "packnest"
    bin.install "pk-mcp"
    bin.install_symlink "packnest" => "pk"
  end

  test do
    assert_match "packnest v#{Regexp.escape(version)} \\\\(", shell_output("#{bin}/pk --version")
    init = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
    out = shell_output("printf '%s\\\\n' '#{init}' | PK_BIN=#{bin}/pk #{bin}/pk-mcp")
    assert_match '"name":"pk-mcp"', out
    assert_match "\"version\":\"#{Regexp.escape(version)}\"", out
  end
end
RB

# packnest.json 是未加引号的 heredoc（要展开 $VER/$BASE），体内只放纯 JSON，注释写在 heredoc 之外。
# checkver 的 (?:^|[^-]) 排除 gui-v*：lookbehind 在 checkver 的 JS 正则里不支持，用 (?:^|[^-]) 保证 v 前面不是连字符。
# 否则 GUI release 排在 releases 列表前面时，CLI 清单会抢到 GUI 版本（2026-12-06 审查）。
# autoupdate.hash：从 release 的 checksums.txt 提取新版本的 sha256（$sha256/$basename 是 scoop 的正则占位符）。
# 缺了它 scoop 升版时只能把 zip 整个下载下来现算哈希（国内网络下大文件易断，升版直接失败）。
"$CATBIN" > packaging/scoop/packnest.json <<JSON
{
  "version": "$VER",
  "description": "国内网络开箱可用的多语言运行时安装器（node/pnpm/bun/go/python）",
  "homepage": "https://gitee.com/$REPO",
  "license": "MIT",
  "architecture": {
    "64bit": {
      "url": "$BASE/packnest_${VER}_windows_amd64.zip",
      "hash": "$win_amd"
    },
    "arm64": {
      "url": "$BASE/packnest_${VER}_windows_arm64.zip",
      "hash": "$win_arm"
    }
  },
  "bin": [["packnest.exe", "pk"], "packnest.exe", ["pk-mcp.exe", "pk-mcp"]],
  "checkver": { "url": "https://gitee.com/$REPO/releases", "regex": "(?:^|[^-])\\\\bv([\\\\d.]+)" },
  "autoupdate": {
    "architecture": {
      "64bit": { "url": "https://gitee.com/$REPO/releases/download/v\$version/packnest_\$version_windows_amd64.zip" },
      "arm64": { "url": "https://gitee.com/$REPO/releases/download/v\$version/packnest_\$version_windows_arm64.zip" }
    },
    "hash": {
      "url": "https://gitee.com/$REPO/releases/download/v\$version/checksums.txt",
      "mode": "extract",
      "regex": "\$sha256\\\\s+\$basename"
    }
  }
}
JSON

# ── GUI（packnest-desktop）的 Scoop 清单 ────────────────────────────────
# 版本从产物文件名里取（GUI 与 CLI 版本解耦，不能拿 dist/latest）；没构建过 GUI 就跳过。
#
# ⚠️ **只写真实存在的架构**：GUI 目前只发 windows-amd64。早先无条件写 64bit + arm64 两条，
# arm64 那条的 hash 是空的（清单里没有那个产物），`scoop install packnest-desktop` 要么解析失败、
# 要么在 ARM Windows 上装到一个不存在的 zip（2026-11-15 实测生成出来的清单就是坏的）。
GUI_SUMS="$DIST/gui/checksums.txt"
if [ -f "$GUI_SUMS" ]; then
  gui_ver=$("$AWKBIN" '{ n=$2; sub(/^\*/, "", n); if (n ~ /^packnest-desktop_[0-9]+\.[0-9]+\.[0-9]+_windows_amd64\.zip$/) { sub(/^packnest-desktop_/, "", n); sub(/_windows_amd64\.zip$/, "", n); print n; exit } }' "$GUI_SUMS")
  if [ -n "$gui_ver" ]; then
    valid_ver "$gui_ver" || { echo "${GUI_SUMS} 里的 GUI 版本号非法：${gui_ver}" >&2; exit 1; }
    gui_sha() {
      _h=$("$AWKBIN" -v f="$1" '{ n=$2; sub(/^\*/, "", n); if (n==f) { print $1; exit } }' "$GUI_SUMS")
      [ -n "$_h" ] || return 0
      valid_sha "$_h" || { echo "${GUI_SUMS} 里 ${1} 的 sha256 非法（${_h}）" >&2; return 1; }
      printf '%s\n' "$_h"
    }
    GUI_BASE="https://gitee.com/$REPO/releases/download/gui-v$gui_ver"
    win64="packnest-desktop_${gui_ver}_windows_amd64.zip"
    winarm="packnest-desktop_${gui_ver}_windows_arm64.zip"
    arch_json=""      # Scoop 的 architecture 段
    autoupdate_json=""
    sepsha=$(gui_sha "$win64")
    if [ -n "$sepsha" ]; then
      arch_json="    \"64bit\": {
      \"url\": \"$GUI_BASE/$win64\",
      \"hash\": \"$sepsha\"
    }"
      autoupdate_json="      \"64bit\": { \"url\": \"https://gitee.com/$REPO/releases/download/gui-v\$version/packnest-desktop_\$version_windows_amd64.zip\" }"
    fi
    armsha=$(gui_sha "$winarm")
    if [ -n "$armsha" ]; then
      [ -n "$arch_json" ] && arch_json="$arch_json,
"
      arch_json="$arch_json    \"arm64\": {
      \"url\": \"$GUI_BASE/$winarm\",
      \"hash\": \"$armsha\"
    }"
      [ -n "$autoupdate_json" ] && autoupdate_json="$autoupdate_json,
"
      autoupdate_json="$autoupdate_json      \"arm64\": { \"url\": \"https://gitee.com/$REPO/releases/download/gui-v\$version/packnest-desktop_\$version_windows_arm64.zip\" }"
    fi
    if [ -z "$arch_json" ]; then
      echo "跳过 GUI 清单：${GUI_SUMS} 里没有任何 windows 产物" >&2
    else
      "$CATBIN" > packaging/scoop/packnest-desktop.json <<JSON
{
  "version": "$gui_ver",
  "description": "packnest 桌面端（GUI；只做 pk 的可视化补充，必须先有 CLI）",
  "homepage": "https://gitee.com/$REPO",
  "license": "MIT",
  "depends": "packnest",
  "architecture": {
$arch_json
  },
  "shortcuts": [["pk-desktop.exe", "packnest"]],
  "checkver": { "url": "https://gitee.com/$REPO/releases", "regex": "gui-v([\\\\d.]+)" },
  "autoupdate": {
    "architecture": {
$autoupdate_json
    },
    "hash": {
      "url": "https://gitee.com/$REPO/releases/download/gui-v\$version/checksums.txt",
      "mode": "extract",
      "regex": "\$sha256\\\\s+\$basename"
    }
  }
}
JSON
      echo "已生成：packaging/scoop/packnest-desktop.json（GUI 版本 ${gui_ver}，架构：$( [ -n "$armsha" ] && echo 'amd64+arm64' || echo 'amd64' )）"
    fi
  else
    echo "跳过 GUI 清单：${GUI_SUMS} 里没有 windows 产物" >&2
  fi
else
  echo "提示：没有 ${GUI_SUMS}，只生成 CLI 清单（GUI 清单要 sh scripts/release-gui.sh 先生成并签名）" >&2
fi

echo "已生成：packaging/brew/packnest.rb · packaging/scoop/packnest.json（版本 ${VER}）"
