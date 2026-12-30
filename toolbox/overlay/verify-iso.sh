#!/usr/bin/env bash
# 验证本次改动是否真的进了 ISO：ISO 内是分层 squashfs (*.sb)，按模块抽取目标文件。
# 用法: ./verify-iso.sh /path/to/xxx.iso
set -u
ISO=${1:?用法: $0 xxx.iso}
WORK=$(mktemp -d /var/tmp/isoverify.XXXXXX)
echo "工作目录: $WORK"

echo "== 1. 解出 ISO =="
xorriso -osirrox on -indev "$ISO" -extract / "$WORK/iso" >/dev/null 2>&1
mapfile -t MODS < <(find "$WORK/iso" -name '*.sb' -o -name '*.squashfs' | sort)
[ ${#MODS[@]} -gt 0 ] || { echo "!! 找不到 .sb 模块"; exit 1; }
echo "找到 ${#MODS[@]} 个模块"

echo "== 2. 建索引 (每个模块的文件清单) =="
for m in "${MODS[@]}"; do
  b=$(basename "$m")
  unsquashfs -l "$m" 2>/dev/null | sed 's#^squashfs-root/##' | awk -v mod="$b" 'NF{print mod"\t"$1}' >"$WORK/idx.$b"
done
cat "$WORK"/idx.* >"$WORK/index"
find_mod() {
  # 取最后一个含该路径的模块：捕获是 delta 增量（只有被改动的文件才进模块），
  # 且模块按 ls -1dr 反序层叠（后模块在上层）→ 最后一个 = 最后写它的 = 启动时生效内容。
  grep -P "\t$1/?$" "$WORK/index" | tail -1 | cut -f1
}

declare -A TARGETS=(
  [user-dirs.dirs]="etc/skel/.config/user-dirs.dirs"
  [skel-bin]="etc/skel/bin"
  [policies.lib]="usr/lib/firefox-esr/distribution/policies.json"
  [policies.share]="usr/share/firefox-esr/distribution/policies.json"
  [minios.js]="usr/lib/firefox-esr/defaults/pref/minios.js"
  [extensions-dir]="usr/share/minios/firefox-extensions"
  [root-crontab]="var/spool/cron/crontabs/root"
  [config0030]="usr/lib/live/config/0030-user-setup"
  [mise-toml]="home/live/.mise.toml"
  [mise-bin]="usr/local/bin/mise"
  [xfce-desktop-xml]="etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"
  [tz-sh]="usr/local/bin/tz.sh"
  [setres-sh]="home/live/.local/bin/set-resolution.sh"
  [setres-desk]="etc/skel/.config/autostart/set-resolution.desktop"
  [skel-xfwm4]="etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml"
  [skel-shortcuts]="etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml"
  [xkb-defaults]="etc/default/keyboard"
)
echo "== 3. 定位目标文件所在模块 =="
declare -A MOD_OF
for k in "${!TARGETS[@]}"; do
  mod=$(find_mod "${TARGETS[$k]}")
  MOD_OF[$k]="$mod"
  echo "  $k -> ${mod:-未找到}"
done

echo "== 4. 抽取 =="
for k in "${!TARGETS[@]}"; do
  [ -n "${MOD_OF[$k]}" ] || continue
  unsquashfs -f -d "$WORK/root.$k" "$WORK/iso/minios/${MOD_OF[$k]}" "${TARGETS[$k]}" >/dev/null 2>&1
done

echo "== 4b. 各层 dpkg status (查语言包) =="
# 两种模块格式都要认：
#   legacy  : var/lib/dpkg/status            (整份 deb822)
#   format-1: var/lib/dpkg/status.d/records/ (DECOMPOSE_DPKG_STATUS=true，
#             每个文件名是 Package:Architecture 的 sha256，内容是一份完整记录；
#             removed/ 是被本层删除的旧记录，不算在装，故不读)
mapfile -t ST_LEGACY < <(grep -P "\tvar/lib/dpkg/status$" "$WORK/index" | cut -f1 | sort -u)
mapfile -t ST_FMT1 < <(grep -P "\tvar/lib/dpkg/status\.d/records/" "$WORK/index" | cut -f1 | sort -u)
echo "     带包状态的模块: legacy ${#ST_LEGACY[@]} 个, format-1 ${#ST_FMT1[@]} 个"
for m in "${ST_LEGACY[@]}"; do
  unsquashfs -f -d "$WORK/st.$m" "$WORK/iso/minios/$m" var/lib/dpkg/status >/dev/null 2>&1 || true
done
for m in "${ST_FMT1[@]}"; do
  unsquashfs -f -d "$WORK/st.$m" "$WORK/iso/minios/$m" var/lib/dpkg/status.d/records >/dev/null 2>&1 || true
done
{ cat "$WORK"/st.*/var/lib/dpkg/status 2>/dev/null
  cat "$WORK"/st.*/var/lib/dpkg/status.d/records/* 2>/dev/null; } \
  | grep -E '^Package: firefox-esr-l10n-' \
  | sed 's/^Package: //' | sort -u >"$WORK/l10n.list"
echo "     镜像里的 firefox 语言包: $(tr '\n' ' ' <"$WORK/l10n.list")"

pass=0; fail=0
chk() { local d=$1; shift; if "$@" >/dev/null 2>&1; then echo "  [OK]   $d"; pass=$((pass+1)); else echo "  [FAIL] $d"; fail=$((fail+1)); fi; }
R() { echo "$WORK/root.$1/${TARGETS[$1]}"; }

echo "== 5. 检查项 =="
echo "-- 040-xdg-user-dirs: skel 瘦身 + bin --"
F=$(R user-dirs.dirs)
if [ -f "$F" ]; then
  echo "     /etc/skel/.config/user-dirs.dirs 内容:"; sed 's/^/       /' "$F"
  chk "只剩 Desktop + Download" bash -c "grep -c '^XDG_.*_DIR' '$F' | grep -qx 2"
  chk "无 Templates/Public/Music/Videos/Pictures 残留" \
      bash -c "! grep -qE 'TEMPLATES|PUBLICSHARE|MUSIC|VIDEOS|PICTURES|DOCUMENTS' '$F'"
else echo "  [FAIL] user-dirs.dirs 不在镜像里"; fail=$((fail+1)); fi
chk "/etc/skel/bin 存在" test -d "$(R skel-bin)"

echo "-- 10-firefox: policies + 主题 + 扩展 --"
P=$(R policies.share); [ -f "$P" ] || P=$(R policies.lib)
if [ -f "$P" ]; then
  echo "     policies.json 关键内容:"; grep -E 'force_installed|install_url|"' "$P" | grep -E 'sqyt|foxpilot|830f38bd|force_installed' | sed 's/^/       /'
  chk "3 个 force_installed" bash -c "[ \$(grep -c force_installed '$P') -eq 3 ]"
else echo "  [FAIL] policies.json 不在镜像里"; fail=$((fail+1)); fi
M=$(R minios.js)
chk "minios.js (默认暗色主题) 存在" test -f "$M"
[ -f "$M" ] && grep -H activeThemeID "$M" | sed 's/^/       /'
E=$(R extensions-dir)
chk "3 个 xpi 已进镜像" bash -c "[ \$(find '$E' -name '*.xpi' 2>/dev/null | wc -l) -eq 3 ]"
if [ -f "$E/SOURCES.txt" ]; then
  echo "     xpi sha256 校验 (vs SOURCES.txt):"
  (cd "$E" && awk '!/^#/ && NF>=3 {print $3"  "$1".xpi"}' SOURCES.txt | sha256sum -c - 2>&1 | sed 's/^/       /')
fi

echo "-- 00-core: root crontab --"
C=$(R root-crontab)
if [ -f "$C" ]; then
  echo "     /var/spool/cron/crontabs/root:"; sed 's/^/       /' "$C"
  chk "包含 apt 升级任务" grep -qi "apt" "$C"
  chk "含 @reboot tz.sh (开机时区+NTP)" grep -qF "@reboot /usr/local/bin/tz.sh" "$C"
else echo "  [FAIL] root crontab 不在镜像里"; fail=$((fail+1)); fi

echo "-- 07-customs: tz.sh / set-resolution 开机链 --"
T=$(R tz-sh)
if [ -f "$T" ]; then
  chk "tz.sh 存在于镜像" test -f "$T"
  chk "tz.sh 可执行" test -x "$T"
else echo "  [FAIL] tz.sh 不在镜像里"; fail=$((fail+1)); fi
T=$(R setres-sh)
if [ -f "$T" ]; then
  chk "set-resolution.sh 存在于镜像" test -f "$T"
  chk "set-resolution.sh 可执行" test -x "$T"
else echo "  [FAIL] set-resolution.sh 不在镜像里 (autostart 将悬空)"; fail=$((fail+1)); fi
T=$(R setres-desk)
if [ -f "$T" ]; then
  chk "autostart 指向 helper (非 screen.sh)" grep -qF "Exec=/home/live/.local/bin/set-resolution.sh" "$T"
else echo "  [FAIL] set-resolution.desktop 不在镜像里"; fail=$((fail+1)); fi

echo "-- skel: 桌面环境与笔记本对齐 --"
T=$(R skel-xfwm4)
if [ -f "$T" ]; then
  chk "xfwm4 theme=Greybird (笔记本对齐)" grep -qF 'value="Greybird"' "$T"
  chk "xfwm4 title_font=Inter Bold 10" grep -qF 'value="Inter Bold 10"' "$T"
else echo "  [FAIL] skel xfwm4.xml 不在镜像里"; fail=$((fail+1)); fi
T=$(R skel-shortcuts)
if [ -f "$T" ]; then
  chk "快捷键含 Alt+Super+n 移窗 (笔记本对齐)" grep -qF "&lt;Alt&gt;&lt;Super&gt;n" "$T"
else echo "  [FAIL] skel 快捷键 xml 不在镜像里"; fail=$((fail+1)); fi
T=$(R xkb-defaults)
if [ -f "$T" ]; then
  chk "XKB ctrl:swap_lwin_lctl (Cmd 位)" grep -qF "ctrl:swap_lwin_lctl" "$T"
else echo "  [FAIL] /etc/default/keyboard 不在镜像里"; fail=$((fail+1)); fi

echo "-- 0030 (minios-live-config 包) --"
T=$(R config0030)
if [ -f "$T" ]; then
  grep -n "DEFAULT_HOME_DIRS\|user-dirs.dirs" "$T" | head -6 | sed 's/^/       /'
  chk "含 DEFAULT_HOME_DIRS 分支(本次子模块改动)" grep -q "DEFAULT_HOME_DIRS" "$T"
  # 慢启动根因: 无条件 chown -R 会在 OverlayFS 上逐项全量 copy-up
  chk "chown 已改为 find 守卫 (0030)" grep -qF 'find "/home/${LIVE_USERNAME}"' "$T"
  chk "无条件 chown -R 已移除 (0030)" bash -c "! grep -qF 'chown -R \${LIVE_USERNAME}:\${LIVE_USERNAME} /home/\${LIVE_USERNAME}' '$T'"
else echo "  [FAIL] 0030-user-setup 不在镜像里"; fail=$((fail+1)); fi

echo "-- /home/live 属主烘焙 (防首启 chown 全量 copy-up) --"
HCHECK="$WORK/homecheck.list"
: >"$HCHECK"
for m in "${MODS[@]}"; do
  b=$(basename "$m")
  unsquashfs -lln "$m" 2>/dev/null | awk -v mod="$b" '$6 ~ /^squashfs-root\/home\/live(\/|$)/ {print mod"\t"$2"\t"$6}' >>"$HCHECK"
done
if [ -s "$HCHECK" ]; then
  HN=$(wc -l <"$HCHECK")
  HBAD=$(awk -F'\t' '$2 != "1000/1000"' "$HCHECK" | wc -l)
  echo "     镜像内 home/live 条目: $HN, 非 1000/1000: $HBAD"
  [ "$HBAD" -gt 0 ] && awk -F'\t' '$2 != "1000/1000"' "$HCHECK" | head -5 | sed 's/^/       /'
  chk "home/live 全部烘焙为 1000/1000" test "$HBAD" -eq 0
else
  echo "  [FAIL] 镜像里没有 home/live 条目"; fail=$((fail+1))
fi

echo "-- GRUB/SYSLINUX 启动菜单 (上游6.0: 不写死 union=, 启动时自动判定; 多语 + F1/F2 导航) --"
GB="$WORK/iso/minios/boot/grub/main.cfg"
SB="$WORK/iso/minios/boot/syslinux"
if [ -f "$GB" ]; then
  # 上游把 union= 从菜单拿掉，交给 livekitlib 的 get_union_fs 在启动时判定
  chk "main.cfg 不硬编码 union=" bash -c "! grep -q 'union=' '$GB'"
  chk "main.cfg 新会话用 perchdir=setup" grep -q 'perchdir=setup' "$GB"
  chk "main.cfg 引入 navigation.cfg (F1/F2 导航)" grep -q 'navigation.cfg' "$GB"
else echo "  [FAIL] grub main.cfg 不在 ISO 里"; fail=$((fail+1)); fi
if [ -d "$SB/lang" ]; then
  # 本地不再生成 overlayfs 双生菜单，由启动时的 get_union_fs 决定
  chk "syslinux 无 *-overlayfs.cfg 双生菜单" bash -c "[ \$(find '$SB/lang' -name '*-overlayfs.cfg' | wc -l) -eq 0 ]"
  chk "syslinux en_US.cfg 不硬编码 union=" bash -c "! grep -q 'union=' '$SB/lang/en_US.cfg'"
  chk "syslinux 新会话用 perchdir=setup" grep -q 'perchdir=setup' "$SB/lang/en_US.cfg"
else echo "  [FAIL] syslinux lang 目录不在 ISO 里"; fail=$((fail+1)); fi

echo "-- mise: 二进制 + 配置 + 工具烘焙 --"
MISE_BIN=$(R mise-bin)
if [ -f "$MISE_BIN" ]; then
  chk "mise 二进制存在 (usr/local/bin/mise)" test -f "$MISE_BIN"
else echo "  [FAIL] mise 不在镜像里"; fail=$((fail+1)); fi
MISE_TOML=$(R mise-toml)
if [ -f "$MISE_TOML" ]; then
  echo "     .mise.toml 内容:"; sed 's/^/       /' "$MISE_TOML"
  chk ".mise.toml 存在于 ISO" test -f "$MISE_TOML"
  chk ".mise.toml 声明了 11 个工具" bash -c "[ \$(grep -cE '^[a-z\"]' '$MISE_TOML') -ge 11 ]"
else echo "  [FAIL] .mise.toml 不在镜像里"; fail=$((fail+1)); fi
# 11 个工具是否真的烘焙进 /home/live (07-customs 的 mise install 产物)
MISE_INST=0
for T in gh node bats black pi ruff shellcheck shfmt uv python; do
  grep -qP "\thome/live/.local/share/mise/installs/$T(/|\$)" "$WORK/index" && MISE_INST=$((MISE_INST+1))
done
grep -qP "\thome/live/.local/share/mise/installs/aqua-firecracker-microvm-firecracker(/|\$)" "$WORK/index" \
  && MISE_INST=$((MISE_INST+1))
chk "11 个 mise 工具已烘焙进镜像 (找到 $MISE_INST/11)" test "$MISE_INST" -eq 11

echo "-- xfce4-desktop: 背景图 zoom 模式 --"
XD=$(R xfce-desktop-xml)
if [ -f "$XD" ]; then
  echo "     xfce4-desktop.xml 关键行:"; grep -E 'last-image|image-style' "$XD" | head -6 | sed 's/^/       /'
  chk "xfce4-desktop.xml 存在于 ISO" test -f "$XD"
  chk "使用 last-image (现代格式)" grep -q "last-image" "$XD"
  chk "image-style=5 (zoom 模式)" grep -q 'image-style.*5' "$XD"
  # last-image 指向的背景图必须真实存在 (按变体动态判断)
  WALL=$(grep -oP 'last-image" type="string" value="\K[^"]+' "$XD" | head -1)
  chk "last-image 背景图存在于镜像 (${WALL##*/})" grep -qP "\t${WALL#/}\$" "$WORK/index"
else echo "  [FAIL] xfce4-desktop.xml 不在镜像里"; fail=$((fail+1)); fi

echo "-- 10-firefox: 语言包 (只留英语+中文) --"
# 先确保真的扫到了包状态（两种格式至少一种），否则下面的断言会因为数据源为空而误报
echo "     dpkg 状态来源: legacy=${#ST_LEGACY[@]} format-1=${#ST_FMT1[@]} l10n 条目=$(wc -l <"$WORK/l10n.list")"
chk "至少读到一个 dpkg 状态来源" test "$(( ${#ST_LEGACY[@]} + ${#ST_FMT1[@]} ))" -gt 0
chk "含中文繁体 firefox-esr-l10n-zh-tw" grep -qx "firefox-esr-l10n-zh-tw" "$WORK/l10n.list"
chk "含中文简体 firefox-esr-l10n-zh-cn" grep -qx "firefox-esr-l10n-zh-cn" "$WORK/l10n.list"
chk "旧 7 个 (de/es/fr/it/pt/ru/id) 已移除" \
    bash -c "! grep -qE 'l10n-(de|es-es|fr|id|it|pt-br|ru)$' '$WORK/l10n.list'"

echo
echo "== 结果: $pass 通过 / $fail 失败 =="
echo "解出的 ISO 留在 $WORK/iso，各模块 root 在 $WORK/root.*"
# Non-zero exit when a check failed, so CI can gate on this.
[ "$fail" -eq 0 ] || exit 1
