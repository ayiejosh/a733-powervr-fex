#!/bin/bash
# open-boot-revert.sh - exact revert of PR13 objective 1 stage 1 boot selection.
# Removes the boot-selection units/scripts and the modprobe blacklist; leaves /opt/mesa-open, Mesa,
# the bootloader and the display manager untouched. Accepts staged or fully installed setups.
set -u
systemctl disable --now open-boot-select.service 2>/dev/null || true
systemctl disable --now open-health-check.service 2>/dev/null || true
systemctl stop pvr-wedge-guard.service 2>/dev/null || true
rm -f /etc/systemd/system/open-boot-select.service /etc/systemd/system/open-health-check.service \
      /usr/local/sbin/open-boot-select.sh /usr/local/sbin/open-health-check.sh /usr/local/sbin/pvr-wedge-guard.sh \
      /etc/modprobe.d/open-boot.conf
systemctl daemon-reload || true
echo "reverted: stage-1 units, scripts and modprobe blacklist removed; vendor pvrsrvkm autoload path is the boot default again"
echo "state/log evidence kept under /var/lib/open-stack-health and /var/log/open-stack (remove with rm -rf if desired)"
