#!/bin/bash
# P4: CRD x86-64 host under FEX mirroring the bridge X11 sink (account 2) **:7** instead of the rootless
# Xwayland :0. The existing :0 scripts (/home/radxa/crd-fex-mirror.sh, crd-fex-mirror2.sh) are
# untouched; this is the opt-in variant. Prerequisites: the bridge is running and has created
# :7 with its own X cookie (run/xauth7); CRD then captures :7, so the remote user sees the live
# Plasma Wayland desktop and remote input goes :7 -> bridge -> kwin (P3).
ROOTFS=/home/radxa/crd-rootfs
BRIDGE=/home/radxa/wayland-x11-bridge
export PATH="/opt/fex/bin:$PATH"
export FEX_ROOTFS="$ROOTFS"
# The bridge's Xvfb cookie (created/rotated by bridge.py each run). Stable copy for the FEX host.
XAUTH=$BRIDGE/run/xauth7
export XDG_RUNTIME_DIR=/tmp/fexrun2; mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
pgrep FEXServer >/dev/null || { FEXServer 2>/dev/null & disown; sleep 3; }
echo "FEX mirror -> :7 (bridge sink) $(date +%T)"
# wait for the bridge to bring :7 up and for its cookie (up to 10 min; the bridge may start later)
for i in $(seq 1 300); do
  [ -f "$XAUTH" ] && DISPLAY=:7 XAUTHORITY="$XAUTH" xdpyinfo >/dev/null 2>&1 && break
  [ $((i % 12)) -eq 0 ] && echo "waiting for bridge :7 ... $(date +%T)"
  sleep 2
done
if ! DISPLAY=:7 XAUTHORITY="$XAUTH" xdpyinfo >/dev/null 2>&1; then
  echo "ERROR: bridge :7 not reachable with $XAUTH (is bridge.py running?)" >&2
  exit 1
fi
echo "FEX mirror -> :7 ready $(date +%T)"
while true; do
  CFG=$(ls "$ROOTFS"/home/crd/acct2/.config/chrome-remote-desktop/host#*.json 2>/dev/null | head -1)
  if [ -z "$CFG" ]; then echo "waiting for host config... $(date +%T)" >>/tmp/qhostloop-x7-2.log; sleep 5; continue; fi
  cat "$CFG" | env DISPLAY=:7 XAUTHORITY="$XAUTH" HOME="$ROOTFS/home/crd/acct2" USER=crd \
    XDG_RUNTIME_DIR=/tmp/fexrun2 FEX_ROOTFS="$ROOTFS" GLIBC_TUNABLES=glibc.pthread.rseq=0 \
    taskset -c 0-1 /opt/fex-test/bin/FEX "$ROOTFS/opt/google/chrome-remote-desktop/chrome-remote-desktop-host" \
    --host-config=- --enable-logging --v=0 >>/tmp/qhost-x7-2.log 2>&1
  echo "fex host (:7) exited rc=$? $(date +%T)" >>/tmp/qhostloop-x7-2.log
  sleep 3
done
