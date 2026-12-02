#!/bin/bash
AUTH=/home/radxa/wayland-x11-bridge/run/xauth7
while :; do
  if [ -f "$AUTH" ]; then
    su -s /bin/sh radxa -c "XCURSOR_PATH=/usr/share/icons DISPLAY=:7 XAUTHORITY=$AUTH /usr/local/bin/setcursor-custom :7" >/dev/null 2>&1 || true
  fi
  sleep 2
done
