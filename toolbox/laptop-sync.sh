#!/usr/bin/env bash
# toolbox/laptop-sync.sh — 笔记本环境 ↔ ISO rootcopy 一致性
#
# 用法:
#   toolbox/laptop-sync.sh --check   两方对比，任何 drift → exit 1（提交前跑）
#   toolbox/laptop-sync.sh --sync    笔记本 → ISO 单向拷贝（改了环境后跑）
#
# 同步是单向拷贝（笔记本 → ISO），恒等关系下两方 cmp 即可抓任何单边 drift。
# XKB 无 ISO 文件对应：运行时 query ↔ build.conf + keyboard-layout.xml 推导比对。
# 退出码: 0 一致 / 1 drift / 2 用法错误
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$HERE")"
XC="$HOME/.config/xfce4"
BUILD_CONF="$REPO/linux-live/build.conf"
KB_XML="$REPO/linux-live/scripts/04-xfce-desktop/rootcopy-install/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/keyboard-layout.xml"

# 格式: 笔记本路径|ISO相对路径(;分隔多个)
MAP=(
  "$XC/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml|linux-live/scripts/05-apps/rootcopy-install/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml;linux-live/scripts/07-customs/rootcopy-install/home/live/bin/xfce4-keyboard-shortcuts.xml"
  "$XC/xfconf/xfce-perchannel-xml/xfwm4.xml|linux-live/scripts/04-xfce-desktop/rootcopy-install/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml"
  "$XC/terminal/accels.scm|linux-live/scripts/05-apps/rootcopy-install/etc/skel/.config/xfce4/terminal/accels.scm;linux-live/scripts/07-customs/rootcopy-install/home/live/bin/accels.scm"
  "$HOME/.local/bin/set-resolution.sh|linux-live/scripts/07-customs/rootcopy-install/home/live/.local/bin/set-resolution.sh"
  "$HOME/.config/autostart/set-resolution.desktop|linux-live/scripts/05-apps/rootcopy-install/etc/skel/.config/autostart/set-resolution.desktop"
  "$HOME/.config/autostart/macos-keyboard.desktop|linux-live/scripts/05-apps/rootcopy-install/etc/skel/.config/autostart/macos-keyboard.desktop"
  # 07-customs 在最上层，其 skel 副本会遮蔽 05-apps — 必须同步，否则镜像生效内容是旧版
  "$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml|linux-live/scripts/07-customs/rootcopy-install/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml"
)

die() { echo "错误: $*" >&2; exit 2; }

sync() {
  local entry laptop iso paths
  for entry in "${MAP[@]}"; do
    laptop="${entry%%|*}"
    [ -f "$laptop" ] || die "笔记本缺少 $laptop"
    paths="${entry#*|}"
    IFS=';' read -ra paths <<<"$paths"
    for iso in "${paths[@]}"; do
      mkdir -p "$(dirname "$REPO/$iso")"
      cp "$laptop" "$REPO/$iso"
      echo "  同步 $iso"
    done
  done
  echo "✅ 已同步（XKB 层不在拷贝范围：改 build.conf / keyboard-layout.xml 后 --check 验证）"
}

# XKB: 运行时 query 必须包含 build.conf 与 keyboard-layout.xml 声明的全部值
check_xkb() {
  local q item ok=0
  q="$(setxkbmap -query 2>/dev/null)" || true
  [ -n "$q" ] || { echo "  [drift] setxkbmap -query 失败"; return 1; }
  local qm ql qo bm bl bo grp
  qm="$(awk '/^model:/{print $2}' <<<"$q")"
  ql="$(awk '/^layout:/{print $2}' <<<"$q")"
  qo="$(awk '/^options:/{print $2}' <<<"$q")"
  bm="$(grep '^LIVE_KEYBOARD_MODEL=' "$BUILD_CONF" | cut -d'"' -f2)"
  bl="$(grep '^LIVE_KEYBOARD_LAYOUTS=' "$BUILD_CONF" | cut -d'"' -f2)"
  bo="$(grep '^LIVE_KEYBOARD_OPTIONS=' "$BUILD_CONF" | cut -d'"' -f2)"
  grp="$(grep -oP 'name="Group" type="string" value="\K[^"]+' "$KB_XML")"
  [ "$qm" = "$bm" ] && [ "$ql" = "$bl" ] || { echo "  [drift] XKB model/layout: query=$qm/$ql build.conf=$bm/$bl"; ok=1; }
  for item in ${bo//,/ } ${grp//,/ }; do
    [[ ",$qo," == *",$item,"* ]] || { echo "  [drift] XKB option 缺失: $item（不在运行时 query 里）"; ok=1; }
  done
  [ "$ok" = 0 ] && echo "  [ok]   XKB（model/layout/option 推导一致）"
  return $ok
}

check() {
  local fail=0 entry laptop iso paths
  echo "== 笔记本 ↔ ISO rootcopy =="
  for entry in "${MAP[@]}"; do
    laptop="${entry%%|*}"
    if [ ! -f "$laptop" ]; then
      echo "  [缺失] 笔记本 $laptop"
      fail=1
      continue
    fi
    paths="${entry#*|}"
    IFS=';' read -ra paths <<<"$paths"
    for iso in "${paths[@]}"; do
      if [ ! -f "$REPO/$iso" ]; then
        echo "  [缺失] ISO $iso"
        fail=1
      elif ! cmp -s "$laptop" "$REPO/$iso"; then
        echo "  [drift] $iso（跑 --sync 同步）"
        fail=1
      else
        echo "  [ok]   $iso"
      fi
    done
  done
  echo "== XKB 推导 =="
  check_xkb || fail=1
  if [ "$fail" = 0 ]; then
    echo "✅ 一致（笔记本 = ISO rootcopy，XKB 推导相符）"
  else
    echo "❌ 发现 drift，按提示处理后重跑" >&2
    exit 1
  fi
}

case "${1:-}" in
  --check) check ;;
  --sync) sync ;;
  *)
    sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
