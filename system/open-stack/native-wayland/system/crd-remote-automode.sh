#!/bin/bash
# Switches X11 to a low mode while CRD clients are connected, restores native when all leave.
LOW=1024x768
NATIVE=1280x1024
export DISPLAY=:0 XAUTHORITY=/home/radxa/.Xauthority
STATE=/run/crd-remote-clients
echo 0 > "$STATE"
set_mode() { xrandr --output HDMI-1 --mode "$1" 2>/dev/null; logger -t crd-automode "mode -> $1"; }
count() { cat "$STATE" 2>/dev/null || echo 0; }
journalctl -f -n0 -u crd-mirror-x0 -u crd-mirror-x0-acct2 --no-pager 2>/dev/null |
while read -r line; do
  case "$line" in
    *"Client connected:"*)
      n=$(( $(count) + 1 )); echo "$n" > "$STATE"
      [ "$n" -eq 1 ] && set_mode "$LOW" ;;
    *"Client disconnected:"*)
      n=$(( $(count) - 1 )); [ "$n" -lt 0 ] && n=0; echo "$n" > "$STATE"
      [ "$n" -eq 0 ] && set_mode "$NATIVE" ;;
  esac
done
