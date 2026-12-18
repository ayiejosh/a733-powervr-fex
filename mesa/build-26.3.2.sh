#!/bin/bash
# Build Mesa 26.3.2 stable with the local A733 open-driver port series.
#   mesa/build-26.3.2.sh [--install]
# Env: MESA_SRC (clone dir), MESA_WORK (patched worktree), MESA_PREFIX, JOBS.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG=mesa-26.3.2
WORK="${MESA_WORK:-/home/radxa/mesa-2632-port}"
PREFIX="${MESA_PREFIX:-/opt/mesa-native}"
JOBS="${JOBS:-$(nproc)}"
DO_INSTALL=0
[ "${1:-}" = "--install" ] && DO_INSTALL=1
[ "${1:-}" = "--help" ] && { echo "usage: $0 [--install] (MESA_WORK, MESA_PREFIX, JOBS)"; exit 0; }

if [ ! -d "$WORK/.git" ]; then
  git clone --depth 1 --branch "$TAG" https://gitlab.freedesktop.org/mesa/mesa.git "$WORK"
  git -C "$WORK" am "$HERE/mesa-26.3.2-open-driver-all.patch"
fi
cd "$WORK"
# Stable 26.3.2 bundles wayland-protocols 1.49 which this host's older
# wayland-scanner (1.23.1) rejects under --strict enum-header. Drop strict only.
[ -f build-port/build.ninja ] || meson setup build-port \
  --prefix="$PREFIX" -Dlibdir=lib/aarch64-linux-gnu -Dbuildtype=release \
  -Dgallium-drivers=zink,pvr,llvmpipe -Dvulkan-drivers=imagination \
  -Dplatforms=wayland,x11 -Dgbm=enabled -Dglvnd=disabled -Dglx=dri \
  -Dvideo-codecs= -Dvalgrind=disabled -Dteflon=false -Dbuild-tests=false \
  -Dgallium-rusticl=false
sed -i "s/^\t\t\t'--strict',\$//" subprojects/wayland-protocols-1.49/include/wayland-protocols/meson.build
ninja -C build-port -j"$JOBS"
if [ "$DO_INSTALL" = 1 ]; then
  sudo ninja -C build-port install
  sudo cp -a /usr/local/sbin/open-stack-integrity.sh /usr/local/sbin/open-stack-integrity.sh.bak-2632 2>/dev/null || true
  sudo sed -i 's#libgallium-26.3.0-devel.so#libgallium-26.3.2.so#g' /usr/local/sbin/open-stack-integrity.sh
  sudo /usr/local/sbin/open-stack-integrity.sh sign
fi
