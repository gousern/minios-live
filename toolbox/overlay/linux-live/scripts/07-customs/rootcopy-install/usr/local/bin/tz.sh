#!/usr/bin/env bash
# tz.sh — 同步 NTP 时间并设置时区为 Asia/Taipei
# 跨平台：支持 Linux (timedatectl/ntpdate) 与 macOS (systemsetup/sntp)
# 幂等：重复运行不会产生副作用
set -euo pipefail

TIMEZONE="Asia/Taipei"
# 常用 NTP 服务器（fallback 用）
NTP_SERVERS=("time.asia.apple.com" "time.google.com" "pool.ntp.org")

# ─── helpers ──────────────────────────────────────────────────
die() {
  echo "error: $*" >&2
  exit 1
}

require_root() {
  if [[ $EUID -ne 0 ]]; then
    die "需要 root 权限，请用 sudo 运行"
  fi
}

cmd_exists() { command -v "$1" >/dev/null 2>&1; }

# ─── 设置时区 ────────────────────────────────────────────────
set_timezone() {
  if [[ "$(readlink -f /etc/localtime 2>/dev/null || true)" == *"$TIMEZONE"* ]]; then
    echo "时区已是 $TIMEZONE，跳过"
    return 0
  fi

  if cmd_exists timedatectl; then
    echo "设置时区 → $TIMEZONE (timedatectl)"
    timedatectl set-timezone "$TIMEZONE"
  elif cmd_exists systemsetup; then
    echo "设置时区 → $TIMEZONE (systemsetup)"
    systemsetup -settimezone "$TIMEZONE"
  else
    die "找不到 timedatectl 或 systemsetup，无法设置时区"
  fi
}

# ─── NTP 同步 ────────────────────────────────────────────────
sync_ntp() {
  if cmd_exists ntpdate; then
    # 尝试多个 NTP 服务器
    for server in "${NTP_SERVERS[@]}"; do
      echo "同步 NTP → $server (ntpdate)"
      if ntpdate "$server"; then
        echo "NTP 同步成功"
        return 0
      fi
    done
    die "所有 NTP 服务器均不可用"
  elif cmd_exists chronyc; then
    echo "同步 NTP → chronyc"
    chronyc makestep
    echo "NTP 同步成功"
  elif cmd_exists sntp; then
    # macOS fallback
    for server in "${NTP_SERVERS[@]}"; do
      echo "同步 NTP → $server (sntp)"
      if sntp "$server"; then
        echo "NTP 同步成功"
        return 0
      fi
    done
    die "所有 NTP 服务器均不可用"
  elif cmd_exists timedatectl; then
    echo "启用 NTP 同步 (timedatectl set-ntp)"
    timedatectl set-ntp true
    echo "NTP 同步已启用（systemd-timesyncd）"
  else
    die "找不到 ntpdate / chronyc / sntp / timedatectl，无法同步 NTP"
  fi
}

# ─── main ─────────────────────────────────────────────────────
main() {
  require_root
  set_timezone
  sync_ntp
  echo "done. 时区=$TIMEZONE，时间已同步"
}

main "$@"
