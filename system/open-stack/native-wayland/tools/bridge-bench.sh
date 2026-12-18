#!/bin/bash
# Two-direction bridge benchmark: X11-in-Wayland (Xwayland+GLX swap) and
# Wayland-in-X11 (GPU KMS mirror). Varies resolution/mode/vsync.
set -u
export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus QT_QPA_PLATFORM=wayland
OUT="${OUT:-/tmp/bridge-bench-fixed.csv}"
DUR="${DUR:-2}"
[ -f "$OUT" ] || echo "direction,resolution,mode,vsync,fps,cpu_xwayland,cpu_mirror,note" > "$OUT"
BENCH="${BENCH:-/usr/local/bin/x11-swap-bench}"
MIRROR="${MIRROR:-/usr/local/bin/kms-x11-mirror}"
XW="${XW:-/usr/bin/Xwayland}"
MODE_ID() {
  case "$1" in
    640x480) echo 59;; 800x600) echo 57;; 1024x768) echo 56;;
    1280x720) echo 52;; 1280x960) echo 51;; 1400x1050) echo 48;;
    1280x1024) echo 49;; 1440x900) echo 50;; 1920x1080) echo 26;;
    3840x2160) echo 1;; 4096x2160) echo 2;; *) echo 49;;
  esac
}
stop_xw() {
  pkill -f '^/usr/bin/Xwayland :8 ' 2>/dev/null
  sleep 1
}
start_xw() {
  local res="$1" mode="$2"
  stop_xw
  local args="-geometry $res -ac -nolisten tcp"
  [ "$mode" = windowed ] && args="$args -decorate"
  env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 "$XW" :8 $args >/tmp/bench-xw.log 2>&1 &
  echo $! > /tmp/bench-xw.pid
  for i in $(seq 1 40); do DISPLAY=:8 xdpyinfo >/dev/null 2>&1 && return 0; sleep 0.2; done
  return 1
}
xw_cpu() { ps -o pcpu= -p "$(cat /tmp/bench-xw.pid 2>/dev/null)" 2>/dev/null | tr -d ' \n'; }
run_a() {
  local res="$1" mode="$2" vs="$3" W=${1%x*} H=${1#*x}
  local out
  if [ "$vs" = on ]; then out=$(DISPLAY=:8 timeout 15 env -u vblank_mode "$BENCH" :8 "$W" "$H" "$DUR" 0 2>/dev/null | tail -1)
  else out=$(DISPLAY=:8 timeout 15 env vblank_mode=0 "$BENCH" :8 "$W" "$H" "$DUR" 0 2>/dev/null | tail -1); fi
  local fps; fps=$(printf '%s' "$out" | sed -n 's/.*= \([0-9.]*\) fps.*/\1/p')
  echo "A_x11_in_wayland,$res,$mode,$vs,${fps:-ERR},$(xw_cpu),,ok" >> "$OUT"
  echo "  A $res $mode vsync=$vs fps=${fps:-ERR} xw_cpu=$(xw_cpu)%"
}
run_b() {
  local res="$1" mode="$2" vs="$3"
  local log="/tmp/bench-mirror.log"
  sudo env DISPLAY=:8 LD_LIBRARY_PATH=/opt/mesa-native/lib/aarch64-linux-gnu LIBGL_DRIVERS_PATH=/opt/mesa-native/lib/aarch64-linux-gnu/dri VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/zz-powervr-open.json PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 "$MIRROR" :8 --duration "$DUR" --stats 1 --vsync "$vs" >"$log" 2>&1 &
  local p=$!
  sleep 1
  local mcpu; mcpu=$(ps -eo pcpu=,comm= | awk '/kms-x11-mirror/ {print $1}' | tail -1)
  wait $p 2>/dev/null
  local fps; fps=$(sed -n 's/.*mirror: done .* (\([0-9.]*\) fps)/\1/p' "$log" | tail -1)
  local note=ok
  echo "B_wayland_in_x11,$res,$mode,$vs,${fps:-ERR},$(xw_cpu),${mcpu:-NA},$note" >> "$OUT"
  echo "  B $res $mode vsync=$vs fps=${fps:-ERR} mirror_cpu=${mcpu:-NA}% xw_cpu=$(xw_cpu)%"
}
RES_LIST="640x480 800x600 1024x768 1280x720 1280x960 1400x1050 1280x1024 1440x900 1920x1080 3840x2160 4096x2160"
for res in $RES_LIST; do
  W=${res%x*}; H=${res#*x}
  for mode in windowed borderless fullscreen; do
    echo "== $res $mode"
    if [ "$mode" = fullscreen ]; then
      kscreen-doctor "output.HDMI-A-1.mode.$(MODE_ID "$res")" >/dev/null 2>&1
      sleep 1
    else
      kscreen-doctor output.HDMI-A-1.mode.49 >/dev/null 2>&1
      sleep 1
    fi
    start_xw "$res" "$mode" || { echo "  Xwayland start failed" >&2; continue; }
    sleep 1
    for vs in on off; do
      run_a "$res" "$mode" "$vs"
      run_b "$res" "$mode" "$vs"
    done
  done
  stop_xw
done
kscreen-doctor output.HDMI-A-1.mode.49 >/dev/null 2>&1
sleep 2
stop_xw
echo "DONE $OUT"
