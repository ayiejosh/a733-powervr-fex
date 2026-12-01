#!/bin/bash
# Second CRD host for the ayie0690 account (profile acct2), same display :0.
ROOTFS=/home/radxa/crd-rootfs
export PATH="/opt/fex/bin:$PATH"
export FEX_ROOTFS="$ROOTFS"
export XDG_RUNTIME_DIR=/tmp/fexrun-acct2; mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
export XAUTHORITY=/home/radxa/.Xauthority
pgrep FEXServer >/dev/null || { FEXServer 2>/dev/null & disown; sleep 3; }
PROFILE="$ROOTFS/home/crd/acct2"
for i in $(seq 1 60); do DISPLAY=:0 xdpyinfo >/dev/null 2>&1 && break; sleep 2; done
CFG=$(ls "$PROFILE"/.config/chrome-remote-desktop/host#*.json 2>/dev/null | head -1)
[ -z "$CFG" ] && { echo "no acct2 host config"; sleep 5; exit 1; }
cat "$CFG" | env DISPLAY=:0 XAUTHORITY="$XAUTHORITY" HOME="$PROFILE" USER=crd \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" FEX_ROOTFS="$ROOTFS" GLIBC_TUNABLES=glibc.pthread.rseq=0 \
/opt/fex-test/bin/FEX "$ROOTFS/opt/google/chrome-remote-desktop/chrome-remote-desktop-host" \
  --host-config=- --audio-pipe-name=/home/crd/audio_fifo --enable-logging --v=0
