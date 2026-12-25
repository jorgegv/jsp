"""Scenario generator of the CPC differential oracle.

A scenario is a 64K memory image (without the library code) in which the
registry, the sprite structs, their clip rects and graphics, the BTT, the DTT
and the FTT are filled at random, shaped by a "kind" (KINDS below).  Everything
the library reaches through a pointer lies in [STRUCT_LO, DATA_HI), which no
call may change, so that a read is the same in both images whatever order they
read and write in.

Preconditions the generator keeps (the library relies on them):
  - rows >= 1 and cols >= 1
  - DTT and FTT bits only for cells that exist: in the Model-B Mode 0 grid
    (20 columns, 3 DTT bytes per row) the 4 bits of each row past column 19
    are clear (no API call sets them)
  - registry entries point to sprite structs; the registry holds count entries
"""
import random

from cpco import (Config, STRUCT_LO, STRUCT_HI, DATA_LO, DATA_HI, w16)

NO_FLAGS = 0        # sprite flags never set (JSP_LONE_SPRITES: bit 3, moved)
SPRITE_SIZE = 14    # struct jsp_sprite_s (JSP_LONE_SPRITES: 17)

KINDS = ['default', 'alldirty', 'sparse', 'nosprites', 'regfull', 'clipall', 'fg',
         'piled', 'aligned', 'edges', 'tall', 'wide', 'onecol', 'samerow', 'types',
         'clipdegen', 'huge']
# kinds for the deferred operations only: 'samefp' starts sprites on cell
# boundaries and makes most moves small (diff.setup_defer), so that a move
# keeps or just changes the cell footprint
DEFER_KINDS = ['samefp']


class Knobs:
    def __init__(self, kind, regsize):
        self.kind = kind
        self.nspr = (0, 6)              # sprites in the registry (min, max)
        self.active = 0.85              # P(initialized and active)
        self.dirty = 0.3                # P(a cell is dirty)
        self.dirty_rows = 0.5           # P(a row has dirty cells at all)
        self.fg = 0.08                  # P(a cell is foreground)
        self.clip = 0.25                # P(a sprite has a clip rect)
        self.clip_weird = 0.2           # P(a clip rect is degenerate / off screen)
        self.clip_edge = 0.35           # P(a clip rect's edges at the footprint's edges +-1)
        self.mask = 0.5                 # P(transparent type: MASK2 or IMASK)
        self.other_type = 0.05          # P(a type pointer that is neither)
        self.share_type = 0.0           # P(that pointer shares a byte with the MASK2/IMASK one)
        self.rows = (1, 4)
        self.cols = (1, 4)              # in screen cells' worth of sprite pixels (scaled per mode)
        self.xaligned = 0.2             # P(x on a byte boundary)
        self.cellaligned = 0.15         # P(x on a cell boundary)
        self.yaligned = 0.25
        self.edges = 0.15               # P(a position across the right / bottom edge or off it)
        self.piled = 0.2                # P(placed on top of the previous sprite)
        self.samerow = 0.0              # P(same y as the first sprite)
        self.huge = 0.0                 # P(a size or position that wraps the 8-bit arithmetic)
        k = kind
        if k == 'alldirty':
            self.dirty, self.dirty_rows = 1.0, 1.0
        elif k == 'sparse':
            self.dirty, self.dirty_rows = 0.08, 0.6
        elif k == 'nosprites':
            self.nspr = (0, 0)
        elif k == 'regfull':
            self.nspr = (regsize, regsize)
            self.dirty = 0.2
        elif k == 'clipall':
            self.clip, self.clip_weird = 1.0, 0.5
        elif k == 'fg':
            self.fg = 0.5
        elif k == 'piled':
            self.piled, self.nspr = 0.9, (2, 8)
        elif k == 'aligned':
            self.xaligned, self.cellaligned, self.yaligned = 0.5, 0.4, 0.7
        elif k == 'edges':
            self.edges = 0.8
        elif k == 'tall':
            self.rows, self.mask = (5, 24), 0.7
        elif k == 'wide':
            self.cols = (4, 12)
        elif k == 'onecol':
            self.cols = (0, 0)          # one graphic column
        elif k == 'samerow':
            self.samerow, self.nspr, self.piled = 0.9, (2, 8), 0.0
        elif k == 'types':
            self.other_type, self.share_type = 0.4, 0.9
        elif k == 'clipdegen':
            self.clip, self.clip_weird = 1.0, 0.9
        elif k == 'huge':
            self.huge, self.edges = 0.5, 0.5
            self.dirty, self.dirty_rows = 0.6, 0.9
        elif k == 'samefp':
            self.xaligned, self.cellaligned, self.yaligned = 0.5, 0.5, 0.7


class Scenario:
    """Builds the image; keeps the addresses the runner needs."""
    def __init__(self, cfg, image, base, rng, knobs):
        self.cfg, self.img, self.rng, self.k = cfg, image, rng, knobs
        self.mem = bytearray(base)
        s = image.syms
        self.reg, self.regcount = s['_jsp_sprite_registry'], s['_jsp_sprite_registry_count']
        self.tmask = s['_JSP_TYPE_IMASK'] if cfg.imask else s['_JSP_TYPE_MASK2']
        self.tload = s['_JSP_TYPE_LOAD1']
        self.sprites = []
        self.struct_p = STRUCT_LO
        self.fill()

    # ---- helpers ----
    def chance(self, p):
        return self.rng.random() < p

    def alloc_struct(self, n):
        """n bytes in the struct area, now and then across a page boundary"""
        r = self.rng
        if r.random() < 0.3:
            nxt = ((self.struct_p + 255) & 0xFF00) - r.randint(1, n - 1)
            if nxt >= self.struct_p:
                self.struct_p = nxt
        p = self.struct_p
        self.struct_p += n + r.randint(0, 3)
        assert self.struct_p < STRUCT_HI
        return p

    def put16(self, a, v):
        self.mem[a] = v & 0xFF
        self.mem[a + 1] = (v >> 8) & 0xFF

    # ---- the pieces ----
    def gen_clip(self):
        c, r, k = self.cfg, self.rng, self.k
        if r.random() < k.clip_weird:
            if k.kind in ('clipdegen', 'clipall') and r.random() < 0.3:
                # empty at the top or left edge (row + height or col + width
                # == 0), the other axis the whole screen
                return [0, 0, c.cols, 0] if r.random() < 0.5 else [0, 0, 0, 25]
            row, col = r.randint(0, 255), r.randint(0, 255)
            w, h = r.choice([0, 0, 1, 255, r.randint(0, 255)]), r.choice([0, 1, 255, r.randint(0, 255)])
            if r.random() < 0.5:
                row, col = r.randint(0, 24), r.randint(0, c.cols - 1)
            if r.random() < 0.3:
                w = (256 - col) & 0xFF              # col + width == 256 exactly
        else:
            row, col = r.randint(0, 24), r.randint(0, c.cols - 1)
            h, w = r.randint(1, 25 - row), r.randint(1, c.cols - col)
        return [row, col, w & 0xFF, h & 0xFF]

    def footprint(self, x, y, rows, cols):
        """the cells jsp_redraw_begin gives a sprite (lib/cpc/jsp_frame.asm):
        r0, r1, c0, c1, in cells (c0/c1 from byte columns >> CELLSHIFT)"""
        c = self.cfg
        r0 = (y >> 3) & 0xFF
        r1 = (r0 + (rows if y & 7 else rows - 1)) & 0xFF
        w = cols * c.spr_ppb // c.ppb                   # screen bytes of a graphic column
        b0 = x >> c.shift
        b1 = b0 + (w if x & (c.ppb - 1) and not c.fast else w - 1)
        cs = c.colbytes.bit_length() - 1                # CELLSHIFT
        return r0, r1, (b0 >> cs) & 0xFF, (b1 >> cs) & 0xFF

    def gen_clip_edges(self, fp):
        """a clip rect whose edges lie at the footprint's edges, or one cell off"""
        c, r = self.cfg, self.rng
        r0, r1, c0, c1 = fp
        d = lambda: r.choice([-1, 0, 0, 1])
        top = r0 + d() if r.random() < 0.6 else r.randint(0, max(0, min(r0, 24)))
        bottom = r1 + d() if r.random() < 0.6 else 24
        left = c0 + d() if r.random() < 0.6 else r.randint(0, max(0, min(c0, c.cols - 1)))
        right = c1 + d() if r.random() < 0.6 else c.cols - 1
        top, left = max(0, top), max(0, left)
        return [top & 0xFF, left & 0xFF, (right - left + 1) & 0xFF, (bottom - top + 1) & 0xFF]

    def gen_sprite(self, prev):
        c, r, k = self.cfg, self.rng, self.k
        rows = r.randint(*k.rows)
        if k.cols == (0, 0):
            cols = 1
        else:
            # cols of graphic bytes: k.cols are in units of 8 screen pixels
            lo, hi = k.cols
            cols = r.randint(max(1, lo * 8 // c.spr_ppb), max(1, hi * 8 // c.spr_ppb))
        mask = r.random() < k.mask
        if c.imask and mask:
            bpl = 1
        else:
            bpl = 2 if mask else 1
        # position
        W = c.width
        if prev is not None and r.random() < k.piled:
            x = (w16(self.mem, prev + 2) + r.randint(-12, 12)) & 0xFFFF
            y = (self.mem[prev + 4] + r.randint(-12, 12)) & 0xFF
        else:
            x = r.randint(0, W + 32)
            y = r.randint(0, 207)
            if r.random() < k.edges:
                e = r.randint(0, 3)
                if e == 0:
                    x = W - r.randint(-8, cols * c.spr_ppb + 8)
                elif e == 1:
                    y = 200 - r.randint(-8, rows * 8 + 8)
                elif e == 2:
                    y = r.randint(192, 255)
                else:
                    x = r.randint(W - 16, W + 300)
            if prev is not None and r.random() < k.samerow and self.sprites:
                y = self.mem[self.sprites[0] + 4]
        if r.random() < k.xaligned:
            x -= x % c.ppb
        if r.random() < k.cellaligned:
            cw = 8 if c.cm == 'pixel' else c.ppb
            x -= x % cw
        if r.random() < k.yaligned:
            y &= 0xF8
        if r.random() < k.huge:
            h = r.choice([0, 1, 2, 2, 2, 3])     # 2: the wrap edges of jsp_frame.asm
            if h == 0:
                rows, cols = r.randint(200, 255), 1     # one column: reads stay near the pointer
            elif h == 1:
                cols, rows = r.randint(120, 255), 1
            elif h == 2:    # c1 = c0 + w wraps 8 bits, back into c0's cell (pixel
                # model): w = 255 (254 aligned), c0 odd, shifted; MONO: W = 2 * cols
                # wraps 8 bits (no spill column), the column j == w on screen
                cols, rows = (r.randint(128, 140) if c.mono else 255), 1
                y = r.randint(0, 190)   # on screen
                x = ((2 * r.randint(0, 20) + 1) << c.shift) | r.randint(min(1, c.ppb - 1), c.ppb - 1)
            else:
                x = r.randint(0, 0xFFFF)
        x = max(0, min(x, 0xFFFF))
        y &= 0xFF
        # graphics: anywhere in the data area with room for every read the
        # kernels make (8 lines above the pointer, (rows+1) lines per column)
        stride = (rows + 1) * 8 * bpl
        # (a huge one-column sprite reads only its 25 visible rows)
        need = 16 * bpl + cols * min(stride, 26 * 8 * bpl) + 16
        assert need < DATA_HI - DATA_LO - 64
        pixels = r.randint(DATA_LO + 16 * bpl, DATA_HI - need)
        # type pointer
        if r.random() < k.other_type:
            t = r.randint(0x5000, 0x97FF)
            if r.random() < k.share_type:
                if r.random() < 0.5:
                    t = (t & 0xFF00) | (self.tmask & 0xFF)
                else:
                    t = (self.tmask & 0xFF00) | (t & 0xFF)
                if t == self.tmask:
                    t ^= 0x0100
        else:
            t = self.tmask if mask else self.tload
        flags = 0x07 if r.random() < k.active else r.choice([0x04, 0x05, 0x06])
        flags |= r.randint(0, 31) << 3 if r.random() < 0.2 else 0
        flags &= ~NO_FLAGS
        clip = 0
        if r.random() < k.clip:
            clip = self.alloc_struct(4)
            if r.random() < k.clip_edge:
                rect = self.gen_clip_edges(self.footprint(x, y, rows, cols))
            else:
                rect = self.gen_clip()
            self.mem[clip:clip + 4] = bytes(rect)
        sp = self.alloc_struct(SPRITE_SIZE)
        m = self.mem
        m[sp + 0], m[sp + 1] = rows & 0xFF, cols & 0xFF
        self.put16(sp + 2, x)
        m[sp + 4], m[sp + 5] = y, flags
        self.put16(sp + 6, pixels)
        self.put16(sp + 8, t)
        m[sp + 10], m[sp + 11] = r.randint(0, 255), r.randint(0, 255)
        self.put16(sp + 12, clip)
        return sp

    def fill(self):
        c, r, k, m = self.cfg, self.rng, self.k, self.mem
        R = self.img.regsize
        n = r.randint(*k.nspr)
        n = min(n, R)
        prev = None
        for i in range(n):
            sp = self.gen_sprite(prev)
            self.sprites.append(sp)
            self.put16(self.reg + 2 * i, sp)
            prev = sp
        m[self.regcount] = n
        self.clean_dtt()
        # BTT: every cell a tile pointer into the data area
        for i in range(c.cells):
            self.put16(c.btt_addr + 2 * i, r.randint(DATA_LO, DATA_HI - c.cell_bytes - 8))
        self.dirt()
        for i in range(c.dtt_bytes):
            m[c.ftt_addr + i] = self.bits(k.fg, i)

    def valid_mask(self, i):
        """bits of DTT/FTT byte i that are cells"""
        c = self.cfg
        b = i % c.rowbytes
        n = c.cols - 8 * b
        return 0xFF if n >= 8 else (1 << n) - 1

    def bits(self, p, i):
        v = 0
        for b in range(8):
            if self.rng.random() < p:
                v |= 1 << b
        return v & self.valid_mask(i)

    def dirt(self, p=None):
        """new random dirt (shaped by the kind), ORed into the DTT"""
        c, r, k, m = self.cfg, self.rng, self.k, self.mem
        p = k.dirty if p is None else p
        for row in range(25):
            if r.random() >= k.dirty_rows:
                continue
            pr = p if r.random() < 0.7 else r.choice([0.05, 0.5, 1.0])
            for b in range(c.rowbytes):
                i = row * c.rowbytes + b
                m[c.dtt_addr + i] |= self.bits(pr, i)

    def clean_dtt(self):
        for i in range(self.cfg.dtt_bytes):
            self.mem[self.cfg.dtt_addr + i] = 0


def make(cfg, image, base, seed, kind):
    rng = random.Random(seed)
    sc = Scenario(cfg, image, base, rng, Knobs(kind, image.regsize))
    return sc
