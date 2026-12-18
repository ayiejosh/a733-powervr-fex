# Mesa 26.3.2 stable port with the local A733 open-driver series

**Result: ported, built, installed and cold-boot verified.** Sync with source commit
`14743ae9` in `/home/radxa/mesa-2632-port` (parent `959338a`, tag `mesa-26.3.2`).

## Why

Clean upstream 26.3.2 had no `gallium/pvr` driver, reported Vulkan 1.2.363, and
ran `glbench loop64` at 6 Mpix/s (vs 468) because it lacked the local 402-commit
series that was based on Mesa main `9a2b374`. A clean replacement was rejected.

The 402 patches were reconstructed onto `9a2b374` (`git am`; one duplicate
patch 0358 of 0357 skipped), then their **net diff (133 files, +27,463/-765)**
was 3-way applied to stable 26.3.2 (`git apply --3way`). There were 38
conflict hunks in 14 files; all resolved and the result is the one-commit port
in `mesa/mesa-26.3.2-open-driver-all.patch`.

Notable resolutions:
- Kept stable 26.3.2's newer XFB counter code (`pdsc_xfb_vertex_count.h`,
  `pvr_arch_xfb.c`, XFB parts of `pvr_arch_cmd_buffer.c`) and stable
  `dri_screen.h` API cleanup; kept local timestamp-query support
  (`pvr_query.c`), local descriptor-check/push-descriptor helpers,
  alt-fragment-variant cleanup, pending clears, RT/load-op/SPM caches and
  `bufferDeviceAddress`.
- Kept stable's `image_sliced_view_of_3d` plumbing plus the local
  zero-initialize-workgroup-memory comment.
- Build workaround: drop `--strict` in the bundled wayland-protocols enum
  generator (host `wayland-scanner` is 1.23.1; protocols 1.49 use newer XML).

## Build and install

```
mesa/build-26.3.2.sh --install
```

(the currently built tree is `/home/radxa/mesa-2632-port`). Install prefix must
be `/opt/mesa-native` (the GBM DRI backend path is compiled in; installing a
`/tmp/mesa-2632-port` build over `/opt` makes `gbm_create_device` fail looking
for `/tmp/mesa-2632-port/lib/.../gbm/dri_gbm.so`).

Backup of the previous active libraries: `/opt/mesa-native.bak-2630-20261219`.
Installed `/usr/local/sbin/open-stack-integrity.sh` path updated to
`libgallium-26.3.2.so`; manifest re-signed (42 entries, verify OK).

## Measured (interleaved before/after deploy, CRD active)

| probe | 26.3.0-devel before | 26.3.2 port |
|---|---:|---:|
| glbench loop4 Mpix/s | 4923 / 4924 | 5007 / 4966 |
| glbench loop16 | 1790 / 1787 | 1790 / 1788 |
| glbench loop64 | 467 / 467 | 467 / 468 |
| glbench loop256 | 108 / 108 | 108 / 108 |
| vkmark score median (2) | 605.5 | 605.5 |
| glmark2-wayland score median (2) | 362 | 360 |
| glxinfo GL | zink Vulkan 1.3 Mesa 26.3.0-devel | zink Vulkan 1.3 Mesa 26.3.2 |
| vulkaninfo | API 1.3.363 Mesa 26.3.0-devel | API 1.3.363 Mesa 26.3.2 |

Parity within noise; no regression. (glmark2-es2 X11 still segfaults at its
`texture` scene on this stack; glmark2-wayland is used.)

## Verification

- After cold boot: open mode, powervr bound, 0 failed units; binfmt/FEXServer
  still the 2612.1 hybrid; IRQ pins still GPU CPU6 / gpadc CPU2 / UFS CPU7 /
  tcon3 CPU3.
- CRD capture restarted with the new Mesa: ~52-58 fps, both hosts `Host ready`,
  input `libei: READY` + `XRecord enabled`.
- KWin and `:99` screenshots visually inspected and match the 1280x1024 Plasma
  desktop, no recursion.
- `open-stack-integrity.service verify` OK after re-signing.
