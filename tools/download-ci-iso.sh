#!/usr/bin/env bash
# tools/download-ci-iso.sh — 断点续传下载最新 CI build 的 ISO
#
# 用法:
#   tools/download-ci-iso.sh [workflow] [destdir]
# 例:
#   tools/download-ci-iso.sh trixie-xfce-toolbox-amd64 /var/tmp/iso-test
#
# 行为:
#   1. 用 gh 查该 workflow 最近一次成功的 run 及其 artifact
#   2. 对 <artifact>.zip 做 curl -C - 断点续传下载（中断后重跑脚本即从断点继续）
#   3. zip 大小与 artifact API 返回一致后解压出 *.iso + *.sha256
#   4. sha256 校验通过才输出 ISO 路径（非零退出 = 失败）
#
# 环境变量:
#   CI_REPO  目标仓库 (默认 gousern/minios-live)
#   MAX_TRY  续传重试上限 (默认 8)
set -euo pipefail

WORKFLOW=${1:-trixie-xfce-toolbox-amd64}
DEST=${2:-/var/tmp/iso-test}
REPO=${CI_REPO:-gousern/minios-live}
MAX_TRY=${MAX_TRY:-8}
GH_BIN=${GH_BIN:-gh}

log()  { printf '[download-ci-iso] %s\n' "$*"; }
die()  { printf '[download-ci-iso] 错误: %s\n' "$*" >&2; exit 1; }

command -v "$GH_BIN" >/dev/null 2>&1 || die "需要 gh CLI"
command -v curl >/dev/null 2>&1 || die "需要 curl"
mkdir -p "$DEST"

# 1. 定位 workflow（用文件名查 runs 会 404，先拿 id），再取最近一次成功的 run
WF_ID=$("$GH_BIN" api "repos/$REPO/actions/workflows" --paginate \
  --jq ".workflows[] | select(.path | endswith(\"/$WORKFLOW.yml\")) | .id" | head -1)
[ -n "$WF_ID" ] || die "在 $REPO 找不到 workflow '$WORKFLOW'"
RUN_ID=$("$GH_BIN" api "repos/$REPO/actions/workflows/$WF_ID/runs?per_page=30" \
  --jq '[.workflow_runs[] | select(.conclusion=="success")][0].id // empty')
[ -n "$RUN_ID" ] || die "workflow '$WORKFLOW' 在 $REPO 没有成功的 run"
log "最新成功 run: #$RUN_ID ($REPO/$WORKFLOW)"

# 2. 该 run 的 artifact（构建产物 = ISO + sha256）
ART=$("$GH_BIN" api "repos/$REPO/actions/runs/$RUN_ID/artifacts" \
  --jq '.artifacts[0] | "\(.id) \(.name) \(.size_in_bytes)"')
[ -n "$ART" ] || die "run #$RUN_ID 没有 artifact"
read -r ART_ID ART_NAME ART_SIZE <<<"$ART"
ZIP="$DEST/$ART_NAME.zip"
log "artifact: $ART_NAME (id=$ART_ID, size=$ART_SIZE)"

TOKEN=$("$GH_BIN" auth token)
[ -n "$TOKEN" ] || die "gh 未登录，无法下载 artifact"

# 3. 断点续传下载
try=0
while :; do
  have=$(stat -c%s "$ZIP" 2>/dev/null || echo 0)
  if [ "$have" -eq "$ART_SIZE" ]; then
    log "zip 已完整: $have / $ART_SIZE bytes"
    break
  fi
  try=$((try + 1))
  [ "$try" -le "$MAX_TRY" ] || die "重试 $MAX_TRY 次仍未下完 (have=$have want=$ART_SIZE)"
  # 签名下载 URL 1 小时过期，每次续传前重新获取
  URL=$("$GH_BIN" api "repos/$REPO/actions/artifacts/$ART_ID" \
    --jq .archive_download_url)
  log "续传下载: $have / $ART_SIZE bytes (第 $try 次)"
  # -C - 从断点续传；网络中断时 curl 非零退出，由下一轮循环继续
  curl -L -C - --fail --retry 3 --retry-delay 2 \
    -H "Authorization: Bearer $TOKEN" \
    -o "$ZIP" "$URL" || true
done

# 4. 解压（先删旧的，防止半截 ISO 残留被误用）
ISO_FILE=$(unzip -Z1 "$ZIP" | grep -m1 '\.iso$' || true)
[ -n "$ISO_FILE" ] || die "zip 内没有 .iso"
rm -f "$DEST/$ISO_FILE"
log "解压 $ISO_FILE ..."
unzip -o -d "$DEST" "$ZIP" >/dev/null
[ -s "$DEST/$ISO_FILE" ] || die "解压后 ISO 为空"

# 5. sha256 校验（.sha256 由 artifact 一并解出）
[ -f "$DEST/$ISO_FILE.sha256" ] || die "缺少 $ISO_FILE.sha256"
(cd "$DEST" && sha256sum -c --quiet "$ISO_FILE.sha256") \
  || die "sha256 校验失败: $DEST/$ISO_FILE"
log "sha256 校验通过"
printf '%s\n' "$DEST/$ISO_FILE"
