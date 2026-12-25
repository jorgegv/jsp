#!/usr/bin/env python3
"""diff.py - old-versus-new differential oracle of the CPC library, under z88dk-ticks.

Two builds of lib/cpc for the same configuration (OLD: the baseline sources,
NEW: the sources under test; tools/cpc-oracle/build.sh links each with
harness.asm at 0x1200) run the same call from the same random 64K memory image
(gen.py), and afterwards their memories are compared:

  - the screen (0xC000-0xFFFF) and the DTT are the same in OLD and NEW
  - IX, SP and AF' at exit are what the harness loaded (0x1234, 0x5000, 0x5AA5)
    in both: IX and AF' are preserved by every entry point.  Every other
    register (A, F, BC, DE, HL unless an argument, IY, BC', DE', HL') enters
    the call with random values, drawn per scenario (and per chain round), the
    same in OLD and NEW: a library that relies on a register it did not set
    fails
  - nothing changed outside what the call may change (Image.allowed): the
    screen, the DTT, the stack area 0x4F00-0x4FFF, the library's own smc/data/
    bss, the work tables C owns for the redraw (cpco.WORK_TABLES, exactly their
    C size), and for the deferred operations the sprite struct and the
    registry, which must be the same in OLD and NEW.  So the BTT, FTT,
    rotation tables, sprite graphics, tiles, clip rects and the library code
    are untouched; the image starts from fixed pseudo-random bytes, so a stray
    write of any value shows
  - deferred operations: the return value (L) is the same

Operations (--op): redraw (one jsp_redraw), chain (four redraws in a row, each
image continuing from its own memory, with the same random changes made to
both in between: sprites moved, parked, activated, retyped, new dirt, new FTT
bits, the registry shortened), defer (one random jsp_move_sprite /
jsp_draw_sprite / jsp_sprite_park / jsp_dtt_mark_rect, on a registered,
unregistered, inactive or uninitialized sprite, with a full or a non-full
registry).  --ints: NEW runs its redraw (or its deferred operation) with
interrupts on, z88dk-ticks raising one every 300 to 20,000 T-states (deferred
operations: 260 to 1,200; a period per scenario), served by the harness's ISR
(EX AF,AF', pushes below SP); OLD is the reference, without.

A MISMATCH line names (config, op, kind, seed, scenario number): the scenario is
reproducible.  The summary line gives the mismatches, the deepest stack use
seen and the mean T-states of OLD and NEW per call.

Usage (normally through oracle.py, which builds the images):
  diff.py --dir DIR --old NAME --new NAME --cfg 2:pixel [--op redraw] [--kind default]
          [--n 200] [--seed 1] [--ints] [--maxfail 3]
"""
import argparse
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpco
from cpco import Config, Image, STACK_TOP, IX_MAGIC, AF2_MAGIC, SCREEN, w16
import gen


def unchanged_ranges(allowed):
    """complement of the allowed ranges in [0, 0x10000)"""
    out, p = [], 0
    for a, b in sorted(allowed):
        if a > p:
            out.append((p, a))
        p = max(p, b)
    if p < 0x10000:
        out.append((p, 0x10000))
    return out


class Pair:
    def __init__(self, workdir, oldname, newname, cfg, seed):
        self.cfg = Config(cfg)
        self.workdir = workdir
        self.old = Image(workdir, oldname, self.cfg)
        self.new = Image(workdir, newname, self.cfg)
        assert self.old.regsize == self.new.regsize
        # (_jsp_cc_row_active: the harness's, for the OLD library only)
        for k in ('_jsp_sprite_registry', '_jsp_frame_sprites', '_jsp_cc_row_active', 'arg_sp', 'end_ix', 'reg_af'):
            assert self.old.syms[k] == self.new.syms[k]
        self.base = cpco.base_memory(self.cfg, self.old.syms)
        self.unch = {}
        for img in (self.old, self.new):
            for op in ('redraw', 'defer'):
                self.unch[(img.name, op)] = unchanged_ranges(img.allowed(op))
        self.tmp = os.path.join(workdir, 'run')
        os.makedirs(self.tmp, exist_ok=True)

    def check_image(self, img, op, before, after, why, ints=False):
        s = img.syms
        if w16(after, s['end_sp']) != STACK_TOP:
            why.append('%s: did not return (SP %04X)' % (img.name, w16(after, s['end_sp'])))
            return
        if w16(after, s['end_ix']) != IX_MAGIC:
            why.append('%s: IX not preserved (%04X)' % (img.name, w16(after, s['end_ix'])))
        if not ints and w16(after, s['end_af2']) != AF2_MAGIC:   # the ISR leaves garbage in AF'
            why.append('%s: AF\' not preserved (%04X)' % (img.name, w16(after, s['end_af2'])))
        for a, b in self.unch[(img.name, op)]:
            if after[a:b] != before[a:b]:
                for x in range(a, b):
                    if after[x] != before[x]:
                        why.append('%s: stray write at %04X (%02X -> %02X)' % (img.name, x, before[x], after[x]))
                        break
                break

        if op == 'redraw' and 'lo_pass' in s:       # JSP_LONE_SPRITES: flags.moved, solid: bits 3, 4
            for x in range(cpco.STRUCT_LO, cpco.STRUCT_HI):
                if (after[x] ^ before[x]) & ~0x18:
                    why.append('%s: stray write at %04X (%02X -> %02X)' % (img.name, x, before[x], after[x]))
                    break

    def stack_depth(self, before, after):
        for a in range(cpco.STACK_LO, STACK_TOP):
            if after[a] != before[a]:
                return STACK_TOP - a
        return 0

    def compare(self, op, ob, oa, nb, na, why, ints=False):
        c = self.cfg
        self.check_image(self.old, 'redraw' if op == 'redraw' else 'defer', ob, oa, why)
        self.check_image(self.new, 'redraw' if op == 'redraw' else 'defer', nb, na, why, ints)
        if oa[SCREEN:] != na[SCREEN:]:
            n = sum(1 for i in range(SCREEN, 0x10000) if oa[i] != na[i])
            first = next(i for i in range(SCREEN, 0x10000) if oa[i] != na[i])
            why.append('screen differs: %d bytes, first at %04X (old %02X new %02X)' % (n, first, oa[first], na[first]))
        d = c.dtt_addr
        if oa[d:d + c.dtt_bytes] != na[d:d + c.dtt_bytes]:
            why.append('DTT differs')
        if op != 'redraw':
            so, sn = self.old.syms, self.new.syms
            if oa[so['ret_l']] != na[sn['ret_l']]:
                why.append('return value differs (old %02X new %02X)' % (oa[so['ret_l']], na[sn['ret_l']]))
            r, R = so['_jsp_sprite_registry'], self.old.regsize
            if oa[r:r + 2 * R] != na[r:r + 2 * R] or oa[so['_jsp_sprite_registry_count']] != na[sn['_jsp_sprite_registry_count']]:
                why.append('registry differs')
            if oa[cpco.STRUCT_LO:cpco.STRUCT_HI] != na[cpco.STRUCT_LO:cpco.STRUCT_HI]:
                why.append('sprite structs differ')

    # ---- one scenario ----
    def scenario(self, op, kind, seed, it, ints):
        rng = random.Random('%d/%d/%s/%s/%s' % (seed, it, kind, op, self.cfg.token))
        sc = gen.make(self.cfg, self.old, self.base, rng.getrandbits(32), kind)
        if op == 'lone':
            return self.scenario_lone(rng, sc)
        mem = sc.mem
        so = self.old.syms
        ob, nb = cpco.with_code(mem, self.old), cpco.with_code(mem, self.new)
        why, depth, t_old, t_new = [], 0, 0, 0
        self.set_regs(rng, (ob, nb))
        if op in ('redraw', 'chain'):
            rounds = 4 if op == 'chain' else 1
            intr = rng.randint(300, 20000) if ints else 0
            for k in range(rounds):
                oa, to = cpco.run(ob, so['entry_redraw'], so['entry_halt'], self.tmp, 'old')
                pc = self.new.syms['entry_redraw_ei' if ints else 'entry_redraw']
                na, tn = cpco.run(nb, pc, self.new.syms['entry_halt'], self.tmp, 'new', intr=intr)
                self.compare('redraw', ob, oa, nb, na, why, ints)
                depth = max(depth, self.stack_depth(nb, na), self.stack_depth(ob, oa))
                t_old += to
                t_new += tn
                if why:
                    why.insert(0, 'round %d' % k)
                    break
                if k + 1 < rounds:
                    ob, nb = bytearray(oa), bytearray(na)
                    self.mutate(rng, sc, (ob, nb))
                    self.set_regs(rng, (ob, nb))
            return why, depth, t_old / rounds, t_new / rounds
        # defer
        entry = self.setup_defer(rng, sc, (ob, nb))
        intr = 0
        if ints:
            intr = rng.randint(260, 1200)
            nb[self.new.syms['arg_ei']] = 1
        oa, to = cpco.run(ob, so[entry], so['entry_halt'], self.tmp, 'old')
        na, tn = cpco.run(nb, self.new.syms[entry], self.new.syms['entry_halt'], self.tmp, 'new', intr=intr)
        self.compare('defer', ob, oa, nb, na, why, ints)
        if why:
            why.insert(0, entry)
        return why, max(self.stack_depth(nb, na), self.stack_depth(ob, oa)), to, tn

    def set_regs(self, rng, mems):
        """random entry registers (reg_af .. reg_hl2: 16 bytes), the same in both images"""
        a = self.old.syms['reg_af']
        regs = bytes(rng.getrandbits(8) for _ in range(16))
        for m in mems:
            m[a:a + 16] = regs
            m[self.old.syms['arg_ei']] = 0

    def mutate(self, rng, sc, mems):
        """the same public-API-like changes to both images between two redraws:
        sprites moved, re-flagged, retyped; new dirt; FTT bytes; the registry cut"""
        c = self.cfg
        ops = []
        if rng.random() < 0.3:
            if rng.random() < 0.4:
                # every sprite parked: a redraw without frame entries after
                # one with them, so state patched by the previous redraw is
                # exercised
                ops = [('b', sp + 5, 0x05) for sp in sc.sprites]
                dirt = [sc.bits(0.5, i) for i in range(c.dtt_bytes)]
                self.apply_mutation(sc, mems, ops, dirt, [], False)
                return
            # a quiet round: no sprite moves, some sprites parked or brought
            # back, and only the lowest sprite row is dirty -- likely the row
            # the previous redraw composited last, so state the library keeps
            # from one redraw to the next (e.g. a per-row cache) is exercised
            low = -1
            for sp in sc.sprites:
                y, rows = mems[0][sp + 4], mems[0][sp + 0]     # where the sprite is now
                if rows and (y >> 3) <= 24:
                    low = max(low, min(24, (y >> 3) + rows - (0 if y & 7 else 1)))
                if rng.random() < 0.3:
                    ops.append(('b', sp + 5, rng.choice([0x07, 0x05])))
            row = low if low >= 0 else rng.randint(0, 24)
            dirt = [sc.bits(1.0, i) if i // c.rowbytes == row else 0 for i in range(c.dtt_bytes)]
            self.apply_mutation(sc, mems, ops, dirt, [], False)
            return
        for sp in sc.sprites:
            r = rng.random()
            if r < 0.4:
                ops.append(('x', sp + 2, rng.randint(-6, 6)))
                ops.append(('y', sp + 4, rng.randint(-6, 6)))
            elif r < 0.5:
                ops.append(('b', sp + 5, rng.choice([0x07, 0x05, 0x06, 0x04])))
            elif r < 0.6:
                ops.append(('b', sp + 4, rng.randint(0, 215)))
            elif r < 0.65:
                ops.append(('w', sp + 8, rng.choice([sc.tmask, sc.tload])))
        dirt = [sc.bits(rng.choice([0.0, 0.1, 0.4, 1.0]), i) if rng.random() < 0.4 else 0
                for i in range(c.dtt_bytes)]
        ftt = [(i, sc.bits(0.2, i)) for i in range(c.dtt_bytes) if rng.random() < 0.05]
        shorten = rng.random() < 0.1
        self.apply_mutation(sc, mems, ops, dirt, ftt, shorten)

    def apply_mutation(self, sc, mems, ops, dirt, ftt, shorten):
        for m in mems:
            for kind, a, v in ops:
                if kind == 'x':
                    x = (w16(m, a) + v) & 0xFFFF
                    m[a], m[a + 1] = x & 0xFF, x >> 8
                elif kind == 'y':
                    m[a] = (m[a] + v) & 0xFF
                elif kind == 'b':
                    m[a] = v
                else:
                    m[a], m[a + 1] = v & 0xFF, v >> 8
            for i, v in enumerate(dirt):
                m[self.cfg.dtt_addr + i] |= v
            for i, v in ftt:
                m[self.cfg.ftt_addr + i] = v
            if shorten:
                m[sc.regcount] = m[sc.regcount] // 2

    def lone_sprites(self, rng, sc, sizes=None):
        """a few small sprites, with the blank lines above and below that the
        format asks for, their graphics apart, and every cell dirty; `sizes`: MASK2,
        of these rows and columns"""
        c, m = self.cfg, sc.mem
        sprites = sc.sprites[:len(sizes) if sizes else 5]
        m[sc.regcount] = len(sprites)
        p = cpco.DATA_LO + rng.randint(0, 255)
        for i, sp in enumerate(sprites):
            rows, cols, mask = rng.randint(1, 4), rng.randint(1, 5), rng.random() < 0.85
            if sizes:
                rows, cols, mask = sizes[i] + (True,)
            m[sp], m[sp + 1], m[sp + 5] = rows, cols, 0x07 if rng.random() < 0.9 else 0x05
            sc.put16(sp + 8, sc.tmask if mask else sc.tload)
            clip = w16(m, sp + 12)
            if clip and rng.random() < 0.5:
                m[clip:clip + 4] = bytes(sc.gen_clip_edges(sc.footprint(w16(m, sp + 2), m[sp + 4], rows, cols)))
            blank, line = (b'\xFF\x00', 2) if mask else (b'\x00', 1)
            m[p:p + 8 * line] = blank * 8
            p += 8 * line
            sc.put16(sp + 6, p)
            for _ in range(cols):
                m[p:p + 8 * rows * line] = rng.randbytes(8 * rows * line)
                p += 8 * rows * line
                m[p:p + 8 * line] = blank * 8
                p += 8 * line
        for i in range(c.dtt_bytes):
            m[c.dtt_addr + i] = sc.valid_mask(i)
        return sprites

    def touch(self, rng, sc, sprites):
        """the sprites in a group: each one on, beside, above or below one before it"""
        m, put = sc.mem, []
        for sp in sprites:
            rows, cols = m[sp], m[sp + 1]
            if put:
                x, y, r, c = rng.choice(put)
                x += rng.randint(-8 * cols - 1, 8 * c + 1) if rng.random() < 0.6 else rng.randint(-4, 4)
                y += rng.randint(-8 * rows - 1, 8 * r + 1)
            else:
                x, y = rng.randint(0, 300), rng.randint(0, 180)
            x, y = max(0, min(x, 319)), max(0, min(y, 199))
            put.append((x, y, rows, cols))
            sc.put16(sp + 2, x)
            m[sp + 4], m[sp + 5] = y, 0x07
            clip = w16(m, sp + 12)
            if clip and rng.random() < 0.7:
                sc.put16(sp + 12, 0)
            elif clip:
                m[clip:clip + 4] = bytes(sc.gen_clip_edges(sc.footprint(x, y, rows, cols)))

    def lone_move(self, rng, m, sp):
        """where to move sprite sp from its place in m"""
        d = rng.choice([1, 4, 4, 4, 15, 40])
        x, y = w16(m, sp + 2) + rng.randint(-d, d), m[sp + 4] + rng.randint(-d, d)
        if rng.random() < 0.05:
            x, y = rng.randint(0, self.cfg.width), rng.randint(0, 200)
        return max(0, min(x, 0xFFFF)), max(0, min(y, 255))

    def run_move(self, img, m, sp, x, y):
        s = img.syms
        m[s['arg_sp']], m[s['arg_sp'] + 1] = sp & 0xFF, sp >> 8
        m[s['arg_x']], m[s['arg_x'] + 1], m[s['arg_y']] = x & 0xFF, x >> 8, y
        return cpco.run(m, s['entry_move'], s['entry_halt'], self.tmp, img.name)[0]

    def scenario_lone(self, rng, sc):
        """JSP_LONE_SPRITES: sprites moved by jsp_move_sprite, then a redraw, in
        both libraries, from a screen wholly drawn: the screens must be equal,
        though NEW writes fewer lines."""
        c, so, sn = self.cfg, self.old.syms, self.new.syms
        sprites = self.lone_sprites(rng, sc)
        if rng.random() < 0.5:
            self.touch(rng, sc, sprites[:rng.randint(2, 4)])
        ob, nb = cpco.with_code(sc.mem, self.old), cpco.with_code(sc.mem, self.new)
        why, depth, t_old, t_new, rounds = [], 0, 0, 0, 5
        for k in range(rounds):
            for sp in sprites if k else []:
                if rng.random() < 0.25:
                    continue
                x, y = self.lone_move(rng, ob, sp)
                ob, nb = self.run_move(self.old, ob, sp, x, y), self.run_move(self.new, nb, sp, x, y)
            if rng.random() < 0.1:
                i = rng.randrange(c.dtt_bytes)
                ob[c.dtt_addr + i] = nb[c.dtt_addr + i] = sc.valid_mask(i)
            self.set_regs(rng, (ob, nb))
            oa, to = cpco.run(ob, so['entry_redraw'], so['entry_halt'], self.tmp, 'old')
            na, tn = cpco.run(nb, sn['entry_redraw'], sn['entry_halt'], self.tmp, 'new')
            self.compare('redraw', ob, oa, nb, na, why)
            depth = max(depth, self.stack_depth(nb, na), self.stack_depth(ob, oa))
            t_old, t_new = t_old + to, t_new + tn
            if why:
                why.insert(0, 'round %d' % k)
                break
            ob, nb = oa, na
        return why, depth, t_old / rounds, t_new / rounds

    def setup_defer(self, rng, sc, mems):
        """arguments of one deferred operation, written into both images"""
        c, s = self.cfg, self.old.syms
        op = rng.choice(['entry_move', 'entry_move', 'entry_draw', 'entry_park', 'entry_markrect'])
        clipall = sc.k.kind == 'clipall'
        if clipall:                     # the operations that clip
            op = rng.choice(['entry_move', 'entry_move', 'entry_draw'])
        if sc.k.kind == 'samefp':       # mostly moves
            op = rng.choice(['entry_move'] * 6 + ['entry_draw', 'entry_park'])
        if clipall or rng.random() < 0.5:   # a clean DTT: every cell the operation marks shows
            for m in mems:
                m[c.dtt_addr:c.dtt_addr + c.dtt_bytes] = bytes(c.dtt_bytes)
        if sc.sprites and rng.random() < 0.8:
            sp = rng.choice(sc.sprites)
        else:
            sp = sc.gen_sprite(None)            # not in the registry
            if rng.random() < 0.8:
                sc.mem[sp + 5] &= ~0x04         # so not flagged registered either
            for m in mems:
                m[sp:sp + 14] = sc.mem[sp:sp + 14]
                cl = w16(sc.mem, sp + 12)
                if cl:
                    m[cl:cl + 4] = sc.mem[cl:cl + 4]
        if sc.k.kind == 'samefp' and op == 'entry_move' and rng.random() < 0.9:
            for m in mems + (sc.mem,):  # a move of an active sprite: the old footprint counts
                m[sp + 5] |= 0x03
        x = rng.choice([rng.randint(0, c.width + 32), rng.randint(0, 0xFFFF), c.width - rng.randint(0, 24)])
        y = rng.choice([rng.randint(0, 215), rng.randint(0, 255), rng.randint(0, 24) * 8])
        r = rng.random() if sc.k.kind == 'samefp' else 1.0
        if r < 0.15:
            # x moved by a multiple of 256 pixels, y kept: the first byte
            # column changes in its high bits only (or wraps to the same one);
            # one of the two positions has x < 256, which is on the screen
            # (but in Mode 0 for x >= 160)
            a, b = rng.randint(0, 255), rng.randint(0, 255) + 256 * rng.randint(1, 8)
            b = (b & 0xFF00) | (a & 0xFF)
            xo, x = (a, b) if rng.random() < 0.5 else (b, a)
            for m in mems + (sc.mem,):
                m[sp + 2], m[sp + 3] = xo & 0xFF, xo >> 8
            y = sc.mem[sp + 4]
        elif r < 0.9:
            # a move within about a cell: the footprint stays or just changes
            # (first byte or cell column, the y alignment class, the cell row)
            cw = 8 if c.cm == 'pixel' else c.ppb
            xo = w16(sc.mem, sp + 2)
            if rng.random() < 0.5:      # within the same cell column
                x = (xo & ~(cw - 1)) | rng.randint(0, cw - 1)
            else:
                x = (xo + rng.randint(-cw - 1, cw + 1)) & 0xFFFF
            # (y: kept, or moved a little; up by 1-7 from an aligned y adds a
            # row above that the old footprint does not have)
            y = (sc.mem[sp + 4] + rng.choice([0, 0, 0, rng.randint(-9, 9), -rng.randint(1, 7)])) & 0xFF
        elif rng.random() < 0.3:    # a small move: the footprint may stay
            x = (w16(sc.mem, sp + 2) + rng.randint(-3, 3)) & 0xFFFF
            y = (sc.mem[sp + 4] + rng.randint(-3, 3)) & 0xFF
        cl = w16(sc.mem, sp + 12)
        if cl and rng.random() < (1.0 if clipall else 0.5):   # across the edges of the sprite's clip rect
            crow, ccol, cw, ch = sc.mem[cl:cl + 4]
            cwpx = 8 if c.cm == 'pixel' else c.ppb
            rows, cols = sc.mem[sp + 0], sc.mem[sp + 1]
            y = (crow * 8 + rng.randint(-rows * 8 - 8, ch * 8 + 8)) & 0xFF
            x = max(0, ccol * cwpx + rng.randint(-cols * c.spr_ppb - cwpx, cw * cwpx + cwpx))
            if rng.random() < 0.75:     # across exactly one edge, inside the rect along it
                w, h = max(1, cols * c.spr_ppb), max(1, rows * 8)
                xin = ccol * cwpx + rng.randint(0, max(0, cw * cwpx - w))
                yin = crow * 8 + rng.randint(0, max(0, ch * 8 - h))
                e = rng.randint(0, 3)
                if e == 0:
                    x, y = (ccol + cw) * cwpx - rng.randint(1, w), yin       # right edge
                elif e == 1:
                    x, y = ccol * cwpx - rng.randint(1, w), yin              # left edge
                elif e == 2:
                    x, y = xin, (crow + ch) * 8 - rng.randint(1, h)          # bottom edge
                else:
                    x, y = xin, crow * 8 - rng.randint(1, h)                 # top edge
                x, y = max(0, x) & 0xFFFF, y & 0xFF
        rect = [rng.randint(0, 30), rng.randint(0, 100), rng.randint(0, 30), rng.randint(0, 100)]
        if rng.random() < 0.3:
            rect = [rng.randint(0, 255) for _ in range(4)]
        for m in mems:
            m[s['arg_sp']], m[s['arg_sp'] + 1] = sp & 0xFF, sp >> 8
            m[s['arg_x']], m[s['arg_x'] + 1] = x & 0xFF, x >> 8
            m[s['arg_y']] = y
            m[s['arg_r0']], m[s['arg_c0']], m[s['arg_r1']], m[s['arg_c1']] = rect
        return op


def run_kind(pairs, op, kind, n, seed, ints=False, maxfail=3, out=sys.stdout, start=0):
    """pairs: one Pair, or a list (one per harness layout): scenario it runs in
    pairs[(start + it) % len] (start: the scenarios run before, so that a plan
    goes round the layouts)"""
    if not isinstance(pairs, list):
        pairs = [pairs]
    pair = pairs[0]
    fails, depth, to, tn = 0, 0, 0.0, 0.0
    for it in range(n):
        why, d, a, b = pairs[(start + it) % len(pairs)].scenario(op, kind, seed, it, ints)
        depth, to, tn = max(depth, d), to + a, tn + b
        if why:
            fails += 1
            if fails <= maxfail:
                print('MISMATCH cfg=%s op=%s kind=%s seed=%d it=%d (layout %d)%s: %s' % (
                    pair.cfg.token, op, kind, seed, it, (start + it) % len(pairs), ' ints' if ints else '',
                    '; '.join(why[:4])), file=out)
    return fails, depth, to / max(n, 1), tn / max(n, 1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', required=True)
    ap.add_argument('--old', required=True)
    ap.add_argument('--new', required=True)
    ap.add_argument('--cfg', required=True)
    ap.add_argument('--op', default='redraw', choices=['redraw', 'chain', 'defer'])
    ap.add_argument('--kind', default='default', choices=gen.KINDS + gen.DEFER_KINDS)
    ap.add_argument('--n', type=int, default=200)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--ints', action='store_true')
    ap.add_argument('--maxfail', type=int, default=3)
    a = ap.parse_args()
    pair = Pair(a.dir, a.old, a.new, a.cfg, a.seed)
    f, d, to, tn = run_kind(pair, a.op, a.kind, a.n, a.seed, a.ints, a.maxfail)
    print('%s %s %s: %d scenarios, %d mismatches, stack %d bytes, T old %.0f new %.0f' % (
        a.cfg, a.op, a.kind, a.n, f, d, to, tn))
    sys.exit(1 if f else 0)


if __name__ == '__main__':
    main()
