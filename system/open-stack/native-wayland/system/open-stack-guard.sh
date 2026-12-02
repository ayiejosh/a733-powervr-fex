#!/bin/bash
# Boot guard: verify the open GPU stack, fall back to software GL if it is missing.
FLAG=/run/open-stack-guard.done
DROPIN=/etc/systemd/system/display-manager.service.d/zz-software-gl.conf
GPU=/sys/bus/platform/devices/1800000.gpu/driver
log() { logger -t open-stack-guard "$*"; }
MODE=$(cat /var/lib/open-stack-health/boot-mode 2>/dev/null || echo open)
if [ "$MODE" = vendor ]; then log "vendor boot mode selected; skipping open-GPU fallback"; exit 0; fi
if [ -e /dev/dri/card1 ] && [ -e "$GPU" ] && [ "$(basename "$(readlink -f "$GPU")")" = powervr ]; then
  log "open GPU OK (card1/powervr); removing any software-GL fallback"
  if [ -e "$DROPIN" ]; then
    RESTART_ON_REMOVE=1
  fi
  rm -f "$DROPIN"
  rm -f /run/open-stack-software-gl
  if [ "${RESTART_ON_REMOVE:-0}" = 1 ]; then
    log "software-GL drop-in removed; restarting display-manager to restore zink"
    systemctl restart display-manager
  fi
  exit 0
fi
log "open GPU missing (card1 or powervr driver); enabling software GL fallback"
mkdir -p /etc/systemd/system/display-manager.service.d
cat > "$DROPIN" <<'CONF'
[Service]
Environment=LIBGL_ALWAYS_SOFTWARE=1
Environment=GALLIUM_DRIVER=llvmpipe
CONF
touch /run/open-stack-software-gl
systemctl daemon-reload
systemctl restart display-manager
