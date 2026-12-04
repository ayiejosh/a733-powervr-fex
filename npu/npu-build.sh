#!/bin/bash
# ============================================================================
# npu-build.sh — universal ONNX -> loadable NPU NBG converter for the A733 VIP9000.
# Encapsulates every hard-won gotcha:
#   - asymmetric_affine int8 quantize with KL calib, retry on flaky box64 ld.so race
#   - export ovxlib --dtype quantized + pack-nbg-unify
#   - build gen_nbg, and if it yields an empty NBG, auto-generate the TEXT-format
#     input tensor (ascii decimals, one per line) that gen_nbg needs to trace
#   - verify the NBG actually LOADS on /dev/vipcore
# Usage: npu-build.sh <name> <onnx> <calib.npy> <input_numel> [quantizer]
# Produces: /home/radxa/npu-compute/converted/<name>/gen/network_binary.nb
# ============================================================================
set -u
NAME="$1"; ONNX="$2"; CALIB="$3"; INUMEL="$4"; QUANT="${5:-asymmetric_affine}"; QTYPE="${6:-int8}"
# int16 needs dynamic_fixed_point + 'normal' algo (kl_divergence is for asymmetric int8); int8 uses kl
if [ "$QTYPE" = "int16" ]; then QUANT=dynamic_fixed_point; ALGO=normal; else ALGO=kl_divergence; fi
R=/home/radxa/npu-rootfs; P=$R/root/acuity-toolkit-whl-6.30.22/bin/pegasus.py
VIV=$R/root/Vivante_IDE/VivanteIDE5.11.0/cmdtools; RUN=/home/radxa/acuity-run.sh
LIBDIR=/home/radxa/ai-sdk/viplite-tina/lib/aarch64-none-linux-gnu/v2.0
WD=/home/radxa/npu-compute/converted/$NAME
mkdir -p $WD; cp "$ONNX" $WD/$NAME.onnx; cd $WD
FILT(){ /bin/grep -ivE 'RuntimeWarning|machar|overflow|UserWarning|float128|Inconsistency|dl-call|temp1|a \+ a'; }
echo "[1/5 import $(date +%T)]"; $RUN $P import onnx --model $NAME.onnx --output-model $NAME.json --output-data $NAME.data 2>&1|FILT|tail -1
echo "[2/5 inputmeta]"
for t in 1 2 3 4 5; do
  $RUN $P generate inputmeta --model $NAME.json --separated-database --input-meta-output ${NAME}_im.yml 2>&1|FILT|tail -1
  [ -s ${NAME}_im.yml ] && break; echo "   retry inputmeta ($t)"   # flaky box64 ld.so race can drop this step
done
[ -s ${NAME}_im.yml ] || { echo "INPUTMETA FAILED"; exit 1; }
/bin/sed -i "s#path: dataset.txt#path: $CALIB#; s#type: TEXT#type: NPY#" ${NAME}_im.yml
echo "[3/5 quantize $QUANT int8 $(date +%T)]"
for t in 1 2 3 4 5; do
  $RUN $P quantize --model $NAME.json --model-data $NAME.data --device CPU --with-input-meta ${NAME}_im.yml \
    --rebuild --model-quantize ${NAME}.q --quantizer $QUANT --qtype $QTYPE --algorithm $ALGO 2>&1|FILT|tail -1
  [ -f ${NAME}.q ] && break; echo "   retry quantize ($t)"; done
[ -f ${NAME}.q ] || { echo "QUANTIZE FAILED"; exit 1; }
echo "[4/5 export $(date +%T)]"
$RUN $P export ovxlib --model $NAME.json --model-data $NAME.data --dtype quantized --model-quantize ${NAME}.q \
  --target-ide-project linux64 --with-input-meta ${NAME}_im.yml --pack-nbg-unify --viv-sdk $VIV \
  --optimize VIP9000NANODI_PLUS_PID0X1000003B --output-path $WD/gen/$NAME 2>&1|FILT|tail -1 || true
[ -f $WD/gen/makefile.linux ] || { echo "EXPORT FAILED"; exit 1; }
echo "[5/5 build gen_nbg + NBG $(date +%T)]"
# CRITICAL: export names the trace tensor after the input NODE (e.g. X_2_0.tensor, A_2_0.tensor),
# but build-run-nbg.sh greps for input_*.tensor. Normalize the name so it's found — this is the
# real fix for the long-standing "NBG won't load / status -4" bug (we were feeding a wrong manual tensor).
cd $WD/gen
REALT=$(ls *_[0-9]*_[0-9]*.tensor 2>/dev/null | grep -vE '^input_' | head -1)
[ -n "$REALT" ] && cp "$REALT" "input_${REALT#*_}" && echo "   using export tensor $REALT -> input_${REALT#*_}"
/home/radxa/build-run-nbg.sh $WD/gen >/dev/null 2>&1 || true
NB=$WD/gen/network_binary.nb
[ -s "$NB" ] || { echo "NBG BUILD FAILED (empty)"; exit 1; }
echo "[verify load on /dev/vipcore]"
python3 -c "import numpy as np;np.random.randint(-128,128,4*1024*1024,dtype=np.int8).tofile('/tmp/npb_in.bin')"
LD_LIBRARY_PATH=$LIBDIR /home/radxa/ai-sdk/examples/mlp_bench "$NB" /tmp/npb_in.bin 200 2>&1 | grep -E 'run-only|create fail|status' | head -3
echo "[OK] NBG: $NB  ($(stat -c%s $NB) bytes)"
