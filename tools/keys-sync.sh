#!/bin/sh
# 发布签名公钥必须六处一致：pk 内置、install.sh、install.ps1、install-gui.sh、install-gui.ps1、GUI 自更新器。
# 漏一处就是"静默降级成只比 sha256"——所以做成门禁，而不是靠记忆。
#
#   用法：make keys / sh tools/keys-sync.sh
#   未配公钥（自己从源码构建）时：打印 warn，不失败。
set -eu
cd "$(dirname "$0")/.."

# 唯一路径清单：文件缺失检查、公钥提取与比较都只遍历这一份，扩展时不会漏比。
# 每行一个路径（可含空格），下面一律用 IFS= read -r 逐行读取，避免 for 循环按空白拆词。
SIGNER_FILES="internal/verify/keys/allowed_signers
scripts/install.sh
scripts/install.ps1
scripts/install-gui.sh
scripts/install-gui.ps1
cmd/pk-desktop/internal/update/allowed_signers"
REF_FILE=internal/verify/keys/allowed_signers

pick_pk() {   # 从文本里挑出 ssh-ed25519 <base64> 对，排序去重
  [ -f "$1" ] || { echo "✘ 找不到公钥文件：$1" >&2; return 1; }
  sed -n 's/.*\(ssh-ed25519[[:space:]][A-Za-z0-9+/=]\{20,\}\).*/\1/p' "$1" | sort -u
}

# 文件缺失是配置错误，不能当成「没有公钥」的源码构建场景跳过
while IFS= read -r _kf; do
  [ -n "$_kf" ] || continue
  [ -f "$_kf" ] || { echo "✘ 找不到公钥文件：${_kf}（无法核对公钥，拒绝当作源码构建跳过）" >&2; exit 1; }
done <<EOF
$SIGNER_FILES
EOF

a=$(pick_pk "$REF_FILE")
all_empty=1
while IFS= read -r _kf; do
  [ -n "$_kf" ] || continue
  [ -n "$(pick_pk "$_kf")" ] && { all_empty=0; break; }
done <<EOF
$SIGNER_FILES
EOF
if [ "$all_empty" = 1 ]; then
  echo "keys-sync: 六处都没有公钥（源码构建场景，跳过）"
  exit 0
fi

fail=0
same() { [ "$1" = "$2" ] || { echo "✘ $3 不一致"; fail=1; }; }
while IFS= read -r _kf; do
  [ -n "$_kf" ] || continue
  [ "$_kf" = "$REF_FILE" ] && continue
  v=$(pick_pk "$_kf")
  same "$a" "$v" "$REF_FILE 与 $_kf"
done <<EOF
$SIGNER_FILES
EOF
if [ "$fail" -ne 0 ]; then
  echo "  把 scripts/sign-release.sh 打印的公钥同时写进这六处，再重跑。" >&2
  exit 1
fi
n=$(printf '%s\n' "$a" | sed '/^$/d' | wc -l | tr -d ' ')
echo "keys-sync: ok（$n 把公钥，六处一致）"
