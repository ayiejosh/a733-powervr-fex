#!/bin/bash
# Build upstream FEX-2612.1 with the local A733 patches and optional install.
#   fex/build-fex-2612.sh [--install]
# FEX_SRC default: $HOME/fex-src (fresh clone of FEX-2612.1 expected).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG="FEX-2612.1"
SRC="${FEX_SRC:-$HOME/fex-src}"
BUILD="${FEX_BUILD:-$SRC/Build}"
INSTALL="${FEX_INSTALL:-/opt/fex-test}"
PATCHES="$HERE/patches/2612.1"
JOBS="${JOBS:-$(nproc)}"

if [ "${1:-}" = "--help" ]; then
  echo "usage: $0 [--install]  (env: FEX_SRC FEX_BUILD FEX_INSTALL JOBS)"
  exit 0
fi
[ "${1:-}" = "--install" ] && DO_INSTALL=1 || DO_INSTALL=0

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 --branch "$TAG" https://github.com/FEX-Emu/FEX.git "$SRC"
  git -C "$SRC" submodule update --init --depth 1 --recursive
fi

# Refuse to apply onto an already patched tree; the caller can reset or use a new clone.
if ! git -C "$SRC" apply --check "$PATCHES/01-unaligned-atomic-backpatch.patch"; then
  echo "FEX source is already patched or not at FEX-2612.1: reset $SRC to $TAG first" >&2
  exit 1
fi
for p in 01-unaligned-atomic-backpatch.patch 02-thread-context-pooling.patch 05-smc-tracking-nullguard.patch; do
  echo "applying $p"
  git -C "$SRC" apply "$PATCHES/$p"
done

CC=clang CXX=clang++ cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DENABLE_LTO=False -DBUILD_THUNKS=False \
  -DBUILD_FEXCONFIG=False -DENABLE_CCACHE=False -DBUILD_TESTING=False
ninja -C "$BUILD" Bin/FEX Bin/FEXServer -j"$JOBS"
ls -l "$BUILD/Bin/FEX" "$BUILD/Bin/FEXServer"

if [ "$DO_INSTALL" = 1 ]; then
  STAMP="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$INSTALL.bak-$STAMP/bin"
  if [ -e "$INSTALL/bin/FEX" ]; then
    cp -a "$INSTALL/bin/FEX" "$INSTALL/bin/FEXServer" "$INSTALL.bak-$STAMP/bin/"
  fi
  sudo mkdir -p "$INSTALL/bin"
  sudo install -m 755 "$BUILD/Bin/FEX" "$INSTALL/bin/FEX"
  sudo install -m 755 "$BUILD/Bin/FEXServer" "$INSTALL/bin/FEXServer"
  sudo ln -sfn FEX "$INSTALL/bin/FEXInterpreter"
  echo "installed to $INSTALL/bin (backup: $INSTALL.bak-$STAMP)"
  # Keep the boot-time binfmt registration and FEXServer unit on the same build.
  if [ "$INSTALL" = "/opt/fex-test" ] && [ -f /opt/fex/register-fex-binfmt.sh ]; then
    if grep -q '/opt/fex/bin/FEXInterpreter' /opt/fex/register-fex-binfmt.sh; then
      sudo cp -a /opt/fex/register-fex-binfmt.sh "/opt/fex/register-fex-binfmt.sh.bak-$(date +%Y%m%d-%H%M%S)"
      sudo sed -i 's#/opt/fex/bin/FEXInterpreter#/opt/fex-test/bin/FEXInterpreter#g' /opt/fex/register-fex-binfmt.sh
    fi
    sudo /opt/fex/register-fex-binfmt.sh
  fi
  if [ "$INSTALL" = "/opt/fex-test" ] && [ -f /etc/systemd/system/fex-server.service ]; then
    if grep -q '/opt/fex/bin/FEXServer' /etc/systemd/system/fex-server.service; then
      sudo cp -a /etc/systemd/system/fex-server.service "/etc/systemd/system/fex-server.service.bak-$(date +%Y%m%d-%H%M%S)"
      sudo sed -i 's#/opt/fex/bin/FEXServer#/opt/fex-test/bin/FEXServer#g' /etc/systemd/system/fex-server.service
    fi
    sudo systemctl daemon-reload
    sudo systemctl restart fex-server.service || true
  fi
  echo "installed; new x86 execs use $(awk '/^interpreter /{print $2; exit}' /proc/sys/fs/binfmt_misc/FEX-x86_64 2>/dev/null || echo unknown)"
fi
