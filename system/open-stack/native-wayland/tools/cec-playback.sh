#!/bin/sh
# Claims the HDMI-CEC playback logical address from the HDMI EDID.
for i in $(seq 1 50); do
  [ -e /dev/cec0 ] && [ -e /sys/class/drm/card0-HDMI-A-1/edid ] && break
  sleep 0.2
done
exec cec-ctl -d /dev/cec0 -e /sys/class/drm/card0-HDMI-A-1/edid --playback --osd-name "Cubie A7A"
