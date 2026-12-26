#!/usr/bin/env python3
"""pens.py - per-pixel check of JSP_MONO_PENS (make cpc-pens-check).

CPC_MODE1_MONO with sprites in pens 1, 2 and 3 has no OLD library to compare
with.  Here the reference is a model in Python, one pixel at a time, written
from the definition and not from the assembly:

  - a pixel of a dirty cell starts as the tile's (pen 0 / 1); a foreground cell
    or one no sprite covers stays so
  - each sprite whose visible rectangle holds the cell, in registry order: a
    pixel set in its graph takes the sprite's pen; else, clear in its mask, it
    is pen 0; else it stays (LOAD1: the mask is 0 in the footprint's byte
    columns).  The pen is color & 3, 0 meaning 1; with --second, that of a pixel
    set in the graph and in the mask is jsp_mono_second_pen
  - the other cells of the screen do not change

The scenarios are the oracle's (gen.py: random sprites, phases, overlaps, clip
rects, foreground cells, dirt), as chains of redraws with the oracle's changes
in between; the harness checks (registers kept, no stray write) are diff.py's.

  pens.py --src lib/cpc [--out DIR] [--configs "1_mono:pixel ..."] [--n 40]
          [--seed 1] [--pens random|1] [--no-option] [--layouts 8] [--mutants]
          [--lone] [--second]
--lone: with JSP_LONE_SPRITES.  In the chains no sprite is marked as moved (the
cell walk); after them, chains of jsp_move_sprite calls and redraws, where the
moved sprites that touch nothing are drawn in strips (lib/cpc/jsp_lone.asm): the
screen must be the model's with every cell drawn anew.  Every other redraw of these
runs with interrupts.
--second: with JSP_MONO_SECOND_PEN.  The second pen is 1 at the start; it changes in the chains, 0 to 3;
in those of moves all the sprites are moved then, some to where they are.
--pens 1: every color 0 or 1; with --no-option too, the model is checked
against the library without JSP_MONO_PENS.  --mutants: plant each bug of
MUTANTS in a copy of the sources instead (LONE_MUTANTS with --lone, by the moved
sprites; SECOND_MUTANTS, SECOND_LONE_MUTANTS with --second); every one must be caught.
"""
import argparse
import collections
import os
import random
import re
import shutil
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import cpco
import diff
import gen
import oracle
from cpco import SCREEN, w16

CONFIGS = '1_mono:pixel 1_mono:byte'
KINDS = [k for k in gen.KINDS if k not in ('nosprites', 'huge')]    # huge: 8-bit wraps, not of the pens

# (name, file, regex, replacement[, the cell model it is in]): the first match is replaced
MUTANTS = [
    ('pen-0', 'jsp_frame.asm', r'inc a(\t+; 0: pen 1)', r'nop\1'),
    ('fetch-left', 'jsp_mono_pens.inc', r'ld l,\(ix\+ofs\)', r'ld l,(ix+0)'),
    ('fetch-odd-left', 'jsp_mono_pens.inc', r'xor \(hl\)(\t+; the low nibble of IN)', r'nop\1', 'pixel'),
    ('fetch-norot-odd', 'jsp_mono_pens.inc', r'(xor \(ix\+ofs\)\n\tand )0xF0', r'\g<1>0xE0', 'pixel'),
    ('out-second', 'jsp_mono_pens.inc', r'xor lo(\t+; the second)', r'xor hi\1', 'pixel'),
    ('kernel-odd-out', 'jsp_mono_pens.inc', r'MP_OUT l, c, 0xF0', r'MP_OUT l, c, 0xE0'),
    ('kernel-odd-tile', 'jsp_mono_pens.inc', r'NIB_SWAP(\n\tENDIF\n\tld c,a)', r'nop\1', 'pixel'),
    ('kernel-step', 'jsp_mono_pens.inc', r'add ix,bc', r'add ix,de'),
    ('kernel-op2', 'jsp_mono_pens.inc', r'ld \(op \+ n \* \( op2 - op \)\),a', r'ld (op),a'),
    ('pen-1', 'jsp_mono_pens.inc', r'defc MP_LD_L_B = 0x68', r'defc MP_LD_L_B = 0'),
    ('pen-2', 'jsp_mono_pens.inc', r'jr nc,mp_go', r'jr c,mp_go'),
    ('tile-swap', 'jsp_mono_pens.inc', r'call c,mp_tile_swap', r'nop', 'byte'),
    ('cell-swap', 'jsp_mono_pens.inc', r'call nz,mp_tile_swap', r'nop', 'byte'),
    ('sprite-p0-op', 'jsp_mono_pens.inc', r'ld a,MP_XOR_L(\t+; pen 2)', r'nop\1'),
    ('sprite-p1-op', 'jsp_mono_pens.inc', r'ld a,MP_XOR_L(\t+; pen 1)', r'nop\1'),
    ('sprite-p1-mask', 'jsp_mono_pens.inc', r'and \(iy\+8\)', r'or (iy+8)'),
    ('sprite-l1-right', 'jsp_mono_pens.inc', r'ld l,0x0F\n', r'ld l,0\n', 'pixel'),
    ('seed-p1', 'jsp_mono_pens.inc', r'ld \(hl\),b\n', r'nop\n'),
    ('scan-next', 'jsp_mono_pens.inc', r'jr nc,mp_scan', r'nop'),
    ('cols-right', 'jsp_mono_pens.inc', r'call z,mp_dummy', r'nop'),
    ('cols-left', 'jsp_mono_pens.inc', r'call mp_dummy(\t+; left)', r'nop\1'),
]
# the strip kernels (jsp_lone.asm), by the kind of LO_KERNEL
KERNELS = [('n', 0), ('e1', 1), ('e2', 2), ('h1', 3), ('h2', 5), ('o1', 6), ('o2', 7), ('o3', 8)]
LONE_KINDS = ['default', 'clipall', 'clipdegen', 'edges', 'fg']
LONE_MUTANTS = [
    # a kernel that ignores the pen (the LO_PATCH without the argument of JSP_MONO_SECOND_PEN's)
    ('pen-' + k, 'jsp_lone.asm', r'\tLO_PATCH lp_%s, \w+, \w+\n' % k, '') for k, _ in KERNELS] + [
    # the second of its two lines
    ('pen-line2-' + k, 'jsp_lone.asm', r'(LO_PATCH lp_%s, .*), 2\n' % k, r'\1, 1\n') for k in ('e2', 'o2')] + [
    # a kernel that never sets plane 2
    ('plane2-' + k, 'jsp_lone.asm', r'(; patched: LO_PEN\n)', r'\1\tIF kind = %d\n\tld b,0\n\tENDIF\n' % n) for k, n in KERNELS] + [
    # plane 2 left as it was on the screen (LO_OUT_PENS's first byte, its second)
    ('left-1', 'jsp_lone.asm', r"(; P0's low nibble, P1's\n\tENDIF\n)\tld \(de\),a\n", r'\1LEFT'),
    ('left-2', 'jsp_lone.asm', r'(xor b\n\tLO_SWAP\n\txor c\n\tENDIF\n)\tld \(de\),a\n', r'\1LEFT'),
    ('pen-kept', 'jsp_lone.asm', r'jr z,lo_pen_done', r'jr lo_pen_done'),
    # the test of two sprites that touch: left out, or one line or column short
    ('pair-none', 'jsp_lone.asm', r'lo_pair_i:\n', r'lo_pair_i:\n\tjp lo_draw_all\n')] + [
    ('pair-' + k, 'jsp_lone.asm', r'cp \(%s\)\n\tjr c,(lo_pair_\w+)' % o, r'cp (%s)\n\tjr z,\1\n\tjr c,\1' % o.replace('\\', ''))
        for k, o in (('line-1', r'ix\+0'), ('line-2', r'iy\+0'), ('col-1', r'ix\+2'), ('col-2', r'iy\+2'))] + [
    # the group: what is in it and what it needs
    ('group-gap', 'jsp_lone.asm', r'\tcall nz,lo_not_lone\n(lo_pair_no:)', r'\1'),
    ('group-again', 'jsp_lone.asm', r'\tjr nz,lo_pairs\n', '\tscf\n'),
    ('group-test', 'jsp_lone.asm', r'\tcall z,lo_test(\t+; \(the moved)', r'\1'),
    ('group-undo', 'jsp_lone.asm', r'\tjp c,lg_undo\n', ''),
    ('group-limit', 'jsp_lone.asm', r'cp LG_LINES\n', r'cp 200\n'),
    ('group-extent', 'jsp_lone.asm', r'(ld hl,lg_moved\n\tld a,\(ix\+0\)\n\tld c,\(ix\+)1', r'\g<1>0'),
    ('group-cols', 'jsp_lone.asm', r'(ld a,\(ix\+2\)\n\tld c,\(ix\+)3(\)\nlg_add)', r'\g<1>2\2'),
    ('group-still', 'jsp_lone.asm', r'\tor \(hl\)\n(\tld \(hl\),a\n\tinc hl\n\tld a,b\n)', r'\1'),
    ('group-order', 'jsp_lone.asm', r'(?s)ld ix,_jsp_frame_sprites\nlg_each_box:(.*?)ld de,16\n', 'ld l,a\n\tld h,0\n' + 4 * '\tadd hl,hl\n' +
        r'\tld de,_jsp_frame_sprites - 16\n\tadd hl,de\n\tpush hl\n\tpop ix\nlg_each_box:\1ld de,-16\n'),
    # its strips
    ('strip-row', 'jsp_lone.asm', r'call c,lo_row_screen', 'nop'),
    ('strip-plane2', 'jsp_lone.asm', r'\tld \(hl\),0\n', ''),
    ('strip-left', 'jsp_lone.asm', r'\tld ix,lg_clear\n', ''),
    ('strip-this', 'jsp_lone.asm', r'jr nz,lg_this', 'jr lg_this'),
    ('strip-half', 'jsp_lone.asm', r'jr nz,lg_half', 'jr lg_half'),
    ('strip-rot', 'jsp_lone.asm', r'\tjr z,lg_rot\n', ''),
    ('strip-pen', 'jsp_lone.asm', r'\tld \(lg_p\),hl\n', ''),
    ('strip-pen-1', 'jsp_lone.asm', r'\tcpl(\t+; \(a pixel)', r'\tld a,c\1')]
LEFT = '\n'.join(['\tpush af', '\tex de,hl', '\txor (hl)', '\tand 0xF0', '\txor (hl)', '\tld (hl),a', '\tex de,hl', '\tpop af', ''])
LONE_MUTANTS = [(n, f, a, b.replace('LEFT', LEFT)) for n, f, a, b in LONE_MUTANTS]

# --second: the table of the instructions, what they are patched in, what they work on
SECOND_MUTANTS = [
    ('start', 'jsp_mono_pens.inc', r'(_jsp_mono_second_pen:\n\tdefb )1', r'\g<1>2'),
    ('tab-0', 'jsp_mono_pens.inc', r'xor l(\t+; 0: )', r'or l\1'),
    ('tab-1', 'jsp_mono_pens.inc', r'xor l(\n\tnop\t+; \(no)', r'nop\1'),
    ('tab-4', 'jsp_mono_pens.inc', r'and c(\t+; 5: )', r'nop\1'),
    ('tab-5', 'jsp_mono_pens.inc', r'or l(\n\tENDIF\n\n\tsection smc)', r'xor l\1'),
    ('kernels-kept', 'jsp_mono_pens.inc', r'\tcall nz,mp_patch\n', ''),
    ('kernels-same', 'jsp_mono_pens.inc', r'(mp_patch:.*\n)\tld \(hl\),a\n', r'\1\tld (hl),7\n'),
    ('load1-mask', 'jsp_mono_pens.inc', r'ld l,0x0F\n', r'ld l,0\n', 'pixel'),
    ('sprite-m', 'jsp_mono_pens.inc', r'\tld \(mp_smc_c\+1\),a\n', ''),
    ('sprite-ops', 'jsp_mono_pens.inc', r'ld \(mp_op1\),de', r'ld (mp_op1),hl')] + [
    ('patch-%s-%d' % (k, p), 'jsp_mono_pens.inc', r'\tMP_PATCH (\d), mp_%s_op, mp_%s_op2\n' % (k, k),
        r'\tpush %s\n\tld %s,0\n\tMP_PATCH \1, mp_%s_op, mp_%s_op2\n\tpop %s\n' % (r, r, k, k, r))
        for k in ('re', 'ro', 'ne', 'no') for p, r in enumerate(('hl', 'de'))] + [
    ('patch-line2', 'jsp_mono_pens.inc', r'\tld \(op2\),de\n', '')]
SECOND_LONE_MUTANTS = [
    ('patch-%s-%d' % (k, p), 'jsp_lone.asm', r'\tLO_PATCH (lp_%s, .*)\n' % k, r'\tpush %s\n\tld %s,0\n\tLO_PATCH \1\n\tpop %s\n' % (r, r, r))
        for k, _ in KERNELS for p, r in enumerate(('hl', 'de'))] + [
    ('patch-line2-' + k, 'jsp_lone.asm', r'(LO_PATCH lp_%s, .*), 2, ' % k, r'\1, 1, ') for k in ('e2', 'o2')] + [
    ('pens-0', 'jsp_mono_pens.inc', r'(mp_pens:\n\tand 3\n\tjr nz,mp_pens_go\n)\tinc a\n', r'\1'),
    ('second-kept', 'jsp_lone.asm', r'\tcp \(hl\)\n(\tjr z,lo_pens_done)', r'\tld c,a\n\txor (hl)\n\tand 3\n\tld a,c\n\1'),
    ('first-kept', 'jsp_lone.asm', r'\tcp \(hl\)\n(\tjr z,lo_pens_done)', r'\tld c,a\n\txor (hl)\n\tand 12\n\tld a,c\n\1'),
    ('group-af2', 'jsp_lone.asm', r'lg_ops:', "\\tex af,af'\\n\\tex af,af'\\nlg_ops:"),
    ('group-0', 'jsp_lone.asm', r'\tld \(lg_ops\),hl\n', ''),
    ('group-1', 'jsp_lone.asm', r'\tld \(lg_ops\+6\),de\n', '')]

GROUPS = collections.Counter()      # redraws without the cell walk by the number of sprites in the group


def s8(v):
    return v & 0xFF


class Model:
    """the redraw of one memory image, pixel by pixel"""
    def __init__(self, img):
        self.c, self.s = img.cfg, img.syms

    def sprites(self, m):
        """active sprites in registry order, with their visible cells"""
        c, s, out = self.c, self.s, []
        for i in range(m[s['_jsp_sprite_registry_count']]):
            sp = w16(m, s['_jsp_sprite_registry'] + 2 * i)
            rows, cols, x, y = m[sp], m[sp + 1], w16(m, sp + 2), m[sp + 4]
            if m[sp + 5] & 3 != 3:
                continue
            r0, r1 = y >> 3, (y + 8 * rows - 1) >> 3            # rows of cells it touches
            b0, b1 = x >> 2, (x + 8 * cols - 1) >> 2            # screen byte columns
            c0, c1 = b0 // c.colbytes, b1 // c.colbytes
            clip = w16(m, sp + 12)
            if clip:
                row, col, w, h = m[clip:clip + 4]
                er, ec = s8(row + h), s8(col + w)
                r0, r1, c0, c1 = max(r0, row), min(r1, er - 1), max(c0, col), min(c1, ec - 1)
            mask = w16(m, sp + 8) == s['_JSP_TYPE_MASK2']
            out.append((r0, r1, c0, c1, b0, b1, x, y, rows, cols, w16(m, sp + 6), mask, max(1, m[sp + 10] & 3)))
        return out

    def second(self, m):
        """the second pen, or None"""
        a = self.s.get('_jsp_mono_second_pen')
        return m[a] if a else None

    def pixel(self, m, f, px, py, pen):
        """screen pixel (px, py) of pen `pen` after sprite f"""
        _, _, _, _, b0, b1, x, y, rows, cols, gfx, mask, own = f
        if not b0 <= px >> 2 <= b1:
            return pen                                          # not a byte column of the sprite
        sx, sy = px - x, py - y
        gm, gg = (1 if mask else 0), 0                          # left and right of it: transparent
        if 0 <= sx < 8 * cols:
            # columns of 8 * rows lines and an 8-line pad, which a cell row
            # crossed by the top or the bottom edge shows too
            a = gfx + ((sx >> 3) * (rows + 1) * 8 + sy) * (2 if mask else 1)
            bit = 7 - (sx & 7)
            if mask:
                gm, gg = m[a & 0xFFFF] >> bit & 1, m[(a + 1) & 0xFFFF] >> bit & 1
            else:
                gg = m[a & 0xFFFF] >> bit & 1
        if gg and gm and self.second(m) is not None:
            return self.second(m)
        return own if gg else pen if gm else 0

    def redraw(self, m):
        """the 16K screen after jsp_redraw"""
        c = self.c
        scr = bytearray(m[SCREEN:0x10000])
        sprites = self.sprites(m)
        cw = 4 * c.colbytes                                     # cell width in pixels
        over = {'cells': 0, 'pens': 0}
        for cell in range(c.cells):
            row, col = divmod(cell, c.cols)
            i, bit = row * c.rowbytes + (col >> 3), 1 << (col & 7)
            if not m[c.dtt_addr + i] & bit:
                continue
            tile = w16(m, c.btt_addr + 2 * cell)
            fs = [] if m[c.ftt_addr + i] & bit else \
                [f for f in sprites if f[0] <= row <= f[1] and f[2] <= col <= f[3]]
            if len(fs) > 1:
                over['cells'] += 1
                over['pens'] += any(f[12] > 1 for f in fs)
            if not fs:                                              # the tile, a nibble a byte, pen 0 / 1
                for y in range(8):
                    for bc in range(col * c.colbytes, (col + 1) * c.colbytes):
                        scr[y * 0x800 + row * 80 + bc] = m[tile + y] & 0xF0 if not bc & 1 else m[tile + y] << 4 & 0xF0
                continue
            for py in range(8 * row, 8 * row + 8):
                for bc in range(col * c.colbytes, (col + 1) * c.colbytes):
                    b = 0
                    for k in range(4):
                        px = 4 * bc + k
                        pen = m[tile + (py & 7)] >> (7 - (px & 7)) & 1
                        for f in fs:
                            pen = self.pixel(m, f, px, py, pen)
                        # Mode 1: bit 0 of the pens in bits 7-4, bit 1 in bits 3-0
                        b |= (pen & 1) << (7 - k) | (pen >> 1) << (3 - k)
                    scr[(py & 7) * 0x800 + row * 80 + bc] = b
        self.over = over
        return scr


SECOND = '_jsp_mono_second_pen'


def set_pens(rng, sc, m, mode):
    if SECOND in sc.img.syms:
        m[sc.img.syms[SECOND]] = rng.randint(0, 3)
    for sp in sc.sprites:
        m[sp + 10] = rng.randint(0, 1) if mode == '1' else rng.choice([0, 1, 2, 2, 3, 3]) | rng.randint(0, 63) << 2


def scenario(pair, kind, seed, it, mode, rounds=3):
    """a chain of redraws; the reasons of a mismatch, the overlapped cells"""
    img = pair.new
    model = Model(img)
    rng = random.Random('%d/%d/%s/pens/%s' % (seed, it, kind, pair.cfg.token))
    sc = gen.make(pair.cfg, img, pair.base, rng.getrandbits(32), kind)
    m = cpco.with_code(sc.mem, img)
    cells = pens = 0
    for k in range(rounds):
        set_pens(rng, sc, m, mode)
        if rng.random() < 0.5:                                  # more cells under several sprites
            for i in range(pair.cfg.dtt_bytes):
                m[pair.cfg.dtt_addr + i] = sc.valid_mask(i)
        pair.set_regs(rng, (m,))
        want = model.redraw(m)
        cells, pens = cells + model.over['cells'], pens + model.over['pens']
        after, _ = cpco.run(m, img.syms['entry_redraw'], img.syms['entry_halt'], pair.tmp, 'pens', counter=60000000)
        why = []
        pair.check_image(img, 'redraw', m, after, why)
        got = after[SCREEN:]
        if got != want:
            a = next(i for i in range(0x4000) if got[i] != want[i])
            y, bx = (a % 0x800) // 80 * 8 + a // 0x800, a % 0x800 % 80
            why.append('screen differs: %d bytes, first at x %d y %d (%02X, model %02X)' % (
                sum(p != q for p, q in zip(got, want)), 4 * bx, y, got[a], want[a]))
        if any(after[pair.cfg.dtt_addr:pair.cfg.dtt_addr + pair.cfg.dtt_bytes]):
            why.append('DTT not clean')
        if why:
            return ['round %d' % k] + why, cells, pens
        m = bytearray(after)
        pair.mutate(rng, sc, (m,))
    return [], cells, pens


def moved(pair, kind, seed, it, mode, rounds=6):
    """sprites moved by jsp_move_sprite, some with another pen, and a redraw: the
    reasons of a mismatch, the redraws after a move, those without the cell walk"""
    img, c, s = pair.new, pair.cfg, pair.new.syms
    model = Model(img)
    rng = random.Random('%d/%d/%s/moved/%s' % (seed, it, kind, c.token))
    sc = gen.make(c, img, pair.base, rng.getrandbits(32), kind)
    # a tall sprite, two on its side and, between them, a fourth that touches none and stands still
    ring = rng.sample([(4, 1, 4, 0), (1, 3, 8, 0), (1, 3, 8, 24)], 3) if len(sc.sprites) > 3 and rng.random() < 0.1 else None
    if ring:
        ring.insert(rng.randint(0, 3), (1, 1, 16, 12))
    sprites = pair.lone_sprites(rng, sc, [r[:2] for r in ring] if ring else None)
    if ring:
        x, y = 8 * rng.randint(1, 30), rng.randint(1, 160)
        for sp, r in zip(sprites, ring):
            sc.put16(sp + 2, x + r[2])
            sc.mem[sp + 4], sc.mem[sp + 5] = y + r[3], 0x07
            sc.put16(sp + 12, 0)
        sc.mem[c.ftt_addr:c.ftt_addr + c.dtt_bytes] = bytes(c.dtt_bytes)
    elif rng.random() < 0.8:                                      # few sprites, no foreground: most are drawn without the walk
        sprites = sprites[:rng.randint(1, 3)]
        sc.mem[sc.regcount] = len(sprites)
        sc.mem[c.ftt_addr:c.ftt_addr + c.dtt_bytes] = bytes(c.dtt_bytes)
    pair_d = 0
    if ring:
        pass
    elif len(sprites) > 1 and rng.random() < 0.7:                 # a group
        pair.touch(rng, sc, sprites)
        if rng.random() < 0.2:                                  # a foreground cell in it
            x, y = (w16(sc.mem, sprites[0] + 2) >> 3) + 1, (sc.mem[sprites[0] + 4] >> 3) + 1
            if x < 40 and y < 25:
                sc.mem[c.ftt_addr + y * c.rowbytes + (x >> 3)] |= 1 << (x & 7)
    elif len(sprites) == 2 and all(w16(sc.mem, sp + 8) == sc.tmask for sp in sprites):  # two alone, moved so that their boxes share one line or column
        pair_d, sign = rng.randint(1, 4), rng.choice((1, -1))
        a, b = rng.sample(sprites, 2)
        for sp in a, b:
            sc.mem[sp + 5] = 0x07
            sc.put16(sp + 12, 0)
        rows, cols, x, y = sc.mem[a], sc.mem[a + 1], rng.randint(16, 200), rng.randint(4, 100)
        if rng.random() < 0.5:                                  # a's last new line is b's first old one
            bx, by = x + rng.randint(-6, 6), y + pair_d + 8 * rows - 1
        else:                                                   # the same with a cell column
            bx, by = (x + pair_d + 8 * cols - 1) & ~7, y + rng.randint(-6, 6)
            if sign < 0:
                bx = ((x + 8 * cols - 1) & ~7) + pair_d
        for sp, u, v in (a, x, y), (b, bx, max(4, by)):
            sc.put16(sp + 2, u)
            sc.mem[sp + 4] = v
    set_pens(rng, sc, sc.mem, mode)
    m = cpco.with_code(sc.mem, img)
    after_move = no_walk = 0
    for k in range(rounds):
        moves = 0
        turn = k and SECOND in s and not ring and not pair_d and rng.random() < 0.3
        if turn:
            m[s[SECOND]] = rng.randint(0, 3)
        for sp in sprites if k else []:
            together = k == 1 and pair_d
            inring = k == 1 and ring and ring[sprites.index(sp)]
            if inring and inring[2] == 16 or not (together or inring) and rng.random() < 0.25:
                if turn:                                        # it stands still: drawn again for the second pen
                    m = pair.run_move(img, m, sp, w16(m, sp + 2), m[sp + 4])
                    moves += m[sp + 5] & 3 == 3
                continue
            if rng.random() < 0.3 and mode != '1':
                m[sp + 10] = rng.randint(0, 255)
            to = (w16(m, sp + 2) + sign * pair_d, m[sp + 4] + sign * pair_d) if together else pair.lone_move(rng, m, sp)
            if inring:
                to = w16(m, sp + 2) + rng.randint(-1, 1), m[sp + 4] + rng.randint(-1, 1)
            m = pair.run_move(img, m, sp, *to)
            moves += m[sp + 5] & 3 == 3
        whole = bytearray(m)
        for i in range(c.dtt_bytes):
            whole[c.dtt_addr + i] = sc.valid_mask(i)
        want = model.redraw(whole)
        pair.set_regs(rng, (m,))
        ints = k & 1                                            # every other redraw with interrupts
        after, _ = cpco.run(m, s['entry_redraw_ei' if ints else 'entry_redraw'], s['entry_halt'], pair.tmp, 'moved',
                            counter=60000000, intr=rng.randint(260, 1200) if ints else 0)
        why = []
        pair.check_image(img, 'redraw', m, after, why, ints)
        got = after[SCREEN:]
        if got != want:
            a = next(i for i in range(0x4000) if got[i] != want[i])
            why.append('screen differs: %d bytes, first at %04X (%02X, model %02X)' % (
                sum(p != q for p, q in zip(got, want)), SCREEN + a, got[a], want[a]))
        if any(after[c.dtt_addr:c.dtt_addr + c.dtt_bytes]):
            why.append('DTT not clean')
        alone = moves > 0 and not after[s['lo_walk']]
        after_move, no_walk = after_move + (moves > 0), no_walk + alone
        if alone:                                               # the sprites in a group (box + 6, bit 2), if any
            GROUPS[sum(after[s['_jsp_frame_sprites'] + 16 * i + 6] >> 2 & 1 for i in range(after[s['lo_boxes']]))] += 1
        if why:
            return ['round %d' % k] + why, after_move, no_walk
        m = bytearray(after)
    return [], after_move, no_walk


def build(out, name, src, cfg, layout, option, second):
    mode, cm = cfg.split(':')
    kr, kf, kc, pad = layout
    r = subprocess.run([os.path.join(here, 'build.sh'), out, name, src, mode, cm] + (['-DJSP_MONO_PENS'] if option else []) +
                       (['-DJSP_LONE_SPRITES'] if gen.NO_FLAGS else []) +
                       (['-DJSP_MONO_SECOND_PEN'] if second else []) +
                       ['-DREG_ADDR=0x%04X' % (0x3100 - kr), '-DFS_ADDR=0x%04X' % (0x3200 - kf),
                        '-DCRA_ADDR=0x%04X' % (0x4300 - kc), '-DCODE_PAD=%d' % pad], capture_output=True, text=True)
    if r.returncode:
        sys.exit('BUILD FAILED %s %s:\n%s%s' % (name, cfg, r.stdout, r.stderr))


def check(a, src, cfg, tag, stop=False, run=scenario, kinds=KINDS, count=None):
    """(scenarios, failures, first reason, overlapped cells, those with a pen 2 / 3 sprite);
    the last two are what `run` counts"""
    pairs = []
    for i in range(a.layouts):
        name = 'pens_%s_%s_%d' % (tag, cfg.replace(':', '_'), i)
        build(a.out, name, src, cfg, ((7 * i) % 16 + 1, (5 * i) % 32 + 1, 1, (37 * i) % 256), not a.no_option, a.second)
        pairs.append(diff.Pair(a.out, name, name, cfg, a.seed))
    img = pairs[0].new
    if a.second and img.code[img.syms[SECOND] - cpco.ORG] != 1:
        return 0, 1, 'the second pen is not 1 at the start', 0, 0
    n = fails = cells = pens = 0
    first = ''
    for it in range(count or a.n):
        for kind in kinds:
            why, c, p = run(pairs[n % len(pairs)], kind, a.seed, it, a.pens)
            n, cells, pens = n + 1, cells + c, pens + p
            if why:
                fails += 1
                first = first or '%s #%d: %s' % (kind, it, '; '.join(why[:3]))
                if stop:
                    return n, fails, first, cells, pens
    return n, fails, first, cells, pens


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--src', default='lib/cpc')
    ap.add_argument('--out', default='build/oracle/pens')
    ap.add_argument('--configs', default=CONFIGS)
    ap.add_argument('--n', type=int, default=20)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--pens', default='random', choices=['random', '1'])
    ap.add_argument('--no-option', action='store_true')
    ap.add_argument('--layouts', type=int, default=8)
    ap.add_argument('--mutants', action='store_true')
    ap.add_argument('--lone', action='store_true')
    ap.add_argument('--second', action='store_true')
    a = ap.parse_args()
    if a.lone:                                                  # (pixel cells only)
        gen.NO_FLAGS, gen.SPRITE_SIZE = 0x08, 17
        a.configs = '1_mono:pixel'
    os.makedirs(a.out, exist_ok=True)
    t0, bad = time.time(), 0
    if a.mutants:
        a.layouts = 1
        mutants = (SECOND_LONE_MUTANTS if a.lone else SECOND_MUTANTS) if a.second else LONE_MUTANTS if a.lone else MUTANTS
        lone = dict(run=moved, kinds=LONE_KINDS, count=4 * a.n) if a.lone else {}
        for name, fname, rx, rep, *model in mutants:
            src = os.path.join(a.out, 'src')
            shutil.rmtree(src, ignore_errors=True)
            shutil.copytree(a.src, src)
            p = os.path.join(src, fname)
            text, k = re.subn(rx, rep, open(p).read(), count=1)
            if not k:
                sys.exit('PENS MUTANT %s: the edit does not apply' % name)
            open(p, 'w').write(text)
            for cfg in a.configs.split():
                if model and not cfg.endswith(model[0]):
                    continue
                n, fails, first, _, _ = check(a, src, cfg, 'mut', stop=True, **lone)
                bad += not fails
                print('PENS MUTANT %-16s %-13s %s' % (name, cfg, 'CAUGHT ' + first[:110] if fails else 'SURVIVED (%d scenarios)' % n))
                sys.stdout.flush()
    else:
        for cfg in a.configs.split():
            n, fails, first, cells, pens = check(a, a.src, cfg, 'run')
            bad += fails
            print('PENS %-13s pens %s%s%s: %d chains of 3 redraws, %d mismatches; cells under 2+ sprites %d, with a pen 2/3 sprite %d%s' % (
                cfg, a.pens, ' (option off)' if a.no_option else '', ' LONE' * a.lone + ' SECOND' * a.second, n, fails, cells, pens, '\n  ' + first if fails else ''))
            if a.lone:
                n, fails, first, moves, alone = check(a, a.src, cfg, 'run', run=moved, kinds=LONE_KINDS, count=4 * a.n)
                bad += fails or not (alone and GROUPS[2] and GROUPS[3])
                print('PENS %-13s pens %s%s LONE%s: %d chains of 5 moves, %d mismatches; redraws after a move %d, without the cell walk %d (in groups of 2: %d, of 3: %d, of 4 or 5: %d)%s' % (
                    cfg, a.pens, ' (option off)' if a.no_option else '', ' SECOND' * a.second, n, fails, moves, alone, GROUPS[2], GROUPS[3], GROUPS[4] + GROUPS[5], '\n  ' + first if fails else ''))
            sys.stdout.flush()
    print('PENS: %s (%.0f s)' % ('FAIL' if bad else 'PASS', time.time() - t0))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
