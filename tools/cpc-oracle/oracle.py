#!/usr/bin/env python3
"""oracle.py - the CPC differential oracle over every configuration (make cpc-oracle).

For each configuration (mode token x cell model) and registry size, builds the
OLD and the NEW lib/cpc with the harness (build.sh), then runs diff.py's
scenarios: every kind of gen.KINDS as single redraws, the chains, the deferred
operations, and redraws with interrupts on in NEW.  One line per configuration;
exit status 1 on any mismatch.

  oracle.py --old-src DIR --new-src DIR [--out build/oracle] [--configs "2:pixel 0:byte"]
            [--n 60] [--seed 1] [--regsizes "16 1 20"] [--quiet] [--lone]
--lone: NEW with JSP_LONE_SPRITES (1_mono:pixel).  With it a move marks no cells,
so the deferred operations differ from OLD and are left out.  The redraws have no
sprite marked as moved: they check the cell walk.  The 'lone' ones move sprites
with jsp_move_sprite and compare the screens after each redraw.
--n is the number of scenarios per kind (chains, defer, defer clipall and defer
samefp get 4n, redraws with interrupts 2n, deferred operations with interrupts
2n + n);
registry sizes other than the first run the kinds regfull, samerow, piled,
chain and defer only.

Every configuration and registry size is built in several harness layouts
(layouts()): where the C arrays cross a page boundary, and where the library's
own code and data fall.  The layouts come from the map of a first build of NEW
(the probe): every data object of the library lies across a page boundary at
every byte offset inside it in one layout or another, and jsp_frame_sprites'
boundary falls after 1 .. 32 bytes (inside entry 0 or 1); the scenarios of a configuration go round
the layouts, one each in turn, across the whole plan.
"""
import argparse
import os
import re
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import cpco
import diff
import gen


# A harness layout: bytes of jsp_sprite_registry (2-byte entries),
# jsp_frame_sprites (16-byte entries) and jsp_cc_row_active (2-byte entries;
# only the OLD library, 467b30b, has that table)
# before the page boundary each one crosses, so the boundary falls after those
# bytes (in the first entry, or between two), and bytes of padding between the
# harness and the library (CODE_PAD, which moves the library's code and data).
MIN_LAYOUTS = 32        # jsp_frame_sprites: the boundary after 1 .. 32 bytes (in entry 0 or 1)
MAX_SWEEP = 32          # offsets swept in one data object (cc_scratch: 8 * COLBYTES <= 32)


def data_objects(path):
    """The library's data objects in a map: [(name, address, extent)].  An
    object is a label of lib/cpc in a section other than code; it extends up to
    the next label, or to the end of its section (the last one)."""
    labels, objs, tails = [], [], {}
    for line in open(path):
        m = re.match(r'^(\S+)\s+=\s+\$([0-9A-Fa-f]+)\s*;\s*(.*?)\s*$', line)
        if not m:
            continue
        f = [x.strip() for x in m.group(3).split(',', 5)]
        a = int(m.group(2), 16)
        t = re.match(r'^__(\w+)_tail$', m.group(1))
        if t:
            tails[t.group(1)] = a
        if f[0] != 'addr':
            continue
        labels.append(a)
        if len(f) == 6 and f[5].startswith('lib/cpc/') and not f[4].startswith('code'):
            objs.append((m.group(1), a, f[4]))
    labels.sort()
    out = []
    for name, a, sec in objs:
        nxt = [x for x in labels if x > a]
        out.append((name, a, (nxt[0] if nxt else tails.get(sec, a + 1)) - a))
    return out


def layouts(out, src, cfg, regsize, lone=False):
    """The harness layouts of a configuration, from the map of a probe build of
    src (NEW): ([(kr, kf, kc, pad)], the probe's first data address).  For every data object of the library and
    every byte offset k inside it (MAX_SWEEP at most), one layout's pad puts
    the object across a page boundary after its first k bytes; there are
    MIN_LAYOUTS at least (pads repeat), and kf goes 1 .. 32 round them
    (the boundary inside entry 0 or entry 1 of jsp_frame_sprites)."""
    name = 'probe_%s_r%d' % (cfg.replace(':', '_'), regsize)
    build(out, name, src, cfg, regsize, (1, 1, 1, 0), lone)
    objs = data_objects(os.path.join(out, name + '.map'))
    if not objs:
        print('NO LIBRARY DATA in the map of %s' % name)
        sys.exit(2)
    pads = []
    for _, a, ext in objs:
        for k in range(1, min(ext - 1, MAX_SWEEP) + 1):
            p = -(a + k) & 0xFF
            if p not in pads:
                pads.append(p)
    pads = pads or [0]
    return [((7 * i) % 16 + 1, i % 32 + 1, (3 * i) % 16 + 1, pads[i % len(pads)])
            for i in range(max(MIN_LAYOUTS, len(pads)))], objs[0][1]


def check_layout(out, name, layout, first):
    """the library's first data object moved by the layout's pad"""
    objs = data_objects(os.path.join(out, name + '.map'))
    if objs[0][1] != first + layout[3]:
        print('LAYOUT %s: pad %d does not move the library data (%04X, probe %04X)' % (
            name, layout[3], objs[0][1], first))
        sys.exit(2)


def build(out, name, src, cfg, regsize, layout, lone=False):
    mode, cm = cfg.split(':')
    kr, kf, kc, pad = layout
    opts = ['-DREGSIZE=%d' % regsize, '-DREG_ADDR=0x%04X' % (0x3100 - kr), '-DFS_ADDR=0x%04X' % (0x3200 - kf),
            '-DCRA_ADDR=0x%04X' % (0x4300 - kc), '-DCODE_PAD=%d' % pad] + (['-DJSP_LONE_SPRITES'] if lone else [])
    r = subprocess.run([os.path.join(here, 'build.sh'), out, name, src, mode, cm] + opts,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print('BUILD FAILED %s %s:\n%s%s' % (name, cfg, r.stdout, r.stderr))
        sys.exit(2)


def remove_build(out, name):
    """delete the .bin and .map of a build (build.sh already deleted its sources)"""
    for ext in ('.bin', '.map'):
        try:
            os.remove(os.path.join(out, name + ext))
        except FileNotFoundError:
            pass


def plan(n, full, lone=False):
    kinds = gen.KINDS if full else ['regfull', 'samerow', 'piled']
    p = [('redraw', k, n, False) for k in kinds]
    p += [('chain', 'default', 4 * n, False), ('chain', 'fg', n, False),
          ('defer', 'default', 4 * n, False), ('defer', 'regfull', n, False),
          ('defer', 'clipall', 4 * n, False), ('defer', 'edges', n, False),
          ('defer', 'samefp', 4 * n, False), ('defer', 'aligned', n, False),
          ('defer', 'huge', n, False), ('defer', 'wide', n, False)]
    if full:
        p += [('redraw', 'default', 2 * n, True), ('redraw', 'piled', n, True),
              ('chain', 'default', n, True),
              ('defer', 'default', 2 * n, True), ('defer', 'clipall', n, True)]
    if lone:
        p = [x for x in p if x[0] != 'defer']
        p += [('lone', 'default', 4 * n, False), ('lone', 'clipall', 2 * n, False), ('lone', 'clipdegen', 2 * n, False),
              ('lone', 'edges', 2 * n, False), ('lone', 'fg', n, False)]
    return p


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--old-src', required=True)
    ap.add_argument('--new-src', required=True)
    ap.add_argument('--out', default='build/oracle')
    ap.add_argument('--configs', default=' '.join(cpco.CONFIGS))
    ap.add_argument('--n', type=int, default=60)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--regsizes', default='16 1 20')
    ap.add_argument('--quiet', action='store_true')
    ap.add_argument('--lone', action='store_true')
    a = ap.parse_args()
    if not a.configs.split():
        sys.exit('ORACLE: no configuration to check')
    if a.lone:
        if a.configs.split() != ['1_mono:pixel']:
            sys.exit('ORACLE: --lone (LONE=1) is for CONFIGS=1_mono:pixel only')
        gen.NO_FLAGS, gen.SPRITE_SIZE = 0x08, 17
    total_fail = total = 0
    t0 = time.time()
    for cfg in a.configs.split():
        for ri, rs in enumerate(int(x) for x in a.regsizes.split()):
            pairs = []
            lays, first = layouts(a.out, a.new_src, cfg, rs, a.lone)
            for lay, layout in enumerate(lays):
                tag = '%s_r%d_l%d' % (cfg.replace(':', '_'), rs, lay)
                oldn, newn = 'old_' + tag, 'new_' + tag
                build(a.out, oldn, a.old_src, cfg, rs, layout)
                build(a.out, newn, a.new_src, cfg, rs, layout, a.lone)
                check_layout(a.out, newn, layout, first)
                pairs.append(diff.Pair(a.out, oldn, newn, cfg, a.seed))
            fails = depth = cnt = 0
            to = tn = 0.0
            for op, kind, n, ints in plan(a.n, ri == 0, a.lone):
                f, d, x, y = diff.run_kind(pairs, op, kind, n, a.seed, ints, start=cnt)
                fails += f
                cnt += n
                depth = max(depth, d)
                if op == 'redraw' and not ints:
                    to, tn = to + x * n, tn + y * n
                if not a.quiet or f:
                    print('  %-10s r%-3d %-6s %-9s%s %5d scenarios, %d mismatches' % (
                        cfg, rs, op, kind, ' ints' if ints else '     ', n, f))
            print('ORACLE %-10s%s registry %-3d %6d scenarios, %d mismatches, stack %d bytes, redraw T new/old %.3f, %d layouts' % (
                cfg, ' LONE' if a.lone else '', rs, cnt, fails, depth, tn / to if to else 0, len(pairs)))
            sys.stdout.flush()
            # the builds of this configuration are done with: delete them
            # (a whole run makes tens of thousands of files)
            for lay in range(len(lays)):
                for pre in ('old_', 'new_'):
                    remove_build(a.out, '%s%s_r%d_l%d' % (pre, cfg.replace(':', '_'), rs, lay))
            remove_build(a.out, 'probe_%s_r%d' % (cfg.replace(':', '_'), rs))
            total_fail += fails
            total += cnt
    print('ORACLE: %s (%d scenarios, %d mismatches, %.0f s)' % (
        'PASS' if total_fail == 0 else 'FAIL', total, total_fail, time.time() - t0))
    sys.exit(1 if total_fail else 0)


if __name__ == '__main__':
    main()
