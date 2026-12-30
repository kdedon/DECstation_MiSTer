#!/usr/bin/env python3
"""Check the OSD string in DECstation5k.sv.

Fails on: a status bit used twice, a prefix out of order, a hide index the
menumask does not drive, a main page over 15 lines (16 with Exit) for any
model, a missing System / Audio & Video / BIOS page, an NVRAM line that is
not the SC line before the disks, an MGL slot (S0-S4) off the main page, or a
RESET_MASK that differs from the status bits dec5k takes at reset.
"""
import re
import sys

src = open(sys.argv[1] if len(sys.argv) > 1 else 'DECstation5k.sv').read()
a = src.index('localparam CONF_STR')
body = src[a:src.index('};', a)]
# Every quoted piece, ifdef'd lines included (the worst case).
text = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', body))
lines = [l for l in text.split(';') if l]
# Title, then the core's option field
title, lines = lines[0], lines[2:]
err = []

used = {}
pat = re.compile(r'^((?:[HDhd][0-9A-V])*)(P\d+)?(.*)$')
for l in lines:
    m = pat.match(l)
    pre, page, d = m.groups()
    if re.match(r'^[HDhd]', d) or re.search(r'P\d', pre):
        err.append('prefix order: ' + l)
    for i in re.findall(r'[HDhd]([0-9A-V])', pre):
        if int(i, 32) not in (0, 1, 2, 3, 4, 5, 6, 15):
            err.append('hide index not driven: ' + l)
    o = re.match(r'O\[(\d+)(?::(\d+))?\]', d)
    if o:
        hi = int(o.group(1)); lo = int(o.group(2) or hi)
        for b in range(lo, hi + 1):
            if b in used:
                err.append('status bit %d twice: %s / %s' % (b, used[b], l))
            used[b] = l

def mask(model, pend):
    # .status_menumask in DECstation5k.sv, status[8] and status[12] at 0
    kn01 = model >= 2; kn02 = model == 0
    return [kn01, True, False, model != 1, not kn02, kn01, not kn01] + \
           [False] * 8 + [pend]

nonosd = re.compile(r'^(v,|I,|V,|J|DEFMRA)')
for model, pend in [(m, p) for m in range(4) for p in (False, True)]:
    mk = mask(model, pend); n = 0
    for l in lines:
        pre, page, d = pat.match(l).groups()
        if (page and not d.startswith(',')) or nonosd.match(d):
            continue
        hid = any(mk[int(i, 32)] for i in re.findall(r'H([0-9A-V])', pre)) or \
              any(not mk[int(i, 32)] for i in re.findall(r'h([0-9A-V])', pre))
        n += not hid
    if n > 15:
        err.append('model %d: main page has %d lines (max 15 + Exit)' % (model, n))

main = [l for l in lines if not pat.match(l).group(2) or pat.match(l).group(3).startswith(',')]
for name in ('System', 'Audio & Video', 'BIOS'):
    if not any(re.match(r'^P\d+,%s$' % re.escape(name), l) for l in main):
        err.append('no page item ' + name)
nv = [i for i, l in enumerate(main) if l.startswith('SC')]
s0 = [i for i, l in enumerate(main) if l.startswith('S0,')]
if not nv or not s0 or nv[0] > s0[0]:
    err.append('NVRAM SC line must be on the main page before the disks')
if sum(1 for l in main if re.match(r'^[Hh]F', l) and 'R[0],' in l) != 2:
    err.append('Reset / Apply and reset rows (HF/hF) missing')

# RESET_MASK: the status bits behind the cfg_ ports dec5k reads in its
# cfg_take block (model also through model, m_kn01 and m_kn02)
rm = int(re.search(r"RESET_MASK = 64'h([0-9A-Fa-f_]+)", src).group(1).replace('_', ''), 16)
d5 = open(sys.argv[2] if len(sys.argv) > 2 else 'rtl/fit/dec5k.sv').read()
blk = d5[d5.index('if (cfg_take) begin'):]
blk = blk[:blk.index('\n    end\n')]
taken = set(re.findall(r'\bcfg_\w+', blk))
# memory muxes feed the block through b1_/b2_ banks
taken |= {'cfg_mem', 'cfg_k2mem'}
want = 0
for port, expr in re.findall(r'\.(cfg_\w+)\(([^;]*?)\),?\n', src):
    if port not in taken:
        continue
    for hi, lo in re.findall(r'status\[(\d+)(?::(\d+))?\]', expr):
        for b in range(int(lo or hi), int(hi) + 1):
            want |= 1 << b
    if re.search(r'\b(model|m_kn01|m_kn02)\b', expr):
        want |= 3 << 6
if rm != want:
    err.append('RESET_MASK %x, reset-only bits %x' % (rm, want))
for s in ('S0', 'S1', 'S2', 'S4'):
    if not any(l.startswith(s + ',') for l in main):
        err.append(s + ' not on the main page')

for e in err:
    print('FAIL', e)
print('FAIL' if err else 'PASS', 'conf_check: %d lines, %d status bits' % (len(lines), len(used)))
sys.exit(1 if err else 0)
