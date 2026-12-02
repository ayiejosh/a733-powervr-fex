#!/bin/bash
# Feeds CRD acct2 audio pipe from the HDMI sink monitor.
FIFO=/home/radxa/crd-rootfs/home/crd/audio_fifo_acct2
[ -p "$FIFO" ] || { rm -f "$FIFO"; mkfifo -m 600 "$FIFO"; }
exec pw-cat --record --target alsa_output.platform-soc_3000000_i2s3_mach.HDMI__HDMI0__sink --rate 48000 --channels 2 --format s16 --raw - > "$FIFO"
