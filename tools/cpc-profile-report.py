#!/usr/bin/env python3
"""cpc-profile-report.py - T-state profile report of a z88dk-ticks `hotspots` file.

The CPC counterpart of tools/zx-profile-report.pl.  z88dk-ticks, run with its
debugger (-d) and the `hotspot on` command, writes a file `hotspots` with one
line per executed instruction address:

    <times executed> TAB <T-states spent there> TAB TAB <disassembly ;[addr] bytes>

This script joins it with the z88dk .map file of the program and prints where
the time went, per module (object file), per routine (nearest preceding public
label or C function) and optionally per label (any label, local asm ones too).

Two units are printed:

  T     Z80 T-states as z88dk-ticks counts them (exact for a Z80 without wait
        states).
  NOP   CPC time in microseconds ("NOPs").  The CPC Gate Array stretches every
        instruction to a whole number of 4-T slots.  The NOPs of an
        instruction come from its opcode bytes and caprice32's timing tables
        (src/z80.cpp: cc_op, cc_cb, cc_ed, cc_xy, cc_xycb, cc_ex and the
        OUT/IN wait-state extras, copied below in NOPs), so the figure is the
        time cap32 gives the same code.  For a conditional instruction the
        number of times it was taken is recovered from its T-states.

Usage:
  cpc-profile-report.py -m prog.map [-d N] [-n TOP] [-l] [-t TOTAL] < hotspots
    -d N      divide every figure by N (e.g. the iteration count)
    -n TOP    rows per table (default 25)
    -l        also print the per-label table
    -t TOTAL  the exact T-states of the run (z88dk-ticks -start/-end): the
              difference to the sum of the file is reported as "unattributed"
              (z88dk-ticks leaves the highest executed address out of the file)
Python 3, standard library only.
"""
import re
import sys

# ---------------------------------------------------------------------------
# CPC timing: NOPs per instruction, from caprice32's tables (src/z80.cpp,
# caprice32 93486f8), which count T-states in whole 4-T slots: every value
# below is the caprice32 one / 4.  An instruction costs CC_OP[op], plus for a
# prefix the second table: CB -> CC_CB, ED -> CC_ED, DD/FD -> CC_XY, DD/FD CB
# -> CC_XY[CB] + CC_XYCB; a conditional one that is taken adds CC_EX of its
# opcode (DJNZ, JR cc, CALL cc, RET cc, the repeating ED block instructions).
# caprice32 adds a wait-state extra after OUT (n),A (Oa_), OUT (C),r (Ox_) and
# OUTI/OUTD/OTIR/OTDR (Oy_): 1 NOP each; its IN extras are 0.
# ---------------------------------------------------------------------------
def _t(text):
    v = [int(x) for x in text.replace('\n', ',').split(',') if x.strip()]
    assert len(v) == 256
    return v


CC_OP = _t("""
    1,3,2,2,1,1,2,1,1,3,2,2,1,1,2,1
    3,3,2,2,1,1,2,1,3,3,2,2,1,1,2,1
    2,3,5,2,1,1,2,1,2,3,5,2,1,1,2,1
    2,3,4,2,3,3,3,1,2,3,4,2,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    2,2,2,2,2,2,1,2,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    2,3,3,3,3,4,2,4,2,3,3,1,3,5,2,4
    2,3,3,2,3,4,2,4,2,1,3,3,3,1,2,4
    2,3,3,6,3,4,2,4,2,1,3,1,3,1,2,4
    2,3,3,1,3,4,2,4,2,2,3,1,3,1,2,4
""")
CC_CB = _t("""
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,2,1,1,1,1,1,1,1,2,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
    1,1,1,1,1,1,3,1,1,1,1,1,1,1,3,1
""")
CC_ED = _t("""
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    3,2,3,5,1,3,1,2,3,2,3,5,1,3,1,2
    3,2,3,5,1,3,1,2,3,2,3,5,1,3,1,2
    3,2,3,5,1,3,1,4,3,2,3,5,1,3,1,4
    3,2,3,5,1,3,1,1,3,2,3,5,1,3,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    4,3,4,3,1,1,1,1,4,3,4,3,1,1,1,1
    4,3,4,3,1,1,1,1,4,3,4,3,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
""")
CC_XY = _t("""
    1,3,2,2,1,1,2,1,1,3,2,2,1,1,2,1
    3,3,2,2,1,1,2,1,3,3,2,2,1,1,2,1
    2,3,5,2,1,1,2,1,2,3,5,2,1,1,2,1
    2,3,4,2,5,5,5,1,2,3,4,2,1,1,2,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    4,4,4,4,4,4,1,4,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    1,1,1,1,1,1,4,1,1,1,1,1,1,1,4,1
    2,3,3,3,3,4,2,4,2,3,3,1,3,5,2,4
    2,3,3,2,3,4,2,4,2,1,3,3,3,1,2,4
    2,3,3,6,3,4,2,4,2,1,3,1,3,1,2,4
    2,3,3,1,3,4,2,4,2,2,3,1,3,1,2,4
""")
CC_XYCB = _t("""
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4
    4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4
    4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4
    4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
    5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5
""")
CC_EX = _t("""
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    1,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0
    1,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    1,2,1,1,0,0,0,0,1,2,1,1,0,0,0,0
    2,0,0,0,2,0,0,0,2,0,0,0,2,0,0,0
    2,0,0,0,2,0,0,0,2,0,0,0,2,0,0,0
    2,0,0,0,2,0,0,0,2,0,0,0,2,0,0,0
    2,0,0,0,2,0,0,0,2,0,0,0,2,0,0,0
""")

OUT_EXTRA = {('', 0xD3)} | {('ed', op) for op in (0x41, 0x49, 0x51, 0x59, 0x61, 0x69, 0x71, 0x79,
                                                 0xA3, 0xAB, 0xB3, 0xBB)}
# Z80 T-states (taken, not taken) of the conditional instructions, to recover
# how many times each was taken from the T-states z88dk-ticks gives
COND_T = {}
COND_T[('', 0x10)] = (13, 8)                                             # djnz
for op in (0x20, 0x28, 0x30, 0x38):
    COND_T[('', op)] = (12, 7)                                           # jr cc
for op in range(0xC0, 0x100, 8):
    COND_T[('', op)] = (11, 5)                                           # ret cc
    COND_T[('', op + 4)] = (17, 10)                                      # call cc
for op in (0xB0, 0xB1, 0xB2, 0xB3, 0xB8, 0xB9, 0xBA, 0xBB):
    COND_T[('ed', op)] = (21, 16)                                        # ldir, cpir, inir, otir, ...


def decode(code):
    """(table, opcode, NOPs not taken / unconditional) of an instruction's bytes"""
    p = code[0]
    if p == 0xCB:
        return 'cb', code[1], CC_OP[p] + CC_CB[code[1]]
    if p == 0xED:
        op = code[1]
        return 'ed', op, CC_OP[p] + CC_ED[op] + (('ed', op) in OUT_EXTRA)
    if p in (0xDD, 0xFD):
        op = code[1]
        if op == 0xCB:
            return 'xycb', code[3], CC_OP[p] + CC_XY[0xCB] + CC_XYCB[code[3]]
        return '', op, CC_OP[p] + CC_XY[op] + (('', op) in OUT_EXTRA)
    return '', p, CC_OP[p] + (('', p) in OUT_EXTRA)


def nops_of(code, count, tstates):
    """CPC NOPs spent by an instruction (its bytes) executed `count` times in `tstates` T."""
    if not tstates:         # listed without T-states (where z88dk-ticks stopped): none counted
        return 0
    table, op, n = decode(code)
    if (table, op) in COND_T:
        tt, tn = COND_T[(table, op)]
        taken = (tstates - count * tn) / (tt - tn)
        taken = min(max(round(taken), 0), count)
        return count * n + taken * CC_EX[op]
    return count * n


def load_syms(path):
    syms = []
    rx = re.compile(r'^\s*(\S+)\s*=\s*\$([0-9A-Fa-f]+)\s*;\s*(.*)$')
    for line in open(path):
        m = rx.match(line)
        if not m:
            continue
        name, addr, rest = m.group(1), int(m.group(2), 16), m.group(3)
        c = [x.strip() for x in rest.split(',')]
        if len(c) < 5 or c[0] != 'addr' or not re.match(r'^(code|smc)', c[4], re.I):
            continue
        syms.append({'name': name, 'addr': addr, 'public': c[1] == 'public', 'module': c[3]})
    syms.sort(key=lambda s: (s['addr'], not s['public']))
    routine, rmodule = '?', ''
    for s in syms:
        if s['public'] or re.match(r'^_[A-Za-z]', s['name']) or s['module'] != rmodule:
            routine, rmodule = s['name'], s['module']
        s['routine'] = routine
    return syms


def main():
    args = sys.argv[1:]
    mapf, div, top, labels, total_exact = None, 1, 25, False, None
    while args:
        a = args.pop(0)
        if a == '-m' and args:
            mapf = args.pop(0)
        elif a == '-d' and args:
            div = int(args.pop(0))
        elif a == '-n' and args:
            top = int(args.pop(0))
        elif a == '-l':
            labels = True
        elif a == '-t' and args:
            total_exact = int(args.pop(0))
        else:
            sys.exit(__doc__)
    if not mapf:
        sys.exit(__doc__)
    syms = load_syms(mapf)
    addrs = [s['addr'] for s in syms]

    rows = []
    rx_addr = re.compile(r';\[([0-9a-fA-F]+)\]((?:\s+[0-9a-fA-F]{2})+)')
    for line in sys.stdin:
        f = line.rstrip('\n').split('\t')
        if len(f) < 4:
            continue
        m = rx_addr.search(f[-1])
        if not m:
            continue
        count, t = int(f[0]), int(f[1])
        rows.append((int(m.group(1), 16), count, t, [int(x, 16) for x in m.group(2).split()]))

    import bisect
    by = {'module': {}, 'routine': {}, 'label': {}}
    tot_t = tot_n = 0
    for addr, count, t, code in rows:
        n = nops_of(code, count, t)
        tot_t += t
        tot_n += n
        i = bisect.bisect_right(addrs, addr) - 1
        if i < 0:
            keys = ('(unknown)',) * 3
        else:
            s = syms[i]
            keys = (s['module'], s['routine'], s['routine'] + ' : ' + s['name'])
        for k, kind in zip(keys, ('module', 'routine', 'label')):
            e = by[kind].setdefault(k, [0, 0])
            e[0] += t
            e[1] += n

    print('total: %.1f T, %.1f NOPs%s' % (tot_t / div, tot_n / div,
          ' (per unit; divided by %d)' % div if div != 1 else ''))
    if total_exact is not None:
        print('exact total of the run: %.1f T (unattributed: %.1f T)'
              % (total_exact / div, (total_exact - tot_t) / div))

    def table(title, h):
        print('\n== %s ==' % title)
        print('  %12s  %6s  %12s  %s' % ('T', 'share', 'NOPs', 'name'))
        for k, (t, n) in sorted(h.items(), key=lambda kv: -kv[1][0])[:top]:
            print('  %12.1f  %5.1f%%  %12.1f  %s' % (t / div, 100.0 * t / tot_t if tot_t else 0, n / div, k))
    table('by module', by['module'])
    table('by routine', by['routine'])
    if labels:
        table('by label', by['label'])


if __name__ == '__main__':
    main()
