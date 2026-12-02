#!/bin/sh
# Toggle HDR and wide color gamut on the HDMI Wayland output.
OUT=HDMI-A-1
case "${1:-status}" in
  on)  exec kscreen-doctor "output.$OUT.hdr.enable" "output.$OUT.wcg.enable" ;;
  off) exec kscreen-doctor "output.$OUT.hdr.disable" "output.$OUT.wcg.disable" ;;
  status) exec kscreen-doctor -o ;;
  *) echo "usage: $0 on|off|status" >&2; exit 2 ;;
esac
