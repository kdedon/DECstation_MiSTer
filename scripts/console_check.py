#!/usr/bin/env python3
"""Check a KN02-BA or KN02-AA serial console transcript against the expected one.

usage: console_check.py <expected.txt> <console capture> [--normalize]

The ROM redraws each test name in place (spaces and carriage returns), so
both sides are normalised: split at CR and LF, NUL and 0xFF bytes (line
noise while the FPGA loads) removed, trailing blanks removed, empty lines
dropped, repeats of the same line collapsed; the self-test starts at the
first line with the ROM banner (KN02-BA or KN02-AA).

expected.txt has two sections:
  [selftest]  every normalised line from power-up to the first ">>" line,
              in order; the capture must match it exactly
  [after]     text that must follow, in order, each within one line
              (other lines may come between), e.g. the printenv output
Lines starting with # are comments. With --normalize the capture is
printed normalised (to make an expected file from a simulation log).
"""
import sys


def normalise(raw):
    out = []
    raw = raw.replace(b"\x00", b"").replace(b"\xff", b"")
    for part in raw.replace(b"\r", b"\n").split(b"\n"):
        line = part.decode("latin-1").rstrip()
        if line and (not out or out[-1] != line):
            out.append(line)
    return out


def main():
    if len(sys.argv) >= 3 and sys.argv[-1] == "--normalize":
        with open(sys.argv[1], "rb") as f:
            print("\n".join(normalise(f.read())))
        return 0
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    sections = {"selftest": [], "after": []}
    cur = None
    with open(sys.argv[1]) as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("#") or not line.strip():
                continue
            if line in ("[selftest]", "[after]"):
                cur = line[1:-1]
                continue
            sections[cur].append(line.rstrip())
    with open(sys.argv[2], "rb") as f:
        got = normalise(f.read())

    fails = 0
    prompt = next((i for i, l in enumerate(got) if l.startswith(">>")), None)
    if prompt is None:
        print("FAIL no >> prompt; last lines:")
        for l in got[-8:]:
            print("   ", l)
        return 1
    start = next((i for i, l in enumerate(got) if "KN02-BA" in l or "KN02-AA" in l), 0)
    st = got[start:prompt] + [">>"]       # what is typed is echoed after >>
    want = sections["selftest"]
    if st != want:
        fails += 1
        print("FAIL self-test transcript differs (expected | got):")
        n = max(len(st), len(want))
        for i in range(n):
            a = want[i] if i < len(want) else ""
            b = st[i] if i < len(st) else ""
            print("  %s %-40s | %s" % ("  " if a == b else "!!", a, b))
    else:
        print("PASS self-test transcript: %d lines, %d tests, errors: %s" % (
            len(st), sum(1 for l in st if l[1:2] == "/" and l[:1].isdigit()),
            "; ".join(l for l in st if l.startswith("?")) or "none"))
    rest = got[prompt + 1:]
    k = 0
    for l in rest:
        if k < len(sections["after"]) and sections["after"][k] in l:
            k += 1
    if k < len(sections["after"]):
        fails += 1
        print("FAIL after >>: missing %r; got:" % sections["after"][k])
        for l in rest[:20]:
            print("   ", l)
    elif sections["after"]:
        print("PASS console commands: %d expected lines" % k)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
