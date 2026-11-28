#!/bin/bash
# Stop the nested Plasma Wayland session and restore the X11 Plasma shell.
set -u
R=/home/radxa/open-perf/nested-wayland
for f in plasma.pid xwayland.pid kwin.pid; do
    [ -f "$R/$f" ] && { kill "$(cat "$R/$f")" 2>/dev/null || true; rm -f "$R/$f"; }
done
rm -f "$R/xdisplay"
pkill -x weston-terminal 2>/dev/null || true
pkill -x glxgears 2>/dev/null || true
export DISPLAY=:0
export XDG_RUNTIME_DIR=/run/user/1000
: "${XAUTHORITY:=$(sudo ls -t /run/sddm/xauth_* 2>/dev/null | head -1)}"
export XAUTHORITY
sleep 1
# restore the X11 desktop shell (SDDM plasmax11 session owns it)
systemctl --user start plasma-kwin_x11 plasma-plasmashell 2>/dev/null || true
echo "stopped: kwin=$(pgrep -c -x kwin_wayland) plasmash=$(pgrep -c -x plasmashell) X11-kwin=$(pgrep -c -x kwin_x11)"
