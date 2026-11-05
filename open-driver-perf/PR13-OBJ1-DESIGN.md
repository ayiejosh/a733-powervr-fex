# PR13 objective 1 — open stack by default: design (DRAFT — awaiting owner approval)

**Status 2026-11-05: owner approved; STAGE 1 IMPLEMENTED and tested.** Boot-config changes are in
`system/open-stack/`: `open-boot.conf` (modprobe blacklist), `open-boot-select.service/.sh` (explicit
driver swap before the display manager, SDDM session selection, wedge-guard start), updated
`open-health-check.service/.sh` (post-graphical checks: driver/decision match, kwin stability, render
smoke via eglinfo as the session user, GPU-error filter, failure evidence collection, reboot-only
fallback), `pvr-wedge-guard.sh`, `startplasma-wayland-zink`, `open-boot-revert.sh`. Default remains
VENDOR (`/var/lib/open-stack-health/boot-mode=vendor`); see the evidence table in
`open-perf/tasks/T-2026-11-03-daily/runs/obj2-open-0109/stage1/`. Stage 2 (open-default boot policy)
still needs its own owner approval.

## Goal (from PR13-OBJECTIVES.md)
Boot into the open stack and never get stuck: powervr loaded at boot, `open-stack-libs.sh on` before
the display manager, Plasma Wayland session, boot counter with vendor fallback after failures,
wedge-guard service, hang detection via hardware watchdog, reboot-only fallback, DKMS/rebuild step,
one command back to vendor. Done when: 5 cold boots land in the open Plasma session; each of
{driver blocked from loading, kwin crash at start, forced GPU hang} lands in the vendor desktop within
3 reboots without a power cycle; a 24-hour open-stack soak passes.

## 1. Open-by-default boot flow
1. **Kernel module**: open `powervr.ko` (out-of-tree for `6.6.98-5-aw2511`) is installed under
   `/lib/modules/$(uname -r)/extra/powervr/`; vendor `pvrsrvkm` under `.../updates/dkms/`. Both can
   be loaded at boot; only one binds (DT compatible `img,gpu`). Make the *open* module win by blacklisting
   `pvrsrvkm` from auto-load (modprobe.d blacklist) and loading `powervr` via
   `/etc/modules-load.d/powervr.conf`, or by a `powervr-load.service` ordered before
   `display-manager.service`. Rebuild/DKMS step keeps `powervr.ko` matching the running kernel.
2. **Libraries**: `mesa-open-boot-check.service` already turns open libs *off* unless `powervr` is
   bound (`readlink /sys/bus/platform/devices/1800000.gpu/driver`). Invert the policy for the
   open-default boot: a one-shot `mesa-open-libs.service` runs `open-stack-libs.sh on` when powervr is
   bound (and off otherwise), ordered `After=systemd-modules-load.service`, `Before=display-manager.service`.
3. **Display manager**: keep the stock display-manager unit. Plasma Wayland starts with
   `KWIN_DRM_DEVICES=/dev/dri/card0`, open-stack env from `/etc/environment.d/90-mesa-open.conf`
   `PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1` (+ `MOZ_ENABLE_WAYLAND=0` mitigation from objective 2), and
   **no** per-user vendor overrides (`10-software-render.sh`, user-manager `MESA_LOADER_DRIVER_OVERRIDE`,
   `LIBGL_DRIVERS_PATH`, `VK_ICD_FILENAMES`). PR #12's launcher must be reverted to normal Plasma start.
4. **Boot counter**: `/usr/local/sbin/bootguard` already counts failed boots; count a boot as good only
   once the Plasma session is up (logind session for user + kwin_wayland running). Two consecutive bad
   boots → next boot uses vendor (add `pvrsrvkm` load and skip `open-stack-libs on` for that boot).

## 2. Vendor fallback trigger
- **Health check** (one-shot, after session up, e.g. `open-health-check.service`): verify powervr bound,
  kwin_wayland alive, a trivial GL client works (`tools/verify` gate or `eglinfo`), and no GPU errors in
  dmesg (no job timeout/CCCB overflow/mmu fault); mark boot good/failed for bootguard. On failure:
  write `failed` and `systemctl reboot` (reboot-only fallback; never rmmod a possibly-wedged driver).
  **Check order (required):** a DRM/module-only precheck runs FIRST — bound-driver readlink, module
  identity (vermagic vs running kernel, installed `powervr.ko` hash), kernel/journal GPU error scan —
  and the GL/EGL check runs only afterwards. A broken open-Mesa library must be reported as a Mesa
  failure with the driver precheck clean, never conflated with a driver failure.
  **Boot counter (required):** power-loss safe — state is written to a temp file, fsynced, then
  renamed over the old file — and explicitly distinguishes `open-success`, `open-failed` and
  `vendor-fallback`; a vendor-fallback boot is NOT counted as a failed open boot. Manual reset:
  `open-health-check.sh --reset` (documented, also `--status`).
- **Wedge-guard interaction**: `wedge-guard.sh` (already exists) arms at session start and reboots via
  sysrq on CCCB overflow/repeated job timeouts; it must also mark the boot failed before rebooting so
  the loop converges to vendor. Its unit must be enabled for the open boot only.
- **Hang detection**: hardware watchdog must fire when PID 1/logind is stuck in the kernel (the state
  that blocks sudo); watchdog timeout and sysrq path configured at boot.
- **Automatic revert**: two failed open boots in a row → vendor boot (no open libs, vendor module).
  A successful open boot resets the counter.

## 3. Rescue / rollback
- One command: `open-stack-libs.sh off`, `modprobe -r powervr; modprobe pvrsrvkm`, switch default back
  to vendor (modprobe.d entry / bootguard override file), reboot.
- If the display manager cannot start: `multi-user.target` + serial/SSH rescue; bootguard counter file
  is the manual override (`/var/lib/bootguard/...`), documented in `system/open-stack/README.md`.
- Missing/broken `powervr.ko` after a kernel update: boot check must detect the module missing for the
  running kernel and fall back to vendor rather than booting a GPU-less desktop.

## 4. Logging / journal
- Boot marker file with kernel/uname, module verity/hash, lib stage (`/opt/mesa-open` version/git id),
  and bootguard counter at each boot (e.g. `/var/log/open-stack/boot-<date>.log` + journal).
- The health check logs each check (driver, module identity+sha256, kernel GPU error count, GL renderer)
  and the decision to the journal (tag `open-health-check`) and `/var/log/open-stack/health.log`, with
  the kernel boot id as the session id; the state file (`/var/lib/open-stack-health/state`) records
  state, consecutive open failures, last check time, boot id and kernel, power-loss safe.
- Health check logs its checks and the decision (good/failed/vendor-fallback) with the same session id;
  wedge-guard and bootguard append their events to the same journal file.
- `open-driver-perf/session.log` keeps bench/test records; boot logs separate.

## 5. Test matrix
| test | expected |
|---|---|
| 5 cold boots | all land in open Plasma session (objective acceptance) |
| driver blocked from loading (`modprobe -b powervr` / module renamed) | vendor desktop within 3 reboots, no power cycle |
| kwin crash at start (kill kwin_wayland during startup / bad config) | boot marked failed, vendor desktop within 3 reboots |
| forced GPU hang during boot (job timeout/CCCB reset injection) | wedge-guard reboots, boot marked failed, vendor desktop within 3 reboots |
| missing firmware | open module probe fails cleanly, boot falls back to vendor (no hang) |
| user logout/login | Plasma Wayland session restarts normally on open stack |
| kernel/module update + rollback | rebuilt module binds; missing module falls back to vendor; previous kernel still boots |
| 24-hour soak | session up, 0 GPU errors while in use, no wedges |

## 6. Risks / open questions
- **Open-stack Mesa/GL/GBM in the display manager path affects the boot chain** — a broken lib can
  prevent the login screen; mitigations: keep vendor module/lib path intact, bootguard + reboot-only
  fallback, test with `systemctl isolate multi-user.target` escape hatch.
- **Boot counter state must survive power loss** (fsync + simple file), otherwise a wedge loop can
  reset the counter.
- **watchdog semantics** for PID1/logind stuck: needs hardware watchdog (SoC watchdog) with
  `RuntimeWatchdogSec`/`RebootWatchdogSec` + magic-sysrq; verify the board watchdog driver works.
- **Module-load ordering vs DT matching**: ensuring powervr (not pvrsrvkm) binds without blacklisting
  the vendor module for the fallback boot needs a per-boot mechanism (env file read by a oneshot).
- **DKMS**: whether to wire `powervr.ko` into DKMS or keep the existing out-of-tree rebuild service.
- **Owner approval required** before any boot-loader/module-load-order/display-manager change (PR13
  rules), and again before each change to boot configuration.

## 7. Staged implementation / verification plan
1. Stage 0 (offline): implement boot-counter health check + logging only (log-only, run after the
   display manager; harmless on the vendor desktop). Check order = DRM/module precheck before GL/EGL;
   power-loss-safe state; states open-success/open-failed/vendor-fallback; manual reset; test mode
   (`OPEN_HEALTH_TEST_FAIL=driver|gl`) only logs/marks, never falls back. Verify the state/counter
   survive 2 controlled reboots and the vendor desktop still boots normally; no boot behavior change.
2. Stage 1: add `powervr` load + `open-stack-libs on` ordering; keep vendor fallback path; owner
   approves boot-config changes; test 3 controlled bad boots (driver blocked, kwin crash, missing fw).
3. Stage 2: enable open default (bootguard open path) for a 5-cold-boot run.
4. Stage 3: 24-hour soak + final acceptance matrix; update README/STATUS/GLES-PARITY docs.
Each stage: revert instructions, board restore, session.log record; no reboot without warning.
