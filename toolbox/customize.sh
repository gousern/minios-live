#!/usr/bin/env bash
# toolbox/customize.sh — 把定制层应用到 MiniOS 上游代码树，生成定制版
#
# 退出码: 0 成功 / 1 冲突或漂移 / 2 用法错误
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
PATCHES="$HERE/patches"
OVERLAY="$HERE/overlay"

die() { echo "错误: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
用法:
  toolbox/customize.sh <上游树路径>     应用定制（幂等，重复执行安全）
  toolbox/customize.sh --check <路径>   预检能否干净应用，不改动任何文件
  toolbox/customize.sh --verify         校验定制层与本仓库工作树是否漂移

上游树获取:
  git clone https://github.com/minios-linux/minios-live.git /tmp/minios-upstream
  toolbox/customize.sh /tmp/minios-upstream
EOF
}

is_git() { git -C "$1" rev-parse --git-dir >/dev/null 2>&1; }

# 预检全部 patch：任何一个冲突就退出（此时零改动）
preflight() {
  local target=$1 p name
  for p in "$PATCHES"/*.patch; do
    name="$(basename "$p")"
    if is_git "$target"; then
      if git -C "$target" apply --reverse --check "$p" 2>/dev/null; then
        echo "  skip   $name (已应用)"
      elif git -C "$target" apply --check "$p" 2>/dev/null; then
        echo "  ready  $name"
      else
        git -C "$target" apply --check "$p" 2>&1 | sed 's/^/    /' >&2 || true
        die "$name 与目标树冲突，需手工处理"
      fi
    else
      if patch -d "$target" -p1 -R --dry-run -f -s <"$p" >/dev/null 2>&1; then
        echo "  skip   $name (已应用)"
      elif patch -d "$target" -p1 --dry-run -f -s <"$p" >/dev/null 2>&1; then
        echo "  ready  $name"
      else
        die "$name 与目标树冲突（patch dry-run 失败）"
      fi
    fi
  done
}

apply_patches() {
  local target=$1 p name
  for p in "$PATCHES"/*.patch; do
    name="$(basename "$p")"
    if is_git "$target"; then
      if git -C "$target" apply --reverse --check "$p" 2>/dev/null; then
        echo "  skip   $name (已应用)"
      else
        git -C "$target" apply "$p"
        echo "  apply  $name"
      fi
    else
      if patch -d "$target" -p1 -R --dry-run -f -s <"$p" >/dev/null 2>&1; then
        echo "  skip   $name (已应用)"
      else
        patch -d "$target" -p1 -N -f -s <"$p"
        echo "  apply  $name"
      fi
    fi
  done
}

# 同名条目比较：symlink 比链接目标字符串，普通文件比内容
same_entry() {
  if [ -L "$1" ] || [ -L "$2" ]; then
    [ -L "$1" ] && [ -L "$2" ] && [ "$(readlink "$1")" = "$(readlink "$2")" ]
  else
    cmp -s "$1" "$2"
  fi
}

# overlay 覆盖式拷贝（幂等）。check=1 只报告不改动。
apply_overlay() {
  local target=$1 check=$2 src rel dst total=0 creates=0 overwrites=0
  while IFS= read -r -d '' src; do
    rel="${src#"$OVERLAY"/}"
    dst="$target/$rel"
    total=$((total + 1))
    if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
      creates=$((creates + 1))
      [ "$check" = 1 ] || { mkdir -p "$(dirname "$dst")"; cp -a "$src" "$dst"; }
    elif same_entry "$src" "$dst"; then
      : # 完全一致，跳过
    elif [ -d "$dst" ] && [ ! -L "$dst" ]; then
      die "overlay 冲突: $rel 在目标中是目录（上游结构性变化，需人工处理）"
    else
      overwrites=$((overwrites + 1))
      echo "  overwrite $rel"
      # 先删后拷：避免 cp 把源拷进 symlink 指向的目录
      [ "$check" = 1 ] || { rm -f "$dst"; cp -a "$src" "$dst"; }
    fi
  done < <(find "$OVERLAY" \( -type f -o -type l \) -print0)
  echo "  overlay: $total 文件（新建 $creates，覆盖 $overwrites）"
}

# 漂移检查：定制层必须与本仓库工作树一致
verify() {
  local fail=0 n=0 src rel p
  echo "== overlay vs 本仓库工作树 =="
  while IFS= read -r -d '' src; do
    rel="${src#"$OVERLAY"/}"
    n=$((n + 1))
    if [ ! -e "$REPO/$rel" ] && [ ! -L "$REPO/$rel" ]; then
      echo "  [缺失] $rel"
      fail=1
    elif ! same_entry "$src" "$REPO/$rel"; then
      echo "  [漂移] $rel"
      fail=1
    fi
  done < <(find "$OVERLAY" \( -type f -o -type l \) -print0)
  echo "  $n 个文件"
  echo "== patches vs 本仓库工作树 =="
  for p in "$PATCHES"/*.patch; do
    if git -C "$REPO" apply --reverse --check "$p" 2>/dev/null; then
      echo "  [ok]   $(basename "$p")"
    else
      echo "  [失效] $(basename "$p")"
      fail=1
    fi
  done
  if [ "$fail" = 0 ]; then
    echo "✅ 定制层与工作树一致"
  else
    die "发现漂移：改了实际文件没同步定制层（或反之），先同步再提交"
  fi
}

main() {
  local check=0 target=""
  case "${1:-}" in
    -h | --help)
      usage
      exit 0
      ;;
    --verify)
      verify
      exit 0
      ;;
    --check)
      check=1
      shift
      ;;
    "")
      usage >&2
      exit 2
      ;;
  esac
  target="${1:-}"
  [ -n "$target" ] || { usage >&2; exit 2; }
  [ -d "$target" ] || die "目标不存在: $target"

  echo "== 预检 patch（冲突则零改动退出）=="
  preflight "$target"

  echo "== overlay =="
  apply_overlay "$target" "$check"

  if [ "$check" = 1 ]; then
    echo "== --check：预检通过，未改动任何文件 =="
    exit 0
  fi

  echo "== 应用 patch =="
  apply_patches "$target"

  local expect
  expect=$(($(grep -h '^diff --git' "$PATCHES"/*.patch | wc -l) + $(find "$OVERLAY" \( -type f -o -type l \) | wc -l)))
  if is_git "$target"; then
    git -C "$target" submodule sync >/dev/null 2>&1 || true
    local changed
    changed=$(git -C "$target" status --short --untracked-files=all | wc -l)
    echo "== 完成：目标树改动 $changed / 预期 $expect 个文件（目标为干净上游时相等）=="
    git -C "$target" status --short --untracked-files=all | sed 's/^/  /' | head -70
    echo "提示: .gitmodules 子模块 URL 已改为 gousern fork，需要时执行:"
    echo "  git -C $target submodule update --init submodules/minios-live-config"
  else
    echo "== 完成：预期改动 $expect 个文件 =="
  fi
}

main "$@"
