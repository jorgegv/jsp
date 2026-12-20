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
import math
import os
import re
import shutil
import sys
import random
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import cpco
import diff
import gen
import oracle

# a mutant that loops would otherwise run to the 2e9 T default counter
_run = cpco.run
cpco.run = lambda *a, **k: _run(*a, **dict(k, counter=60000000))

A = '2:byte'        # Model A, Mode 2 (rotating, MASK2 + LOAD1)
P1 = '1:pixel'      # Model B, Mode 1 (2 byte-columns per cell)
P0 = '0:pixel'      # Model B, Mode 0 (4 byte-columns per cell, row-padded DTT)

# (name, file, [(regex, replacement, occurrence)], configs[, layouts])
# layouts, for a mutant that only shows when a pointer it steps crosses a page
# boundary: the harness layouts it is run in (the others run the original
# code), so that the small plan of this run meets that boundary.
# {'kf': {k...}}: those whose jsp_frame_sprites boundary falls after k bytes;
# {'obj': (label, {k...})}: those whose pad puts that data object of the
# library across a boundary after its first k bytes.
# {'second_scan': (kf, kind)}: instead of the plan, second_scan()'s fixed
# scenario at registry 20 (see there).
# {'n': n}: a longer plan for this mutant (a scratch kernel that, since T11,
# only draws the sprites below the top one of a cell: fewer scenarios reach it).
MUTANTS = [
    # ---- jsp_redraw.asm: DTT walk (stage C1: row skip, walk in registers,
    # DTT cleared as read, inline background cell, FTT split) ----
    ('walk-row-or-short', 'jsp_redraw.asm', [(r'(rd_walk:\n\tld a,\(hl\)\n\t)REPT JSP_GEOM_DTT_ROWBYTES-1', r'\1REPT JSP_GEOM_DTT_ROWBYTES-2', 1)], [A, P0]),
    ('walk-rows-24', 'jsp_redraw.asm', [(r'ld b,25(\t+; B = rows left)', r'ld b,24\1', 1)], [A, P1]),
    ('walk-clean-cell-col', 'jsp_redraw.asm', [(r'(rd_bg_next:\n)\tinc b', r'\1\tnop', 1)], [A, P1]),
    # (stage C6: the row's DTT bytes unrolled, one rd_byte_k entry per byte)
    ('scan-count', 'jsp_redraw.asm', [(r'(rd_scan:\n\tREPTI k, .*\n\t)IF k < JSP_GEOM_DTT_ROWBYTES\n', r'\1IF k < JSP_GEOM_DTT_ROWBYTES-1\n', 1)], [A, P1]),
    ('scan-hl-not-saved', 'jsp_redraw.asm', [(r'\tld \(rd_smc_l\+1\),hl(\t+; HL is restored)', r'\tnop\1', 1)], [A, P0]),
    ('scan-k-col', 'jsp_redraw.asm', [(r'\tld b,8\*k(\t+; B = column)', r'\tld b,8*k+1\1', 1)], [A, P1]),
    ('scan-k-entry', 'jsp_redraw.asm', [(r'call nz,rd_byte_k \+ RD_BYTE_K_SIZE \* k', 'call nz,rd_byte_k + RD_BYTE_K_SIZE * ( k / 2 )', 1)], [A, P0]),
    ('scan-k-fallthrough', 'jsp_redraw.asm', [(r'IF k < JSP_GEOM_DTT_ROWBYTES - 1\n(\tjr rd_byte)', r'IF k < JSP_GEOM_DTT_ROWBYTES - 2\n\1', 1)], [A, P1]),
    ('dtt-not-cleared', 'jsp_redraw.asm', [(r'\tld \(hl\),0(\t+; consumed)', r'\tnop\1', 1)], [A, P1]),
    ('row-5x', 'jsp_redraw.asm', [(r'\tadd a,c(\t+; A = 5 \* row)', r'\tnop\1', 1)], [A, P1]),
    ('m0-row-first-byte', 'jsp_redraw.asm', [(r'sub JSP_GEOM_DTT_ROWBYTES-1\n', 'sub JSP_GEOM_DTT_ROWBYTES-2\n', 1)], [P0, '0_imask:pixel']),
    ('bg-btt-index', 'jsp_redraw.asm', [(r'(\tpush hl\n)\tadd hl,hl\n(\tld de,_jsp_btt)', r'\1\2', 1)], [A, P1]),
    ('bg-scr-base', 'jsp_redraw.asm', [(r'or JSP_CPC_SCREEN_BASE / 256\n(\tld h,a\t+; HL = the cell)', r'or JSP_CPC_SCREEN_BASE / 256 + 1\n\1', 1)], [A, P1]),
    # stage C5, X4: the unrolled background blit
    ('x4-bg-lines', 'jsp_redraw.asm', [(r'(MACRO RD_BG_COLUMN\n\t)REPT 7', r'\1REPT 6', 1)], [A, P1]),
    ('x4-bg-line-step', 'jsp_redraw.asm', [(r'ld bc,0x0800(\n\tREPT JSP_GEOM_COLBYTES-1)', r'ld bc,0x0700\1', 1)], [P1, P0]),
    ('x4-bg-col-step', 'jsp_redraw.asm', [(r'sub 0x38\n(\tld h,a\t+; back to line 0)', r'sub 0x30\n\1', 1)], [P1, P0]),
    ('x4-bg-col-l', 'jsp_redraw.asm', [(r'(\tld h,a\t+; back to line 0\n)\tinc l', r'\1\tnop', 1)], [P1, P0]),
    ('x4-bg-col-de', 'jsp_redraw.asm', [(r'(\tRD_BG_COLUMN\n)\tinc de\n', r'\1', 1)], [P1, P0]),
    ('x4-bg-bc-lost', 'jsp_redraw.asm', [(r'\tpush bc\n(\tld bc,0x0800\n)', r'\1', 1), (r'(\tRD_BG_COLUMN\n)\tpop bc\n', r'\1', 1)], [P1, P0]),
    ('bg-mono-parity', 'jsp_redraw.asm', [(r'bit 0,b', 'bit 1,b', 1)], ['1_mono:byte']),
    ('split-no-ftt', 'jsp_redraw.asm', [(r'(ld h,_jsp_ftt/256.*\n)\tld a,\(hl\)\n', r'\1\txor a\n', 1)], [A, P0]),
    ('redraw-ix-lost', 'jsp_redraw.asm', [(r'\tld ix,\(rd_saved_ix\)\n', '', 1)], [A, P1]),
    ('redraw-afx-used', 'jsp_redraw.asm', [(r'(\nrd_bg_cell:\n)', "\\1\tex af,af'\n", 1)], [A]),
    ('redraw-below-sp', 'jsp_redraw.asm', [(r'(\tpush hl\t+; HL -> it\n)', r'\1\tinc sp\n\tinc sp\n', 1),
                                           (r'(\n)(\tpop hl\t+; HL -> the row.s first DTT byte)', r'\1\tdec sp\n\tdec sp\n\2', 1)], [A, P1]),

    # ---- stage C2: the row list (jsp_redraw.asm, T6), replacing the walk's
    # covered-cell call, the frame-without-sprites test and the split tail ----
    ('list-row-test', 'jsp_redraw.asm', [(r'(\tsub \(hl\)\t+; row - rmin\n)', r'\1\tinc a\n', 1)], [A, P1]),
    ('list-nrows-eq', 'jsp_redraw.asm', [(r'(cp \(hl\)\t+; below nrows\?\n\t)jr c,rd_list_add', r'\1jr z,rd_list_add', 1)], [A, P0]),
    ('list-skip-step', 'jsp_redraw.asm', [(r'add a,15(\t+; a C array)', r'add a,16\1', 1)], [A, P1]),
    ('list-skip-inc-h', 'jsp_redraw.asm', [(r'(jr nc,rd_list_skip\n)\tinc h\n', r'\1', 1)], [A, P1]),
    ('list-step-inc-h', 'jsp_redraw.asm', [(r'(jr nc,rd_list_step\n)\tinc h(\t+; HL -> the next entry)', r'\1\tnop\2', 1)], [A, P1]),
    ('list-gv-inc-l', 'jsp_redraw.asm', [(r'(\tld a,\(hl\)\n)\tinc hl(\t+; HL -> \+4 cmin)', r'\1\tinc l\2', 1)], [A, P1]),
    ('list-link-hi', 'jsp_redraw.asm', [(r'\tld \(hl\),d(\t+; link = &entry.cmin)', r'\tnop\1', 1)], [A, P0]),
    ('list-next-link', 'jsp_redraw.asm', [(r'\tld d,h(\t+; DE = the next link to set)', r'\tld d,h\n\tinc e\1', 1)], [A, P1]),
    ('list-cs16', 'jsp_redraw.asm', [(r'jr c,rd_list_cs16', 'jr nc,rd_list_cs16', 1)], [A, P1, '1_mono:byte']),
    ('list-imask-cs', 'jsp_redraw.asm', [(r'(\texx\n)\tadd hl,bc(\t+; cs = 8 always)', r'\1\tadd hl,de\2', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('list-rowgraph-hi', 'jsp_redraw.asm', [(r'(\tld a,h\n\texx\n\tld \(hl\),a)(\t+; HL -> \+10)', r'\tld a,h\n\tinc a\n\texx\n\tld (hl),a\2', 1)], [A, P1]),
    ('list-row8', 'jsp_redraw.asm', [(r'\tld b,0(\t+; BC. = row \* 8)', r'\tld b,1\1', 1)], [A, '1:byte']),
    ('list-row16', 'jsp_redraw.asm', [(r'\tadd hl,hl\n(\tex de,hl\t+; DE. = row \* 16)', r'\1', 1)], [A, P1]),
    ('list-row8-imask', 'jsp_redraw.asm', [(r'(\tadd a,a\t+; A = row \* 8.*)', r'\1\n\tinc a', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('list-end-marker', 'jsp_redraw.asm', [(r'ld bc,rd_list_end\n', 'ld bc,rd_list_end+2\n', 1)], [A, P1]),
    ('list-mode-empty', 'jsp_redraw.asm', [(r'jr z,rd_list_mode', 'jr rd_list_mode', 1)], [A, P1]),
    ('list-mode-tail', 'jsp_redraw.asm', [(r'\tld \(rd_bg_tail\+1\),de\n', '', 1)], [A, P0]),
    ('mode-init-tail', 'jsp_redraw.asm', [(r'(\tld \(rd_byte_mode\+1\),hl\n)\tld \(rd_bg_tail\+1\),hl\n', r'\1', 1)], [A, P1]),
    ('split-fg-tail', 'jsp_redraw.asm', [(r'\tld \(rd_bg_tail\+1\),hl(\t+; a background cell goes back to the background loop)', r'\tnop\1', 1)], [A, P0]),
    ('split-rest-tail', 'jsp_redraw.asm', [(r'\tld \(rd_bg_tail\+1\),hl(\t+; a background cell goes back to the sprite loop)', r'\tnop\1', 1)], [A, P0]),
    ('row-cell-store', 'jsp_redraw.asm', [(r'\tld \(rd_row_cell\),hl\n', '\tinc hl\n\tld (rd_row_cell),hl\n', 1)], [A, P1]),
    ('bg-cell-hi', 'jsp_redraw.asm', [(r'(rd_bg_cell:\n\tld hl,\(rd_row_cell\).*\n\tld e,b\n)\tld d,0', r'\1\tld d,e', 1)], [A, P1, '1:byte']),
    # stage C6, part 2: a row list of one entry sends a covered cell straight
    # to dc_single (rd_smc_one); the count, the test, the target, A
    ('one-init-2', 'jsp_redraw.asm', [(r'ld ixl,1(\t+; IXL = 1 - entries linked)', r'ld ixl,2\1', 1)], [A, P1, '1_mono:byte']),
    ('one-test-inv', 'jsp_redraw.asm', [(r'jr nz,rd_list_more', 'jr z,rd_list_more', 1)], [A, P0, '1_mono:pixel']),
    ('two-first-test', 'jsp_redraw.asm', [(r'jr c,rd_list_more(\t+; cmin2 is a column of the first one)', r'nop\1', 1)], [A, P1]),
    ('two-second-test', 'jsp_redraw.asm', [(r'jr c,rd_list_more(\t+; cmin1 is a column of the second one)', r'nop\1', 1)], [A, P0]),
    ('two-only', 'jsp_redraw.asm', [(r'jr nz,rd_list_more(\t+; IXL = 0xFF: two entries)', r'nop\1', 1)], [A, P1, '1_mono:byte']),
    ('two-ncols', 'jsp_redraw.asm', [(r'ld c,\(hl\)(\t+; C = ncols1)', r'ld c,1\1', 1)], [A, P1]),
    # stage C6, part 2: a row reuses the list of the row above (rd_reuse)
    # unless the change map (rd_chg) says an entry starts or ended there
    ('reuse-no-chg', 'jsp_redraw.asm', [(r'jr z,rd_list_new(\t+; an entry starts here)', r'nop\1', 1)], [A, P1, '1_mono:byte']),
    ('reuse-not-above', 'jsp_redraw.asm', [(r'jr nz,rd_list_new(\t+; the row above has no list)', r'nop\1', 1)], [A, P0]),
    ('reuse-last-reset', 'jsp_redraw.asm', [(r'\tld \(rd_last\),a(\t+; no row list yet in this redraw)', r'\tnop\1', 1)], [A, P1]),
    ('reuse-cs16', 'jsp_redraw.asm', [(r'\tadd a,a\nrd_reuse_cs:', '\tnop\nrd_reuse_cs:', 1)], [A, P1]),
    ('reuse-imask-cs', 'jsp_redraw.asm', [(r'ld a,8(\t+; cs = 8 always)', r'ld a,16\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('reuse-carry', 'jsp_redraw.asm', [(r'\tinc \(hl\)(\t+; rowgraph \+ cs)', r'\tnop\1', 1)], [A, P1]),
    ('reuse-end', 'jsp_redraw.asm', [(r'(rd_reuse:.*\n\tinc hl\n\tld a,\(hl\)\n)\tinc a', r'\1\tadd a,2', 1)], [A, P1]),
    ('chg-start', 'jsp_redraw.asm', [(r'\tld \(hl\),c(\t+; an entry starts at rmin)', r'\tnop\1', 1)], [A, P1, '1_mono:pixel']),
    ('chg-end', 'jsp_redraw.asm', [(r'\tld \(hl\),c(\t+; \.\.\. and ends at)', r'\tnop\1', 1)], [A, P0]),
    ('chg-end-row', 'jsp_redraw.asm', [(r'\tadd a,\(hl\)(\t+; rmin \+ nrows)', r'\tadd a,(hl)\n\tdec a\1', 1)], [A, P1]),
    ('chg-step', 'jsp_redraw.asm', [(r'add a,15(\t+; the next entry \(16-bit step\))', r'add a,16\1', 1)], [A, P1]),
    ('chg-step-inc-h', 'jsp_redraw.asm', [(r'(jr nc,rd_chg_next\n)\tinc h\n', r'\1', 1)], [A, P1], {'kf': {8, 16}}),
    ('chg-index-8bit', 'jsp_redraw.asm', [(r'\tld hl,rd_chg\n\tadd hl,de\n(\tld a,\(rd_gen\))', r'\tld hl,rd_chg\n\tld a,l\n\tadd a,e\n\tld l,a\n\1', 1)], [A, P1], {'obj': ('rd_chg', {1, 5, 13, 24})}),
    ('one-target', 'jsp_redraw.asm', [(r'\tld hl,dc_single\n', '\tld hl,rd_bg_cell\n', 1)], [A, P1]),
    ('one-a-lost', 'jsp_covered.asm', [(r'\tld a,e(\t+; A = col - cmin\n\t;; a row list of one entry)', r'\tnop\1', 1)], [A, '1_mono:byte']),

    # ---- stage C2: the sprite loop and the covered cell (jsp_covered.asm,
    # T6 / T8 / T9 / X3), replacing the row sweep, the per-cell clip test and
    # the repeated-addition graph pointers ----
    ('spr-first-eq', 'jsp_covered.asm', [(r'(cp \(hl\)\t+; below ncols\?\n\t)jr c,cc_first_found', r'\1jr z,cc_first_found', 1)], [A, P1]),
    ('spr-first-link', 'jsp_covered.asm', [(r'\tld l,a(\t+; HL -> the next entry.s \+4\n\tjp cc_first)', r'\tld l,a\n\tinc hl\1', 1)], [A, P0]),
    ('spr-first-link-inc-l', 'jsp_covered.asm', [(r'(cp \(hl\)\t+; below ncols\?\n\tjr c,cc_first_found\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    ('spr-end-marker', 'jsp_covered.asm', [(r'jp z,rd_bg_cell(\t+; no sprite covers the cell)', r'jp c,rd_bg_cell\1', 1)], [A, P1]),
    ('spr-seed-cell', 'jsp_covered.asm', [(r'\tld b,0\n(\tadd hl,bc\t+; HL = cell)', r'\tld b,1\n\1', 1)], [A, P1]),
    ('spr-seed-short', 'jsp_covered.asm', [(r'REPT JSP_GEOM_COLBYTES\*8\n\tldi', 'REPT JSP_GEOM_COLBYTES*8-1\n\tldi', 1)], [A, P1, P0]),
    ('spr-next-inc-l', 'jsp_covered.asm', [(r'(cc_record:\n\tinc hl\n\tld e,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'kf': {7, 23}}),
    ('spr-more-col', 'jsp_covered.asm', [(r'(\tpop hl\t+; HL -> the next entry.s \+4\n\tpop bc\n\tpush bc)', r'\1\n\tinc b', 1)], [A, P0]),
    ('spr-blit-cell', 'jsp_covered.asm', [(r'(\tld e,b\n)\tld d,0\n(\tadd hl,de\t+; HL = cell\n\tld de,cc_scratch)', r'\1\tld d,1\n\2', 1)], [A, P1]),
    ('a-dj', 'jsp_covered.asm', [(r'add a,\(hl\)(\t+; \+ dj)', r'add a,(hl)\n\tinc a\1', 1)], [A, '0:byte']),
    ('a-kind-rot', 'jsp_covered.asm', [(r'jp p,cc_load1_nr', 'jp m,cc_load1_nr', 1)], [A, '1:byte']),
    ('a-kind-mask', 'jsp_covered.asm', [(r'(\tld a,b\t+; A = kind\n\n.*\n\tadd a,a)', r'\1\n\tccf', 1)], [A, '1_fast:byte']),
    ('a-rb-test', 'jsp_covered.asm', [(r'(\tsub \(hl\)\t+; Z: j == w, right border)', r'\tdec a\n\1', 1)], [A, '0:byte']),
    ('a-nr-mul', 'jsp_covered.asm', [(r'(cc_nr_mul:\n\tadd hl,de\n\tdec c\n\t)jr nz,cc_nr_mul', r'\1nop', 1)], ['2_fast:byte', '0_fast:byte', '0:byte']),
    ('a-dst', 'jsp_covered.asm', [(r'(ELSE\n\tld bc,)cc_scratch', r'\1cc_scratch+1', 1)], [A, '0_imask:byte']),
    ('b-lo-neg', 'jsp_covered.asm', [(r'\tneg(\t+; B0 < c0: lo = c0)', r'\tnop\1', 1)], [P1, P0]),
    ('b-lo-slot', 'jsp_covered.asm', [(r'ld e,0(\t+; lo = B0)', r'ld e,1\1', 1)], [P1, P0]),
    ('b-n-min', 'jsp_covered.asm', [(r'jr c,cb_nset', 'jr nc,cb_nset', 1)], [P1, P0]),
    ('b-n-inc', 'jsp_covered.asm', [(r'(cb_nset:\n)\tinc a', r'\1\tnop', 1)], [P1, P0]),
    ('b-g0', 'jsp_covered.asm', [(r'(cb_g0:\n\tadd hl,de\n\tdec c\n\t)jr nz,cb_g0', r'\1nop', 1)], [P1, P0]),
    ('b-j-step', 'jsp_covered.asm', [(r'\tinc \(hl\)(\t+; j \+ 1)', r'\tnop\1', 1)], [P1, P0]),
    ('b-dst-step', 'jsp_covered.asm', [(r'ld de,8\n\tadd hl,de\n(\tld \(cc_dst\),hl\t+; the next slot)', r'ld de,7\n\tadd hl,de\n\1', 1)], [P0, '0_imask:pixel']),
    ('b-dst-step-8bit', 'jsp_covered.asm', [(r'\tld de,8\n\tadd hl,de\n(\tld \(cc_dst\),hl\t+; the next slot)', r'\tld a,l\n\tadd a,8\n\tld l,a\n\1', 1)], [P1, P0]),
    ('b-g-step', 'jsp_covered.asm', [(r'(\tld d,\(ix\+11\)\n)\tadd hl,de(\t+; G \+ rowstride)', r'\1\tnop\2', 1)], [P1, P0]),
    ('b-rb-test', 'jsp_covered.asm', [(r'(\tor a\n\tjr z,cb_rot_lb\t+; j == 0: left border\n\t)cp \(ix\+8\)', r'\1cp (ix+7)', 1)], [P1, P0]),
    ('b-left-borrow', 'jsp_covered.asm', [(r'(\tld a,h\n\t)sbc a,d(\n\tld d,a\t+; DE = G - rowstride)', r'\1sub d\2', 1)], [P1, P0]),
    ('b-fast-type', 'jsp_covered.asm', [(r'jr c,cb_mask_nr', 'jr nc,cb_mask_nr', 1)], ['1_fast:pixel', '0_fast:pixel']),
    ('b-bcol', 'jsp_covered.asm', [(r'(\tld a,b\t+; B0 = col << CELLSHIFT\n)', r'\1\tinc a\n', 1)], [P1, P0]),


    # ---- stage C2: the frame entry (jsp_frame.asm, T7 / T8 / T14) ----
    ('frame-c1-aligned', 'jsp_frame.asm', [(r'\tdec a(\t+; aligned: w = W - 1)', r'\tnop\1', 1)], [A, P1, '2_fast:byte']),
    ('frame-er-eq', 'jsp_frame.asm', [(r'\tjp z,rb_rows_none(\t+; er == clip->row)', r'\tnop\1', 1)], [A, P1]),
    ('frame-rmax', 'jsp_frame.asm', [(r'\tld c,a(\t+; rmax = er - 1)', r'\tnop\1', 1)], [A, P1]),
    ('frame-rmin', 'jsp_frame.asm', [(r'\tld b,\(hl\)(\t+; rmin = clip->row)', r'\tnop\1', 1)], [A, P0]),
    ('frame-rows-23', 'jsp_frame.asm', [(r'\tld a,24\n', '\tld a,23\n', 1)], [A, P1]),
    ('frame-nrows', 'jsp_frame.asm', [(r'(\tsub b\n\tjp c,rb_skip\t+; rmax < rmin: nothing visible\n)\tinc a', r'\1\tnop', 1)], [A, P1]),
    ('frame-gv-mask2', 'jsp_frame.asm', [(r'\tsla c\n\trl b(\t+; BC = ypos \* 2)', r'\tnop\1', 1)], [A, P1]),
    ('frame-gv-borrow', 'jsp_frame.asm', [(r'(ld a,\(iy\+7\)\n\t)sbc a,b', r'\1sub b', 1)], [A, P1]),
    ('frame-page', 'jsp_frame.asm', [(r'add a,_jsp_rottbl/256 - 2(\t+; page)', r'add a,_jsp_rottbl/256\1', 1)], [A, P1]),
    ('frame-kind-rot', 'jsp_frame.asm', [(r'\tset 6,e\n', '\tnop\n', 1)], [A, P1, '1_mono:byte']),
    ('frame-mono-wrap', 'jsp_frame.asm', [(r'bit 7,\(iy\+1\)', 'bit 6,(iy+1)', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('frame-c1-wrap', 'jsp_frame.asm', [(r'\tjp c,rb_cols_none(\t+; c1 < c0)', r'\tnop\1', 1)], [P1, P0]),
    ('frame-cellshift-c1', 'jsp_frame.asm', [(r'(\tsrl b\n)\tsrl c\n', r'\1', 1)], [P1, P0]),
    ('frame-ec-eq', 'jsp_frame.asm', [(r'\tjp z,rb_cols_none_clip(\t+; ec == clip->col)', r'\tnop\1', 1)], [A, P1]),
    ('frame-cmax', 'jsp_frame.asm', [(r'\tld c,a(\t+; cmax = ec - 1)', r'\tnop\1', 1)], [A, P1]),
    ('frame-cmin', 'jsp_frame.asm', [(r'\tld b,\(hl\)(\t+; cmin = clip->col)', r'\tnop\1', 1)], [A, P0]),
    ('frame-cols-cap', 'jsp_frame.asm', [(r'ld a,JSP_GEOM_COLS - 1\n', 'ld a,JSP_GEOM_COLS - 2\n', 1)], [A, P1]),
    ('frame-dj', 'jsp_frame.asm', [(r'(\tld a,b\n\t)sub e(\n\tld \(hl\),a\t+; \+11 dj)', r'\1ld a,e\2', 1)], [A, '0:byte']),
    ('frame-c0-field', 'jsp_frame.asm', [(r'\tld \(hl\),e(\t+; \+11 c0)', r'\tld (hl),b\1', 1)], [P1, P0]),
    ('frame-stride16', 'jsp_frame.asm', [(r'\trlca(\t+; mask2: \* 16)', r'\tnop\1', 1)], [A, P1]),
    ('frame-stride-hi', 'jsp_frame.asm', [(r'(\tld a,c\n\t)and 0x07', r'\1and 0x03', 1)], [A, P1, '1_imask:byte']),
    ('frame-count', 'jsp_frame.asm', [(r'\tinc c(\t+; n\+\+)', r'\tnop\1', 1)], [A]),
    ('frame-rewind', 'jsp_frame.asm', [(r'(rb_cols_none:\n\tdec hl.*\n)\tdec hl', r'\1\tnop', 1)], [A, P1]),
    ('frame-type-lo-only', 'jsp_frame.asm', [(r'(\tld a,\(iy\+9\)\n\tcp _JSP_TYPE_MASK2 / 256\n)', r'\tld a,(iy+9)\n\tcp a\n', 1)], [A, '1:byte']),
    ('frame-entry-inc-l', 'jsp_frame.asm', [(r'(\tld \(hl\),b\t+; \+4 cmin\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    ('frame-gv-inc-l', 'jsp_frame.asm', [(r'(ld a,\(iy\+6\)\n\tsub c\n\tld \(hl\),a\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    ('frame-regptr-inc-l', 'jsp_frame.asm', [(r'(rb_sprite:.*\n\tld e,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    ('frame-afx', 'jsp_frame.asm', [(r'(rb_kind0:\n)', "\\1\tex af,af'\n\tex af,af'\n\tex af,af'\n", 1)], [A]),
    ('frame-below-sp', 'jsp_frame.asm', [(r'(\tpush de\t+; D = w, E = c0\n)', r'\1\tinc sp\n\tinc sp\n', 1),
                                         (r'(rb_cols_screen:\n)(\tpop de\t+; D = w, E = c0)', r'\1\tdec sp\n\tdec sp\n\2', 1)], [A, P1]),

    # ---- jsp_covered.asm: covered-cell compositing ----
    ('b-dst-slot', 'jsp_covered.asm', [(r'ld hl,cc_scratch\n(\tadd hl,de\n\tld \(cc_dst\),hl)', r'ld hl,cc_scratch+1\n\1', 1)], [P1, P0]),
    ('b-seed-short', 'jsp_covered.asm', [(r'REPT JSP_GEOM_COLBYTES\*8\n', 'REPT JSP_GEOM_COLBYTES*8-1\n', 1)], [P1, P0]),


    # ---- jsp_frame.asm: per-frame sprite precompute ----
    ('frame-r1-aligned', 'jsp_frame.asm', [(r'(jr nz,rb_r1\n)\tdec a', r'\1\tnop', 1)], [A, P1]),
    ('frame-flags', 'jsp_frame.asm', [(r'and 0x03(\t+; bits 0,1)', r'and 0x02\1', 1)], [A, P1]),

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

    # ---- draw kernels ----
    ('k-load1nr', 'jsp_draw_load1nr.asm', [(r'\tldi(\t; why the previous)', r'\tnop\1', 1)], ['2_fast:byte', '1_fast:pixel']),
    ('k-imask-mid', 'jsp_draw_imask.asm', [(r'\tor \(hl\)(\t+; A = G = IN\(this\))', r'\tand (hl)\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('k-imask-nr', 'jsp_draw_imask.asm', [(r'(\tand \(ix\+0\)\t+; background & mask\n)\tor c\n', r'\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('k-imask-lut', 'jsp_draw_imask.asm', [(r'ld d,_jsp_imask_tbl/256(\t+; D = LUT page \(E set per line\))', r'ld d,_jsp_imask_tbl/256-1\1', 1)], ['1_imask:byte', '0_imask:pixel']),

    # ---- planted by the stage C0 review (f-clip-left-cellshift left out: equivalent,
    # a more conservative clip); the entry-register, interrupt, clip-edge and
    # layout ones need the oracle's random entry registers, deferred operations
    # with interrupts, clip rects at the footprint's edges and harness layouts ----
    # ---- review: walk (jsp_redraw.asm), replaced in stage C1 by bugs of the new walk ----
    ('r-split-rest-all', 'jsp_redraw.asm', [(r'(\txor c\n)\tld c,a(\t+; C = the dirty cells that are not foreground)', r'\1\tnop\2', 1)], [A, P0]),
    ('r-mono-bg-halves', 'jsp_redraw.asm', [(r'\tdec l\n(\tinc de\n)', r'\tnop\n\1', 1)], ['1_mono:pixel']),
    # ---- review: covered (jsp_covered.asm) ----
    # ---- review: frame precompute (jsp_frame.asm) ----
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

    # ---- planted by the stage C0 fix's verifier: the three marked "layout" survived
    # the four fixed harness layouts (caught by cpc-stress-layouts only) ----
    # layout: an 8-bit step inside a frame entry at +10 -> +11
    ('v-fs-base-inc-l', 'jsp_frame.asm', [(r'(\tsub c\n\tld \(hl\),a\n\t)inc hl', r'\1inc l', 1)], [A, P1]),
    # layout: Model B dst slot = cc_scratch + k*8 with an 8-bit add
    ('v-b-dst-8bit', 'jsp_covered.asm', [(r'ld hl,cc_scratch\n\tadd hl,de\n(\tld \(cc_dst\),hl)', r'ld hl,cc_scratch\n\tld a,l\n\tadd a,e\n\tld l,a\n\1', 1)], [P1, P0], {'obj': ('cc_scratch', set(range(1, 25)))}),
    # layout: MONO tile expand, an 8-bit step into cc_scratch
    ('v-imask-nr-inc-e', 'jsp_draw_imask.asm', [(r'(ld a,\(de\)\t+; G = graph \(no shift\)\n\t)inc de', r'\1inc e', 1)], ['1_imask:byte', '0_imask:pixel'], {'n': 24}),
    # (stage C3: v-markrect-b-entry, v-defer-afx and v-d-clip-c1-under rewritten
    # for the new jsp_sprite_defer.asm, same categories)
    ('v-move-entry-b', 'jsp_sprite_defer.asm', [(r'(_jsp_move_sprite:\n)', r'\1\tbit 7,b\n\tjp nz,_jsp_draw_sprite\n', 1)], [A, P1]),
    ('v-defer-afx', 'jsp_sprite_defer.asm', [(r'(_jsp_move_sprite:\n)', "\\1\tld a,1\n\tex af,af'\n", 1),
                                             (r'\tjp nz,defer_place(\t+; +return)', "\tex af,af'\n\txor a\n\tex af,af'\n\tjp nz,mv_flags\\1", 1),
                                             (r'(\tjr z,defer_uninit\t+;.*\n)', "\\1\tex af,af'\n\tor a\n\tex af,af'\n\tjp z,defer_place\n", 1)], [A, P1]),
    ('v-d-clip-c1-under', 'jsp_sprite_defer.asm', [(r'(\tcp c\t+; if \( c1 > cc1 \) c1 = cc1;\n\tjr nc,mark_rect_core\n)\tld c,a', r'\1\tdec a\n\tld c,a', 1)], [A, P1]),
    # a 9th write of the Model A blit that lands in page 0 only (0x0000-0x002F)
    ('v-m0fast-xrot', 'jsp_cpc_geom.inc', [(r'(IFDEF CPC_MODE0_FAST\n\tdefc JSP_PPB_SHIFT = 1\n\tdefc JSP_XROT_MASK = )0', r'\g<1>1', 1)], ['0_fast:pixel', '0_fast:byte']),
    # ---- stage C4, T10: one-sprite cells straight to the screen (the second-
    # sprite test in jsp_covered.asm, the handlers and kernels of
    # jsp_draw_direct.asm) ----
    ('t10-second-always', 'jsp_covered.asm', [(r'jp z,dc_single', 'jp dc_single', 1)], [A, P1]),
    ('t10-second-eq', 'jsp_covered.asm', [(r'jr c,cc_second_found', 'jr z,cc_second_found', 1)], [A, P0]),
    # 8-bit steps inside the entries cc_second's scan reads; at registry 16
    # (the plan's) they survive, so they run second_scan()'s scenario instead
    # (the C4 review's)
    ('t10-first-link-inc-l', 'jsp_covered.asm', [(r'(\tpush hl\t+; HL -> the first one.s ncols \(\+5\)\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'second_scan': (6, 'A')}),
    ('t10-second-inc-l', 'jsp_covered.asm', [(r'(cc_second:\n\tld a,b\n\tsub \(hl\)\t+; col - cmin\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'second_scan': (5, 'B')}),
    ('t10-second-link-inc-l', 'jsp_covered.asm', [(r'(jr c,cc_second_found\n\tinc hl\n\tld a,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'second_scan': (7, 'B')}),
    # the C2 review's: the skip path of the scan for further covering entries
    ('t10-second-col', 'jsp_covered.asm', [(r'(cc_second:\n\tld a,b\n)', r'\1\tinc a\n', 1)], [A, P1]),
    ('t10-second-first', 'jsp_covered.asm', [(r'(\tinc a\t+; ncols 0xFF: the end marker, no other one\n)\tpop hl', r'\1\tpop de', 1)], [A, P1]),
    ('dc-cell-col', 'jsp_draw_direct.asm', [(r'\tld b,0\n(\tadd hl,bc\t+; HL = cell = row \* COLS \+ col \(1999)', r'\tld b,1\n\1', 1)], [A, '1_fast:byte']),
    ('dc-scr-base', 'jsp_draw_direct.asm', [(r'or JSP_CPC_SCREEN_BASE / 256\n(\tld b,a\n\tld c,l\t+; BC = the cell)', r'or JSP_CPC_SCREEN_BASE / 256 + 8\n\1', 1)], [A, '0_imask:byte']),
    ('dc-kind-mask', 'jsp_draw_direct.asm', [(r'(add a,a\t+; carry = MASK2 / IMASK, sign = rotated\n\tIF CPC_MODE0_FAST.*\n\t)jp c,dc_mask', r'\1jp nc,dc_mask', 1)], ['2_fast:byte', A]),
    ('dc-kind-rot', 'jsp_draw_direct.asm', [(r'jp m,dc_load1_rot', 'jp p,dc_load1_rot', 1)], [A, '1:byte']),
    ('dc-tile', 'jsp_draw_direct.asm', [(r'add a,_jsp_btt % 256\n', 'add a,_jsp_btt % 256 + 2\n', 1)], [A, '1_imask:byte']),
    ('dc-tile-index', 'jsp_draw_direct.asm', [(r'(dc_mask:\n)\tadd hl,hl\n', r'\1', 1)], [A, '2_fast:byte']),
    # the carry of the tile address's low-byte add (the BTT does not start a
    # page since #29: the block is packed per configuration)
    ('dc-tile-carry', 'jsp_draw_direct.asm', [(r'adc a,_jsp_btt / 256', 'add a,_jsp_btt / 256', 1)], [A, '1_imask:byte']),
    ('mono-tile-carry-b', 'jsp_draw_mono.asm', [(r'adc a,_jsp_btt / 256', 'add a,_jsp_btt / 256', 1)], ['1_mono:byte']),
    ('mono-tile-carry-p', 'jsp_draw_mono.asm', [(r'adc a,_jsp_btt / 256', 'add a,_jsp_btt / 256', 2)], ['1_mono:pixel']),
    ('dc-tile-hi', 'jsp_draw_direct.asm', [(r'(\tld a,)h\n(\tadc a,_jsp_btt / 256)', r'\1l\n\2', 1)], [A, '2_fast:byte']),
    ('dc-m2nr-tile', 'jsp_draw_direct.asm', [(r'\tpop de(\t+; DE = background\n\tjp dk_mask2_n)', r'\tpop iy\n\tpush iy\n\tpop de\n\tinc de\1', 1)], [A, '2_fast:byte', '0_fast:byte']),
    ('dc-m2rot-tile', 'jsp_draw_direct.asm', [(r'(dc_mask2_rot:\n\tpush )de', r'\1hl', 1)], [A, '1:byte']),
    ('dc-l1nr-mul', 'jsp_draw_direct.asm', [(r'(dc_load1_nrn_mul:\n\tadd hl,de\n\tdec ixl\n\t)jr nz,dc_load1_nrn_mul', r'\1nop', 1)], ['2_fast:byte', '0:byte']),
    ('dc-m2nr-mul', 'jsp_draw_direct.asm', [(r'(dc_mask2_nrn_mul:\n\tadd hl,de\n\tdec ixl\n\t)jr nz,dc_mask2_nrn_mul', r'\1nop', 1)], [A, '2_fast:byte', '1_imask:byte']),
    ('dc-m2nr-j', 'jsp_draw_direct.asm', [(r'(dc_mask2_nr:\n\tpush de.*\n\tld e,\(hl\)\n\tinc hl\n\tld d,\(hl\)\t+; DE = rowgraph\n\tinc hl\n\tld a,ixl\n)', r'\1\tinc a\n', 1)], [A, '1_fast:byte']),
    ('dc-l1-rb-page', 'jsp_draw_direct.asm', [(r'(dc_load1_rb:.*\n\tdec a.*\n\tjr z,dc_load1_rb1.*\n\tld ixl,a.*\n\tld a,\(hl\)\n)\tinc a', r'\1\tnop', 1)], [A, '0:byte']),
    ('dc-l1-rb1-page', 'jsp_draw_direct.asm', [(r'(dc_load1_rb1:\n\tld a,\(hl\)\n)\tinc a', r'\1\tnop', 1)], [A, '1:byte']),
    ('dc-l1-mid1-left', 'jsp_draw_direct.asm', [(r'(jr nz,dc_load1_midn\n)\tld ixl,e', r'\1\tld ixl,d', 1)], [A, '0:byte']),
    ('dc-l1-midn-this', 'jsp_draw_direct.asm', [(r'(jr nz,dc_load1_midn_mul.*\n\tld a,ixh.*\n\tpush hl\n\tpop ix.*\n)\tadd hl,de\n', r'\1', 1)], [A, '1:byte']),
    ('dc-l1-rb-test', 'jsp_draw_direct.asm', [(r'(dc_load1_notlb:.*\n)\tcp \(hl\)', r'\1\tcp 0', 1)], [A, '1_imask:byte']),
    ('dc-m2-rb-page', 'jsp_draw_direct.asm', [(r'(dc_mask2_rb:.*\n\tdec a.*\n\tjr z,dc_mask2_rb1.*\n\tld ixl,a.*\n\tld a,\(hl\)\n)\tinc a', r'\1\tnop', 1)], [A, '0:byte']),
    ('dc-m2-mid1-this', 'jsp_draw_direct.asm', [(r'(jr nz,dc_mask2_midn\n(?:.*\n){4})\tadd a,e', r'\1\tadd a,d', 1)], [A, '1:byte']),
    ('dc-imask-rb-page', 'jsp_draw_direct.asm', [(r'(dc_imask_rb:.*\n\tdec a.*\n\tld ixl,a.*\n\tld a,\(hl\)\n)\tinc a', r'\1\tnop', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dc-imask-rb-count', 'jsp_draw_direct.asm', [(r'\tinc ixl\n(\tjr dc_imask_rb_next)', r'\1', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dc-imask-mid-left', 'jsp_draw_direct.asm', [(r'(dc_imask_mid_next:\n\tdec ixl\n\t)jr nz,dc_imask_mid_mul', r'\1nop', 1)], ['1_imask:byte', '0_imask:byte']),
    # (#35: the background reaches dc_mask_go in DE in the IMASK builds too;
    # dc_imask_rot moves it to IY, dc_mask2_nr hands the graphic to dk_imask_n
    # in IY; dk_imask_m reads the next rotation page from D)
    ('dc-imask-rot-bg', 'jsp_draw_direct.asm', [(r'(dc_imask_rot:\n\t)ld iyl,e', r'\1ld iyl,d', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dc-imask-nr-bg', 'jsp_draw_direct.asm', [(r'\tpop de(\t+; DE = background\n\tjp dk_imask_n)', r'\tpop hl\1', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dc-imask-mid-page', 'jsp_draw_direct.asm', [(r'(\tld d,a\n\t)inc d(\t+; D = the next one)', r'\1nop\2', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dc-imask-lb-page', 'jsp_draw_direct.asm', [(r'(\tld ixh,d\t+; IX = rowgraph\n)\tld h,a', r'\1\tld h,a\n\tinc h', 1)], ['1_imask:byte', '0_imask:byte']),
    ('dk-step', 'jsp_draw_direct.asm', [(r'(MACRO DK_STEP\n\tld a,b\n\t)add a,8', r'\1add a,9', 1)], [A, P1]),
    ('dk-load1-n-last', 'jsp_draw_direct.asm', [(r'(dk_load1_n:\n(?:.*\n){6}\tld a,\(hl\)\n)\tld \(bc\),a', r'\1\tnop', 1)], ['2_fast:byte', '1_fast:pixel']),
    ('dk-end-inc-b', 'jsp_draw_direct.asm', [(r'(\tpop bc\t+; the loop.s B and C\n)\tinc b(\t+; next cell\n\tld a,c\n\tor a\n\tjp nz,rd_spr_bits\t+; dirty cells left in this byte\n\tjp rd_byte_done\n\tENDIF)', r'\1\tnop\2', 1)], [A, '1_imask:byte']),
    ('dk-load1-b', 'jsp_draw_direct.asm', [(r'(dk_load1_b:\n\tREPT 7\n\tld e,\(hl\)\n\t)inc hl', r'\1nop', 1)], [A, P1]),
    ('dk-load1-m-carry', 'jsp_draw_direct.asm', [(r'(dk_load1_m:\n(?:.*\n){5})\tinc h', r'\1\tnop', 1)], [A, P0]),
    ('dk-mask2-n', 'jsp_draw_direct.asm', [(r'(dk_mask2_n:\n\tREPT 7\n\tld a,\(de\)\n\t)and \(hl\)', r'\1or (hl)', 1)], [A, '2_fast:byte']),
    ('dk-mask2-n-inc-e', 'jsp_draw_direct.asm', [(r'(\tor \(hl\)\n\tinc hl\n\t)inc de(\t+; a tile may straddle a page)', r'\1inc e\2', 1)], ['2_fast:byte', '0_fast:pixel', A]),
    ('dk-mask2-b-border', 'jsp_draw_direct.asm', [(r'(dk_mask2_b:\n\t)ld e,0xFF', r'\1ld e,0xFE', 1)], [A, P1]),
    ('dk-mask2-b-or', 'jsp_draw_direct.asm', [(r'(\tld a,\(de\)\t+; mask, rotated\n\t)or ixl', r'\1nop', 1)], [A, P0]),
    ('dk-mask2-m-bg', 'jsp_draw_direct.asm', [(r'(\tor \(hl\)\t+; mask pushed in by the left column\n\t)and \(iy\+n\)', r'\1and (iy+n+1)', 1)], [A, P1]),
    ('dk-mask2-m-lg', 'jsp_draw_direct.asm', [(r'ld l,\(ix\+2\*n\+1\)', 'ld l,(ix+2*n)', 1)], [A, P0]),
    ('dk-mask2-m-last', 'jsp_draw_direct.asm', [(r'ld l,\(ix\+15\)', 'ld l,(ix+14)', 1)], [A, P1]),
    ('dk-imask-n-lut', 'jsp_draw_direct.asm', [(r'ld h,_jsp_imask_tbl/256(\t+; H = the mask table page)', r'ld h,_jsp_imask_tbl/256-1\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('dk-imask-n-or', 'jsp_draw_direct.asm', [(r'(\tand \(hl\)\t+; & its mask\n)\tor l\n', r'\1', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('dk-imask-b-or', 'jsp_draw_direct.asm', [(r'(\tld a,\(de\)\t+; its mask\n\tand \(iy\+n\)\n)\tor e\n', r'\1', 1)], ['1_imask:pixel', '0_imask:byte']),
    ('dk-imask-m-carry', 'jsp_draw_direct.asm', [(r'(\tld e,\(ix\+n\)\n\t)ld a,\(de\)(\t+; what the left column pushes in)', r'\1xor a\2', 1)], ['1_imask:byte', '0_imask:pixel']),
    # (#35: the IMASK kernels' line steps: DK_STEPN's SET 3,B, the Gray-code
    # order of dk_imask_b)
    ('dk-stepn-set', 'jsp_draw_direct.asm', [(r'(MACRO DK_STEPN n\n(?:.*\n){4}\tELSE\n\t)set 3,b', r'\1set 4,b', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('dk-stepn-add', 'jsp_draw_direct.asm', [(r'(MACRO DK_STEPN n\n\tIF n & 1\n\tld a,b\n\t)add a,8', r'\1add a,16', 1)], ['1_imask:pixel', '0_imask:byte']),
    ('dk-imask-b-gray', 'jsp_draw_direct.asm', [(r'res 4,b\n(\tDK_IMB_LINE 5)', r'res 5,b\n\1', 1)], ['1_imask:pixel', '0_imask:byte']),
    ('dk-imask-m-bg-step', 'jsp_draw_direct.asm', [(r'(\tand \(hl\)\t+; background\n\t)inc hl', r'\1nop', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('dcb-cell-index', 'jsp_draw_direct.asm', [(r'(\tld e,b\n)\tld d,0\n(\tadd hl,de\t+; HL = cell = row \* COLS \+ col\n\tpush hl)', r'\1\tld d,1\n\2', 1)], [P1, P0]),
    ('dcb-bcol', 'jsp_draw_direct.asm', [(r'(\tENDR\t+; A = B0\n)', r'\1\tinc a\n', 1)], [P1, P0]),
    ('dcb-lo-neg', 'jsp_draw_direct.asm', [(r'\tneg(\t+; B0 < c0: lo = c0, the slot c0 - B0\n\tld c,a)', r'\tnop\1', 1)], [P1, P0]),
    ('dcb-lo-slot', 'jsp_draw_direct.asm', [(r'ld c,0(\t+; lo = B0)', r'ld c,1\1', 1)], [P1, P0]),
    ('dcb-n-min', 'jsp_draw_direct.asm', [(r'jr c,dcb_nset', 'jr nc,dcb_nset', 1)], [P1, P0]),
    # (stage C6: the range drawn by one loop per kind, its state in registers;
    # replace dcb-after, -g0, -j-step, -scr-step, -bg-step, -g-step, -after-col,
    # -ix-lost, -rb-test, -left-borrow, -rb-page, -fast-type, -imask-mid-bg)
    ('dcb-after', 'jsp_draw_direct.asm', [(r'(\tld iyh,a\t+; IYH = n\n\tadd a,c\n)\tneg\n', r'\1', 1)], [P1, P0]),
    ('dcb-after-skip', 'jsp_draw_direct.asm', [(r'jr z,dcb_no_after', 'jr dcb_no_after', 1)], [P1, P0]),
    ('dcb-after-col', 'jsp_draw_direct.asm', [(r'(\tld a,iyh\n\t)add a,l\n', r'\1add a,l\n\tinc a\n', 1)], [P1, P0]),
    ('dcb-after-bg', 'jsp_draw_direct.asm', [(r'\tadd a,a\n(\tadd a,a\n\tadd a,a\t+; 8 \* n)', r'\1', 1)], [P1, P0]),
    ('dcb-after-bg-8bit', 'jsp_draw_direct.asm', [(r'(\tld l,a\n\t)adc a,d\n\tsub l\n(\tld h,a\n\tld \(dcb_bg\),hl)', r'\1ld a,d\n\2', 1)], [P1, P0]),
    ('dcb-fast-type', 'jsp_draw_direct.asm', [(r'jr c,dcb_m2n', 'jr nc,dcb_m2n', 1)], ['1_fast:pixel', '0_fast:pixel']),
    ('dcb-l1n-g0', 'jsp_draw_direct.asm', [(r'(dcb_l1n_mul:\n)\tadd hl,de', r'\1\tnop', 1)], [P1, P0, '0_fast:pixel']),
    ('dcb-l1n-count', 'jsp_draw_direct.asm', [(r'ld ixl,c(\t+; IXL = columns left\n\tpop bc\t+; BC = the screen\ndcb_l1n_col)', r'ld ixl,1\1', 1)], [P0, '1_fast:pixel']),
    ('dcb-l1n-scr', 'jsp_draw_direct.asm', [(r'(\tadd hl,de\t+; G \+ rowstride\n)\tinc c', r'\1\tnop', 1)], [P1, P0]),
    ('dcb-l1n-bfix', 'jsp_draw_direct.asm', [(r'(\tinc c\t+; the next screen byte column\n\tld a,b\n\t)sub 0x38', r'\1sub 0x30', 1)], [P1, '0_fast:pixel']),
    ('dcb-m2n-g0', 'jsp_draw_direct.asm', [(r'(dcb_m2n_mul:\n)\tadd hl,de', r'\1\tnop', 1)], [P1, P0, '1_fast:pixel']),
    ('dcb-m2n-bg', 'jsp_draw_direct.asm', [(r'\tinc de(\t+; the tile.s next column)', r'\tnop\1', 1)], [P1, P0]),
    ('dcb-m2n-bg-inc-e', 'jsp_draw_direct.asm', [(r'\tinc de(\t+; the tile.s next column)', r'\tinc e\1', 1)], [P1, P0, '0_fast:pixel']),
    ('dcb-g-step', 'jsp_draw_direct.asm', [(r'(\tld d,\(ix\+11\)\n)\tadd hl,de(\t+; G \+ rowstride\n\tpop de)', r'\1\tnop\2', 1)], [P1, P0]),
    ('dcb-imn-g0', 'jsp_draw_direct.asm', [(r'(dcb_imn_mul:\n)\tadd hl,de', r'\1\tnop', 1)], ['1_imask:pixel', '0_imask:pixel']),
    # (#35: dcb_imn patches the rowstride, the background steps in DE)
    ('dcb-imn-rs', 'jsp_draw_direct.asm', [(r'\tld \(dcb_imn_rs\+1\),de\n', r'\tnop\n', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imn-bg', 'jsp_draw_direct.asm', [(r'\tinc de(\t+; the next column of the background)', r'\tnop\1', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imn-count', 'jsp_draw_direct.asm', [(r'ld ixl,c(\t+; IXL = columns left\n\tpop bc\t+; BC = the screen\n\tpop de)', r'ld ixl,1\1', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-rb-test', 'jsp_draw_direct.asm', [(r'cp \(ix\+8\)\n(\tjr nz,rset_no)', r'cp (ix+7)\n\1', 1)], [P1, P0]),
    ('dcb-rb-count', 'jsp_draw_direct.asm', [(r'\tdec c(\t+; the right border is drawn after)', r'\tnop\1', 1)], [P1, P0]),
    ('dcb-rot-pg-patch', 'jsp_draw_direct.asm', [(r'\tld \(pg\+1\),a(\t+; the rotation page)', r'\tnop\1', 1)], [P1, P0, '0_imask:pixel']),
    ('dcb-rot-rs-patch', 'jsp_draw_direct.asm', [(r'\tld \(rs\+1\),de(\t+; the rowstride)', r'\tnop\1', 1)], [P1, P0, '1_imask:pixel']),
    ('dcb-l1r-left', 'jsp_draw_direct.asm', [(r'\tdec b\n(\tjr z,dcb_l1r_left)', r'\1', 1)], [P1, P0]),
    ('dcb-l1r-lb-left', 'jsp_draw_direct.asm', [(r'(\tld d,\(ix\+9\)\t+; D = rotation page\n\tpush hl\n)\tpop ix', r'\1\tpop iy', 1)], [P1, P0]),
    ('dcb-l1r-this', 'jsp_draw_direct.asm', [(r'(dcb_l1r_rs:\n\tld de,0.*\n)\tadd hl,de', r'\1\tnop', 1)], [P1, P0]),
    ('dcb-l1r-page', 'jsp_draw_direct.asm', [(r'(dcb_l1r_pg:\n\tld h,0.*\n)', r'\1\tinc h\n', 1)], [P1, P0]),
    ('dcb-l1r-rb-page', 'jsp_draw_direct.asm', [(r'(\tld a,\(dcb_l1r_pg\+1\)\n)\tinc a', r'\1\tnop', 1)], [P1, P0]),
    ('dcb-l1r-scr', 'jsp_draw_direct.asm', [(r'(\tcall dk_load1_m.*\n\tpop ix.*\n)\tinc c', r'\1\tnop', 1)], [P1, P0]),
    ('dcb-m2r-left', 'jsp_draw_direct.asm', [(r'(dcb_m2r_mul:\n\tadd hl,de\n\t)djnz dcb_m2r_mul', r'\1nop', 1)], [P1, P0]),
    ('dcb-m2r-lb-left', 'jsp_draw_direct.asm', [(r'\tpush hl(\t+; G: the left of the next column)', r'\tpush de\1', 1)], [P1, P0]),
    ('dcb-m2r-left-this', 'jsp_draw_direct.asm', [(r'(\tcall dk_mask2_m.*\n)\tpop ix', r'\1\tpop hl', 1)], [P1, P0]),
    ('dcb-m2r-bg-step', 'jsp_draw_direct.asm', [(r'(\tcall dk_mask2_m(?:.*\n){6}\t)ld de,8', r'\1ld de,7', 1)], [P1, P0]),
    ('dcb-m2r-bg-8bit', 'jsp_draw_direct.asm', [(r'(\tcall dk_mask2_m(?:.*\n){6}\t)ld de,8\n\tadd iy,de', r'\1ld a,iyl\n\tadd a,8\n\tld iyl,a', 1)], [P1, P0]),
    ('dcb-m2r-count', 'jsp_draw_direct.asm', [(r'(DCB_ROT_SET dcb_m2r_pg, dcb_m2r_rs\n\tld a,c\n)', r'\1\tinc a\n', 1)], [P1, P0]),
    ('dcb-m2r-rb-page', 'jsp_draw_direct.asm', [(r'(\tld a,\(dcb_m2r_pg\+1\)\n)\tinc a', r'\1\tnop', 1)], [P1, P0]),
    ('dcb-imr-this', 'jsp_draw_direct.asm', [(r'\tadd iy,de(\t+; IY = this = left \+ rowstride)', r'\tnop\1', 1)], ['1_imask:pixel', '0_imask:pixel']),
    # (#35: the rowstride is added at the top of the loop, dcb-imr-this; D =
    # the next rotation page for dk_imask_m; dk_imask_b ends at line 4)
    ('dcb-imr-next-page', 'jsp_draw_direct.asm', [(r'(\tld d,h\n\t)inc d(\t+; D = the next rotation page)', r'\1nop\2', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imr-lb-line0', 'jsp_draw_direct.asm', [(r'res 5,b(\t+; back to line 0)', r'res 4,b\1', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imr-bg-step', 'jsp_draw_direct.asm', [(r'(\texx\n\t)inc hl(\t+; the tile.s next column)', r'\1nop\2', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imask-mid-bg', 'jsp_draw_direct.asm', [(r'(\texx\n\t)pop hl(\t+; HL. = the background\n\t)pop bc', r'\1pop bc\2pop hl', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imr-back', 'jsp_draw_direct.asm', [(r'(\tpop bc\t+; BC = the screen\n\t)pop iy(\t+; IY = the background\ndcb_imr_end)', r'\1pop hl\2', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-imr-rb-page', 'jsp_draw_direct.asm', [(r'(\tld a,\(dcb_imr_pg\+1\).*\n)\tinc a', r'\1\tnop', 1)], ['1_imask:pixel', '0_imask:pixel']),
    ('dcb-below-sp', 'jsp_draw_direct.asm', [(r'(\ndc_single:\n\tpush bc.*\n)', r'\1\tinc sp\n\tinc sp\n', 2),
                                             (r'(dcb_done:\n)(\tpop bc)', r'\1\tdec sp\n\tdec sp\n\2', 1)], [P1]),
    # (merged with C5: its unrolled dcb_copy uses BC, so B = j0 = 0 is set again
    # after the columns before the range)
    ('dcb-before-j0', 'jsp_draw_direct.asm', [(r'\tld b,0(\t+; j0 = 0 when the range starts after B0)', r'\tnop\1', 1)], [P1, P0]),
    ('dcb-before-count', 'jsp_draw_direct.asm', [(r'(\tld iyl,a)(\t+; the columns before the range)', r'\1\n\tinc iyl\2', 1)], [P0, '0_fast:pixel']),
    ('dcb-copy-col', 'jsp_draw_direct.asm', [(r'(\tld h,a\t+; back to line 0\n)\tinc l', r'\1\tnop', 1)], [P0, '0_imask:pixel']),
    ('x4-dcb-copy-lines', 'jsp_draw_direct.asm', [(r'(dcb_copy_col:\n\t)REPT 7', r'\1REPT 6', 1)], [P1, P0]),
    ('x4-dcb-copy-step', 'jsp_draw_direct.asm', [(r'ld bc,0x0800(\ndcb_copy_col:)', r'ld bc,0x0700\1', 1)], [P1, P0]),
    ('x4-dcb-copy-back', 'jsp_draw_direct.asm', [(r'sub 0x38\n(\tld h,a\t+; back to line 0)', r'sub 0x30\n\1', 1)], [P1, P0]),
    ('dc-afx', 'jsp_draw_direct.asm', [(r'(\ndc_single:\n\tpush bc.*\n)', "\\1\tex af,af'\n", 1)], [A]),
    ('dcb-afx', 'jsp_draw_direct.asm', [(r'(\ndc_single:\n\tpush bc.*\n)', "\\1\tex af,af'\n", 2)], [P1]),
    ('dc-below-sp', 'jsp_draw_direct.asm', [(r'(\ndc_single:\n\tpush bc.*\n)', r'\1\tinc sp\n\tinc sp\n', 1),
                                            (r'(MACRO DK_END\n\tIF JSP_GEOM_COLBYTES > 1\n\tret\n\tELSE\n)', r'\1\tdec sp\n\tdec sp\n', 1)], [A]),
    # ---- stage C4, T15: a border column through the middle kernel next to a
    # dummy column (replace a-rb-page, a-mid-left, a-imask-rb, k-mask2lb,
    # k-load1lb, k-imask-rb, k-imask-border-or: their code is gone) ----
    ('a-rb-this', 'jsp_covered.asm', [(r'\tld hl,dummy(\t+; right border: this = the dummy column)', r'\tld hl,dummy+1\1', 1)], [A, '1:byte']),
    ('a-mid-left', 'jsp_covered.asm', [(r'(\tdec c\n\tjr z,)cc_rot_left\n', r'\1cc_rot_mul\n', 1)], [A, '0:byte']),
    ('a-rb-flag', 'jsp_covered.asm', [(r'(\tadd hl,de\t+; HL = this = left \+ rowstride\n\t)jr nz,cc_rot_go', r'\1jr cc_rot_go', 1)], [A, '1_imask:byte']),
    ('a-imask-lb-left', 'jsp_covered.asm', [(r'\tld de,dummy(\t+; left border)', r'\tld de,_JSP_DRAW_IMASK\1', 1)], ['1_imask:byte', '0_imask:byte']),
    ('b-rb-this', 'jsp_covered.asm', [(r'\tld hl,dummy(\t+; right border: this = the dummy column)', r'\tld hl,dummy+1\1', 2)], [P1, P0]),
    ('b-lb-left', 'jsp_covered.asm', [(r'\tld de,dummy(\t+; left border)', r'\tld de,dummy+2\1', 2)], [P1, '0_imask:pixel']),
    ('k-dummy-m2', 'jsp_covered.asm', [(r'(cc_dummy_m2:\t+defb )0xFF', r'\g<1>0xFE', 1)], [A, P1]),
    ('k-dummy-0', 'jsp_covered.asm', [(r'(cc_dummy_0:\t+defs 8, )0', r'\g<1>1', 1)], [A, P1, '1_imask:byte']),
    # ---- stage C5, T11: cells with two or more sprites (the first pass, the
    # topmost LOAD1 that fills the cell, the count, the top one to the
    # screen over the scratch); they replace spr-more-skip and
    # spr-more-link-inc-l (the end-marker test of cc_more is gone) ----
    ('t11-more-link-inc-l', 'jsp_covered.asm', [(r'(jp c,cc_record\t+; A = col - cmin, HL -> its ncols\n\tinc hl\n\tld a,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'second_scan': (7, 'C')}),
    ('t11-scan-link-inc-l', 'jsp_covered.asm', [(r'(jr c,cc_m_found\n\tinc hl\n\tld a,\(hl\)\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'kf': {7, 23}}),
    ('t11-count-link-inc-l', 'jsp_covered.asm', [(r'(cc_m_count:\n\tinc d\n\t)inc hl', r'\1inc l', 1)], [A, P1], {'kf': {6, 22}}),
    ('t11-start-count', 'jsp_covered.asm', [(r'(ld \(cc_starta\),a\n\tld d,)0', r'\g<1>0xFF', 1)], [A, P1]),
    ('t11-seed-never', 'jsp_covered.asm', [(r'ld c,1(\t+; C = 1: the scratch is seeded)', r'ld c,0\1', 1)], [A, P1]),
    ('t11-load1-ends', 'jsp_covered.asm', [(r'\tjr c,cc_m_count(\t+; \.\.\. or ends left)', r'\tnop\1', 1)], [P1, P0]),
    ('t11-load1-starts', 'jsp_covered.asm', [(r'\tjr c,cc_m_count(\t+; the sprite starts right)', r'\tnop\1', 1)], [P1, P0]),
    ('t11-load1-width', 'jsp_covered.asm', [(r'cp JSP_GEOM_COLBYTES-1\n(\tjr c,cc_m_count)', r'cp JSP_GEOM_COLBYTES-2\n\1', 1)], [P1, P0]),
    ('t11-kind-test', 'jsp_covered.asm', [(r'bit 7,\(ix\+3\)', 'bit 6,(ix+3)', 1)], [A, P1]),
    ('t11-top-alone-a', 'jsp_covered.asm', [(r'(;; straight to the screen\n)\tld a,iyl\n', r'\1', 1)], [A, P1]),
    ('t11-cnt', 'jsp_covered.asm', [(r'(\tld a,d\n)(\tld \(cc_cnt\),a)', r'\1\tdec a\n\2', 1)], [A, P1]),
    ('t11-top-ptr', 'jsp_covered.asm', [(r'ld hl,\(cc_top\)(\t+; HL -> the top entry)', r'ld hl,(cc_start)\1', 1)], [A, '0:byte']),
    ('t11-top-ptr-b', 'jsp_covered.asm', [(r'(cc_top_draw:\n\tIF JSP_GEOM_COLBYTES > 1\n\tld hl,)\(cc_top\)', r'\1(cc_start)', 1)], [P1, P0]),
    ('t11-topa', 'jsp_covered.asm', [(r'ld a,\(cc_topa\)', 'ld a,(cc_starta)', 1)], [A, '1:byte']),
    # (merged with C6 part 1; #35: every build hands the scratch to dc_mask_go
    # in DE)
    ('t11-top-bg', 'jsp_draw_direct.asm', [(r'ld de,cc_scratch(\t+; DE = the background)', r'ld de,cc_scratch+1\1', 1)], ['1_imask:byte']),
    ('t11-top-bg-de', 'jsp_draw_direct.asm', [(r'ld de,cc_scratch(\t+; DE = the background)', r'ld de,cc_scratch+1\1', 1)], [A]),
    ('t11-top-bg-b', 'jsp_covered.asm', [(r'ld de,cc_scratch(\t+; its background)', r'ld de,cc_scratch+8\1', 1)], [P1, P0]),
    ('t11-afx', 'jsp_covered.asm', [(r'(\ncc_m_entry:.*\n)', "\\1\tex af,af'\n", 1)], [A]),
    # ---- stage C5, X5: MONO drawn by its own kernels (jsp_draw_mono.asm:
    # 1bpp rotation tables, nibble alignment, the background nibble, the
    # dummy columns, the pixel model's slots; mc_col, the scratch kernel of
    # cells with two or more sprites; the seed and the unrolled background
    # cell).  They replace the mutants of jsp_covered_mono.asm (deleted), of
    # the MONO kernels of jsp_draw_mask2 / load1 / mask2nr (no longer
    # assembled in MONO) and of jsp_screen.asm's blit (MONO was its only
    # caller in lib/cpc: no oracle entry reaches it now) ----
    ('m5-r0-carry', 'jsp_draw_mono.asm', [(r'(; IN\( mask \)\n)\tinc h\n', r'\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-r0-pb-up', 'jsp_draw_mono.asm', [(r'(and \(iy\+n\)\t+; & the tile.s low nibble\n)\tNIB_UP\n', r'\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-r0-and', 'jsp_draw_mono.asm', [(r'(; \| IN\( graph \)\n)\tand 0xF0', r'\1\tand 0xF8', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-r1-swap', 'jsp_draw_mono.asm', [(r'(\tIF pb = 0\n)\tNIB_SWAP(\t+; the high nibble of G)', r'\1\tnop\2', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-r1-mask', 'jsp_draw_mono.asm', [(r'and \(hl\)(\t+; & IN\( mask \))', r'or (hl)\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-n-up', 'jsp_draw_mono.asm', [(r'(\tIF ps = 0 && pb = 1\n)\tNIB_UP', r'\1\tnop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-n-swap', 'jsp_draw_mono.asm', [(r'(\tIF ps = 1 && pb = 0\n)\tNIB_SWAP', r'\1\tnop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-n-graph', 'jsp_draw_mono.asm', [(r'or \(ix\+2\*n\+1\)', 'or (ix+2*n)', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-l1-r0-carry', 'jsp_draw_mono.asm', [(r'\tinc h\n(\tld l,\(ix\+n\))', r'\tnop\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-l1-r1-up', 'jsp_draw_mono.asm', [(r'(\tld a,\(hl\)\t+; IN\( graph \)\n)\tNIB_UP', r'\1\tnop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-l1-n-and', 'jsp_draw_mono.asm', [(r'(\tELSE\n)\tand 0xF0(\n\tENDIF\n\tld \(bc\),a)', r'\1\tand 0x70\2', 2)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-col-q', 'jsp_draw_mono.asm', [(r'\tsrl a(\t+; A = q = j >> 1)', r'\tnop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    # stage C6, part 2: the MONO column dispatch (DC_P, DC_R0, the kind split
    # of dc_single) and the pixel model's straight-line cell
    ('m6-p-mul', 'jsp_draw_mono.asm', [(r'(p_mul:\n\tadd hl,de\n\tdec a\n\t)jr nz,p_mul', r'\1nop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-pb', 'jsp_draw_mono.asm', [(r'bit 0,d\n(\tjr nz,dc_m2_r0_1)', r'bit 1,d\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-spill', 'jsp_draw_mono.asm', [(r'bit 6,\(ix\+4\)(\t+; kind: a spill column\?)', r'bit 5,(ix+4)\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-spill-j', 'jsp_draw_mono.asm', [(r'(cp \(ix\+8\)\n\t)jr z,r0_w(\t+; j == w)', r'\1nop\2', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-lb', 'jsp_draw_mono.asm', [(r'ld ix,dummy(\t+; IX = left = the dummy column)', r'ld ix,dummy+1\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-left-mul', 'jsp_draw_mono.asm', [(r'(r0_mul:\n\tadd hl,de\n\tdec a\n\t)jr nz,r0_mul', r'\1nop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-q', 'jsp_draw_mono.asm', [(r'\tdec a\n(\tjr z,r0_left)', r'\tnop\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-this', 'jsp_draw_mono.asm', [(r'\tadd hl,de(\t+; HL = this = left \+ rowstride)', r'\tnop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-wleft', 'jsp_draw_mono.asm', [(r'(r0_wmul:\n\tadd hl,de\n\tdec a\n\t)jr nz,r0_wmul', r'\1nop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r0-spill-dummy', 'jsp_draw_mono.asm', [(r'ld de,dummy(\t+; the spill column)', r'ld de,dummy+2\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-r1-page', 'jsp_draw_mono.asm', [(r'(dc_m2_r1:.*\n\tDC_P\n\t)ld a,\(ix\+9\)', r'\1ld a,(ix+8)', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-l1-r1-page', 'jsp_draw_mono.asm', [(r'(dc_l1_r1:.*\n\tDC_P\n\t)ld a,\(ix\+9\)', r'\1ld a,(ix+8)', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m6-single-tile', 'jsp_draw_mono.asm', [(r'(\tjp z,dc_col_l1\n)\tadd hl,hl\n', r'\1', 1)], ['1_mono:byte']),
    ('m6-single-kind', 'jsp_draw_mono.asm', [(r'\tjp z,dc_col_l1\n(\tadd hl,hl)', r'\tjp z,dc_col_m2\n\1', 1)], ['1_mono:byte']),
    ('m5-col-norot', 'jsp_draw_mono.asm', [(r'(cp DC_NOROT\n\t)jr z,dc_m2_nr', r'\1nop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-col-ps', 'jsp_draw_mono.asm', [(r'bit 0,e\n(\tjr z,dc_m2_r0)', r'bit 1,e\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-col-left-borrow', 'jsp_draw_mono.asm', [(r'sbc a,\(ix\+11\)', 'sub (ix+11)', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-l1-ps', 'jsp_draw_mono.asm', [(r'bit 0,e\n(\tjr nz,dc_l1_r1)', r'bit 1,e\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-dummy-m2', 'jsp_draw_mono.asm', [(r'(mono_dummy_m2:\t+defb )0xFF', r'\g<1>0xFE', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-dummy-l1', 'jsp_draw_mono.asm', [(r'(mono_dummy_l1:\t+defs 8, )0', r'\g<1>1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-single-pb', 'jsp_draw_mono.asm', [(r'and 1\n(\tld d,a\t+; D = pb)', r'and 2\n\1', 1)], ['1_mono:byte']),
    ('m5-single-dj', 'jsp_draw_mono.asm', [(r'add a,\(ix\+7\)(\n\tld e,a\t+; E = j = col - cmin \+ dj)', r'add a,(ix+8)\1', 1)], ['1_mono:byte']),
    ('m5-top-pb', 'jsp_draw_mono.asm', [(r'ld d,0(\t+; D = pb: the scratch)', r'ld d,1\1', 1)], ['1_mono:byte']),
    ('m5-top-bg', 'jsp_draw_mono.asm', [(r'ld iy,cc_scratch(\t+; IY = the background)', r'ld iy,cc_scratch+1\1', 1)], ['1_mono:byte']),
    ('m6b-c0-slot', 'jsp_draw_mono.asm', [(r'ld de,0x0100(\t+; slot 1: pb = 1, j = 0)', r'ld de,0x0101\1', 1)], ['1_mono:pixel']),
    ('m6b-last', 'jsp_draw_mono.asm', [(r'(cp \(ix\+8\)\n\t)jr z,dcs_last_bg', r'\1jr dcs_last_bg', 1)], ['1_mono:pixel']),
    ('m6b-next-col', 'jsp_draw_mono.asm', [(r'\tinc c(\t+; byte column B0 \+ 1)', r'\tnop\1', 1)], ['1_mono:pixel']),
    ('m6b-next-line', 'jsp_draw_mono.asm', [(r'sub 0x38\n(\tld b,a\t+; back to line 0)', r'sub 0x30\n\1', 1)], ['1_mono:pixel']),
    ('m6b-scratch-slot1', 'jsp_draw_mono.asm', [(r'ld iy,cc_scratch\+8(\t+; IY = slot 1)', r'ld iy,cc_scratch+7\1', 1)], ['1_mono:pixel']),
    ('m6b-bg-lo', 'jsp_draw_mono.asm', [(r'(dcb_bg_lo:\n\tREPTI n, 0, 1, 2, 3, 4, 5, 6, 7\n\tld a,\(iy\+n\)\n)\tNIB_UP', r'\1\tnop', 1)], ['1_mono:pixel']),
    ('m6b-pb1', 'jsp_draw_mono.asm', [(r'ld d,1(\t+; slot 1: pb = 1)', r'ld d,0\1', 1)], ['1_mono:pixel']),
    ('m6b-ix-lost', 'jsp_draw_mono.asm', [(r'(\tcall dc_col\t+; sprite column j0 into byte column B0\n\tpop de\n)\tpop ix', r'\1\tpop hl', 1)], ['1_mono:pixel']),
    ('m6b-de-lost', 'jsp_draw_mono.asm', [(r'(\tcall dc_col\t+; sprite column j0 into byte column B0\n)\tpop de', r'\1\tpop hl', 1)], ['1_mono:pixel']),
    ('m6b-j0', 'jsp_draw_mono.asm', [(r'(\tsub \(ix\+7\)\n\tld e,a)(\t+; E = j0 = B0 - c0, or 0xFF)', r'\1\n\tinc e\2', 1)], ['1_mono:pixel']),
    ('mc-ps-shift', 'jsp_draw_mono.asm', [(r'(jr z,mc_col_m0\n)\tNIB_UP', r'\1\tnop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-rot-flag', 'jsp_draw_mono.asm', [(r'set 6,c(\t+; C bit 6: rotated)', r'nop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-left-j0', 'jsp_draw_mono.asm', [(r'jr z,mc_col_ldummy(\t+; j == 0)', r'nop\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-l1-zero', 'jsp_draw_mono.asm', [(r'ld \(iy\+0\),0(\t+; LOAD1: m = 0)', r'ld (iy+0),0x10\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-count', 'jsp_draw_mono.asm', [(r'ld b,8\n(mc_col_line:)', r'ld b,7\n\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-left-step', 'jsp_draw_mono.asm', [(r'(mc_col_mnr:\n)\tinc ix', r'\1\tnop', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-spill', 'jsp_draw_mono.asm', [(r'bit 6,\(ix\+4\)(\n\tjr z,mc_col_this)', r'bit 5,(ix+4)\1', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('mc-ix', 'jsp_draw_mono.asm', [(r'(djnz mc_col_line\n)\tpop ix', r'\1\tpop hl', 1)], ['1_mono:byte', '1_mono:pixel']),
    ('m5-seed-odd', 'jsp_covered.asm', [(r'bit 0,c(\t+; C = col)', r'bit 1,c\1', 1)], ['1_mono:byte']),
    ('m5-seed-slot1', 'jsp_covered.asm', [(r'ld hl,8\n(\tadd hl,de\n\tld \(hl\),a\t+; slot 1)', r'ld hl,7\n\1', 1)], ['1_mono:pixel']),
    ('m5-rec-dj', 'jsp_covered.asm', [(r'add a,\(ix\+7\)(\n\tld e,a\t+; E = j = col - cmin \+ dj)', r'add a,(ix+8)\1', 1)], ['1_mono:byte']),
    ('m5-cb-dst', 'jsp_covered.asm', [(r'ld iy,\(cc_dst\)', 'ld iy,(cb_g)', 1)], ['1_mono:pixel']),
    ('m5-bg-pixel-lo', 'jsp_redraw.asm', [(r'(\tinc l\n\tld a,\(de\)\n)\tadd a,a\n', r'\1', 1)], ['1_mono:pixel']),
    ('m5-bg-odd-up', 'jsp_redraw.asm', [(r'(rd_bg_mono_odd:\n.*\n\tld a,\(de\)\n)\tadd a,a\n', r'\1', 1)], ['1_mono:byte']),
    ('m5-t11-start', 'jsp_covered.asm', [(r'(ld \(cc_starta\),a\n\tld d,)0', r'\g<1>0xFF', 1)], ['1_mono:byte', '1_mono:pixel']),
    # ---- stage C4, T15: the scratch kernels looped outside MONO (k-mask2-mid,
    # k-mask2nr, k-load1-mid, k-load1-ix5 and k-mask2-ix3 now reach MONO's
    # unrolled copies only) ----
    ('kl-mask2-mid-and', 'jsp_draw_mask2.asm', [(r'(\tor \(hl\)\t+; \| mask rotated from the left column\n\t)and \(iy\+0\)', r'\1or (iy+0)', 1)], [A, P1]),
    ('kl-mask2-mid-ix', 'jsp_draw_mask2.asm', [(r'(\tor c\n\tld \(iy\+0\),a\n\tinc ix\n)\tinc ix\n', r'\1', 1)], [A, P0]),
    ('kl-mask2-count', 'jsp_draw_mask2.asm', [(r'ld b,8\n(_JSPMask2Loop:)', r'ld b,7\n\1', 1)], [A, P1]),
    ('kl-load1-carry', 'jsp_draw_load1.asm', [(r'(_JSPLoad1Loop:\n(?:.*\n){4})\tinc h', r'\1\tnop', 1)], [A, P1]),
    ('kl-load1-count', 'jsp_draw_load1.asm', [(r'ld b,8\n(_JSPLoad1Loop:)', r'ld b,7\n\1', 1)], [A, P0]),
    ('kl-mask2nr-and', 'jsp_draw_mask2nr.asm', [(r'(_JSPMask2NRLoop:\n\tld a,\(hl\)\n\t)and \(ix\+0\)', r'\1or (ix+0)', 1)], ['2_fast:byte', A]),
    ('kl-mask2nr-step', 'jsp_draw_mask2nr.asm', [(r'(\tld \(ix\+0\),a\n\t)inc ix\n(\tdjnz _JSPMask2NRLoop)', r'\1nop\n\2', 1)], ['1_fast:pixel', P0]),
    ('kl-imask-count', 'jsp_draw_imask.asm', [(r'(\texx\n\t)ld b,8(\n\texx\n_JSPImaskLoop)', r'\1ld b,7\2', 1)], ['1_imask:byte', '0_imask:pixel']),
    ('kl-imask-dst', 'jsp_draw_imask.asm', [(r'(\tld \(iy\+0\),a\t+; store\n\tinc ix\n)\tinc iy', r'\1\tnop', 1)], ['1_imask:pixel', '0_imask:byte']),
    ('kl-imask-nr-count', 'jsp_draw_imask.asm', [(r'ld b,8\n(_JSPImaskNRLoop:)', r'ld b,7\n\1', 1)], ['1_imask:byte', '0_imask:pixel']),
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


def select(lays, out, cfg, sel):
    """the layouts of a mutant's selector (see MUTANTS)"""
    if 'kf' in sel:
        keep = [l for l in lays if l[1] in sel['kf']]
    else:
        label, ks = sel['obj']
        objs = oracle.data_objects(os.path.join(out, 'probe_%s_r16.map' % cfg.replace(':', '_')))
        at = [o[1] for o in objs if o[0] == label][0]
        keep = [l for l in lays if (-(at + l[3])) & 0xFF in ks]
    assert keep, 'no layout for %r' % sel
    return keep


SCAN_REG = 20


def second_scan(out, src, msrc, cfg, kf, kind):
    """The C4 review's scenario for the 8-bit steps of cc_second's scan: the
    mismatches (a list, empty if none) of one redraw of NEW = msrc against
    OLD = src, both at registry SCAN_REG with jsp_frame_sprites' page
    boundary after kf bytes.  With a registry of 17 or more, frame entries k
    and k + 16 share a page offset, so a wrong 8-bit step inside entry 16
    reads entry 0's fields: a real link, left by an earlier row's list (from
    random bytes, the plan's, the scan nearly always finds some "covering
    entry" and takes the scratch path, which draws the same image).  Sprites
    0 and 1 are on row 0 (entry 0 -> entry 1 -> end); sprites 16 and 17
    overlap one cell on row 5; kind 'B' adds sprite 2 over that cell and
    moves sprite 16 elsewhere on the row.  A mutant that follows entry 0's
    link reaches the end marker and draws the two-sprite cell with one.
    Kind 'C' (T11's cc_more): as 'B', with sprite 18 over the cell too, so
    that after sprite 2 is composited the scan steps over entry 16 (not
    covering) to entry 17 (composited), below the top one, 18."""
    lay = (1, kf, 1, 0)
    tag = '%s_%d' % (cfg.replace(':', '_'), kf)
    oracle.build(out, 'sold_' + tag, src, cfg, SCAN_REG, lay)
    oracle.build(out, 'smut_' + tag, msrc, cfg, SCAN_REG, lay)
    pair = diff.Pair(out, 'sold_' + tag, 'smut_' + tag, cfg, 1)
    c = pair.cfg
    sc = gen.make(c, pair.old, pair.base, 1, 'nosprites')
    m, s = sc.mem, pair.old.syms
    ppb = c.ppb if c.cm == 'byte' else 8            # pixels per cell

    def cx(col):                                    # a cell column's x, rotated when it can be
        return col * ppb + max(1, ppb // 2) if c.ppb > 1 else col * ppb
    pos = {0: (0, 0), 1: (12 * ppb, 0)}
    for i in range(2, 16):
        pos[i] = ((4 * (i - 2) % (c.cols - 4)) * ppb, 160)
    for i in (18, 19):
        pos[i] = ((10 * i % (c.cols - 4)) * ppb, 176)
    x = c.cols // 2
    if kind == 'A':
        pos[16] = (cx(x), 40)
    else:
        pos[2] = (cx(x), 40)
        pos[16] = (cx(x + 10), 40)
    pos[17] = (cx(x) + 1, 40)
    if kind == 'C':
        pos[18] = (cx(x) + 2, 40)
    p = cpco.STRUCT_LO
    tm = s['_JSP_TYPE_IMASK'] if c.imask else s['_JSP_TYPE_MASK2']
    for i in range(SCAN_REG):                       # 1x1-cell sprites, active and visible
        m[p + 0], m[p + 1] = 1, 1
        sc.put16(p + 2, pos[i][0])
        m[p + 4], m[p + 5] = pos[i][1], 0x07
        sc.put16(p + 6, 0x7000 + 0x80 * i)
        sc.put16(p + 8, tm)
        m[p + 10], m[p + 11] = 0, 0
        sc.put16(p + 12, 0)
        sc.put16(s['_jsp_sprite_registry'] + 2 * i, p)
        p += 16
    m[s['_jsp_sprite_registry_count']] = SCAN_REG
    for i in range(c.dtt_bytes):
        m[c.dtt_addr + i] = sc.valid_mask(i)
        m[c.ftt_addr + i] = 0
    ob, nb = cpco.with_code(m, pair.old), cpco.with_code(m, pair.new)
    pair.set_regs(random.Random(7), (ob, nb))
    oa, _ = cpco.run(ob, s['entry_redraw'], s['entry_halt'], pair.tmp, 'old')
    na, _ = cpco.run(nb, pair.new.syms['entry_redraw'], pair.new.syms['entry_halt'], pair.tmp, 'new')
    why = []
    pair.compare('redraw', ob, oa, nb, na, why)
    return why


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
    pairs: one per harness layout (oracle.layouts).  The plan goes round them
    with a stride coprime to their number, so that with a small n every kind
    still meets layouts all over the list (the layouts of one data object are
    neighbours in it, and the plan is shorter than oracle.py's)."""
    step = 37
    while math.gcd(step, len(pairs)) != 1:
        step += 2
    done = 0
    for op, kind, cnt, ints in oracle.plan(n, True):
        for it in range(cnt):
            why = pairs[(done + it) * step % len(pairs)].scenario(op, kind, seed, it, ints)[0]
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
        for name, f, _, cfgs in (m[:4] for m in muts):
            print('%-24s %-24s %s' % (name, f, ' '.join(cfgs)))
        return
    os.makedirs(a.out, exist_ok=True)
    t0 = time.time()
    olds = set()
    caught = errors = 0
    survivors = []
    for name, fname, edits, cfgs, *sel in muts:
        msrc = os.path.join(a.out, 'src')
        err = apply(a.src, msrc, fname, edits)
        verdict = None
        if not err and sel and 'second_scan' in sel[0]:
            for cfg in cfgs:
                try:
                    why = second_scan(a.out, a.src, msrc, cfg, *sel[0]['second_scan'])
                except SystemExit:
                    err = 'mutated build failed for %s' % cfg
                    break
                if why:
                    verdict = 'CAUGHT    %-13s second_scan: %s' % (cfg, '; '.join(why[:2]))
                    break
        elif not err:
            for cfg in cfgs:
                try:        # the layouts of the mutated library (its probe build)
                    lays, first = oracle.layouts(a.out, msrc, cfg, 16)
                except SystemExit:
                    err = 'mutated build failed for %s' % cfg
                    break
                if sel and ('kf' in sel[0] or 'obj' in sel[0]):
                    lays = select(lays, a.out, cfg, sel[0])

                def make(i, cfg=cfg, lays=lays, first=first):
                    lay = lays[i]
                    tag = '%s_%d_%d_%d_%d' % ((cfg.replace(':', '_'),) + lay)
                    if tag not in olds:
                        oracle.build(a.out, 'old_' + tag, a.src, cfg, 16, lay)
                        olds.add(tag)
                    oracle.build(a.out, 'mut_' + tag, msrc, cfg, 16, lay)
                    oracle.check_layout(a.out, 'mut_' + tag, lay, first)
                    return diff.Pair(a.out, 'old_' + tag, 'mut_' + tag, cfg, a.seed)
                n = sel[0].get('n', a.n) if sel else a.n
                hit = first_mismatch(LazyPairs(len(lays), make), n, a.seed)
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
    # the mutated sources and every build of the run are done with (a run
    # makes tens of thousands of files): delete them
    shutil.rmtree(a.out, ignore_errors=True)
    ok = caught == len(muts)
    print('MUTANTS: %s (%d/%d caught, %d survived, %d errors, %.0f s)' % (
        'PASS' if ok else 'FAIL', caught, len(muts), len(survivors), errors, time.time() - t0))
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
