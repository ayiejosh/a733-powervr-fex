#!/bin/bash
# Feeds the HDMI sink monitor as raw s16le/48k/stereo into CRD's audio pipe.
FIFO=/home/radxa/crd-rootfs/home/crd/audio_fifo
[ -p "$FIFO" ] || { rm -f "$FIFO"; mkfifo -m 600 "$FIFO"; }
exec pw-cat --record --target 53 --rate 48000 --channels 2 --format s16 --raw - > "$FIFO"
