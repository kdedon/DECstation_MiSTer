#!/usr/bin/env python3
"""mutants.py [FROM TO]: plants one bug after the other in a copy of the
codec and the card, and checks that run-am79 or run-dsp finds each."""
import os, shutil, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
rtl = os.path.join(here, '../../rtl/tc/lofi')
C, M, F, S = 'am79c30a.sv', 'am79_map.sv', 'am79_fir.sv', 'lofi_slot_dsp.sv'
BUGS = [
 ('IR not cleared by a read', C, "if (sel && !we && a == 3'd0) ir4 <= 1'b0;", ''),
 ('interrupt in idle', C, "if (fin && ie && act)", "if (fin && ie)"),
 ('INIT bit 2 ignored', C, 'ir4 && !nint', 'ir4'),
 ('pointer runs over the end', C, "if (n != 6'd1) p <= p + 7'd1;", "p <= p + 7'd1;"),
 ('read-only registers written', C, "&& !ro && (p", "&& (p"),
 ('written word read from the RAM at once', C, "l_we && la == ma[6:1] ? lq : mr", "mr"),
 ('a reset clears the coefficients', C, "wk < 7'd40 || wk == 7'd42 || wk == 7'd43", "1'b0"),
 ('half a coefficient used', C, ".wt(mid && early)", ".wt(1'b0)"),
 ('waits without end', C, ".wt(mid && early)", ".wt(mid)"),
 ('the bus does not hold the program', C, "hold = sel || walk;", "hold = 1'b0;"),
 ('bits not reversed', M, "sa[1] && (sa[0] ? mcr4[5] : mcr4[4])", "1'b0"),
 ('MCR one way only', M, "else if (m[3:0] == 4'd3) sa <= src(m[7:4]);", ''),
 ('A-law first segment', M, "alaw && e0 ? 3'd6", "1'b0 ? 3'd6"),
 ('mu-law bias', M, "!alaw ? -20'sd132", "!alaw ? 20'sd0"),
 ('no limit', M, "SAT:  if (a[19:15] != {5{a[19]}})", "SAT:  if (1'b0)"),
 ('two generators sound', M, "m[4:2] <= 3'd0;", ";"),
 ('generator wraps early', M, "a[9] && a[8:0] != 9'd0", "a[9]"),
 ('shift one short', M, "if (sh != 3'd0) begin", "if (sh > 3'd1) begin"),
 ('filter memory stands', M, "NEXT: head <= head - 3'd1;", "NEXT: ;"),
 ('output filter: phase', F, "ph <= first ? 3'd0", "ph <= first ? 3'd1"),
 ('output filter: a tap missing', F, "if (i >= 7'd90)", "if (i >= 7'd84)"),
 ('output filter: no limit', F, "r[18:15] == {4{r[18]}}", "1'b1"),
 ('second ringer: level', C, "samp[0] ? 15'd32124 : 15'd22715", "15'd32124"),
 ('sum with the ringer wraps', C, "mix[16] == mix[15] ? mix[15:0]", "1'b1 ? mix[15:0]"),
 ('card: frame of 5 samples', S, "c_ph == 3'd5", "c_ph == 3'd4"),
 ('card: codecs swapped for the DSP', S, "c_one  = d_sel ? pery_addr[3]", "c_one  = d_sel ? !pery_addr[3]"),
 ('card: codec 1 heard', S, "17'(h) + 17'(c_audio0)", "17'(h) + 17'(c_audio0) + 17'(c_audio1)"),
 ('card: codec sum wraps', S, "return t[16] == t[15] ? t[15:0]", "return 1'b1 ? t[15:0]"),
 ('card: DSP writes the IR for Bb', S, "c_rsel = d_sel ? caddr", "c_rsel = d_sel ? 3'd0"),
 ('card: host does not wait for the DSP', S, "h_sel  = busy && unit == U_COD && !d_sel", "h_sel  = busy && unit == U_COD"),
 ('card: EA does not reset the codecs', S, "c_rst = !rst_n || !ea", "c_rst = !rst_n"),
 ('card: IRQA from codec 1 only', S, "irqa = pend0 || pend1", "irqa = pend1"),
]
lo, hi = (int(x) for x in sys.argv[1:3]) if len(sys.argv) > 2 else (0, len(BUGS))
bad = []
for k in range(lo, min(hi, len(BUGS))):
	name, f, a, b = BUGS[k]
	d = os.path.join(here, 'obj_mut%d' % k)
	shutil.rmtree(d, ignore_errors=True)
	shutil.copytree(rtl, d)
	p = os.path.join(d, f)
	s = open(p).read()
	if s.count(a) != 1:
		bad.append(name); print('%-40s NOT PLANTED (%d)' % (name, s.count(a))); continue
	open(p, 'w').write(s.replace(a, b))
	o = os.path.join(d, 'o')
	if f == S:
		var = ['LOFI_DIR=' + d + '/', 'DSP56K_DIR=' + os.path.join(here, '../../rtl/vendor/dsp56k/'), 'DSP_OBJ=' + o]
		exe, target = os.path.join(o, 'Vtb_lofi_dsp'), 'run-dsp'
	else:
		var = ['AM79=' + d, 'AM79_OBJ=' + o]
		exe, target = os.path.join(o, 'Vtb_am79'), 'run-am79'
	make = ['make', '-s', '-C', here, 'EXTRA=-Wno-fatal'] + var
	if subprocess.run(make + [exe], capture_output=True).returncode:
		bad.append(name); print('%-40s DOES NOT BUILD' % name); continue
	r = subprocess.run(make + [target], capture_output=True, text=True)
	why = [x for x in r.stdout.split('\n') if x.startswith(('FAIL', 'MISMATCH'))][:1]
	found = r.returncode != 0 and why
	print('%-40s %s' % (name, why[0][:90] if found else 'NOT CAUGHT'), flush=True)
	if not found: bad.append(name)
	shutil.rmtree(d, ignore_errors=True)
if bad:
	print('wrong:', ', '.join(bad)); sys.exit(1)
print('all caught')
