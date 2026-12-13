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
        instruction to a whole number of 4-T slots, so an instruction takes
        ceil(T / 4) slots in most cases, and more in a few (EXCEPTIONS below:
        PUSH, LDI, OUT (C), DJNZ not taken, RET cc taken, ...).  The figure is
        computed from the same counts; for a conditional instruction the
        number of times it was taken is recovered from its T-states.  It is a
        model of the CPC timing tables, not a measurement.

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
import math
import re
import sys

# ---------------------------------------------------------------------------
# CPC timing: NOPs per instruction.  Default ceil(T / 4); these are the known
# exceptions (Z80 T-states -> CPC NOPs), matched on the mnemonic text of the
# z88dk disassembler.  Conditional instructions: (T taken, T not taken,
# NOPs taken, NOPs not taken).
# ---------------------------------------------------------------------------
EXCEPTIONS = [
    (re.compile(r'^push\s'), 4, 5),                         # push rr 11T: 4; push ix/iy 15T: 5
    (re.compile(r'^rst\s'), 4, None),
    (re.compile(r'^ex\s+\(sp\),\s*(hl)$'), 6, None),
    (re.compile(r'^ex\s+\(sp\),\s*i[xy]$'), 7, None),
    (re.compile(r'^(ldi|ldd|cpi|cpd|ini|ind|outi|outd)$'), 5, None),
    (re.compile(r'^out\s+\(c\)'), 4, None),
    (re.compile(r'^in\s+\w+,\s*\(c\)'), 4, None),
    (re.compile(r'^ld\s+\(i[xy][+-]\$?[0-9a-f]+\),\s*\$'), 6, None),   # ld (ix+d),n
    (re.compile(r'^bit\s+\d,\s*\(i[xy]'), 6, None),
    (re.compile(r'^(set|res|rlc|rrc|rl|rr|sla|sra|sll|srl)\s+(\d,\s*)?\(i[xy]'), 7, None),
]
CONDITIONAL = [
    # pattern, T taken, T not taken, NOPs taken, NOPs not taken
    (re.compile(r'^djnz\s'), 13, 8, 4, 3),
    (re.compile(r'^jr\s+(nz|z|nc|c),'), 12, 7, 3, 2),
    (re.compile(r'^jp\s+(nz|z|nc|c|po|pe|p|m),'), 10, 10, 3, 3),
    (re.compile(r'^call\s+(nz|z|nc|c|po|pe|p|m),'), 17, 10, 5, 3),
    (re.compile(r'^ret\s+(nz|z|nc|c|po|pe|p|m)$'), 11, 5, 4, 2),
    (re.compile(r'^(ldir|lddr|cpir|cpdr|inir|indr|otir|otdr)$'), 21, 16, 6, 5),
]


def nops_of(text, count, tstates):
    """CPC NOPs spent by an instruction executed `count` times in `tstates` T."""
    m = text.lower().strip()
    for pat, tt, tn, nt, nn in CONDITIONAL:
        if pat.match(m):
            if tt == tn:
                return count * nt
            taken = (tstates - count * tn) / (tt - tn)
            taken = min(max(round(taken), 0), count)
            return taken * nt + (count - taken) * nn
    per = tstates / count
    for pat, n4, n_ix in EXCEPTIONS:
        if pat.match(m):
            if n_ix is not None and re.search(r'\bi[xy]\b', m):
                return count * n_ix
            return count * n4
    return count * math.ceil(per / 4)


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
    rx_addr = re.compile(r';\[([0-9a-fA-F]+)\]')
    for line in sys.stdin:
        f = line.rstrip('\n').split('\t')
        if len(f) < 4:
            continue
        m = rx_addr.search(f[-1])
        if not m:
            continue
        count, t = int(f[0]), int(f[1])
        text = f[-1].split(';[')[0]
        # drop a leading "label:" column of the disassembly
        text = re.sub(r'^\s*\S+:\s', ' ', text).strip()
        rows.append((int(m.group(1), 16), count, t, text))

    import bisect
    by = {'module': {}, 'routine': {}, 'label': {}}
    tot_t = tot_n = 0
    for addr, count, t, text in rows:
        n = nops_of(text, count, t)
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
