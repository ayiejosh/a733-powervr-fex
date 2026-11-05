#!/bin/bash
# pvr-wedge-guard.sh - reboot-only recovery for a wedged open powervr GPU (PR13 obj1).
# Reads the kernel log from /dev/kmsg; on the first CCCB overflow warning or the 5th GPU job timeout it
# marks the boot failed (open-health-check --mark-failed, idempotent per boot) and reboots through sysrq.
# Stage 1 only starts it for an open boot (open-boot-select.sh); the vendor driver prints neither message.
log=/var/log/open-stack/boot.log
n=0
while read -r line; do
   case "$line" in
      *"pvr_cccb.c:178"*) trip="CCCB overflow warning" ;;
      *"powervr"*"Job timeout"*) n=$((n + 1)); [ $n -ge 5 ] && trip="$n GPU job timeouts" || continue ;;
      *) continue ;;
   esac
   echo "$(date -Is) pvr-wedge-guard: $trip -> mark failed, sysrq sync/remount-ro/reboot" >> $log
   /usr/local/sbin/open-health-check.sh --mark-failed "wedge-guard: $trip" >/dev/null 2>&1 || true
   boot=$(cat /proc/sys/kernel/random/boot_id)
   EV=/home/radxa/open-perf/tasks/T-2026-11-03-daily/runs/obj2-open-0109/stage1/failures/$boot
   mkdir -p "$EV" 2>/dev/null && { journalctl -b --no-pager > "$EV/journal.log" 2>/dev/null || true; dmesg > "$EV/dmesg.log" 2>/dev/null || true; cp -f /var/lib/open-stack-health/state "$EV/state" 2>/dev/null || true; cp -f /var/lib/open-stack-health/boot-decision "$EV/boot-decision" 2>/dev/null || true; echo "reason=wedge-guard: $trip" > "$EV/reason.txt"; }
   sync &
   echo 1 > /proc/sys/kernel/sysrq
   echo s > /proc/sysrq-trigger; sleep 3
   echo u > /proc/sysrq-trigger; sleep 2
   echo b > /proc/sysrq-trigger
done < /dev/kmsg
