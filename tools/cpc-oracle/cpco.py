"""Shared helpers of the CPC differential oracle: configuration geometry, map
loader, 64K base image, linked images and the z88dk-ticks runner."""
import os
import random
import re
import subprocess

TICKS = os.environ.get('TICKS', 'z88dk-ticks')

ORG = 0x1200
STACK_TOP = 0x5000          # the harness loads SP with this
STACK_LO = 0x4F00           # [STACK_LO, STACK_TOP) is the stack area
IX_MAGIC = 0x1234
AF2_MAGIC = 0x5AA5

SCREEN = 0xC000

# Where the generator puts what the library reaches through pointers: sprite
# structs and clip rects, and sprite graphics and tiles (all of it random bytes
# that no call may change).
STRUCT_LO, STRUCT_HI = 0x5000, 0x6800
DATA_LO, DATA_HI = 0x6800, 0x9800

MODES = ['2', '1', '1_mono', '0', '2_fast', '0_fast', '1_fast', '1_imask', '0_imask']
CELLS = ['pixel', 'byte']
CONFIGS = ['%s:%s' % (m, c) for c in CELLS for m in MODES]

# New work tables of an optimized library (C arrays sized by the registry):
# symbol -> bytes per registry entry, extra bytes.  A redraw may write them.
WORK_TABLES = {
    '_jsp_frame_sprites': (16, 0),
    '_jsp_cc_row_active': (2, 0),       # the OLD library's only (467b30b); the library has none since C4
}


class Config:
    """Geometry of one configuration (mode token x cell model), as
    include/jsp_config.h and lib/cpc/jsp_cpc_geom.inc define it."""
    def __init__(self, token):
        self.token = token
        self.mode, self.cm = token.split(':')
        m = self.mode
        self.shift = {'2': 3, '2_fast': 3, '1': 2, '1_mono': 2, '1_fast': 2, '1_imask': 2,
                      '0': 1, '0_fast': 1, '0_imask': 1}[m]
        self.ppb = 1 << self.shift                  # screen pixels per byte
        self.fast = m.endswith('_fast')
        self.mono = m == '1_mono'
        self.imask = m.endswith('_imask')
        self.phases = 0 if self.fast else {3: 7, 2: 3, 1: 1}[self.shift]
        self.width = 80 * self.ppb                   # screen width in pixels
        self.spr_ppb = 8 if self.mono else self.ppb  # sprite pixels per graphic byte
        self.colbytes = (8 >> self.shift) if self.cm == 'pixel' else 1
        self.cols = 80 // self.colbytes
        self.rowbytes = (self.cols + 7) // 8
        self.dtt_bytes = 25 * self.rowbytes
        self.cells = 25 * self.cols
        self.cell_bytes = 8 * self.colbytes
        # the data block, packed per configuration (JSP_CPC_*_ADDR): rotation
        # tables (+ the _IMASK LUT) ending at 0xBFFF, the DTT below them, the
        # FTT a page below the DTT, the BTT below the FTT
        self.rottbl_addr = 0xC000 - self.phases * 512 - (256 if self.imask else 0)
        self.dtt_addr = self.rottbl_addr - self.dtt_bytes
        self.ftt_addr = self.dtt_addr - 0x100
        self.btt_addr = self.ftt_addr - 2 * self.cells

    def rottbl(self, mem, onebpp=False):
        """The rotation tables (and the _IMASK LUT) as jsp_init builds them.
        onebpp: the 1bpp ones (v >> i, v << (8 - i)) whatever the mode: MONO's
        since stage C5 (X5), which an OLD library before it (467b30b) did not
        use (see with_code)."""
        for i in range(1, self.phases + 1):
            for v in range(256):
                if onebpp:
                    a, b = ((256 * v) >> i) // 256, ((256 * v) >> i) % 256
                elif self.shift == 1:
                    a, b = (v & 0xAA) >> 1, (v & 0x55) << 1
                elif self.shift == 2:
                    a = (v & (((0x0F << i) & 0x0F) * 0x11)) >> i
                    b = (v & (((0x0F >> (4 - i)) & 0x0F) * 0x11)) << (4 - i)
                else:
                    a, b = ((256 * v) >> i) // 256, ((256 * v) >> i) % 256
                mem[self.rottbl_addr + 512 * (i - 1) + v] = a & 0xFF
                mem[self.rottbl_addr + 512 * (i - 1) + 256 + v] = b & 0xFF
        if self.imask:
            t = self.rottbl_addr + self.phases * 512
            for g in range(256):
                if self.shift == 2:
                    mem[t + g] = ~(g | (g << 4) | (g >> 4)) & 0xFF
                else:
                    mem[t + g] = (0 if g & 0xAA else 0xAA) | (0 if g & 0x55 else 0x55)


def load_map(path):
    syms = {}
    for line in open(path):
        m = re.match(r'^(\S+)\s+=\s+\$([0-9A-Fa-f]+)\s*;', line)
        if m:
            syms[m.group(1)] = int(m.group(2), 16)
    return syms


class Image:
    """One linked library image (harness + lib/cpc of one configuration)."""
    def __init__(self, outdir, name, cfg):
        self.name, self.cfg = name, cfg
        self.code = open(os.path.join(outdir, name + '.bin'), 'rb').read()
        self.syms = s = load_map(os.path.join(outdir, name + '.map'))
        assert s['__head'] == ORG and s['__code_compiler_head'] == ORG
        self.code_end = s['__code_compiler_tail']     # [ORG, code_end): code, never changes
        self.tail = ORG + len(self.code)               # [code_end, tail): smc + data + bss
        assert self.tail <= 0x30F0, 'image %s too big' % name
        self.regsize = s['REGSIZE']
        for sym, a in (('_jsp_rottbl', cfg.rottbl_addr), ('_jsp_btt', cfg.btt_addr),
                       ('_jsp_dtt', cfg.dtt_addr), ('_jsp_ftt', cfg.ftt_addr)):
            assert s[sym] == a, 'image %s: %s at %04X, the configuration has it at %04X' % (name, sym, s[sym], a)

    def allowed(self, op):
        """Address ranges a call may change (besides what is compared)."""
        s, R, c = self.syms, self.regsize, self.cfg
        a = [(STACK_LO, STACK_TOP), (self.code_end, self.tail),
             (c.dtt_addr, c.dtt_addr + c.dtt_bytes),
             (s['end_ix'], s['end_ix'] + 2), (s['end_sp'], s['end_sp'] + 2),
             (s['end_af2'], s['end_af2'] + 2), (s['ret_l'], s['ret_l'] + 1),
             (s['isr_count'], s['isr_count'] + 2), (0x0038, 0x003B)]
        if op == 'redraw':
            a += [(SCREEN, 0x10000),
                  (s['_jsp_frame_count'], s['_jsp_frame_count'] + 1),
                  # the OLD library's only (467b30b); the library has none since C4
                  (s['_jsp_current_rottbl_msb'], s['_jsp_current_rottbl_msb'] + 1)]
            for sym, (per, extra) in WORK_TABLES.items():
                if sym in s:
                    a.append((s[sym], s[sym] + per * R + extra))
            if 'lo_pass' in s:      # JSP_LONE_SPRITES keeps a flag: diff.py checks it
                a.append((STRUCT_LO, STRUCT_HI))
        else:
            # the sprite struct and the registry (jsp_register_sprite): compared
            a += [(STRUCT_LO, STRUCT_HI),(s['_jsp_sprite_registry'], s['_jsp_sprite_registry'] + 2 * R),
                  (s['_jsp_sprite_registry_count'], s['_jsp_sprite_registry_count'] + 1)]
        return a


def base_memory(cfg, syms, seed=0x5EED):
    """64K image without library code: fixed pseudo-random bytes (a stray write
    of a 0 shows as a change too), the rotation tables, the sprite types."""
    mem = bytearray(random.Random(seed).randbytes(65536))
    cfg.rottbl(mem)
    mem[syms['_JSP_TYPE_MASK2']] = 16
    mem[syms['_JSP_TYPE_LOAD1']] = 8
    mem[syms['_JSP_TYPE_IMASK']] = 8
    return mem


def with_code(mem, image):
    m = bytearray(mem)
    # A MONO library from stage C5 on (X5) shifts the 1bpp bytes with the 1bpp
    # rotation tables (include/jsp_rottbl_formula.h); it says so with the
    # constant JSP_MONO_ROTTBL_1BPP (lib/cpc/jsp_draw_mono.asm).  The OLD
    # library (467b30b) keeps the Mode-1 ones of base_memory.  Each image is
    # only ever compared with its own tables.
    if image.cfg.mono and 'JSP_MONO_ROTTBL_1BPP' in image.syms:
        image.cfg.rottbl(m, onebpp=True)
    m[ORG:ORG + len(image.code)] = image.code
    return m


def run(mem, pc, end, workdir, tag, counter=2000000000, intr=0):
    """Run mem under z88dk-ticks from pc until PC == end: (memory after, T-states)."""
    inp = os.path.join(workdir, tag + '.in')
    outp = os.path.join(workdir, tag + '.out')
    with open(inp, 'wb') as f:
        f.write(mem)
    if os.path.exists(outp):
        os.remove(outp)
    cmd = [TICKS] + (['-int', str(intr)] if intr else []) + \
          ['-pc', '%04X' % pc, '-end', '%04X' % end, '-counter', str(counter), '-output', outp, inp]
    r = subprocess.run(cmd, capture_output=True, text=True)
    try:
        out = bytearray(open(outp, 'rb').read())[:65536]
    except FileNotFoundError:
        out = bytearray(65536)
    try:
        t = int(r.stdout.strip().split()[-1])
    except (ValueError, IndexError):
        t = -1
    return out, t


def w16(mem, a):
    return mem[a] | (mem[a + 1] << 8)
