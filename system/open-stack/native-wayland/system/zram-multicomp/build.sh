#!/bin/sh
# Builds zram.ko with MULTI_COMP/WRITEBACK/ACTIME for the running kernel.
set -e
d=$(cd "$(dirname "$0")" && pwd)
make -C "/lib/modules/$(uname -r)/build" M="$d" modules
install -Dm644 "$d/zram.ko" "/lib/modules/$(uname -r)/updates/zram.ko"
depmod -a
