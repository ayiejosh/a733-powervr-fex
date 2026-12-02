#!/bin/bash
# Post-boot guard: give the Wayland session 90 s to come up, otherwise switch to X11.
LOG=/var/log/open-stack/boot-session-check.log
mkdir -p /var/log/open-stack
say(){ echo "$(date -Is) $*" >> "$LOG"; }
for _i in $(seq 1 20); do
  pgrep -x kwin_wayland >/dev/null && pgrep -x plasmashell >/dev/null && break
  pgrep -x kwin_x11 >/dev/null && pgrep -x plasmashell >/dev/null && break
  sleep 1
done
if pgrep -x kwin_wayland >/dev/null && pgrep -x plasmashell >/dev/null; then
  say "wayland session ok (kwin_wayland+plasmashell)"
  exit 0
fi
if pgrep -x kwin_x11 >/dev/null && pgrep -x plasmashell >/dev/null; then
  say "x11 session ok (kwin_x11+plasmashell)"
  exit 0
fi
say "wayland session missing after 90s - falling back to X11"
/usr/local/sbin/session-x11.sh >> "$LOG" 2>&1
