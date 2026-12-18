#!/bin/sh
# Pin latency-critical IRQs away from CPU0 and keep constant samplers on little cores.
# CPU0 carried 5.8M GPU interrupts under the open driver (IRQ name "gpu") and 7M
# sunxi-gpadc interrupts because this one-shot unit ran before those IRQs existed.
# Re-applied every boot (IRQ numbers change), so this runs from a systemd unit.
set -u
set_irq() {
  name="$1"; cpu="$2"
  for n in $(awk -F: -v pat="$name" '$0 ~ pat {gsub(/[^0-9]/, "", $1); print $1}' /proc/interrupts); do
    [ -n "$n" ] || continue
    [ -w "/proc/irq/$n/smp_affinity_list" ] || continue
    if echo "$cpu" > "/proc/irq/$n/smp_affinity_list" 2>/dev/null; then
      echo "irq $n ($name) -> cpu $cpu"
    fi
  done
}
set_irq gpu 6           # GPU under the open powervr driver
set_irq pvrsrvkm 6      # GPU under the vendor driver
set_irq ufshcd 7        # UFS storage: bursty I/O, benefits from a big core
set_irq sunxi-gpadc 2   # constant ADC sampling: keep off CPU0 and off the big cores
set_irq tcon3 3         # display controller
