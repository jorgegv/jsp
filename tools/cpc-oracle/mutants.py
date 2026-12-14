#!/usr/bin/env python3
"""mutants.py - prove the CPC oracle's sensitivity with planted bugs (make cpc-oracle-mutants).

Each mutant is a small edit of a copy of lib/cpc (never the tree itself): one
or more (regex, replacement, occurrence) substitutions in one file, plus the
configurations whose code the edit reaches.  For every mutant and every one of
its configurations, the mutated sources are built as NEW against the pristine
sources as OLD, and oracle.py's full plan is run scenario by scenario until the
first mismatch.  A mutant is CAUGHT when some configuration shows a mismatch;
an edit that does not apply, or a mutated build that fails, is an ERROR (the
mutant list has gone stale), and both make the run fail.

  mutants.py [--src lib/cpc] [--out build/oracle/mutants] [--n 8] [--seed 1]
             [--only NAME,NAME...] [--list]
"""
import argparse
import os
import re
import shutil
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import cpco
import diff
import oracle

# a mutant that loops would otherwise run to the 2e9 T default counter
_run = cpco.run
cpco.run = lambda *a, **k: _run(*a, **dict(k, counter=60000000))

A = '2:byte'        # Model A, Mode 2 (rotating, MASK2 + LOAD1)
P1 = '1:pixel'      # Model B, Mode 1 (2 byte-columns per cell)
P0 = '0:pixel'      # Model B, Mode 0 (4 byte-columns per cell, row-padded DTT)

# (name, file, [(regex, replacement, occurrence)], configs)
MUTANTS = [
    # ---- jsp_redraw.asm: DTT walk (stage C1: row skip, walk in registers,
    # DTT cleared as read, inline background cell, FTT split) ----
    ('walk-row-or-short', 'jsp_redraw.asm', [(r'(rd_walk:\n\tld a,\(hl\)\n\t)REPT JSP_GEOM_DTT_ROWBYTES-1', r'\1REPT JSP_GEOM_DTT_ROWBYTES-2', 1)], [A, P0]),
    ('walk-rows-24', 'jsp_redraw.asm', [(r'ld b,25(\t+; B = rows left)', r'ld b,24\1', 1)], [A, P1]),
    ('walk-clean-cell-col', 'jsp_redraw.asm', [(r'(rd_bg_next:\n)\tinc b', r'\1\tnop', 1)], [A, P1]),
    ('scan-count', 'jsp_redraw.asm', [(r'ld b,JSP_GEOM_DTT_ROWBYTES(\t+; B = the row)', r'ld b,JSP_GEOM_DTT_ROWBYTES-1\1', 1)], [A, P1]),
    ('scan-b-not-saved', 'jsp_redraw.asm', [(r'\tld \(rd_smc_scan\+1\),a\n', '', 1)], [A, P0]),
    ('dtt-not-cleared', 'jsp_redraw.asm', [(r'\tld \(hl\),0(\t+; consumed)', r'\tnop\1', 1)], [A, P1]),
    ('row-5x', 'jsp_redraw.asm', [(r'\tadd a,c(\t+; A = 5 \* row)', r'\tnop\1', 1)], [A, P1]),
    ('m0-row-first-byte', 'jsp_redraw.asm', [(r'sub JSP_GEOM_DTT_ROWBYTES-1\n', 'sub JSP_GEOM_DTT_ROWBYTES-2\n', 1)], [P0, '0_imask:pixel']),
    ('bg-btt-index', 'jsp_redraw.asm', [(r'(\tpush hl\n)\tadd hl,hl\n(\tld de,_jsp_btt)', r'\1\2', 1)], [A, P1]),
    ('bg-scr-base', 'jsp_redraw.asm', [(r'or 0xC0\n(\tld h,a\t+; HL = the cell)', r'or 0xC1\n\1', 1)], [A, P1]),
    ('bg-blit-one-pass', 'jsp_redraw.asm', [(r'jr nc,rd_bg_lines', 'jr c,rd_bg_lines', 1)], [A, P1]),
    ('bg-col-step', 'jsp_redraw.asm', [(r'or 0xC0\n(\tld h,a\t+; back to line 0)', r'or 0xC8\n\1', 1)], [P1, P0]),
    ('bg-mono-parity', 'jsp_redraw.asm', [(r'bit 0,b', 'bit 1,b', 1)], ['1_mono:byte']),
    ('bg-mono-pixel-lo', 'jsp_redraw.asm', [(r'(\tinc l\n\tld a,\(de\)\n)\trlca\n', r'\1', 1)], ['1_mono:pixel']),
    ('nosprite-test', 'jsp_redraw.asm', [(r'(ld a,\(_jsp_frame_count\)\n\tor a\n\t)jr z,rd_bg_bits', r'\1jr rd_bg_bits', 1)], [A, P1]),
    ('split-no-ftt', 'jsp_redraw.asm', [(r'(ld h,_jsp_ftt/256.*\n)\tld a,\(hl\)\n', r'\1\txor a\n', 1)], [A, P0]),
    ('split-tail-stale', 'jsp_redraw.asm', [(r'(rd_split_rest:\n\tld hl,rd_byte_done\n)\tld \(rd_bg_tail\+1\),hl.*\n', r'\1', 1)], [A, P0]),
    ('cov-cell-index', 'jsp_redraw.asm', [(r'(\tld e,a\n)\tld d,0\n(rd_smc_cell:)', r'\1\tld d,1\n\2', 1)], [A, P1]),
    ('cov-col', 'jsp_redraw.asm', [(r'(\tld a,b\n)\tld \(cc_col\),a', r'\1\tinc a\n\tld (cc_col),a', 1)], [A, P1]),
    ('redraw-ix-lost', 'jsp_redraw.asm', [(r'\tld ix,\(rd_saved_ix\)\n', '', 1)], [A, P1]),
    ('redraw-afx-used', 'jsp_redraw.asm', [(r'(\nrd_bg_cell:\n)', "\\1\tex af,af'\n", 1)], [A]),
    ('redraw-below-sp', 'jsp_redraw.asm', [(r'(\tpush hl\t+; HL -> it\n)', r'\1\tinc sp\n\tinc sp\n', 1),
                                           (r'(\n)(\tpop hl\t+; HL -> the row.s first DTT byte)', r'\1\tdec sp\n\tdec sp\n\2', 1)], [A, P1]),

    # ---- jsp_covered.asm: covered-cell compositing ----
    ('sweep-skip-r1', 'jsp_covered.asm', [(r'(jr c,cc_sweep_hit\n\t)jr nz,cc_sweep_skip', r'\1jr cc_sweep_skip', 1)], [A, P1]),
    ('sweep-stride', 'jsp_covered.asm', [(r'ld de,16(\t+; sizeof)', r'ld de,17\1', 1)], [A]),
    ('a-col-c1', 'jsp_covered.asm', [(r'(jp c,cc_col_ok\n\t)jp nz,cc_comp_next', r'\1jp cc_comp_next', 1)], [A, '1:byte']),
    ('a-pdc-clamp', 'jsp_covered.asm', [(r'(ld a,\(ix\+7\)\n\t)dec a(\t+; pdc = cols-1)', r'\1nop\2', 1)], [A, '0:byte']),
    ('a-i-cs', 'jsp_covered.asm', [(r'ld e,\(ix\+4\)(\t+; DE = cs\ncc_i_add:)', r'ld e,8\1', 1)], [A, '1:byte']),
    ('a-seed-7', 'jsp_covered.asm', [(r'\tldi\n(cc_seeded:)', r'\1', 1)], [A, '0:byte']),
    ('a-graph-left', 'jsp_covered.asm', [(r'(sbc hl,de\t+; HL = graph_left)', r'\1' + '\n\tinc hl', 1)], [A, '1:byte']),
    ('a-lb-as-rb', 'jsp_covered.asm', [(r'jp z,cc_draw_lb', 'jp z,cc_draw_rb', 1)], [A, '0:byte']),
    ('a-mid-type', 'jsp_covered.asm', [(r'jr nz,cc_mid_mask', 'jr z,cc_mid_mask', 1)], ['1_imask:byte', A]),
    ('a-fast-type', 'jsp_covered.asm', [(r'jr nz,cc_fast_mask', 'jr z,cc_fast_mask', 1)], ['2_fast:byte', '0_fast:byte']),
    ('rottbl-msb-unset', 'jsp_covered.asm', [(r'(ld a,\(ix\+6\)\t+; rottbl_msb\n)\tld \(_jsp_current_rottbl_msb\),a', r'\1', 1)], [A, '1:byte']),
    ('draw-unseeded', 'jsp_covered.asm', [(r'jr nz,cc_do_draw(\t+; composited)', r'jr cc_do_draw\1', 1)], [A, P1]),
    ('clip-col-edge', 'jsp_covered.asm', [(r'(cp d\t+; CF if col < col\+width \(inside\)\n\t)jr nc,cc_clip_out', r'\1jr z,cc_clip_out', 1)], [A, P1]),
    ('clip-height', 'jsp_covered.asm', [(r'(ld a,\(hl\)\t+; rect->row\n\tinc hl\n\tinc hl\n)\tinc hl', r'\1', 1)], [A, P1]),
    ('b-overlap-b1', 'jsp_covered.asm', [(r'add a,JSP_GEOM_COLBYTES-1(\t+; B1)', r'add a,JSP_GEOM_COLBYTES-2\1', 1)], [P1, P0]),
    ('b-kloop-short', 'jsp_covered.asm', [(r'cp JSP_GEOM_COLBYTES\n(\tjp c,cb_kloop)', r'cp JSP_GEOM_COLBYTES-1\n\1', 1)], [P1, P0]),
    ('b-pdc-clamp', 'jsp_covered.asm', [(r'(ld a,\(ix\+7\)\n\t)dec a(\ncb_pdc_done:)', r'\1nop\2', 1)], [P1, P0]),
    ('b-basei', 'jsp_covered.asm', [(r'(cb_basei_add:\n\tadd hl,de\n)', r'\1\tadd hl,de\n', 1)], [P1, P0]),
    ('b-dst-slot', 'jsp_covered.asm', [(r'ld hl,cc_scratch\n(\tadd hl,de\n\tld \(cc_dst\),hl)', r'ld hl,cc_scratch+1\n\1', 1)], [P1, P0]),
    ('b-seed-short', 'jsp_covered.asm', [(r'REPT JSP_GEOM_COLBYTES\*8\n', 'REPT JSP_GEOM_COLBYTES*8-1\n', 1)], [P1, P0]),
    ('b-fast-type', 'jsp_covered.asm', [(r'jr nz,cb_fast_mask', 'jr z,cb_fast_mask', 1)], ['1_fast:pixel', '0_fast:pixel']),
    ('b-rottbl-msb-unset', 'jsp_covered.asm', [(r'(ld a,\(ix\+6\)\t+; rottbl_msb \(same for all byte-columns\)\n)\tld \(_jsp_current_rottbl_msb\),a', r'\1', 1)], [P1, P0]),

    # ---- jsp_covered_mono.asm: MONO (1bpp on Mode 1) ----
    ('mono-expand-hi', 'jsp_covered_mono.asm', [(r'(mte_hi:\n\tld a,\(hl\)\n\t)and 0xF0', r'\1and 0xE0', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mono-expand-lo', 'jsp_covered_mono.asm', [(r'(mte_l:\n\tld a,\(hl\)\n\tand 0x0F\n)\trlca\n', r'\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mono-left-col', 'jsp_covered_mono.asm', [(r'\tdec a(\t+; jl = j-1)', r'\tnop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mono-spill', 'jsp_covered_mono.asm', [(r'jr c,mono_this_real', 'jr mono_this_real', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mono-kloop-short', 'jsp_covered_mono.asm', [(r'cp JSP_GEOM_COLBYTES\n(\tjp c,mono_kloop)', r'cp JSP_GEOM_COLBYTES-1\n\1', 1)], ['1_mono:pixel']),

    # ---- jsp_frame.asm: per-frame sprite precompute ----
    ('frame-r1-aligned', 'jsp_frame.asm', [(r'(jr nz,rb_r1\n)\tdec a', r'\1\tnop', 1)], [A, P1]),
    ('frame-c1-aligned', 'jsp_frame.asm', [(r'(jr nz,rb_c1\n)\tdec a', r'\1\tnop', 1)], [A, P1, '2_fast:byte']),
    ('frame-cs', 'jsp_frame.asm', [(r'ld a,16\nrb_cs:', 'ld a,8\nrb_cs:', 1)], [A, P1]),
    ('frame-imask-cs', 'jsp_frame.asm', [(r'ld a,8(\t+; \+4 cs = 8 always)', r'ld a,16\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('frame-base-disp', 'jsp_frame.asm', [(r'\tsla c(\t+; mask2: disp = yrot \* 2)', r'\tnop\1', 1)], [A, P1]),
    ('frame-rowstride', 'jsp_frame.asm', [(r'\tsla c\n\trl b(\t+; \* 16 for mask2)', r'\tnop\1', 1)], [A, P1]),
    ('frame-rottbl-msb', 'jsp_frame.asm', [(r'(add a,_jsp_rottbl/256\n\t)sub 2', r'\1sub 1', 1)], [A, P1]),
    ('frame-flags', 'jsp_frame.asm', [(r'and 0x03(\t+; bits 0,1)', r'and 0x02\1', 1)], [A, P1]),
    ('frame-clip-bottom', 'jsp_frame.asm', [(r'scf\n(\tsbc a,d)', r'or a\n\1', 1)], [A, P1]),
    ('frame-clip-cellshift', 'jsp_frame.asm', [(r'REPT JSP_GEOM_CELLSHIFT(\t+; c1 byte column)', r'REPT JSP_GEOM_CELLSHIFT+1\1', 1)], [P1, P0]),
    ('frame-row-active-reset', 'jsp_frame.asm', [(r'\tld a,0xFF(\t+; jsp_cc_row_active_row = 0xFF)\n\tld \(_jsp_cc_row_active_row\),a\n', '', 1)], [A, P1]),
    ('frame-count', 'jsp_frame.asm', [(r'(ld a,\(rb_n\)\t+; n\+\+\n\tinc a)', r'\1' + '\n\tinc a', 1)], [A]),

    # ---- jsp_sprite_defer.asm: deferred draw/move/park, mark_rect ----
    ('defer-r1-clamp', 'jsp_sprite_defer.asm', [(r'jr c,mrc_r1ok\n\tld a,24', r'jr c,mrc_r1ok\n\tld a,23', 1)], [A, P1]),
    ('defer-c1-clamp', 'jsp_sprite_defer.asm', [(r'ld a,JSP_GEOM_COLS-1\n', 'ld a,JSP_GEOM_COLS-2\n', 1)], [A, P0]),
    ('defer-c-empty', 'jsp_sprite_defer.asm', [(r'\tret c(\t+; c1 < c0 -> empty)', r'\tnop\1', 1)], [A, P1]),
    ('defer-r-empty', 'jsp_sprite_defer.asm', [(r'\tret c(\t+; r1 < r0 -> empty)', r'\tnop\1', 1)], [A, P0]),
    ('defer-mask-tbl', 'jsp_sprite_defer.asm', [(r'defb 0xFF,0xFE,0xFC,0xF8', 'defb 0xFF,0xFE,0xFE,0xF8', 1)], [A, P1]),
    ('defer-mask-one', 'jsp_sprite_defer.asm', [(r'\txor e\n(\tld c,a\t+; C = m0)', r'\tand e\n\1', 1)], [A, P0]),
    ('defer-mask-last', 'jsp_sprite_defer.asm', [(r'(; 0xFF << \(\(last & 7\) \+ 1\)\n)\tcpl\n', r'\1', 1)], [A, P1]),
    ('defer-row-stride', 'jsp_sprite_defer.asm', [(r'ld de,JSP_GEOM_DTT_ROWBYTES\n', 'ld de,JSP_GEOM_DTT_ROWBYTES+1\n', 1)], [A, P0]),
    ('defer-two-step', 'jsp_sprite_defer.asm', [(r'add a,JSP_GEOM_DTT_ROWBYTES-1\n', 'add a,JSP_GEOM_DTT_ROWBYTES-2\n', 1)], [A, P1]),
    ('defer-two-step-b0', 'jsp_sprite_defer.asm', [(r'REPT JSP_GEOM_DTT_ROWBYTES-1\n', 'REPT JSP_GEOM_DTT_ROWBYTES\n', 1)], [P0]),
    ('defer-wide-step', 'jsp_sprite_defer.asm', [(r'ld a,JSP_GEOM_DTT_ROWBYTES-1\n\tsub c', 'ld a,JSP_GEOM_DTT_ROWBYTES\n\tsub c', 1)], [A, P1]),
    ('defer-wide-fill', 'jsp_sprite_defer.asm', [(r'\tdec a\n(\tld c,a\t+; C = n - 1)', r'\1', 1)], [A, P1]),
    ('defer-a-rowptr', 'jsp_sprite_defer.asm', [(r'\tadd a,d(\t+; 10\*r0)', r'\tnop\1', 1)], [A, '1:byte']),
    ('defer-b-rowptr', 'jsp_sprite_defer.asm', [(r'\tadd a,d(\t+; [35]\*r0)', r'\tnop\1', 1)], [P1, P0]),
    ('defer-c0-byte', 'jsp_sprite_defer.asm', [(r'(rrca\n\trrca\n\tand 0x1F\n)\tadd a,d\n', r'\1\tadd a,d\n\tinc a\n', 1)], [A, P1]),
    ('defer-aligned-r1', 'jsp_sprite_defer.asm', [(r'\tdec b(\t+; aligned: rows - 1)', r'\tnop\1', 1)], [A, P1]),
    ('defer-c1-width', 'jsp_sprite_defer.asm', [(r'(\tadd a,e\t+; c1 = c0 \+ W.*\n)', r'\1\tdec a\n', 1)], [A, P1]),
    ('defer-mono-dbl', 'jsp_sprite_defer.asm', [(r'\tadd a,a(\t+; MONO: a 1bpp column spans 2 cells)', r'\tnop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('defer-b-cellshift', 'jsp_sprite_defer.asm', [(r'REPT JSP_GEOM_CELLSHIFT\n(\tsrl a\n\tENDR\n\tld c,a)', r'REPT JSP_GEOM_CELLSHIFT+1\n\1', 1)], [P1, P0]),
    ('defer-x-shift', 'jsp_sprite_defer.asm', [(r'(\tENDR\t+; E = first byte column\n\tld d,\(hl\))', r'\tsrl d\n\trr e\n\1', 1)], [A, P0]),
    ('defer-clip-r1', 'jsp_sprite_defer.asm', [(r'(add a,\(hl\)\t+; cr1 = .*\n)\tdec a', r'\1\tnop', 1)], [A, P1]),
    ('defer-clip-c0', 'jsp_sprite_defer.asm', [(r'(cp e\n\t)jr c,mf_c0ok', r'\1jr z,mf_c0ok', 1)], [A, P1]),
    ('defer-clip-ptr', 'jsp_sprite_defer.asm', [(r'add a,7\n', 'add a,6\n', 1)], [A, P1]),
    ('defer-move-old', 'jsp_sprite_defer.asm', [(r'(; a move of an active sprite \?\n\t)jp z,', r'\1jp nz,', 1)], [A, P1]),
    ('defer-draw-as-move', 'jsp_sprite_defer.asm', [(r'jp nz,defer_place(\t+; +return)', r'jp nz,mv_flags\1', 1)], [A]),
    ('defer-old-ypos', 'jsp_sprite_defer.asm', [(r'\tld d,b(\t+; D = old ypos\n\tdec hl\n\tld c,\(hl\)\t+; C = cols\n\tdec hl\n\tld b,\(hl\)\t+; B = rows; HL = sp\n\tpush hl\n\tld hl,0\t+; clip = NULL \(old)', r'\tld d,c\1', 1)], [A, P1]),
    ('defer-same-r0', 'jsp_sprite_defer.asm', [(r'\tjr nz,mv_ydiff(\t+; ypos >> 3 changes)', r'\tnop\1', 1)], [A, P1]),
    ('defer-same-yclass', 'jsp_sprite_defer.asm', [(r'(\tand 0xF8\n)\tjr nz,mv_ydiff\n\tdec hl', r'\1\tnop\n\tdec hl', 1)], [A, P0]),
    ('defer-same-xlo', 'jsp_sprite_defer.asm', [(r'and XC_MASK % 256', 'and XC_MASK % 256 & 0xF7', 1)], [A, P1]),
    ('defer-same-xhi', 'jsp_sprite_defer.asm', [(r'and XC_MASK / 256', 'and 0', 1)], [A, P0]),
    ('defer-same-sub', 'jsp_sprite_defer.asm', [(r'and JSP_GEOM_COLBYTES-1', 'and 0', 1)], [P1, P0]),
    ('defer-same-subbyte', 'jsp_sprite_defer.asm', [(r'and XSUB_MASK\n\tjr z,mv_same', 'and XSUB_MASK\n\tjr mv_same', 1)], [P1, P0]),
    ('defer-no-register', 'jsp_sprite_defer.asm', [(r'\tcall _jsp_register_sprite', '\tnop', 1)], [A]),
    ('defer-retval', 'jsp_sprite_defer.asm', [(r'and 4\n(\tld l,a\t+; L = 0)', r'and 6\n\1', 1)], [A]),
    ('defer-retval-reg', 'jsp_sprite_defer.asm', [(r'ld l,4(\t+; return)', r'ld l,5\1', 1)], [A]),
    ('defer-uninit', 'jsp_sprite_defer.asm', [(r'\tjr z,defer_uninit', '\tnop', 1)], [A]),
    ('defer-xpos-hi', 'jsp_sprite_defer.asm', [(r'\tld \(hl\),d(\t+; sp->xpos = xpos \(high byte\))', r'\tld (hl),0\1', 1)], [A, P1]),
    ('defer-place-xhi', 'jsp_sprite_defer.asm', [(r'\tld \(hl\),d(\t+; xpos high)', r'\tld (hl),0\1', 1)], [A, P1]),
    ('park-flag', 'jsp_sprite_defer.asm', [(r'res 1,\(hl\)', 'res 0,(hl)', 1)], [A]),
    ('park-ix-used', 'jsp_sprite_defer.asm', [(r'(res 1,\(hl\).*\n)', r'\1\tpush hl\n\tpop ix\n', 1)], [A]),
    ('defer-afx-used', 'jsp_sprite_defer.asm', [(r'(\tcall mark_fp\t+; mark the NEW footprint)', "\tex af,af'\n\\1", 1)], [A]),

    # ---- jsp_rowcolindex.asm / jsp_screen.asm ----
    ('blit-a-7-lines', 'jsp_screen.asm', [(r'ld b,8\n(tile_line:)', r'ld b,7\n\1', 1)], [A, '1:byte']),
    ('blit-b-column', 'jsp_screen.asm', [(r'\tinc de(\t+; next column)', r'\tnop\1', 1)], [P1, P0]),
    ('blit-b-7-lines', 'jsp_screen.asm', [(r'ld b,8\n(tile_col_line:)', r'ld b,7\n\1', 1)], [P1, P0]),

    # ---- draw kernels ----
    ('k-mask2-mid', 'jsp_draw_mask2.asm', [(r'and b( +; mask it)', r'and c\1', 1)], [A, P1]),
    ('k-mask2-aligned', 'jsp_draw_mask2.asm', [(r'\tcp _jsp_rottbl/256 - 2\n\tjp z, _JSP_DRAW_MASK2NR\n', '', 1)], [A, '1:byte']),
    ('k-mask2nr', 'jsp_draw_mask2nr.asm', [(r'(ld e,\(ix\+3\)\n\tld a,\(hl\)\n\t)and e', r'\1or e', 1)], ['2_fast:byte', A]),
    ('k-mask2lb', 'jsp_draw_mask2lb.asm', [(r'ld e,\$ff', 'ld e,$fe', 1)], [A, P1]),
    ('k-mask2rb', 'jsp_draw_mask2rb.asm', [(r'\tld d,a\n\tinc d\n', '\tld d,a\n', 1)], [A, P1]),
    ('k-load1-mid', 'jsp_draw_load1.asm', [(r'\tor \(hl\)\n(\tCC_WR 2)', r'\1', 1)], [A, P1]),
    ('k-load1lb', 'jsp_draw_load1lb.asm', [(r'ld a,\(de\)\n(\tCC_WR 5)', r'ld a,(hl)\n\1', 1)], [A, P1]),
    ('k-load1rb', 'jsp_draw_load1rb.asm', [(r'\tld d,a\n\tinc d\n', '\tld d,a\n', 1)], [A, P1]),
    ('k-load1nr', 'jsp_draw_load1nr.asm', [(r'\tldi(\t; why the previous)', r'\tnop\1', 1)], ['2_fast:byte', '1_fast:pixel']),
    ('k-imask-mid', 'jsp_draw_imask.asm', [(r'\tor \(hl\)(\t+; A = G = IN\(this\))', r'\tand (hl)\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('k-imask-nr', 'jsp_draw_imask.asm', [(r'\tor c\n(\tld \(ix\+n\),a)', r'\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('k-imask-rb', 'jsp_draw_imask.asm', [(r'\tinc h(\t+; H = rottbl CARRY page \(constant\))', r'\tnop\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('k-imask-lut', 'jsp_draw_imask.asm', [(r'ld d,_jsp_imask_tbl/256(\t+; D = LUT page \(E set per line\))', r'ld d,_jsp_rottbl/256\1', 1)], ['1_imask:byte', '0_imask:pixel']),

    # ---- planted by the stage C0 review (f-clip-left-cellshift left out: equivalent,
    # a more conservative clip); the entry-register, interrupt, clip-edge and
    # layout ones need the oracle's random entry registers, deferred operations
    # with interrupts, clip rects at the footprint's edges and harness layouts ----
    # ---- review: walk (jsp_redraw.asm), replaced in stage C1 by bugs of the new walk ----
    ('r-split-rest-all', 'jsp_redraw.asm', [(r'(\txor c\n)\tld c,a(\t+; C = the dirty cells that are not foreground)', r'\1\tnop\2', 1)], [A, P0]),
    ('r-bg-cell-hi', 'jsp_redraw.asm', [(r'(rd_bg_cell:\n\tld hl,\(rd_smc_cell\+1\).*\n\tld e,b\n)\tld d,0', r'\1\tld d,e', 1)], [A, P1, '1:byte']),
    ('r-mono-bg-halves', 'jsp_redraw.asm', [(r'\tdec l\n(\tinc de\n)', r'\tnop\n\1', 1)], ['1_mono:pixel']),
    # ---- review: covered (jsp_covered.asm) ----
    ('c-b-ovl-eq', 'jsp_covered.asm', [(r'jp z,cb_ovl1', 'jp z,cc_comp_next', 1)], [P1, P0]),
    ('c-a-i-d0', 'jsp_covered.asm', [(r'(jr z,cc_no_i\n\tld b,a\n\t)ld d,0\n', r'\1', 1)], [A, '1:byte', '0:byte']),
    ('c-b-dst-k4', 'jsp_covered.asm', [(r'(ld a,\(cc_k\)\n\tadd a,a\n\tadd a,a\n)\tadd a,a\n', r'\1', 1)], [P1, P0]),
    ('c-slot-inc-l', 'jsp_covered.asm', [(r'(cc_comp_loop:\n\tld hl,\(cc_slot\)\n\tld e,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    # ---- review: frame precompute (jsp_frame.asm) ----
    ('f-xor-a-entry', 'jsp_frame.asm', [(r'(push ix\t+; preserve the C caller.s frame pointer\n\n)\txor a(\t+; n = 0)', r'\1\tnop\2', 1)], [A, P1]),
    ('f-clip-right-scf', 'jsp_frame.asm', [(r'scf\n(\tsbc a,e)', r'or a\n\1', 1)], [A, P1, P0]),
    ('f-type-lo-only', 'jsp_frame.asm', [(r'\tld a,\(ix\+9\)\n\tcp b\n\tjr nz,rb_notmask\n', '', 1)], [A, '1_imask:byte']),
    ('f-entry-inc-l', 'jsp_frame.asm', [(r'(rb_cs:\n\tENDIF\n\tld \(hl\),a\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    # ---- review: deferred ops (jsp_sprite_defer.asm), rewritten for stage C3's
    # code: the same categories (clip c1, mask, data below SP, a dropped
    # "redundant" register init, the DTT row index) ----
    ('d-clip-c1-over', 'jsp_sprite_defer.asm', [(r'(add a,\(hl\)\t+; cc1 = clip->col \+ clip->width - 1\n)\tdec a\n', r'\1', 1)], [A, P1]),
    ('d-mask-last-ofs', 'jsp_sprite_defer.asm', [(r'add a,\(mark_mask_tbl\+1\) % 256\n\tld l,a\n\tadc a,\(mark_mask_tbl\+1\) / 256', 'add a,mark_mask_tbl % 256\n\tld l,a\n\tadc a,mark_mask_tbl / 256', 1)], [A, P0, P1]),
    ('d-fp-below-sp', 'jsp_sprite_defer.asm', [(r'(mark_fp:\n)', r'\1\tpush hl\n\tpop hl\n\tld hl,0x5555\n', 1),
                                              (r'(\tld a,h\t+; clip == NULL \?)', '\tdec sp\n\tdec sp\n\tpop hl\n\\1', 1)], [A, P1]),
    ('d-park-clip', 'jsp_sprite_defer.asm', [(r'\tld hl,0(\t+; clip = NULL\n\tjp mark_fp)', r'\tnop\1', 1)], [A, P1]),
    ('d-row-c0-and', 'jsp_sprite_defer.asm', [(r'(rrca\n\trrca\n)\tand 0x1F\n(\tadd a,d\n)', r'\1\2', 1)], [A, P1]),
    # ---- review: kernels ----
    ('k-load1-ix5', 'jsp_draw_load1.asm', [(r'ld l,\(ix\+5\)', 'ld l,(ix+4)', 1)], [A, P1]),
    ('k-mask2-ix3', 'jsp_draw_mask2.asm', [(r'ld l,\(ix\+3\)(\n\tld c,\(hl\))', r'ld l,(ix+2)\1', 1)], [A, P0]),
    ('k-imask-border-or', 'jsp_draw_imask.asm', [(r'(and l\n)\tor e\n(\tCC_WR n\n\tENDM)', r'\1\2', 1)], ['1_imask:pixel', '0_imask:byte']),
    ('s-blit-a-src-inc-l', 'jsp_screen.asm', [(r'(tile_line:\n\tld a,\(hl\)\t+; src byte\n\tld \(de\),a\t+; -> screen\n\t)inc hl', r'\1inc l', 1)], [A, '2_fast:pixel']),

    # ---- planted by the stage C0 fix's verifier: the three marked "layout" survived
    # the four fixed harness layouts (caught by cpc-stress-layouts only) ----
    ('v-rb-regptr-inc-l', 'jsp_frame.asm', [(r'(ld d,\(hl\)\t+; DE = sp\n\t)inc hl\n(\tld \(rb_regptr\),hl)', r'\1inc l\n\2', 1)], [A, P1]),
    # layout: an 8-bit step inside a frame entry at +10 -> +11
    ('v-fs-base-inc-l', 'jsp_frame.asm', [(r'(\tsub c\n\tld \(hl\),a\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    # layout: Model B dst slot = cc_scratch + k*8 with an 8-bit add
    ('v-b-dst-8bit', 'jsp_covered.asm', [(r'ld hl,cc_scratch\n\tadd hl,de\n(\tld \(cc_dst\),hl)', r'ld hl,cc_scratch\n\tld a,l\n\tadd a,e\n\tld l,a\n\1', 1)], [P1, P0]),
    # layout: MONO tile expand, an 8-bit step into cc_scratch
    ('v-mono-mte-inc-e', 'jsp_covered_mono.asm', [(r'(mte_hi:\n\tld a,\(hl\)\n\tand 0xF0\n\tld \(de\),a\n\tinc hl\n\t)inc de', r'\1inc e', 1)], ['1_mono:pixel', '1_mono:byte']),
    ('v-imask-nr-inc-e', 'jsp_draw_imask.asm', [(r'(ld a,\(de\)\t+; G = graph \(no shift\)\n\t)inc de', r'\1inc e', 1)], ['1_imask:byte', '0_imask:pixel']),
    # (stage C3: v-markrect-b-entry, v-defer-afx and v-d-clip-c1-under rewritten
    # for the new jsp_sprite_defer.asm, same categories)
    ('v-move-entry-b', 'jsp_sprite_defer.asm', [(r'(_jsp_move_sprite:\n)', r'\1\tbit 7,b\n\tjp nz,_jsp_draw_sprite\n', 1)], [A, P1]),
    ('v-rb-below-sp', 'jsp_frame.asm', [(r'(\tpush hl\t+; save frame-entry pointer\n)(\tld hl,\(rb_regptr\))', r'\1\tpop hl\n\2', 1),
                                        (r'\tpop hl(\t+; restore frame-entry pointer\n\tpush de)', r'\tdec sp\n\tdec sp\n\tpop hl\1', 1)], [A, P1]),
    ('v-defer-afx', 'jsp_sprite_defer.asm', [(r'(_jsp_move_sprite:\n)', "\\1\tld a,1\n\tex af,af'\n", 1),
                                             (r'\tjp nz,defer_place(\t+; +return)', "\tex af,af'\n\txor a\n\tex af,af'\n\tjp nz,mv_flags\\1", 1),
                                             (r'(\tjr z,defer_uninit\t+;.*\n)', "\\1\tex af,af'\n\tor a\n\tex af,af'\n\tjp z,defer_place\n", 1)], [A, P1]),
    ('v-f-clip-top-1', 'jsp_frame.asm', [(r'(ld a,\(rb_r0\)\n\t)(cp \(hl\)\t+; r0 < row)', r'\1inc a\n\t\2', 1)], [A, P1]),
    ('v-cc-clip-bottom-1', 'jsp_covered.asm', [(r'(add a,\(hl\)\t+; A = rect->row \+ height\n\tld d,a\n\tld a,\(cc_row\)\n\t)cp d', r'\1inc a\n\tcp d', 1)], [A, P1]),
    ('v-d-clip-c1-under', 'jsp_sprite_defer.asm', [(r'(\tcp c\t+; if \( c1 > cc1 \) c1 = cc1;\n\tjr nc,mark_rect_core\n)\tld c,a', r'\1\tdec a\n\tld c,a', 1)], [A, P1]),
    # a 9th write of the Model A blit that lands in page 0 only (0x0000-0x002F)
    ('v-blit-page0', 'jsp_screen.asm', [(r'(\tdjnz tile_line\n)\tret', r'\1\tld a,d\n\tor a\n\tret nz\n\tld a,e\n\tcp 0x30\n\tret nc\n\tld (de),a\n\tret', 1)], [A, '1:byte']),
    ('v-m0fast-xrot', 'jsp_cpc_geom.inc', [(r'(IFDEF CPC_MODE0_FAST\n\tdefc JSP_PPB_SHIFT = 1\n\tdefc JSP_XROT_MASK = )0', r'\g<1>1', 1)], ['0_fast:pixel', '0_fast:byte']),
]


def apply(src_dir, dst_dir, fname, edits):
    """Copy src_dir to dst_dir and apply the edits to fname; return an error or None."""
    if os.path.exists(dst_dir):
        shutil.rmtree(dst_dir)
    shutil.copytree(src_dir, dst_dir)
    path = os.path.join(dst_dir, fname)
    text = open(path).read()
    for rx, repl, nth in edits:
        ms = list(re.finditer(rx, text))
        if len(ms) < nth:
            return 'edit %r matches %d times, occurrence %d wanted' % (rx, len(ms), nth)
        m = ms[nth - 1]
        text = text[:m.start()] + m.expand(repl) + text[m.end():]
    open(path, 'w').write(text)
    return None


class LazyPairs:
    """The pairs of a configuration, one per harness layout, each built when a
    scenario first runs in it (most mutants are caught before most are used)."""
    def __init__(self, n, make):
        self.n, self.make, self.pairs = n, make, {}

    def __len__(self):
        return self.n

    def __getitem__(self, i):
        if i not in self.pairs:
            self.pairs[i] = self.make(i)
        return self.pairs[i]


def first_mismatch(pairs, n, seed):
    """Run oracle.py's full plan until the first mismatch: (op, kind, ints, it, why) or None.
    pairs: one per harness layout (oracle.layouts); the plan goes round them as in oracle.py."""
    done = 0
    for op, kind, cnt, ints in oracle.plan(n, True):
        for it in range(cnt):
            why = pairs[(done + it) % len(pairs)].scenario(op, kind, seed, it, ints)[0]
            if why:
                return op, kind, ints, it, why
        done += cnt
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--src', default='lib/cpc')
    ap.add_argument('--out', default='build/oracle/mutants')
    ap.add_argument('--n', type=int, default=8)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--only', default='')
    ap.add_argument('--list', action='store_true')
    a = ap.parse_args()
    muts = MUTANTS
    if a.only:
        want = a.only.split(',')
        muts = [m for m in MUTANTS if m[0] in want]
        missing = set(want) - set(m[0] for m in muts)
        if missing:
            sys.exit('unknown mutants: %s' % ' '.join(sorted(missing)))
    if a.list:
        for name, f, _, cfgs in muts:
            print('%-24s %-24s %s' % (name, f, ' '.join(cfgs)))
        return
    os.makedirs(a.out, exist_ok=True)
    t0 = time.time()
    olds = set()
    caught = errors = 0
    survivors = []
    for name, fname, edits, cfgs in muts:
        msrc = os.path.join(a.out, 'src')
        err = apply(a.src, msrc, fname, edits)
        verdict = None
        if not err:
            for cfg in cfgs:
                try:        # the layouts of the mutated library (its probe build)
                    lays, first = oracle.layouts(a.out, msrc, cfg, 16)
                except SystemExit:
                    err = 'mutated build failed for %s' % cfg
                    break

                def make(i, cfg=cfg, lays=lays, first=first):
                    lay = lays[i]
                    tag = '%s_%d_%d_%d_%d' % ((cfg.replace(':', '_'),) + lay)
                    if tag not in olds:
                        oracle.build(a.out, 'old_' + tag, a.src, cfg, 16, lay)
                        olds.add(tag)
                    oracle.build(a.out, 'mut_' + tag, msrc, cfg, 16, lay)
                    oracle.check_layout(a.out, 'mut_' + tag, lay, first)
                    return diff.Pair(a.out, 'old_' + tag, 'mut_' + tag, cfg, a.seed)
                hit = first_mismatch(LazyPairs(len(lays), make), a.n, a.seed)
                if hit:
                    op, kind, ints, it, why = hit
                    verdict = 'CAUGHT    %-13s %s/%s%s #%d: %s' % (
                        cfg, op, kind, ' ints' if ints else '', it, '; '.join(why[:2]))
                    break
        if err:
            errors += 1
            print('MUTANT %-24s ERROR     %s' % (name, err))
        elif verdict:
            caught += 1
            print('MUTANT %-24s %s' % (name, verdict[:150]))
        else:
            survivors.append(name)
            print('MUTANT %-24s SURVIVED  (%s)' % (name, ' '.join(cfgs)))
        sys.stdout.flush()
    ok = caught == len(muts)
    print('MUTANTS: %s (%d/%d caught, %d survived, %d errors, %.0f s)' % (
        'PASS' if ok else 'FAIL', caught, len(muts), len(survivors), errors, time.time() - t0))
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
