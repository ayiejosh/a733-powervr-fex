#!/bin/bash
AUTH=/home/radxa/wayland-x11-bridge/run/xauth7
for _i in $(seq 1 100); do [ -f "$AUTH" ] && DISPLAY=:7 XAUTHORITY="$AUTH" xdpyinfo >/dev/null 2>&1 && break; sleep 0.2; done
su -s /bin/sh radxa -c "XCURSOR_PATH=/usr/share/icons DISPLAY=:7 XAUTHORITY=$AUTH /usr/local/bin/setcursor :7" 2>/dev/null || true
