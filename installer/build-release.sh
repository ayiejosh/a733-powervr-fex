#!/usr/bin/env bash
# Build an installer release tarball around an installed or supplied payload.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
OUT="${OUT:-$HERE/dist}"
FROM_SYSTEM=1

usage() {
  cat <<'EOF'
Usage: installer/build-release.sh [--version X] [--out DIR]
Builds dist/a733-installer-<version>.tar.gz and its .sha256 from this
installed open stack. Run from the repo checkout on a working A733.

The payload is snapshotted into payload/rootfs; binaries are never
committed to git. Requires the current kernel's headers and open module.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:?}"; shift 2 ;;
    --version=*) VERSION="${1#*=}"; shift ;;
    --out) OUT="${2:?}"; shift 2 ;;
    --out=*) OUT="${1#*=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done
case "$VERSION" in
  *[!A-Za-z0-9._-]*|'') echo "invalid version: $VERSION" >&2; exit 1 ;;
esac

KVER="$(uname -r)"
ARCH="$(uname -m)"
BOARD="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)"
[ "$ARCH" = aarch64 ] || { echo "build must run on AArch64" >&2; exit 1; }
case "$BOARD" in *Cubie*A7A*|*Cubie*A7S*|*Cubie*A7Z*) ;; *)
  echo "unsupported board: ${BOARD:-unknown}" >&2; exit 1 ;;
esac
[ -e "/lib/modules/$KVER/extra/powervr/powervr.ko" ] ||
  { echo "open module missing for $KVER" >&2; exit 1; }
[ -d /opt/mesa-open ] && [ -d /opt/mesa-native ] ||
  { echo "open Mesa installs missing under /opt" >&2; exit 1; }

STAGE="$OUT/a733-installer-$VERSION"
PAYLOAD="$STAGE/payload"
ROOTFS="$PAYLOAD/rootfs"
rm -rf "$STAGE"
mkdir -p "$ROOTFS" "$STAGE/docs"

cp -a "$HERE/installer/install.sh" "$STAGE/install.sh"
cp -a "$HERE/installer/README.md" "$STAGE/README.md"
cp -a "$HERE/README.md" "$STAGE/PROJECT-README.md"
cp -a "$HERE/docs/." "$STAGE/docs/"

copy_rel() {
  local rel="$1" src="/$1" dst="$ROOTFS/$1"
  [ -e "$src" ] || { echo "missing source: $src" >&2; exit 1; }
  mkdir -p "$(dirname "$dst")"
  cp -a --no-preserve=ownership "$src" "$dst"
}

for rel in \
  "lib/modules/$KVER/extra/powervr" \
  lib/firmware/powervr \
  opt/mesa-open \
  opt/mesa-native \
  usr/local/bin/startplasma-native \
  usr/local/sbin/open-driver-select.sh \
  usr/local/sbin/open-stack-libs.sh \
  usr/local/sbin/open-stack-guard.sh \
  usr/local/sbin/fan-curve.sh \
  usr/local/sbin/cpu-mode.sh \
  usr/local/sbin/cpu-boost.py \
  usr/local/sbin/irq-affinity.sh \
  usr/share/wayland-sessions/plasma-native.desktop \
  etc/modprobe.d/open-boot.conf \
  etc/modprobe.d/powervr-perf.conf \
  etc/udev/rules.d/60-a733-drm-systemd.rules \
  etc/systemd/system/open-driver-select.service \
  etc/systemd/system/open-stack-guard.service \
  etc/systemd/system/mesa-open-boot-check.service \
  etc/systemd/system/fan-curve.service \
  etc/systemd/system/cpu-mode.service \
  etc/systemd/system/cpu-boost.service \
  etc/systemd/system/cpu-boost.service.d/10-idle-profile.conf \
  etc/systemd/system/irq-affinity.service \
  etc/systemd/system/display-manager.service.d/30-a733-drm-device.conf; do
  copy_rel "$rel"
done

if grep -R -I -n '/home/radxa' "$ROOTFS" >/dev/null 2>&1; then
  echo "payload contains a hardcoded /home/radxa path; aborting" >&2
  grep -R -I -n '/home/radxa' "$ROOTFS" >&2 || true
  exit 1
fi
if find "$ROOTFS" -type f \( -name 'libVK_IMG*' -o -name 'libGLESv2_PVR*' \) | grep -q .; then
  echo "payload contains vendor PowerVR userspace; aborting" >&2
  exit 1
fi
if find "$ROOTFS" -type f \( -name '*.img' -o -name '*.deb' \) | grep -q .; then
  echo "payload contains image/package artifacts; aborting" >&2
  exit 1
fi

cat > "$PAYLOAD/payload.conf" <<EOF
FORMAT=1
KERNEL=$KVER
ARCH=$ARCH
BOARD=$BOARD
VERSION=$VERSION
EOF
(cd "$ROOTFS" && find . \( -type f -o -type l \) -printf '%P\n' | sort) > "$PAYLOAD/files.list"
(cd "$ROOTFS" && find . \( -type f -o -type l \) -printf '%P\n' | wc -l) > "$PAYLOAD/file-count"

tar --sort=name --mtime='UTC 2026-01-01' --owner=0 --group=0 --numeric-owner \
  -C "$OUT" -czf "$OUT/a733-installer-$VERSION.tar.gz" "a733-installer-$VERSION"
( cd "$OUT" && sha256sum "a733-installer-$VERSION.tar.gz" \
  > "a733-installer-$VERSION.tar.gz.sha256" )
echo "built $OUT/a733-installer-$VERSION.tar.gz"
echo "files: $(cat "$PAYLOAD/file-count")"
