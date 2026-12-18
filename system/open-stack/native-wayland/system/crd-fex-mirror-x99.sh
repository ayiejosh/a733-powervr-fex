#!/bin/bash
# CRD x86-64 host under FEX against the single Xwayland capture screen :99.
ROOTFS=/home/radxa/crd-rootfs
BRIDGE=/home/radxa/wayland-x11-bridge
export PATH="/opt/fex/bin:$PATH"
export FEX_ROOTFS="$ROOTFS"
export XDG_RUNTIME_DIR=/tmp/fexrun; mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
unset XAUTHORITY
pgrep FEXServer >/dev/null || { FEXServer 2>/dev/null & disown; sleep 3; }
echo "FEX mirror -> :99 (Xwayland capture screen) $(date +%T)"
# Waits for the capture screen to answer on :99 (up to 10 min).
for i in $(seq 1 300); do
  DISPLAY=:99 xdpyinfo >/dev/null 2>&1 && break
  [ $((i % 12)) -eq 0 ] && echo "waiting for capture screen :99 ... $(date +%T)"
  sleep 2
done
if ! DISPLAY=:99 xdpyinfo >/dev/null 2>&1; then
  echo "ERROR: capture screen :99 not reachable" >&2
  exit 1
fi
echo "FEX mirror -> :99 ready $(date +%T)"
while true; do
  CFG=$(ls "$ROOTFS"/home/crd/.config/chrome-remote-desktop/host#*.json 2>/dev/null | head -1)
  if [ -z "$CFG" ]; then echo "waiting for host config... $(date +%T)" >>/tmp/qhostloop-x99.log; sleep 5; continue; fi
  cat "$CFG" | env DISPLAY=:99 HOME="$ROOTFS/home/crd" USER=crd \
    XDG_RUNTIME_DIR=/tmp/fexrun FEX_ROOTFS="$ROOTFS" GLIBC_TUNABLES=glibc.pthread.rseq=0 \
    taskset -c 4-5 /opt/fex-test/bin/FEX "$ROOTFS/opt/google/chrome-remote-desktop/chrome-remote-desktop-host" \
    --host-config=- --enable-logging --v=0 >>/tmp/qhost-x99.log 2>&1
  echo "fex host (:99) exited rc=$? $(date +%T)" >>/tmp/qhostloop-x99.log
  sleep 3
done
