#!/usr/bin/env python3
"""oracle.py - the CPC differential oracle over every configuration (make cpc-oracle).

For each configuration (mode token x cell model) and registry size, builds the
OLD and the NEW lib/cpc with the harness (build.sh), then runs diff.py's
scenarios: every kind of gen.KINDS as single redraws, the chains, the deferred
operations, and redraws with interrupts on in NEW.  One line per configuration;
exit status 1 on any mismatch.

  oracle.py --old-src DIR --new-src DIR [--out build/oracle] [--configs "2:pixel 0:byte"]
            [--n 60] [--seed 1] [--regsizes "16 1 20"] [--quiet]
--n is the number of scenarios per kind (chains, defer, defer clipall and defer
samefp get 4n, redraws with interrupts 2n, deferred operations with interrupts
2n + n);
registry sizes other than the first run the kinds regfull, samerow, piled,
chain and defer only.

Every configuration and registry size is built in the harness layouts of
LAYOUTS (where the C arrays cross a page boundary, and where the library's own
code and data fall); scenario i of a kind runs in layout i % len(LAYOUTS).
"""
import argparse
import os
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import cpco
import diff
import gen


# The harness layouts: bytes of jsp_sprite_registry (2-byte entries),
# jsp_frame_sprites (16-byte entries) and jsp_cc_row_active (2-byte entries)
# before the page boundary each one crosses, so the boundary falls after those
# bytes (in the first entry, or between two), and bytes of padding between the
# harness and the library (which moves the library's code and data)
LAYOUTS = [(15, 13, 11, 0), (6, 5, 4, 7), (1, 9, 1, 3), (10, 2, 3, 12)]


def build(out, name, src, cfg, regsize, layout=0):
    mode, cm = cfg.split(':')
    kr, kf, kc, pad = LAYOUTS[layout]
    opts = ['-DREGSIZE=%d' % regsize, '-DREG_ADDR=0x%04X' % (0x3100 - kr), '-DFS_ADDR=0x%04X' % (0x3200 - kf),
            '-DCRA_ADDR=0x%04X' % (0x4300 - kc), '-DCODE_PAD=%d' % pad]
    r = subprocess.run([os.path.join(here, 'build.sh'), out, name, src, mode, cm] + opts,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print('BUILD FAILED %s %s:\n%s%s' % (name, cfg, r.stdout, r.stderr))
        sys.exit(2)


def plan(n, full):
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
    a = ap.parse_args()
    total_fail = total = 0
    t0 = time.time()
    for cfg in a.configs.split():
        for ri, rs in enumerate(int(x) for x in a.regsizes.split()):
            pairs = []
            for lay in range(len(LAYOUTS)):
                tag = '%s_r%d_l%d' % (cfg.replace(':', '_'), rs, lay)
                oldn, newn = 'old_' + tag, 'new_' + tag
                build(a.out, oldn, a.old_src, cfg, rs, lay)
                build(a.out, newn, a.new_src, cfg, rs, lay)
                pairs.append(diff.Pair(a.out, oldn, newn, cfg, a.seed))
            fails = depth = cnt = 0
            to = tn = 0.0
            for op, kind, n, ints in plan(a.n, ri == 0):
                f, d, x, y = diff.run_kind(pairs, op, kind, n, a.seed, ints)
                fails += f
                cnt += n
                depth = max(depth, d)
                if op == 'redraw' and not ints:
                    to, tn = to + x * n, tn + y * n
                if not a.quiet or f:
                    print('  %-10s r%-3d %-6s %-9s%s %5d scenarios, %d mismatches' % (
                        cfg, rs, op, kind, ' ints' if ints else '     ', n, f))
            print('ORACLE %-10s registry %-3d %6d scenarios, %d mismatches, stack %d bytes, redraw T new/old %.3f' % (
                cfg, rs, cnt, fails, depth, tn / to if to else 0))
            sys.stdout.flush()
            total_fail += fails
            total += cnt
    print('ORACLE: %s (%d scenarios, %d mismatches, %.0f s)' % (
        'PASS' if total_fail == 0 else 'FAIL', total, total_fail, time.time() - t0))
    sys.exit(1 if total_fail else 0)


if __name__ == '__main__':
    main()
