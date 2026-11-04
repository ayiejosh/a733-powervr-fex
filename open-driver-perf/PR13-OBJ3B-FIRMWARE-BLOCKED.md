# PR13 objective 3b — timestamp queries for GL 3.3: firmware-blocked

Status: **blocked on open-ABI firmware; implementation included unverified.** Date: 2026-11-05.

## What was built (included in this PR, unverified)
- Kernel (`kernel/powervr-backport/0008-drm-imagination-add-TIMESTAMP-job-type.patch`):
  UAPI `DRM_PVR_JOB_TYPE_TIMESTAMP` (compute-context job whose 24-byte client stream carries
  `{u64 timestamp_addr; u64 avail_addr}`), firmware CCB command
  `RGXFWIF_CCB_CMD_TYPE_VK_TIMESTAMP` (223), address validation in the context's VM with GEM refs held
  until job release, job-type switch and compute-queue (firmware DM CDM) submission.
- Mesa (`mesa/open-driver-series/0402-pvr-support-vulkan-timestamp-queries.patch`): timestamp query
  pools, `vkCmdWriteTimestamp{,2}` with query-stage barriers, a `timestamp_submit` winsys op on the
  query compute context, and `timestampValidBits=64` / `timestampComputeAndGraphics=true` /
  `timestampPeriod=512.0` so zink can expose `GL_ARB_timer_query` (the missing GL 3.3 piece).
- Aggregate series regenerated: `mesa/mesa-main-open-driver-all.patch`
  (`git diff 9a2b3746..HEAD`).

**These patches are unverified on hardware. Do not treat timestamp/GL 3.3 as supported.**

## Why it is blocked
The open-ABI firmware image used with the open kernel driver is
`powervr/rogue_36.56.104.183_v1.fw`
sha256 `1db1c399c17401d1f79d46c880db81c724d748c784d4639433b076aba2f9c0d2`
(official IMG linux-firmware `powervr` image; runtime `FW version v1.1 (build 6976702 OS)`).
On this image:
1. CCB command 223 is **not implemented**: the firmware takes the generic
   `Unknown Client CCB Command executing kick` forward path (SF id 172), emits no `VK Timestamp`
   (SF id 246) event and writes nothing to either address; the job fence still signals.
2. The classic `PRE_TIMESTAMP` (209) / `POST_TIMESTAMP` (217) commands are recognised and executed in
   order around a NULL DM command but the firmware writes **8-byte zero** values at both addresses.
Evidence: control-object probe where the untouched control object keeps its `0x5A5A5A5A` pattern
while the timestamp object reads zeros after the fence, proving the CPU/readback path and that the
firmware wrote the zeros.
The vendor closed-ABI firmware (`/usr/lib/firmware/rgx.fw.36.56.104.183`, DDK 24.2@6603887) does
produce real timestamps (M0 capture: vendor Vulkan test, 512 ns/tick, monotonic deltas), but the open
KMD rejects it before boot: its FW info header lacks `PVR_FW_FLAGS_OPEN_SOURCE` (`pvr_fw.c:117`).

## Evidence
- `open-perf/tasks/T-2026-11-03-daily/runs/obj3b-timestamp/FW-TRACE-FINDING.md` (223 and 209/217
  traces, control-object values, firmware identities, M0 vendor contrast).
- `runs/obj3b-timestamp/M0-CAPTURE.md` (vendor `pvr_vk` timestamp path: CCB 223 payload = two 64-bit
  GPU virtual addresses; vendor driver returns real deltas).
- `runs/obj3b-timestamp/PROBE-REVERT-NOTE.md`, `kernel-0008-candidate.patch`,
  `mesa-0402-candidate.patch`.
- IMG request addendum: `runs/obj3b-timestamp/IMG-REQUEST-ADDENDUM-TIMESTAMP.md` (ask: open-ABI FW
  build for BVNC 36.56.104.183 with the VK_TIMESTAMP handler and a non-zero PRE/POST timestamp source).

## Unblock condition
An open-ABI firmware image for BXM-4-64 / BVNC 36.56.104.183 with a working timestamp source
(either the VK_TIMESTAMP CCB handler or non-zero PRE/POST timestamps). When such an image is
available, 0008/0402 are the change to verify; the M1 test is
`tools/verify/vktimestamp`-style (5 reps, WAIT/availability/reset checks, 0 faults) followed by
`glxinfo` showing 3.3 core + `GL_ARB_timer_query` and a GL timer query delta check.
