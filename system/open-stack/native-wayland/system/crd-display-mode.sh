#!/bin/bash
# Selects the X11 mode for remote sessions: low (1024x768) or native (1280x1024).
export DISPLAY=:0 XAUTHORITY=/home/radxa/.Xauthority
case "${1:-}" in
  low) xrandr --output HDMI-1 --mode 1024x768 ;;
  native) xrandr --output HDMI-1 --mode 1280x1024 ;;
  *) echo "usage: $0 low|native"; exit 1 ;;
esac
