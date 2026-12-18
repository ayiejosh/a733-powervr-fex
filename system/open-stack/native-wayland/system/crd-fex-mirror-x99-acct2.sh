#!/bin/bash
# CRD host for the ayie0690 profile on the single Xwayland capture screen :99.
ROOTFS=/home/radxa/crd-rootfs
BRIDGE=/home/radxa/wayland-x11-bridge
export PATH="/opt/fex/bin:$PATH"
export FEX_ROOTFS="$ROOTFS"
export XDG_RUNTIME_DIR=/tmp/fexrun-x99-acct2
mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
unset XAUTHORITY
pgrep FEXServer >/dev/null || { FEXServer 2>/dev/null & disown; sleep 3; }
# Waits for the capture screen to answer on :99 (up to 10 min).
for i in $(seq 1 300); do
  DISPLAY=:99 xdpyinfo >/dev/null 2>&1 && break
  sleep 2
done
if ! DISPLAY=:99 xdpyinfo >/dev/null 2>&1; then
  echo "capture screen :99 unavailable" >&2
  exit 1
fi
PROFILE="$ROOTFS/home/crd/acct2"
while true; do
  CFG=$(ls "$PROFILE"/.config/chrome-remote-desktop/host#*.json 2>/dev/null | head -1)
  if [ -z "$CFG" ]; then echo "no acct2 host config" >&2; sleep 5; continue; fi
  cat "$CFG" | env DISPLAY=:99 HOME="$PROFILE" USER=crd \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" FEX_ROOTFS="$ROOTFS" GLIBC_TUNABLES=glibc.pthread.rseq=0 \
    /opt/fex-test/bin/FEX "$ROOTFS/opt/google/chrome-remote-desktop/chrome-remote-desktop-host" \
    --host-config=- --audio-pipe-name=/home/crd/audio_fifo_acct2 --enable-logging --v=0 \
    >>/tmp/qhost-x99-acct2.log 2>&1
  echo "acct2 :99 host exited rc=$? $(date +%T)" >>/tmp/qhost-x99-acct2.log
  sleep 3
done
