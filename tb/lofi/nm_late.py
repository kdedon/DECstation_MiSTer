#!/usr/bin/env python3
"""nm_late.py IN OUT: a copy of dsp56k_core.sv whose N and M RAMs take each
write one clock late, as an untimed MLAB read in the next clock may see."""
import sys
s = open(sys.argv[1]).read()
head = '    always @(posedge clk) begin\n        nm_ini <= rst ? nm_ini + 3\'d1 : 3\'d0;\n'
i = s.index(head)
assert s.count(head) == 1
j = s.index('\n    end\n', i) + len('\n    end\n')
blk = s[i + len(head):j]
for a, b in (('if (nn_wr)', 'if (lt_n)'), ('if (mm_wr)', 'if (lt_m)'), ('[nm_a]', '[lt_a]'),
             ('nm_fill ? ', 'lt_f ? '), ('nm_wd;', 'lt_d;')):
    assert a in blk, a
    blk = blk.replace(a, b)
new = ('    reg lt_n, lt_m, lt_f; reg [2:0] lt_a; reg [15:0] lt_d;\n' + head +
       '        lt_n <= nn_wr; lt_m <= mm_wr; lt_a <= nm_a; lt_f <= nm_fill; lt_d <= nm_wd;\n' + blk)
open(sys.argv[2], 'w').write(s[:i] + new + s[j:])
