#!/bin/sh
# Build an exported Acuity gen/ directory into network_binary.nb.
# The rootfs lacks makefile.linux.def, so use the IDE-lib make branch.
set -e
GEN=${1:?usage: build_nbg_ide.sh gen_dir input.tensor}
TENSOR=${2:?usage: build_nbg_ide.sh gen_dir input.tensor}
cd "$GEN"
R=/home/radxa/npu-rootfs
VIV=$R/root/Vivante_IDE/VivanteIDE5.11.0/cmdtools
VSD=$VIV/vsimulator
BOX64=$(command -v box64)
export BOX64_ROOTFS=$R BOX64_PREFER_EMULATED=1 BOX64_NOBANNER=1 BOX64_LOG=0
export BOX64_LD_LIBRARY_PATH="$R/usr/lib/x86_64-linux-gnu:$R/lib/x86_64-linux-gnu:$R/usr/lib:$R/usr/lib/gcc/x86_64-linux-gnu/9"
BIN=$(sed -n 's/^BIN=//p' makefile.linux | head -1)
rm -f "$BIN" *.o network_binary.nb
PATH=$R/usr/bin:$(dirname "$BOX64"):$PATH make -f makefile.linux all USE_IDE_LIB=1 \
  CC="$BOX64 $R/usr/bin/gcc --sysroot=$R" CXX="$BOX64 $R/usr/bin/g++ --sysroot=$R" \
  VIVANTE_SDK_DIR="$VSD" > /tmp/nbgbuild_ide.log 2>&1
[ -x "$BIN" ] || { echo "BUILD FAIL"; tail -20 /tmp/nbgbuild_ide.log; exit 1; }
DATA=$(ls *.export.data | head -1)
QEMU_LD_PREFIX=$R LD_LIBRARY_PATH="$VSD/lib:$VSD/lib/vsim:$VIV/common/lib:$R/usr/lib/x86_64-linux-gnu:$R/lib/x86_64-linux-gnu" \
VSIMULATOR_CONFIG=VIP9000NANODI_PLUS_PID0X1000003B VSIMULATOR_SHADER_CORE_COUNT=1 VIVANTE_SDK_DIR="$VSD" \
VIV_VX_ENABLE_SAVE_NETWORK_BINARY=1 QEMU_CPU=max \
qemu-x86_64-static "./$BIN" "$DATA" "$TENSOR" > /tmp/nbg_run_ide.log 2>&1
[ -s network_binary.nb ] || { echo "NBG FAIL"; tail -20 /tmp/nbg_run_ide.log; exit 1; }
mkdir -p ../gen_nbg_unify
cp network_binary.nb ../gen_nbg_unify/network_binary.nb
echo "[OK] $(pwd)/../gen_nbg_unify/network_binary.nb ($(stat -c%s network_binary.nb) bytes)"
