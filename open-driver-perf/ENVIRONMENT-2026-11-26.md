# Environment drift: r8 upgrade (2026-11-26)

The board moved from the t4-era stack to the r8 package set. This note records what moved,
what it does to the measurements in this repo, and what must be re-baselined before further
open-driver work.

## Before -> after

| component | before | after |
|---|---|---|
| kernel | 6.6.98-5-aw2511 | **6.6.98-7-aw2511** (same 6.6.98 base; config delta 27 lines, DTB delta = model string + cpul/cpub thermal sensor index) |
| vendor GPU driver | img-bxm 0.1.0-3 (cubie-aiot v1.4.8) | **img-bxm 1.4.9-1** (cubie-aiot v1.5.0) |
| system Mesa | 25.0.7-2+deb13u1 | **26.1.6-1~bpo13+1** (trixie-backports) |
| kwin | 6.3.6-1 | 6.3.6-1+deb13u1 |
| xorg | 21.1.16-1.3+deb13u2 | 21.1.16-1.3+deb13u4 |
| firefox-esr / chromium | 140 / 153 | **153.8 / 156** |
| u-boot | 2026.04-2 (held) | unchanged |
| dpkg DB | broken (x86 amd64 DB since 2026-09-22) | repaired to the arm64 DB |

Open Mesa in /opt/mesa-open (Mesa 26.3.0-devel) and the repo patch series (0001-0402) are
**unaffected** by the system package moves.

## Measured consequences on this environment

1. **Kernel -7: no GPU-facing delta.** Same vermagic base, no DRM/pvr config change. The open
   `powervr` module and the instrumented artefacts (fwva/fwvaw/kickdump ko) are -5 builds and
   must be rebuilt against `/lib/modules/6.6.98-7-aw2511/build` (headers installed).
2. **Vendor driver 1.4.9-1:** despite the package jump (aw-drivers 0.1.0-3 -> 1.4.9-1,
   cubie-aiot v1.4.8 -> v1.5.0) the vendor KMD banner is **unchanged**:
   `[drm] Initialized pvr 24.2.6603887` — same DDK build as the docs reference, so the old
   vendor numbers are probably still comparable (userspace libs may differ). Vendor Vulkan
   reports apiVersion 1.3.277, and
   `timestampComputeAndGraphics=true` (vendor-only; the open firmware still cannot do timestamps).
   `prime_fd_to_handle` is **still not implemented** ("prime_fd_to_handle is not supported"),
   so `kernel/pvrsrvkm-drm-prime-import.patch` is still required.
3. **PRIME patch on the new vendor source:** dry-run applied against
   `/usr/src/img-bxm-dkms-1.4.9-1/img-bxm/linux/rogue_km` -> `physmem_dmabuf.c`,
   `physmem_dmabuf_internal.h`, `pvr_drm.c` all check clean (2026-11-26). No rebase needed yet.
4. **zink over vendor Vulkan still fails** with system Mesa 26.1.6:
   `Zink requires the nullDescriptor feature of KHR/EXT robustness2` (the vendor ICD lacks it).
   The Mesa upgrade does not unblock this path.
5. **System Mesa 26.1.6 ships its own PowerVR ICD** (`/usr/share/vulkan/icd.d/powervr_mesa_icd.json`).
   `system/open-stack/open-stack-libs.sh` now hides that one as well as the vendor `img_icd.json`
   while the open stack is switched on (otherwise two pvr ICDs are visible and "which one loaded"
   is ambiguous).
6. **X11 1080p runtime switch now works** on this stack (was a hard Xorg fb-add failure before):
   kscreen-doctor 1280x1024 -> 1920x1080 -> back, X/kwin/plasmashell survived, 0 fb/drm errors.
   xorg u4 carries fb/mode fixes that plausibly cover the old failure, but boot-time
   `PreferredMode 1920x1080` is still untested.
7. **Vendor-vs-open numbers in this repo are stale**: they were taken against vendor
   0.1.0-3 / kernel -5 / system Mesa 25.0.7. Re-measure with `bench/ab.sh` (or read the pins as
   historical) before publishing new parity claims.

## Re-baseline checklist

```
make -C /lib/modules/$(uname -r)/build M=<open driver tree> modules   # kernel -7
sudo insmod ... ; (see kernel/open-driver-spike/open-run.sh)
bench/ab.sh                    # vendor 1.4.9-1 vs open, new Mesa
```

Docs that still contain the old pins (33 files) are intentionally left as historical records;
add a "measured on <env>" line when re-using a number.

## 2026-11-27 attempt: open driver on kernel -7

- Rebuilt `/home/radxa/kernel-src/powervr` against `linux-headers-6.6.98-7-aw2511`:
  builds clean (only `DRM_PVR_JOB_TYPE_TIMESTAMP` switch warnings), vermagic
  `6.6.98-7-aw2511`, installed to `/lib/modules/6.6.98-7-aw2511/extra/powervr/`.
- Fresh boot, vendor -> open switch: **loads**, firmware `rogue_36.56.104.183` loads,
  `[drm] Initialized powervr 1.0.0 ... for 1800000.gpu` — so no ABI/config blocker on -7.
- First workload (`vkrender 512x50` via the ab.sh harness) hits the known stall:
  `pvr timeout dump: active queue ... in_flight=1/2` repeated, GPU wedges,
  `irq/482-gpu` enters D-state, `rmmod powervr` blocks -> forced reboot required.
  **Kernel -7 does not fix the open-driver stall.** No new A/B numbers were produced.
- Caveat found: a *second* vendor->open switch in the same boot fails with
  `powervr: probe of 1800000.gpu failed with error -22` after the vendor module teardown
  (`HASH_Delete_Extended ... leak detected`). Run at most one open arm per boot.
- `switch-vendor.sh` hardened (tolerates never-bound open driver; retries/verifies vendor
  bind) so a failed switch cannot leave the board with no GPU.

### Is the stall r8-specific? No (tested 2026-11-27 01:03)

Booted the previous kernel (`6.6.98-5-aw2511`, extlinux `l1`) and built the **same** open source
snapshot for it (`powervr-src-current-k5.ko`, clean build, vermagic `6.6.98-5-aw2511`). The same
tiny probe (`vkrender 64 1`) on the open driver produced the same stall:

```
Job timeout: queue=pvr-queue type=3 job=4 ... client=vkrender
Job timeout: queue=pvr-queue type=1 job=2 ...
pvr timeout dump: q=pvr-queue pending[0] ...
```

Wedge guard rebooted after 5 job timeouts; evidence in `failures/782cb1bd-*`. So:

- **r8 / kernel -7 is not the cause.** The stall travels with the current open-driver source
  snapshot (the Nov-5/6 experiment state, incl. the timeout-dump instrumentation), and with the
  test environment, not with the kernel.
- The earlier successful A/B numbers in this repo predate those source changes; bisect the driver
  builds in `/lib/modules/6.6.98-5-aw2511/extra/powervr/` (`.orig-20261010`, `.schedstart-20261010`,
  `.pre-cccbfix-20261104`, `.pre-mmufix-20261104`, `.pre-clientcomm-20261106`,
  `.v2-clientcomm-20261106`, `.pre-timeoutprint-20261106`) to find the first stalling build.
- Board restored: old -5 module back, `extlinux default l0` (kernel -7), vendor driver bound.

## 2026-11-27 final probe results (open driver halted for now)

- Proper teardown (display-manager stopped, X/kwin/sddm/kmscon killed, `pvrsrvkm` refs waited to 0)
  is required before any switch; without it the switch wedges the GPU and the guard reboots.
- Even with the documented teardown, the archived control build (`pre-schedstart-20261010`) stalls
  on both `cstp 64 10` (compute) and `vkrender 512 5` (render): 20 s timeouts with `Job timeout`.
  The old build-x11 Mesa ICD stalls the same way.
- Earlier automated PASS records were artefacts (the "no Job timeout in the last 25 dmesg lines"
  check ran after the timeout window); they must not be quoted.
- Open-stack work is parked until the stall is understood. Board restored to kernel -7 + vendor stack.
