# lib/cpc — Amstrad CPC platform layer

The CPC implementations of the per-platform part of JSP: the redraw walk
(`jsp_redraw.asm`), the per-frame precompute (`jsp_frame.asm`), the cells
sprites cover (`jsp_covered.asm`), the direct-to-screen kernels
(`jsp_draw_direct.asm`; `jsp_draw_mono.asm` in `CPC_MODE1_MONO`), the scratch
kernels (`jsp_draw_mask2*.asm`, `jsp_draw_load1*.asm`, `jsp_draw_imask.asm`),
the deferred sprite operations (`jsp_sprite_defer.asm`), `jsp_rowcolindex`,
`jsp_draw_screen_tile` (`jsp_screen.asm`) and the per-mode geometry constants
(`jsp_cpc_geom.inc`).  The `cpc-*` Makefile targets build these files with
`lib/*` and `-DJSP_TARGET_CPC`; each `.asm` file is guarded by `IFDEF JSP_TARGET_CPC`.
See the CPC section of `doc/ENGINE.md`.
