#!/bin/bash
# Signed integrity manifest for the open-stack customizations.
set -u
BASE=/etc/open-stack
LIST=$BASE/integrity.list
SIG=$BASE/integrity.sig
KEY=$BASE/integrity.key
PUB=$BASE/integrity.pub

PATHS=(
  /opt/mesa-native/lib/aarch64-linux-gnu/libvulkan_powervr_mesa.so
  /opt/mesa-native/lib/aarch64-linux-gnu/libgallium-26.3.0-devel.so
  /opt/mesa-open/lib/aarch64-linux-gnu/libvulkan_powervr_mesa.so
  /usr/lib/xorg/modules/drivers/modesetting_drv.so
  /usr/local/bin/drm-capture
  /opt/fex-test/bin/FEX
  /opt/fex/bin/FEX
  /etc/binfmt.d/FEX-x86.conf
  /etc/binfmt.d/FEX-x86_64.conf
  /etc/systemd/system/crd-mirror-x0.service
  /etc/systemd/system/crd-mirror-x0-acct2.service
  /etc/systemd/system/crd-x0-watchdog.service
  /etc/systemd/system/crd-x0-watchdog.timer
  /etc/systemd/system/crd-audio-jon.service
  /etc/systemd/system/crd-audio-acct2.service
  /etc/systemd/system/open-stack-guard.service
  /usr/local/sbin/crd-x0-supervisor.sh
  /usr/local/sbin/crd-x0-watchdog.sh
  /usr/local/sbin/x0-cookie-sync.sh
  /usr/local/sbin/open-stack-guard.sh
  /usr/local/sbin/open-stack-integrity.sh
  /usr/local/sbin/crd-audio-jon.sh
  /usr/local/sbin/crd-audio-acct2.sh
  /usr/local/sbin/boot-session-check.sh
  /usr/local/sbin/cpu-mode.sh
  /etc/sysctl.d/90-crd-ipv4.conf
  /etc/systemd/system/open-stack-integrity.service
  /etc/systemd/system/open-stack-integrity.timer
  /etc/open-stack/integrity.pub
  /etc/chromium.d/60-use-gl-egl
)

build_list() {
  : > "$1"
  for p in "${PATHS[@]}"; do
    if [ -e "$p" ]; then
      printf '%s  %s\n' "$(sha256sum "$p" | awk '{print $1}')" "$p" >> "$1"
    else
      printf 'MISSING  %s\n' "$p" >> "$1"
    fi
  done
}

cmd=${1:-verify}
case "$cmd" in
  sign)
    build_list "$LIST"
    openssl dgst -sha256 -sign "$KEY" -out "$SIG" "$LIST"
    chmod 644 "$LIST" "$SIG"
    echo "signed $(wc -l < "$LIST") entries"
    ;;
  verify)
    tmp=$(mktemp); build_list "$tmp"
    rc=0
    if ! openssl dgst -sha256 -verify "$PUB" -signature "$SIG" "$LIST" >/dev/null 2>&1; then
      echo "SIGNATURE INVALID"; rc=1
    fi
    if ! diff -q "$LIST" "$tmp" >/dev/null; then
      echo "INTEGRITY MISMATCH:"
      diff "$LIST" "$tmp" | sed 's/^/  /'
      rc=1
    fi
    [ "$rc" -eq 0 ] && echo "integrity OK ($(wc -l < "$LIST") entries)"
    rm -f "$tmp"
    exit "$rc"
    ;;
  *) echo "usage: $0 sign|verify"; exit 2 ;;
esac
