#!/bin/bash
# open-boot-select.sh - PR13 objective 1 stage 1: choose and load the GPU driver before the display
# manager according to /var/lib/open-stack-health/boot-mode (vendor|open). Explicit modprobe; on
# failure falls back to the other module and marks the boot failed - never a GPU-less desktop.
set -u
D=/var/lib/open-stack-health; L=/var/log/open-stack; DEC=$D/boot-decision; LOG=$L/boot.log
BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown); TAG=open-boot-select
log(){ logger -t "$TAG" -- "$*" 2>/dev/null || true; printf '%s %s boot=%s %s\n' "$(date -Is)" "$TAG" "$BOOT" "$*" >> "$LOG" 2>/dev/null || true; }
DEC_WRITTEN=0; CHOSEN=""; DECISION=""
write_decision(){ [ "$DEC_WRITTEN" = 1 ] && return 0; DEC_WRITTEN=1
  mode=$(cat $D/boot-mode 2>/dev/null || echo vendor); fails=$(field consecutive_open_failures); fails=${fails:-0}
  bound=$(basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null)
  printf 'boot_id=%s\nmode=%s\nchosen=%s\ndecision=%s\nfails_before=%s\nbound=%s\nhook=%s\ntime=%s\n' \
     "$BOOT" "$mode" "${CHOSEN:-?}" "${DECISION:-fail-safe-unknown}" "$fails" "$bound" "${hook:-none}" "$(date -Is)" > $DEC.tmp && sync && mv -f $DEC.tmp $DEC; }
# fail-safe: if the selector dies or is killed early, never let the module autoload race decide.
failsafe(){ rc=$?; [ "$DEC_WRITTEN" = 1 ] && return 0
   log "FAIL-SAFE: selector ending early rc=$rc decision='${DECISION:-unset}' - forcing vendor driver"
   /usr/local/sbin/open-stack-libs.sh off 2>/dev/null || true
   modprobe pvrsrvkm 2>>$LOG || true
   /usr/local/sbin/open-health-check.sh --mark-failed "selector fail-safe rc=$rc" >/dev/null 2>&1 || true
   CHOSEN=${CHOSEN:-open}; DECISION=fail-safe-vendor; write_decision; }
trap failsafe EXIT
trap 'log "TERM/INT received"; exit 143' TERM INT
field(){ sed -n "s/^$1=//p" "$D/state" 2>/dev/null | head -1; }
drv(){ basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null; }
load_module(){ # load_module NAME: fully swap drivers - unload the bound one, wait for unbind, load, verify bind
   m=$1; cur=$(drv)
   if [ "$cur" = "$m" ]; then log "driver $m already bound"; return 0; fi
   if [ -n "$cur" ]; then
      log "unloading bound driver $cur"
      modprobe -r "$cur" 2>>$LOG || { log "modprobe -r $cur FAILED"; return 1; }
      for i in $(seq 1 50); do [ -z "$(drv)" ] && break; sleep 0.2; done
      [ -z "$(drv)" ] || { log "device still bound to $(drv) after unload"; return 1; }
   fi
   modprobe "$m" 2>>$LOG || { log "modprobe $m FAILED"; return 1; }
   for i in $(seq 1 50); do [ "$(drv)" = "$m" ] && break; sleep 0.2; done
   [ "$(drv)" = "$m" ] || { log "$m did not bind (bound=$(drv))"; return 1; }
   log "driver $m bound"; return 0
}
mkdir -p "$D" "$L"
mode=$(cat $D/boot-mode 2>/dev/null || echo vendor); mode=${mode:-vendor}
fails=$(field consecutive_open_failures); fails=${fails:-0}
force=$(field force_vendor); force=${force:-0}
forced_fail=0
if [ -e $D/test-fail-open-module ]; then
   n=$(cat $D/test-fail-open-module 2>/dev/null || echo 1); case "$n" in ''|*[!0-9]*) n=1;; esac
   [ "$n" -gt 0 ] && { forced_fail=1; n=$((n - 1)); if [ "$n" -gt 0 ]; then echo "$n" > $D/test-fail-open-module; else rm -f $D/test-fail-open-module; fi; }
fi
chosen=vendor
[ "$mode" = open ] && [ "$fails" -lt 2 ] && [ "$force" != 1 ] && chosen=open
log "boot-mode=$mode failures=$fails force_vendor=$force test-fail=$forced_fail chosen=$chosen"
decision=$chosen
hook=none
if [ "$chosen" = open ]; then
   if [ "$forced_fail" = 1 ]; then log "test hook: forced powervr modprobe failure"; fi
   if [ "$forced_fail" = 0 ] && load_module powervr; then
      /usr/local/sbin/open-stack-libs.sh on 2>>$LOG || true
      if [ -x /usr/local/sbin/pvr-wedge-guard.sh ] && ! systemctl is-active --quiet pvr-wedge-guard 2>/dev/null; then
         systemd-run --no-block --quiet --unit=pvr-wedge-guard --collect /usr/local/sbin/pvr-wedge-guard.sh >/dev/null 2>&1 || true
      fi
      if [ -e $D/test-kill-kwin ]; then
         n=$(cat $D/test-kill-kwin 2>/dev/null || echo 1); case "$n" in ''|*[!0-9]*) n=1;; esac
         if [ "$n" -gt 0 ]; then
            n=$((n - 1)); if [ "$n" -gt 0 ]; then echo "$n" > $D/test-kill-kwin; else rm -f $D/test-kill-kwin; fi
            systemd-run --no-block --quiet --collect --on-active=8 --unit=open-test-kwin-crash /bin/sh -c 'for i in $(seq 1 45); do pkill -9 -x kwin_wayland; pkill -9 -x plasmashell; sleep 1; done' >/dev/null 2>&1 || true
            hook=kill; log "test hook: scheduled kwin_wayland kill in 12s (remain=$n)"
         fi
      fi
      if [ -e $D/test-wedge ]; then
         n=$(cat $D/test-wedge 2>/dev/null || echo 1); case "$n" in ''|*[!0-9]*) n=1;; esac
         if [ "$n" -gt 0 ]; then
            n=$((n - 1)); if [ "$n" -gt 0 ]; then echo "$n" > $D/test-wedge; else rm -f $D/test-wedge; fi
            systemd-run --no-block --quiet --collect --on-active=4 --unit=open-test-wedge /bin/sh -c 'for i in 1 2 3 4 5; do echo "powervr test: Job timeout" > /dev/kmsg; done' >/dev/null 2>&1 || true
            hook=wedge; log "test hook: scheduled 5 fake powervr job timeouts (remain=$n)"
         fi
      fi
   else
      decision=open-load-failed-vendor
      /usr/local/sbin/open-health-check.sh --mark-failed "modprobe powervr failed" >/dev/null 2>&1 || true
      EV=/home/radxa/open-perf/tasks/T-2026-11-03-daily/runs/obj2-open-0109/stage1/failures/$BOOT
      mkdir -p "$EV" 2>/dev/null && { journalctl -b --no-pager > "$EV/journal.log" 2>/dev/null || true; dmesg > "$EV/dmesg.log" 2>/dev/null || true; cp -f "$D/boot-mode" "$EV/boot-mode" 2>/dev/null || true; cp -f "$D/state" "$EV/state" 2>/dev/null || true; cp -f "$LOG" "$EV/boot.log" 2>/dev/null || true; echo "reason=forced/modprobe powervr failure (selector fallback)" > "$EV/reason.txt"; }
      modprobe pvrsrvkm 2>>$LOG || true
      /usr/local/sbin/open-stack-libs.sh off 2>/dev/null || true
   fi
else
   if ! load_module pvrsrvkm; then log "FATAL: vendor driver load failed (bound=$(drv)) - no desktop expected"; fi
   /usr/local/sbin/open-stack-libs.sh off 2>/dev/null || true
fi
# SDDM session selection: open boot must start the Plasma Wayland session (plasma-zink), the vendor
# default stays plasmax11 (X11) from /etc/sddm.conf.d/autologin.conf. Drop the remembered session state
# so the config rather than a stale last-session wins.
if [ "$chosen" = open ] && [ "$decision" = open ]; then
   mkdir -p /etc/sddm.conf.d
   printf '[Autologin]\nSession=plasma-zink\n' > /etc/sddm.conf.d/zz-open-boot.conf
else
   rm -f /etc/sddm.conf.d/zz-open-boot.conf
fi
rm -f /var/lib/sddm/state.conf 2>/dev/null || true
log "sddm session: $(sed -n 's/^Session=//p' /etc/sddm.conf.d/zz-open-boot.conf 2>/dev/null || echo vendor-default-plasmax11)"
CHOSEN=$chosen; DECISION=$decision; write_decision
log "decision=$decision bound=$(basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null)"
