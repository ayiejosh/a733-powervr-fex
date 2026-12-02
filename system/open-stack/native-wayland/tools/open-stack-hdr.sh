#!/bin/sh
# Toggle HDR/WCG; HDR uses 1024x768 to hold 60 fps, SDR restores 1280x1024.
OUT=HDMI-A-1
case "${1:-status}" in
  on)  exec kscreen-doctor "output.$OUT.mode.1024x768@60" "output.$OUT.hdr.enable" "output.$OUT.wcg.enable" ;;
  off) exec kscreen-doctor "output.$OUT.hdr.disable" "output.$OUT.wcg.disable" "output.$OUT.mode.1280x1024@60" ;;
  status) exec kscreen-doctor -o ;;
  *) echo "usage: $0 on|off|status" >&2; exit 2 ;;
esac
