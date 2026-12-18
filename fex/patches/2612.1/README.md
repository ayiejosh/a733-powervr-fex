# FEX-2612.1 local patch set (A733)

These are the A733 local patches rebased onto upstream **FEX-2612.1**
(`89de358992ff7d14a789010f320d067866d9697d`). Upstream FEX-2612.1 is ~1.9x faster
than the FEX-2609 build on single-threaded x86-64 work (OpenSSL SHA-256 238 ->
451 MB/s), but unpatched it regresses unaligned atomics (61 -> 0.75 Mops/s) and
thread create/join (106k -> 700k ns/op). This set keeps the faster JIT and restores
the local wins.

- `01-unaligned-atomic-backpatch.patch` — unchanged from the 2609 set; applies
  cleanly to 2612.1. Fixes the A733 `FEAT_LSE2`-less unaligned-atomic trap path.
- `02-thread-context-pooling.patch` — rebased for 2612.1:
  - code-buffer initial size moved to `SharedCodeBufferManager.cpp`;
  - `ContextImpl` destructor/pool methods added to the 2612.1 `Core.cpp`;
  - `LookupCache::ClearThreadLocalForPooling` reinserted before the private section;
  - alt-stack and call-ret stack pool members added at the current class locations.
  All other hunks apply cleanly.
- `05-smc-tracking-nullguard.patch` — unchanged and applies cleanly.

Measured after install to `/opt/fex-test` (`openssl speed -evp sha256`, pinned big
core): **462 MB/s** vs 238 MB/s; unaligned atomic **62 Mops/s** vs 0.75 unpatched;
thread create/join **111k ns/op** vs 700k unpatched / 106k on FEX-2609.

Build with `fex/build-fex-2612.sh` (fresh clone; run `--install` to replace
`/opt/fex-test/bin/FEX` and `FEXServer` and point both the boot-time binfmt
registration and `fex-server.service` at them).
