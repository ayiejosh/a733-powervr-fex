#!/bin/bash
# open-health-check.sh - PR13 objective 1: boot health check.
#   stage 1: verifies the chosen boot mode after graphical.target; on an open-boot failure it marks the
#   boot failed (power-loss-safe) and reboots (reboot-only fallback). Vendor boots stay log-only and are
#   never counted as failed open boots. Never switches modules/libraries itself.
#   --reset: clear consecutive failures and force-vendor flag (manual reset, mode file untouched).
#   --mark-failed REASON: used by wedge-guard; idempotent per boot id.
#   --status: show state + boot decision.
set -u
DRY=0; [ "${1:-}" = "--dry" ] && { DRY=1; set --; }
D=/var/lib/open-stack-health; L=/var/log/open-stack; STATE=$D/state; LOG=$L/health.log
BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown); TAG=open-health-check
log(){ logger -t "$TAG" -- "$*" 2>/dev/null || true; printf '%s %s boot=%s %s\n' "$(date -Is)" "$TAG" "$BOOT" "$*" >> "$LOG" 2>/dev/null || true; }
collect_failure_evidence(){ # collect_failure_evidence REASON - persistent session evidence before a fallback reboot
   EV=/home/radxa/open-perf/tasks/T-2026-11-03-daily/runs/obj2-open-0109/stage1/failures/$BOOT
   mkdir -p "$EV" 2>/dev/null || { EV=/var/lib/open-stack-health/failures/$BOOT; mkdir -p "$EV"; }
   log "collecting failure evidence in $EV (reason='$1')"
   journalctl -b --no-pager > "$EV/journal.log" 2>/dev/null || true
   dmesg > "$EV/dmesg.log" 2>/dev/null || true
   cp -f "$LOG" "$EV/health.log" 2>/dev/null || true
   cp -f /var/log/open-stack/boot.log "$EV/boot.log" 2>/dev/null || true
   cp -f $D/boot-decision "$EV/boot-decision" 2>/dev/null || true
   cp -f $D/boot-mode "$EV/boot-mode" 2>/dev/null || true
   cp -f $D/health-probe-$BOOT.out "$EV/health-probe.out" 2>/dev/null || true
   cp -f $D/health-probe-$BOOT.err "$EV/health-probe.err" 2>/dev/null || true
   echo "reason=$1" > "$EV/reason.txt"
   pp=$(pgrep -x plasmashell 2>/dev/null | head -1); pp=${pp:-$(pgrep -x kwin_wayland 2>/dev/null | head -1)}
   if [ -n "${pp:-}" ]; then
      u=$(stat -c %U /proc/$pp 2>/dev/null); u=${u:-radxa}
      tr '\0' '\n' < /proc/$pp/environ 2>/dev/null | grep -E '^(WAYLAND_DISPLAY|XDG_RUNTIME_DIR|XDG_SESSION_TYPE|VK_ICD_FILENAMES|PVR_I_WANT_A_BROKEN_VULKAN_DRIVER|LD_LIBRARY_PATH|LIBGL_DRIVERS_PATH|GALLIUM_DRIVER|MESA_LOADER_DRIVER_OVERRIDE)=' > "$EV/session-env.conf"
      printf '#!/bin/bash\nset -a; . %s; set +a\nexport XDG_SESSION_TYPE=wayland\nexec python3 /home/radxa/open-perf/tasks/T-2026-11-03-daily/assets/shot.py %s\n' "$EV/session-env.conf" "$EV/desktop.png" > "$EV/shot.sh"
      chmod 755 "$EV/shot.sh"
      runuser -u "$u" -- bash "$EV/shot.sh" > "$EV/shot.log" 2>&1 || true
      ss -xl 2>/dev/null | grep -c wayland > "$EV/wayland-sockets.txt" 2>/dev/null || true
   fi
}
field(){ sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -1; }
state_write(){ mkdir -p "$D"; tmp=$STATE.tmp.$$; { printf 'state=%s\nconsecutive_open_failures=%s\nforce_vendor=%s\nlast_check=%s\nboot_id=%s\nkernel=%s\n' "$1" "$2" "${3:-0}" "$(date -Is)" "$BOOT" "$(uname -r)"; } > "$tmp" && sync && mv -f "$tmp" "$STATE"; }
mark_failed(){
   reason=$1; fails=$(field consecutive_open_failures); fails=${fails:-0}
   last=$(field boot_id); st=$(field state)
   if [ "$st" = open-failed ] && [ "$last" = "$BOOT" ]; then log "already marked this boot (reason='$reason'); no double count"; return 0; fi
   state_write open-failed "$((fails + 1))" "$(field force_vendor)"; sync
   log "marked open-failed reason='$reason' consecutive_open_failures=$((fails + 1))"
}
case "${1:-check}" in
   --reset) state_write reset 0 0; log "manual reset: state=reset consecutive_open_failures=0 force_vendor=0"; exit 0;;
   --status) cat "$STATE" 2>/dev/null || echo "no state"; echo '--- boot-decision'; cat "$D/boot-decision" 2>/dev/null || echo none; exit 0;;
   --mark-failed) shift; mark_failed "${*:-unknown}"; exit 0;;
esac
mkdir -p "$L" "$D"
mode=$(cat $D/boot-mode 2>/dev/null || echo vendor); mode=${mode:-vendor}
chosen=$(sed -n 's/^chosen=//p' "$D/boot-decision" 2>/dev/null | head -1); chosen=${chosen:-vendor}
decision=$(sed -n 's/^decision=//p' "$D/boot-decision" 2>/dev/null | head -1)
dec_boot=$(sed -n 's/^boot_id=//p' "$D/boot-decision" 2>/dev/null | head -1)
if [ "$mode" = open ] && [ "$dec_boot" != "$BOOT" ]; then
   log "MISMATCH: boot-mode=open but boot-decision is stale (boot_id=${dec_boot:-none} != $BOOT); marking failed"
   [ "$(basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null)" = powervr ] || /usr/local/sbin/open-stack-libs.sh off 2>/dev/null || true
   mark_failed "stale selector decision on open-mode boot"
   if [ "$DRY" = 1 ]; then log "dry-run: stale selector decision"; exit 1; fi
   sync; sleep 2; systemctl reboot
   exit 0
fi
hook=$(sed -n 's/^hook=//p' "$D/boot-decision" 2>/dev/null | head -1)
fails=$(field consecutive_open_failures); fails=${fails:-0}
log "check start mode=${chosen} decision=${decision:-none} hook=${hook:-none} failures=$fails"
if [ "$mode" != open ]; then
   d=$(basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null)
   if [ "$d" != pvrsrvkm ]; then
      log "MISMATCH: boot-mode=vendor but bound=${d:-none}; marking failed and rebooting"
      mark_failed "vendor-mode boot bound $d"; sync; sleep 2; systemctl reboot; exit 0
   fi
   state_write vendor-fallback "$fails" "$(field force_vendor)"; log "decision: vendor-fallback (mode=vendor bound=pvrsrvkm); not counted as a failed open boot"; exit 0
fi
if [ "${decision:-}" != open ]; then
   log "decision: vendor-fallback (selector reported '${decision:-?}' - open module load failed and selector already loaded vendor; not counted again)"; exit 0
fi
for i in $(seq 1 60); do { pgrep -x kwin_wayland >/dev/null 2>&1 || pgrep -x kwin_x11 >/dev/null 2>&1; } && break; sleep 1; done
kw=$(pgrep -x kwin_wayland 2>/dev/null | head -1)
kx=$(pgrep -x kwin_x11 2>/dev/null | head -1)
if [ -n "$kw" ]; then session_type=wayland; elif [ -n "$kx" ]; then session_type=x11; else session_type=none; fi
# give plasmashell a bounded grace period (X11 session startup can be slower than the WM)
for i in $(seq 1 60); do pgrep -x plasmashell >/dev/null 2>&1 && break; sleep 1; done
if [ "${hook:-none}" = kill ]; then log "test hook: waiting for scheduled repeated kwin kill"; sleep 15
   stable=1; for i in $(seq 1 8); do { pgrep -x kwin_wayland >/dev/null 2>&1 || pgrep -x kwin_x11 >/dev/null 2>&1; } || stable=0; sleep 1; done
   [ "$stable" = 1 ] || fail="${fail:+$fail,}kwin_crash_unrecoverable"
   log "test hook: kwin stability over 8s = $stable"
fi
if [ "${hook:-none}" = wedge ]; then log "test hook: waiting 2s before checks (wedge injection scheduled later)"; sleep 2; fi
fail=""
d=$(basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null)
[ "$mode" = open ] || fail="${fail:+$fail,}boot-mode=$mode (expected open)"
[ "$d" = powervr ] || fail="${fail:+$fail,}bound_driver=$d (expected powervr)"
[ "$decision" = open ] || fail="${fail:+$fail,}selector-decision=${decision:-none}"
case "$session_type" in
   wayland) log "session check: wayland kwin_wayland=$kw" ;;
   x11)     log "session check: x11 kwin_x11=$kx" ;;
   *)       fail="${fail:+$fail,}no_desktop_session(kwin_wayland/kwin_x11)" ;;
esac
errs=$(dmesg 2>/dev/null | grep -iE 'Job timeout|pvr_cccb|mmu fault|CCCB overflow|CCB overflow|FWCCB.*reset|context reset' | grep -viE 'iommu|fault callback for|probe.*(defer|deferred)|EPROBE_DEFER' | wc -l)
# render smoke check: run eglinfo with the actual logged-in session environment and demand zink on PowerVR
pp=$(pgrep -x plasmashell 2>/dev/null | head -1)
if [ -z "$pp" ]; then
   fail="${fail:+$fail,}plasmashell_not_running"
else
   u=$(stat -c %U /proc/$pp 2>/dev/null); u=${u:-radxa}
   envf=$D/session-env-$BOOT.conf; probe=$D/health-probe-$BOOT.out; probeerr=$D/health-probe-$BOOT.err
   tr '\0' '\n' < /proc/$pp/environ 2>/dev/null | grep -E '^(WAYLAND_DISPLAY|XDG_RUNTIME_DIR|XDG_SESSION_TYPE|DISPLAY|XAUTHORITY|VK_ICD_FILENAMES|PVR_I_WANT_A_BROKEN_VULKAN_DRIVER|LD_LIBRARY_PATH|LIBGL_DRIVERS_PATH|GALLIUM_DRIVER|MESA_LOADER_DRIVER_OVERRIDE)=' > "$envf"
   if [ "$session_type" = x11 ]; then
      printf '#!/bin/bash\nset -a; . %s; set +a\nexport XDG_SESSION_TYPE=x11\nexport DISPLAY="${DISPLAY:-:0}"\nglxinfo -B 2>&1\necho "DRI3_COUNT=$(xdpyinfo 2>/dev/null | grep -c DRI3)"\n' "$envf" > $D/egl-probe.sh; chmod 755 $D/egl-probe.sh
   else
      printf '#!/bin/bash\nset -a; . %s; set +a\nexport XDG_SESSION_TYPE=wayland\nexec eglinfo -B\n' "$envf" > $D/egl-probe.sh; chmod 755 $D/egl-probe.sh
   fi
   runuser -u "$u" -- bash $D/egl-probe.sh > "$probe" 2> "$probeerr" || true
   renderer=$(sed -n 's/^OpenGL core profile renderer: //p' "$probe" | head -1)
   if [ "$session_type" = x11 ]; then
      renderer=$(sed -n 's/^ *Device: //p' "$probe" | head -1)
      direct=$(sed -n 's/^direct rendering: //p' "$probe" | head -1)
      dri3=$(sed -n 's/^DRI3_COUNT=//p' "$probe" | head -1); dri3=${dri3:-0}
      log "render probe user=$u type=x11 renderer='${renderer:-none}' direct='${direct:-none}' dri3=$dri3 env: $(tr '\n' ' ' < "$envf")"
      [ "$direct" = Yes ] || fail="${fail:+$fail,}glx_direct=${direct:-none}"
      [ "$dri3" != 0 ] || fail="${fail:+$fail,}dri3_absent"
      case "$renderer" in *zink*PowerVR*) log "render check ok: $renderer";; *) fail="${fail:+$fail,}renderer=${renderer:-none}";; esac
   else
      log "render probe user=$u type=wayland renderer='${renderer:-none}' env: $(tr '\n' ' ' < "$envf")"
      case "$renderer" in *zink*PowerVR*) log "render check ok: $renderer";; *) fail="${fail:+$fail,}renderer=${renderer:-none}";; esac
   fi
   [ -s "$probeerr" ] && log "render probe stderr: $(tr '\n' ' ' < "$probeerr" | cut -c1-300)"
fi
# vkCreateInstance journal failures are a Wayland-session signal (zink->Vulkan); the X11 branch
# already verifies GLX/zink/DRI3 explicitly and other apps may log transient attempts.
if [ "$session_type" = wayland ]; then
   vkerr=$(journalctl -b --no-pager 2>/dev/null | grep -c 'vkCreateInstance failed' || true)
   [ "$vkerr" = 0 ] || fail="${fail:+$fail,}vkCreateInstance_failed=$vkerr"
fi
[ "$errs" = 0 ] || fail="${fail:+$fail,}kernel_gpu_errors=$errs"
if [ -z "$fail" ]; then
   if [ "$DRY" = 1 ]; then log "dry-run: open-success session=$session_type (bound=powervr, gpu_errors=0) renderer=${renderer:-none}"; exit 0; fi
   state_write open-success 0 0; log "decision: open-success session=$session_type (bound=powervr, desktop up, gpu_errors=0) renderer=${renderer:-none}"; exit 0
fi
if [ "$DRY" = 1 ]; then log "dry-run: open-failed ($fail)"; exit 1; fi
mark_failed "$fail"; collect_failure_evidence "$fail"
if [ -f "$D/no-reboot-test" ]; then
   log "decision: open-failed ($fail) -> reboot suppressed by $D/no-reboot-test (matrix test safety); leaving board up"
   exit 1
fi
log "decision: open-failed ($fail) -> reboot-only fallback"; sync; sleep 2; systemctl reboot
