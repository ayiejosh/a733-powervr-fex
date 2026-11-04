#!/bin/bash
# open-health-check.sh - PR13 objective 1, STAGE 0: boot health check, LOG-ONLY.
#
# Runs once at boot after the display manager. It performs the open-stack health checks in order and
# records the result; stage 0 NEVER reboots, NEVER switches kernel modules, NEVER enables/disables the
# open Mesa libraries. On the vendor desktop it is harmless: it records "vendor-fallback" and stops.
#
# Check order (deliberate): DRM/module precheck FIRST (bound driver, module identity, kernel GPU
# errors), GL/EGL check only after that, so a broken open-Mesa library is logged as a Mesa problem and
# not as a driver failure.
#
# State file is power-loss safe: written to a temp file, synced, then renamed over the old state.
# States: open-success, open-failed, vendor-fallback (a vendor boot is NOT counted as a failed open
# boot). Manual reset: `sudo /usr/local/sbin/open-health-check.sh --reset` (also `--status`).
#
# Test mode: OPEN_HEALTH_TEST_FAIL=driver|gl forces the corresponding check to fail and only logs /
# marks the state (no fallback, no reboot), used to verify stage 0.
set -u

STATE_DIR=/var/lib/open-stack-health
LOG_DIR=/var/log/open-stack
STATE=$STATE_DIR/state
LOG=$LOG_DIR/health.log
TAG=open-health-check
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)

log() { logger -t "$TAG" -- "$*" 2>/dev/null || true; printf '%s %s boot=%s %s\n' "$(date -Is)" "$TAG" "$BOOT_ID" "$*" >> "$LOG" 2>/dev/null || true; }
drv() { basename "$(readlink /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null; }
fails_now() { [ -f "$STATE" ] && sed -n 's/^consecutive_open_failures=//p' "$STATE" | head -1 || echo 0; }
state_write() { # state fails
   mkdir -p "$STATE_DIR"
   tmp=$STATE.tmp.$$
   { printf 'state=%s\nconsecutive_open_failures=%s\nlast_check=%s\nboot_id=%s\nkernel=%s\n' \
        "$1" "$2" "$(date -Is)" "$BOOT_ID" "$(uname -r)"; } > "$tmp" && sync && mv -f "$tmp" "$STATE"
}

case "${1:-check}" in
   --reset)
      state_write reset 0
      log "manual reset: state=reset consecutive_open_failures=0"
      exit 0 ;;
   --status)
      cat "$STATE" 2>/dev/null || echo "no state file ($STATE)"
      exit 0 ;;
esac

mkdir -p "$LOG_DIR" "$STATE_DIR"
fails=$(fails_now); fails=${fails:-0}
log "check start (stage0 log-only; test-mode=${OPEN_HEALTH_TEST_FAIL:-none})"

# --- check 1: DRM/module precheck (must be first) ---
d=$(drv)
log "check1_driver: bound=${d:-none}"
if [ "${OPEN_HEALTH_TEST_FAIL:-}" = "driver" ]; then
   state_write open-failed $((fails + 1))
   log "check1_driver: TEST-MODE forced failure; decision: open-failed (stage0: no fallback, no reboot) consecutive_open_failures=$((fails + 1))"
   exit 0
fi
if [ "$d" != powervr ]; then
   state_write vendor-fallback 0
   log "decision: vendor-fallback (driver=${d:-none}); not counted as a failed open boot; no open checks run"
   exit 0
fi

# --- check 2: module identity ---
ko=/lib/modules/$(uname -r)/extra/powervr/powervr.ko
vermagic=$(cat /sys/module/powervr/vermagic 2>/dev/null || echo unknown)
refcnt=$(cat /sys/module/powervr/refcnt 2>/dev/null || echo '?')
if [ -f "$ko" ]; then kosha=$(sha256sum "$ko" | cut -d' ' -f1); else kosha=missing; fi
log "check2_module: vermagic='$vermagic' refcnt=$refcnt ko=$ko sha256=$kosha"

# --- check 3: kernel GPU errors (dmesg is separate from GL so driver faults are distinguishable) ---
errs=$(dmesg 2>/dev/null | grep -ciE 'Job timeout|pvr_cccb|mmu fault|CCCB overflow|CCB overflow|FWCCB.*reset|context reset' || true)
log "check3_kernel_gpu_errors: count=$errs"

# --- check 4: GL/EGL precheck (only now; a broken open Mesa lib is a Mesa problem, not a driver one) ---
glok=0; glrenderer=missing
if [ "${OPEN_HEALTH_TEST_FAIL:-}" = gl ]; then
   log "check4_gl: TEST-MODE forced failure"
else
   glout=$(eglinfo -B 2>/dev/null || true)
   glrenderer=$(printf '%s\n' "$glout" | sed -n 's/^OpenGL core profile renderer: //p' | head -1)
   [ -n "$glrenderer" ] || glrenderer=missing
   printf '%s' "$glrenderer" | grep -qi zink && glok=1
fi
log "check4_gl: renderer='$glrenderer' zink_ok=$glok"

# --- decision (stage 0: record only) ---
if [ "$glok" = 1 ] && [ "$errs" = 0 ] && printf '%s' "$vermagic" | grep -q "$(uname -r)"; then
   state_write open-success 0
   log "decision: open-success consecutive_open_failures=0"
else
   state_write open-failed $((fails + 1))
   log "decision: open-failed (stage0: log/mark only, NO fallback, NO reboot) consecutive_open_failures=$((fails + 1))"
fi
log "check end"
