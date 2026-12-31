#!/usr/bin/env python3
# Virtual USB keyboard on the MiSTer through uinput, for typing on the
# LK401 (hps_io ps2_key) when the HX is the console. Copy it to /tmp on the
# MiSTer and run it there:
#   python3 /tmp/vkbd.py ARG...
# Each ARG is text to type ("4", "boot 3/rz4/vmunix"), or "@NN[+NN...]",
# a chord of Linux key codes (e.g. @28 Enter, @1 Escape). Text ends with no
# Enter; add @28. Characters other than lower case letters, digits, space
# and - = [ ] ; ' , . / \ ` (and their shifted forms) are skipped.
import fcntl, os, struct, sys, time
# runs only on the MiSTer: never open a keyboard on any other machine
if not (os.path.exists('/tmp/CORENAME') and os.path.exists('/media/fat/MiSTer')):
    sys.exit('not on the MiSTer: no keyboard')

EV_SYN, EV_KEY = 0, 1
SHIFT = 42
PLAIN = {}
for i, c in enumerate('1234567890'):
    PLAIN[c] = 2 + i
for row, base in (('qwertyuiop', 16), ('asdfghjkl', 30), ('zxcvbnm', 44)):
    for i, c in enumerate(row):
        PLAIN[c] = base + i
PLAIN.update({' ': 57, '-': 12, '=': 13, '[': 26, ']': 27, ';': 39, "'": 40, '`': 41,
              '\\': 43, ',': 51, '.': 52, '/': 53, '\t': 15, '\n': 28})
SHIFTED = {c.upper(): PLAIN[c] for c in 'abcdefghijklmnopqrstuvwxyz'}
SHIFTED.update(dict(zip('!@#$%^&*()_+{}:"~|<>?', [PLAIN[c] for c in "1234567890-=[];'`\\,./"])))

fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
fcntl.ioctl(fd, 0x40045564, EV_KEY)                 # UI_SET_EVBIT
for k in range(1, 128):
    fcntl.ioctl(fd, 0x40045565, k)                  # UI_SET_KEYBIT
os.write(fd, struct.pack('80sHHHHi', b'vkbd', 3, 0x1234, 0x5678, 1, 0) + b'\0' * (64 * 4 * 4))
fcntl.ioctl(fd, 0x5501)                             # UI_DEV_CREATE
time.sleep(3)                                       # Main finds the device


def ev(t, c, v):
    s = time.time()
    os.write(fd, struct.pack('llHHi', int(s), int((s % 1) * 1e6), t, c, v))


def key(c, v):
    ev(EV_KEY, c, v)
    ev(EV_SYN, 0, 0)
    time.sleep(0.06)


def chord(ks):
    for k in ks:
        key(k, 1)
    for k in reversed(ks):
        key(k, 0)
    time.sleep(0.12)


for arg in sys.argv[1:]:
    if arg.startswith('@'):
        chord([int(x) for x in arg[1:].split('+')])
        continue
    for c in arg:
        if c in PLAIN:
            chord([PLAIN[c]])
        elif c in SHIFTED:
            chord([SHIFT, SHIFTED[c]])
time.sleep(1)
fcntl.ioctl(fd, 0x5502)                             # UI_DEV_DESTROY
os.close(fd)
