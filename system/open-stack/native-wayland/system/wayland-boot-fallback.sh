#!/bin/bash
# If the Wayland session did not start, switch autologin back to X11 and retry.
sleep 40
pgrep -x kwin_wayland >/dev/null && pgrep -x plasmashell >/dev/null && exit 0
logger -t wayland-fallback "no Wayland session after 40s; restoring X11 autologin"
sed -i 's/^Session=.*/Session=plasmax11/' /etc/sddm.conf.d/autologin.conf
sed -i 's/^DisplayServer=.*/DisplayServer=x11/' /etc/sddm.conf
systemctl restart display-manager
