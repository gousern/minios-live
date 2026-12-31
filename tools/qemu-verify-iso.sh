#!/usr/bin/env bash
# tools/qemu-verify-iso.sh — 用 QEMU 启动 ISO 做虚拟机启动验证
#
# 用法:
#   tools/qemu-verify-iso.sh [--timeout SECS] ISO
# 例:
#   tools/qemu-verify-iso.sh --timeout 240 /var/tmp/iso-test/minios-trixie-xfce-toolbox-amd64-20261230_0846.iso
#
# 验证方式 (headless):
#   - QEMU 以 BIOS/SeaBIOS 引导 ISO (-cdrom -boot order=d)
#   - 每 10s 通过 monitor socket 做 screendump，分析 PPM 像素:
#       * 全黑 / 启动中 → 继续等待
#       * 非黑且颜色数高，连续两次稳定 → 判定到达桌面/登录界面 → 通过
#   - 串口输出同时写入 serial.log 供事后排查
# 通过时 exit 0，超时/失败 exit 1。
set -euo pipefail

TIMEOUT=240
ISO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT=$2; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) ISO=$1; shift ;;
  esac
done
[ -f "$ISO" ] || { echo "找不到 ISO: $ISO" >&2; exit 2; }

# sha256 附带校验（若同目录有 .sha256）
SHA=${ISO}.sha256
if [ -f "$SHA" ]; then
  (cd "$(dirname "$ISO")" && sha256sum -c --quiet "$(basename "$SHA")") \
    || { echo "sha256 校验失败，拒绝启动" >&2; exit 2; }
fi

WORK=$(mktemp -d /var/tmp/qemuverify.XXXXXX)
echo "工作目录: $WORK"
trap 'if [ -f "$WORK/qemu.pid" ]; then kill "$(cat "$WORK/qemu.pid")" 2>/dev/null || true; fi; wait 2>/dev/null || true' EXIT

ACCEL="-accel tcg"
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  ACCEL="-accel kvm -accel tcg"
fi
echo "accel: $ACCEL"

qemu-system-x86_64 \
  $ACCEL -machine q35 \
  -m 2048 -smp 2 -cpu max \
  -cdrom "$ISO" -boot order=d \
  -display none -vga std \
  -netdev user,id=n0 -device e1000,netdev=n0 \
  -monitor unix:"$WORK/monitor.sock",server,nowait \
  -serial file:"$WORK/serial.log" \
  -pidfile "$WORK/qemu.pid" \
  -D "$WORK/qemu.log" &
QEMU_PID=$!
echo "$QEMU_PID" >"$WORK/qemu.pid"

# 等 monitor socket 就绪
for i in $(seq 1 50); do
  [ -S "$WORK/monitor.sock" ] && break
  sleep 0.2
done
[ -S "$WORK/monitor.sock" ] || { echo "monitor socket 未就绪"; exit 1; }

shot() { # $1 index
  printf 'screendump %s/shot-%03d.ppm\n' "$WORK" "$1" \
    | socat -t 2 - UNIX-CONNECT:"$WORK/monitor.sock" >/dev/null 2>&1 || true
}

analyze() { # $1 ppm -> "nonblack_ratio distinct_colors width height"
  python3 - "$1" <<'PY'
import sys
p=sys.argv[1]
try:
    with open(p,'rb') as f:
        h=f.readline().strip()
        assert h==b'P6', h
        line=f.readline()
        while line.startswith(b'#'): line=f.readline()
        w,h2=map(int,line.split())
        f.readline() # maxval
        data=f.read()
except Exception as e:
    print("0 0 0 0"); sys.exit(0)
n=w*h2
if n==0 or len(data)<n*3:
    print("0 0 0 0"); sys.exit(0)
# 采样每 16 像素
step=16
nb=0; colors=set()
for i in range(0,n,step):
    r,g,b=data[i*3],data[i*3+1],data[i*3+2]
    if r>12 or g>12 or b>12:
        nb+=1
    colors.add((r>>3,g>>3,b>>3))
samples=n//step
ratio=nb/samples if samples else 0
print(f"{ratio:.3f} {len(colors)} {w} {h2}")
PY
}

echo "开始验证 (timeout=${TIMEOUT}s, 每 10s 采样截图)..."
stable=0
last_sig=""
deadline=$((SECONDS+TIMEOUT))
i=0
while [ "$SECONDS" -lt "$deadline" ]; do
  # 检查 qemu 是否还活着
  if ! kill -0 "$QEMU_PID" 2>/dev/null; then
    echo "QEMU 已退出 (可能崩溃)，退出码:"; wait "$QEMU_PID" 2>/dev/null; echo $?
    exit 1
  fi
  i=$((i+1))
  shot "$i"
  sleep 10
  sig=$(analyze "$WORK/shot-$(printf '%03d' $i).ppm")
  echo "  [$(date +%H:%M:%S)] shot-$i: $sig"
  # sig = ratio colors w h
  ratio=$(echo "$sig" | awk '{print $1}')
  colors=$(echo "$sig" | awk '{print $2}')
  # 判定到达桌面: 非黑比例 > 0.3 且 颜色数 > 100
  ok=$(python3 -c "print(1 if float('$ratio')>0.3 and int('$colors')>100 else 0)")
  if [ "$ok" = "1" ]; then
    if [ "$sig" = "$last_sig" ]; then
      stable=$((stable+1))
    else
      stable=1
    fi
    last_sig="$sig"
    if [ "$stable" -ge 2 ]; then
      echo "=> 通过: 检测到稳定桌面/登录画面 (shot-$i)"
      echo "串口日志尾部:"; tail -20 "$WORK/serial.log" 2>/dev/null | sed 's/^/   /' || true
      exit 0
    fi
  else
    stable=0
    last_sig=""
  fi
done

echo "=> 超时: ${TIMEOUT}s 内未检测到稳定桌面/登录画面"
echo "串口日志尾部:"; tail -30 "$WORK/serial.log" 2>/dev/null | sed 's/^/   /' || true
echo "截图保留在 $WORK"
exit 1
