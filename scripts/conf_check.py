#!/usr/bin/env python3
"""Check the OSD string in DECstation5k.sv.

Fails on: a status bit used twice, a prefix out of order, a hide index the
menumask does not drive, a main page over 15 lines (16 with Exit) for any
model, a missing System / Video/Audio / BIOS page, an NVRAM line that is not
the SC line right after the BIOS page item, or an MGL slot (S0-S4) off the
main page.
"""
import re
import sys

src = open(sys.argv[1] if len(sys.argv) > 1 else 'DECstation5k.sv').read()
a = src.index('localparam CONF_STR')
body = src[a:src.index('};', a)]
# Every quoted piece, ifdef'd lines included (the worst case).
text = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', body))
text = text.replace('V-Integer,Normal', '')  # SCALE_DFLT alternative
lines = [l for l in text.split(';') if l]
# Title, then the core's option field
title, lines = lines[0], lines[2:]
err = []

used = {}
pat = re.compile(r'^((?:[HDhd]\d)*)(P\d+)?(.*)$')
for l in lines:
    m = pat.match(l)
    pre, page, d = m.groups()
    if re.match(r'^[HDhd]', d) or re.search(r'P\d', pre):
        err.append('prefix order: ' + l)
    for i in re.findall(r'[HDhd](\d)', pre):
        if int(i) > 6:
            err.append('hide index not driven: ' + l)
    o = re.match(r'O\[(\d+)(?::(\d+))?\]', d)
    if o:
        hi = int(o.group(1)); lo = int(o.group(2) or hi)
        for b in range(lo, hi + 1):
            if b in used:
                err.append('status bit %d twice: %s / %s' % (b, used[b], l))
            used[b] = l

def mask(model):
    # .status_menumask in DECstation5k.sv, status[8] and status[12] at 0
    kn01 = model >= 2; kn02 = model == 0
    return [kn01, True, False, model != 1, not kn02, kn01, not kn01]

nonosd = re.compile(r'^(v,|I,|V,|J|DEFMRA)')
for model in range(4):
    mk = mask(model); n = 0
    for l in lines:
        pre, page, d = pat.match(l).groups()
        if (page and not d.startswith(',')) or nonosd.match(d):
            continue
        hid = any(mk[int(i)] for i in re.findall(r'H(\d)', pre)) or \
              any(not mk[int(i)] for i in re.findall(r'h(\d)', pre))
        n += not hid
    if n > 15:
        err.append('model %d: main page has %d lines (max 15 + Exit)' % (model, n))

main = [l for l in lines if not pat.match(l).group(2) or pat.match(l).group(3).startswith(',')]
for name in ('System', 'Video/Audio', 'BIOS'):
    if not any(re.match(r'^P\d+,%s$' % re.escape(name), l) for l in main):
        err.append('no page item ' + name)
bios = [i for i, l in enumerate(lines) if re.match(r'^P\d+,BIOS$', l)]
if not bios or not lines[bios[0] + 1].startswith('SC'):
    err.append('NVRAM SC line must follow the BIOS page item')
for s in ('S0', 'S1', 'S2', 'S4'):
    if not any(l.startswith(s + ',') for l in main):
        err.append(s + ' not on the main page')

for e in err:
    print('FAIL', e)
print('FAIL' if err else 'PASS', 'conf_check: %d lines, %d status bits' % (len(lines), len(used)))
sys.exit(1 if err else 0)
