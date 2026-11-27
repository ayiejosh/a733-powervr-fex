# Open vs vendor on r8 (kernel 6.6.98-7), 2026-11-27

Protocol: offscreen harness probes, desktop display-manager stopped during vendor runs; open runs
had the X11 desktop up (idle). Open = pvrsrvkm absent, `powervr` bound as the boot driver + open Mesa
ICD (/home/radxa/pvr_gen_icd.json). Vendor = pvrsrvkm + img_icd.json.

| probe | vendor | open (warm) | open/vendor |
|---|---|---|---|
| cstp 64x100 | 129.3 M inv/s (cold, one run) | **326.4 M inv/s** | ~2.5x faster |
| vkrender 512 | 1.118 ms / 234.5 Mpix/s | **0.746 ms / 351.5 Mpix/s** | ~1.5x faster |
| vkrender 2048 | 8.431 ms / 497.5 Mpix/s | **5.815 ms / 721.3 Mpix/s** | ~1.45x faster |
| vkheavy 2048 | 206.259 ms | **223.759 ms** | **~8.5% slower** |
| regress suite | 27/27 PASS | 26/27 PASS (IO16 FAIL) | capability gap |

Caveats: vendor numbers are single cold runs; a warm vendor run with the same protocol is pending.
`vkrender IO16` fails on the open stack (`vkCreateDevice -> VkResult -8`, feature not present) - the
open Mesa pvr driver does not enable the 16-bit storage/varying feature set. X11 desktop GLX is broken
under the open driver (`glamor initialization failed`, DRISWRAST provider); CRD capture still works.
