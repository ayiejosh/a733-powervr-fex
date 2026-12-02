# GLES parity roadmap: match and beat the vendor driver (2026-10-29)

Target: feature and performance parity with IMG's shipping **GLES 3.2 build 24.2@6603887**, then beat it.
Measured state 2026-11-02 (bench31, three stacks, one session): native **833/831**, zink
**781/781**, vendor **1211/1199**. The 2026-10-30 run was native 805/806, zink 775/772, vendor
1218/1203; round-82 numbers (2026-10-29 23:28-00:02) were native **810/807**, zink **776/774**,
vendor **1216/1199** - the native driver beats zink
(1.10x on summed per-scene FPS) and reaches 0.71x of vendor (was 0.57x before the MRT/instancing/
sRGB/cube-map rounds). Per-scene gaps vs vendor are listed in round-82 notes: refract 0.49, terrain
0.51, shadow 0.57, shading 0.58, ideas 0.61, bump 0.64, effect2d 0.67, jellyfish 0.75, build 0.82,
texture 0.96.

GL versions today (probe `open-perf/glinfo`):
- vendor: **ES 3.2**, 120 extensions
- native: **ES 2.0**, 59 extensions (after MRT: `GL_EXT_draw_buffers`/`GL_NV_draw_buffers`)
- zink (open Vulkan): ES 3.1, 136 extensions

## Gap matrix (vendor extensions absent from native, 88, grouped by subsystem)

**Core ES3 requirements (must land before the version can be raised at all)**
- ~~MRT: >1 colour attachment end-to-end~~ **DONE (2026-10-29, patches 0332 + 0333)**: 2 and 4
  colour attachments, per-attachment EOT emits + PBE words, fragment data0..3 -> output dwords,
  MRT GPU clear, pixel-output width derived from the dword count; `GL_EXT_draw_buffers` advertised;
  mrt_test matches zink for 1/2/4 targets and for mixed RGBA8+BGRA8 (patch 0334: PBE source data is
  packed in logical channel order, which also fixed BGRA8 targets). Open MRT sub-items: all
  attachments must be one dword per pixel; no per-render-target blend state (ES2 has none). GL_NONE
  draw buffers (a hole, or draw buffer 0) are drawn since patch 0396. The earlier note that a render
  continued after a flush reloads attachment 0 only did not reproduce (round 254): the failing probe
  was a discarding draw, which wrote nothing on every build before patch 0395.
- 2D array + 3D textures: `resource_create` refuses them; twiddled/stride descriptors are 2D-only
- UBOs: uniforms are push-constants/shared-reg only; needs a real constant-buffer binding path
- ~~Instancing (core; also EE: `GL_NV_draw_instanced`, `GL_NV_instanced_arrays`)~~ **DONE (patch
  0335)**: instance count in the index list (count-minus-one encoding), PDS instance-rate divisors,
  `GL_EXT_draw_instanced` + `GL_EXT_instanced_arrays`; non-indexed and indexed instanced draws match
  zink for 2/3/4 instances. Open: gl_InstanceID (needs ES3 GLSL), max 16 instances for large VS output
- Compressed formats (ES3 requires ETC2/EAC; vendor also ships ASTC): absent or CPU-fallback only
- ~~sRGB formats and sRGB render targets (`GL_EXT_sRGB`, `_sRGB_write_control`, `_sRGB_decode`)~~
  **DONE for ES2 (patch 0336)**: sRGB sample decode (TEXSTATE gamma + alpha_msb) and sRGB targets
  (PBE gamma, 16F source, multi-dword colour outputs) match zink; `GL_EXT_sRGB` advertised. ES3
  `SRGB8_ALPHA8` renderability follows the same paths.
- Integer vertex/fragment formats (ES3 core integer API; `_gpu_shader5` needs more)
- Occlusion queries (`GL_EXT_occlusion_query_boolean`)
- MSAA 4x (`GL_EXT_multisampled_render_to_texture*`, `_sample_variables`, `_sample_shading`)
- VAOs, primitive restart, sampler objects, PBO, RBO, texture LOD, transform feedback (st gives some free)
- GLSL ES 3.00 language level (`essl_feature_level` cap is the version gate; raising it without the above
  makes st call paths the driver does not have)

**ES2-level extensions that are cheap and honest** (raise ES2 parity immediately)
- `GL_EXT_texture_rg`: **verified (2026-10-30)**: R8 samples (128,0,0,255) and RG8 (128,64,0,255)
  identically on native and zink (`tools/verify/rg_probe.c`), so the old "unverified/black" note was
  stale and the advertised extension is honest. Original note (kept for context): implement TPU decode
  (WIP branch `wip/linear-mips` has the pck-info work), or convert; either way stop advertising formats
  that read back wrong
- `GL_OES_standard_derivatives` **DONE (patch 0337)**: pco lowers ddx/ddy; cap set, matches zink.
  `GL_EXT_shader_texture_lod` is a Mesa-core gap (no ES2 entry in the extension table);
  `GL_OES_fragment_precision_high` not in Mesa's list.
- `GL_OES_texture_float` **DONE (patch 0337)**: RGBA32F sampler decode (TPU F32F32F32F32) matches
  zink. `GL_OES_texture_half_float_linear` **DONE (patch 0338)** from `has_pbe_filterable_f16`;
  float_linear correctly still absent (no 32-bit float filtering in the hardware).
- `GL_IMG_texture_npot`: alias advertising (we already do NPOT via OES_texture_npot)
- ~~Cube maps (ES2 core) are missing entirely~~ **DONE (patch 0339)**: six twiddled faces with
  per-face mip chains, `TEXSTATE_TEXTYPE_CUBE` + `word1.depth=5`, `PCO_IMAGE_META_LAYER_SIZE` face
  stride, layered transfer/mip-generation blits; single-level and mipmapped cubes match zink.
  `GL_OES_depth_texture_cube_map` now only needs the depth format in the same layout.
- `GL_EXT_texture_type_2_10_10_10_REV` **DONE (patch 0337)**: 1010102 sampler decode (TPU
  A2R10B10G10) matches zink. `GL_EXT_texture_format_BGRA8888` already advertised.

**ES3.1/3.2-era extensions (vendor advertises; larger or software-emulated)**
- Geometry/tessellation shaders (`GL_EXT_geometry_shader`, `_tessellation_shader`): hardware has no
  dedicated stages; vendor emulates. Lowest priority for matching - software emulation is its own project.
- Texture buffers, cube-map arrays, sparse textures, YUV/external, multiview, texture storage
  compression (`GL_EXT_texture_storage_compression`), EGL image storage/array, memory objects
- `GL_EXT_shader_pixel_local_storage`/`_framebuffer_fetch`: hardware-assisted on PVR; medium effort
- `GL_KHR_blend_equation_advanced` (coherent fb fetch), `GL_EXT_draw_buffers_indexed` (follows MRT),
  `GL_EXT_robustness`/`GL_KHR_robustness`, `GL_EXT_clip_control`, `GL_EXT_conservative_depth`,
  `GL_EXT_buffer_storage`, `GL_EXT_clear_texture`, `GL_EXT_copy_image`, `GL_EXT_polygon_offset_clamp`
- `GL_IMG_program_binary`/`GL_IMG_shader_binary`: vendor-specific blob formats; implement own cache or skip

## Phases and order (each gated by a runnable test before the next starts)
1. **ES2 cheap wins + honesty** (1-2 sessions): texture_rg decode fix, derivatives/textureLOD/precision
   caps, float/half-float caps, 1010102/BGRA/IMG_npot/depth-cube/stencil8 format work. Every extension
   added must have a gltri mode proving it renders identically to zink.
2. ~~**MRT** (foundational, also ES3)~~ **DONE**: 2/4 targets, PBE state/EOT programs per attachment,
   fragment output map via pco, MRT GPU clear, mixed formats (RGBA8+BGRA8) and `mrt_test` matching
   zink; leftover MRT work is `GL_EXT_draw_buffers_indexed` and >32-bit attachment formats.
3. ~~**Instancing**~~ **DONE (patch 0335)**: VDM index/instance state + PDS per-instance attribute
   fetch (divisor); test `open-perf/inst_test.c` matches zink (2/3/4 instances, indexed too).
4. **ES3 texture/model core**: 2D-array + 3D textures, UBOs, integer formats, sampler objects,
   occlusion queries, MSAA 4x, primitive restart, then raise `essl_feature_level` to 300 and run
   GL-CTS/glmark2-es3 as the gate. sRGB formats/RT done in patch 0336 (ES2 EXT_sRGB parity).
5. **ES3.1/3.2 extras and vendor-only extensions**: as ranked above; skip geometry/tessellation emulation
   unless an app demands it.
6. **Performance**: pco codegen parity (round-66), per-scene tuning; re-run the same-binary three-way
   after each phase. Round-82 baseline: native 810/807 vs zink 776/774 vs vendor 1216/1199; native wins
   9/10 scenes against zink, worst against vendor: refract, terrain, shadow, shading.
   Round-84: terrain CPU overhead fixed (EOT cache misses recompiled end-of-tile programs per render:
   user CPU 12.1 -> 1.9 ms/frame, patch 0340); terrain is now GPU-bound (native ~46 ms GPU vs zink
   ~34 ms), so the next lever there is pco codegen, plus submit-path batching (~60-90 us per flush).

## Standing rules
Board between tests: vendor + desktop + original firmware (`tools/verify/switch-safe.sh`). Never start GL
harnesses while vendor is bound (caused a watchdog reset). Every feature needs its own gltri (or new test)
mode comparing against zink checksums, plus the existing full gltri gate and 0 MMU faults before pushing.
Patch series continues at the next number in `mesa/open-driver-series/` (currently ends at 0400;
the next patch is 0401). Kernel patches continue in `kernel/powervr-backport/` (currently ends at
0007; the next patch is 0008).

### MRT design notes (recon 2026-10-29; implemented as patch 0332 - see round-73 notes for the
`nir_lower_blend` colormask trap that ate attachment 1's store)
The plumbing is closer than it looks; the reference reads as follows.

- Fragment static stream: `pvr_frag_static_stream()` is already sized for `PVR_MAX_COLOR_ATTACHMENTS`,
  takes `nr_attachments` and `pbe_words[]` (3 dwords per attachment: PBESTATE_REG_WORD0/1/2). The
  current flush fills one attachment (`nr_attachments = 1`); S2 of the work is just looping
  `pvr_csb_pbe_words()` over `ctx->fb.cbufs[]` with each attachment's resource/level/format/layout.
- End-of-tile: one EOT **program per render**, not per attachment. The reference's
  `pvr_usc_eot()` takes `emit_count` and a `state_words[]` array (2 dwords per attachment), emits one
  pixel event per attachment with `nir_wop_pco()` between, and `freep` on the last. Our
  `pvr_shader_eot_create()` currently takes a single pair; extend its signature to
  `(ctx, eot, nr_attachments, state_words)` and mirror the loop. EOT program caching then keys on
  all addresses + formats instead of one address.
- Fragment variants: `pvr_shader_create_with()` sets `data.fs.output_formats[FRAG_RESULT_DATA0]` and
  the blend options for rt[0] only. MRT needs `output_formats[DATA0..DATA{n-1}]`, `blend.rt[i]` for
  each attachment (same blend state in ES2, but formats differ), and the variant cache key must
  include the attachment format list.
- Background/clear: the clear background program stores one packed colour into the tile buffer; the
  EOT program's per-attachment state words then emit it to each attachment, so a same-colour
  `glClear` works once (2) and (3) are in. Per-attachment `glClearBuffer` colours and MRT *load*
  backgrounds (fetch each target's previous content per attachment) are v1 limitations to document -
  load on MRT should fall back to a clear or the app's own writes.
- Caps: `caps->max_render_targets = 4` (u_init_pipe_screen_caps defaults to 1; ES2
  `EXT_draw_buffers`/`NV_draw_buffers` are already advertised by st for ES2, so the driver must not
  lie: today those extensions are advertised while a second attachment would be silently ignored).
- Test: new `gltri` mode with 2 RGBA8 attachments, `glDrawBuffersEXT`, fragment writes
  `gl_FragData[0]=red`, `[1]=blue`, clear both, `glReadPixels` each in turn; compare against zink
  (zink reports GLES 3.1 so it has MRT). Add `rt8test`-style pixel checks to the gate.


### End-of-session status 2026-10-30 (patch series 0357, head 2a77f280)

Completed on the ES2 axis: 72 extensions, all backed by verification probes; one-command gate
`tools/verify/run-all.sh` (17 groups) all pass; cube maps, EOT cache, ISP tile config, honesty
withdrawals, border/mirror clamp, anisotropy, emulated polygon offset, half-float colour targets
(`EXT_color_buffer_half_float`). glmark2: native 806/806 vs zink 775/777 vs vendor 1226/1196.

End-of-session status 2026-10-31 (patch series 0361, head 51b209dc) supersedes block 1 below: the
copy replay was launching the wrong TQ shader (16-word 0x7340 instead of the 20-word 0x73c0 the IPF
control stream's kickusc program at PDS 0x42000 names) and never installed the IPF control stream
itself; both are fixed in probe 0361 and every input is now byte-exact (except PDS+0x1e40, which 0361
zeroed - see TA-KICK-DISASSEMBLY.md round 251). The replay still stores
nothing, but a kernel-side decode of the firmware's CCB shows it is a **hard fault**, not silence:
`CTXRESET reason=1 (GUILTY_LOCKUP) dm=3 flags=0x1 fault=0xe00004b080` - the ISP data master page-faults
on the texture-state DMA source `0x800004b080` resolved with the USC-heap base (`0xe000000000`) as its
upper part. Next step: diff the fw `rogue_fwif_cmd_transfer` for the reference vs the replay with a
temporary kernel print, then find the PDS/ISP DMA address-base state the reference sets up. See
TA-KICK-DISASSEMBLY.md round-161 and captures/tq-fault/. (Superseded, round 251: the missing piece was
the unitex program at PDS+0x1e40, not DMA address-base state.)

End-of-session status 2026-10-31 round-162 (patch series 0362, head 41f0d30d): the firmware command
is now **byte-identical** to the reference's (only the deliberately patched clear register differs);
the last job-description difference was `ROGUE_TRANSFER_FLAGS_SINGLE_CORE` (the reference always sets
it; the probe now does too). The replay still faults in the ISP data master, and the fault address
tracks the **first dword of the PDS program named by the IPF control stream's texture-database field**,
resolved against the USC/PDS heap base - i.e. that program's first word is consumed as an address. Next:
same-run capture of both texture-data programs *and* both control streams with per-pass tags (the copy
blit builds two passes), then replay the matching pass; if it still faults, the remainder is per-context
firmware state and the TQ path needs a transfer-context init job. **Superseded (TA-KICK-DISASSEMBLY.md
round 251):** the remainder was not firmware state: the probe installed the unitex program at
PDS+0x1e40 as two zero words; with the generated program the replay copies 4096/4096 and no init job
is needed.

Open blocks, each with its precise next step:
1. **Transfer-job copy replay**: see round-162 above - job description proven identical; remaining
   question is which control-stream/texture-data pair the reference executes per pass.
   **Resolved 2026-11-03 (TA-KICK-DISASSEMBLY.md round 251):** the remaining difference was the
   texture unicode program at PDS+0x1e40, installed as two zero words; generated with libpowervr_pds
   (patch 0392) the captured copy job copies 4096/4096 on the open kernel. Mip generation runs on
   native transfer jobs since patch 0399.
2. **Performance**: remaining gap is FP16 ALU; pco has an lp-fmad bit but it gives only ~2%, and the
   vendor's ~2x on shading/terrain/refract needs F16SOP single-op FP16 encodings that pco lacks entirely.
   Since then (TA-KICK-DISASSEMBLY.md rounds 243-250): the f16/F16SOP route is parked (243/245); a
   non-batchable render pass costs native ~0.30 vs vendor ~0.25 ms (246/248; desktop emits 10 per
   frame); compressing the RGB textures cut effect2d/desktop DRAM reads by 28-75 % for at most ~1 % fps
   (249; bandwidth vs decode cost not separated); 0388 and 0390 gained 2-7 % on the gl_FragCoord and
   client-texture scenes (249/250).
3. **ES3 core**: needs the transfer/twiddle work (1) for 3D/array/compressed/depth uploads.

## Session summary 2026-10-30 (patch series 0346, head 483a4890)

State: native driver is **ES 2.0**, 71 extensions (all advertised ES2 extensions backed by a
zink-matching probe), glmark2 three-way **native 806/805 vs zink 778/771 vs vendor 1211/1196**
(~0.67x vendor, ~1.04x zink). One-command gate `tools/verify/run-all.sh` runs 16 groups and passes.

Done this session (patches 0332-0346): MRT 2/4 + mixed formats, instancing + EXT_draw_instanced/
EXT_instanced_arrays, sRGB textures/targets + multi-dword colour outputs, derivatives/1010102/RGBA32F,
half-float linear, cube maps (six twiddled faces + per-face mip chains), 512-entry EOT cache (terrain CPU
12.1->1.9 ms/frame), ISP tile config derived from device features, withdrawn unimplemented EXT_frag_depth
and EXT_shadow_samplers, border-clamp sampling with a real border colour table, EXT_texture_mirror_clamp_to_edge,
anisotropic filtering, and an emulated glPolygonOffset (constant term exact via viewport depth shift,
slope term documented as not applied) + EXT_polygon_offset_clamp.

Performance profile conclusion: native beats zink on every per-primitive GPU path measured (fill, texture
nearest/linear, mip, cube, vertex, blending ~2x) and on CPU in every glmark2 scene; the only remaining GPU
gap is many-small-render-passes, attributed to GPU/firmware per-kick cost (submission batching measured
neutral, round-94).

Open items, in order of value:
1. **Transfer-job port** (unblocks depth-cube, compressed/ETC2, 3D/array, depth uploads). All RE is
   done: stream format decoded, field semantics confirmed from the reference source, PDS/USC programs
   and the per-command DMA space captured, and the address model solved (32-bit fields are
   heap-relative offsets; every heap base has low 32 bits zero). Remaining work is driver integration:
   transfer context + install captured pixel-event/kickusc/unitex programs + generate the DMA
   space/stream + submit/verify. Artifacts: `tools/verify/captures/tq-ref/` (streams, pds.dump,
   usc.dump, heap.dump (all zeros, TA-KICK-DISASSEMBLY.md round 251), dma.dump,
   decode_transfer_stream.py, vktq_copy.c).
2. **ES3 core block** (2D-array/3D, UBOs, integer formats, MSAA, primitive restart, occlusion queries,
   sampler objects, ES3 GLSL) - most of it also needs the transfer-job/upload work above.
3. Polygon-offset slope term and the hardware depth-bias integer mode (parked: the int-mode bit hangs
   this firmware even though the reference packs it always).
4. Per-scene GPU work for refract/terrain/shadow (all CPU/feature paths are done; the gap is the
   per-kick cost above).

Safety: never run GL harnesses with pvrsrvkm bound; `switch-safe.sh` now waits for DRM clients to close
before rmmod and for vendor firmware/shader images before starting display-manager (both races caused
hard resets on 2026-10-30).

5. Per-pass GPU kick cost (measured 2026-10-31, round 177): 0.256 ms/pass native vs 0.0065 ms/pass
   zink, one kick per render pass.  Batching the ioctls (patch 0367) is neutral; the next change is
   to merge several render passes into one geometry/PR/fragment job set (Vulkan command-buffer
   style), which is what the reference driver does.

6. Reference job granularity (measured 2026-10-31, round-177 addendum): zink's whole 27-pass frame is
   ONE geometry+PR+fragment job set (3 jobs per submit, 2 submits/frame).  Native pays one job set per
   render pass; its serial cost is GPU/firmware completion (0.189 ms/render) not the ioctl (0.015 ms).
   The next change must put several passes into one job set.

7. The reference batches render passes as hardware passes inside one sub-command, submitted as one
   geometry+PR+fragment job set (`pvr_arch_hw_pass.c`, `pvr_arch_render_job_submit`).  The next
   implementation step is to re-emit per-hw-pass state into a single control stream in
   `pvr_draw_flush()` instead of one static geometry/fragment stream per render.

### Implementation plan for the hw-pass merge (round 179, no code yet)

Goal: one geometry+PR+fragment job set per batch of up to 8 renders instead of one per render,
removing the 0.189 ms serial GPU completion per render.

1. Keep the per-render state that is currently baked into the static streams (`pvr_draw_flush`, lines
   ~2040-2245): `term`/`sc` blocks in the per-slot `d->gen` arena, `pbe_words[]`, EOT program offset
   (`draw_eot_program()`), ZLS/bgnd pieces of `fstream`, and the control-stream commands
   (`pvr_csb_emit_ppp_state` + `pvr_csb_emit_stream_terminate`).
2. Build one batch control stream in a batch BO: for each render append (a) the per-hw-pass register
   state the reference emits in `pvr_setup_emit_state()` / `pvr_setup_pbe_state()`
   (`pvr_arch_cmd_buffer.c:1622+`), (b) its PPP state block pointer, (c) one stream terminate at the
   end of the batch only.
3. Build one geometry static stream (`pvr_geom_static_stream`, once) referencing the batch control
   stream, and one fragment static stream with the batch-invariant ISP/EOT defaults.
4. `struct pvr_render_batch_entry` then carries only the batch stream address/length; submit one job
   set for the whole batch.
5. Keep the `NO_DEFER` and CPU-reader submission points; only the job granularity changes.
6. Open question to answer first: the exact per-hw-pass command encoding the reference uses for the
   PBE/ZLS/scissor/EOT register writes inside the control stream (trace `pvr_setup_pbe_state()`'s
   `pbe_cs_words`/`pbe_reg_words` to their emit site and to the CSCB command definitions).

8. Mip generation: patch 0368 caches chains whose base contents are unchanged (glmark2 terrain
   20->23, refract 37->43 fps; gate all pass). Patch 0399 generates each regenerated level with one
   transfer job instead of a render job set (terrain 21->25, refract 38->41; chain 256x256
   2.18->0.63 ms). Remaining gap (vendor terrain 38, refract 54): the vendor builds a whole chain in
   one transfer kick of about 2 levels per pass (round 255); the large levels are bound by the
   four-fetch box shader, which one bilinear fetch per pixel would cut.
