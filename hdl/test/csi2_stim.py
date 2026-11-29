#!/usr/bin/env python3
"""Stimulus and expected events for the CSI-2 core tests (TestCsi2L1, TestCsi2L2, TestCsi2L4).

For n lanes and two modes it writes data/csi2_L<n>_<mode>.hex, one 40-bit word per byte clock:
lane l's byte (first bit in bit 0) at bits 8l+7:8l and its LP "armed" flag at bit 32+l, and
data/csi2_L<n>_<mode>.txt with the events the core must print.
  free: clean idle, lp_gate off (the original HS-only test)
  lp:   idle with fake sync patterns outside the bursts and one burst that ends inside a packet, lp_gate on
  L4m2: the L2 stimulus on physical lanes 2 and 0 (logical 0 and 1) of a 4 lane build, lanes 0 and 2
        inverted, lanes 1 and 3 carrying junk with sync patterns and random armed flags
  csi2_rx.hex: a two-lane HS-only stream for TestCsi2Rx, 16 bits per byte clock: two frames on VC 0,
        one on VC 1, embedded data, a generic short packet, a line of the wrong length, a frame end without start
Usage: csi2_stim.py                       generate all
       csi2_stim.py --check <log>          check a simulation log, a core test against its events, others for PASS
"""
import random
import sys
from pathlib import Path

WORDS = 16384


def ecc(d):
    b = [(d >> i) & 1 for i in range(24)]
    rows = [
        [0, 1, 2, 4, 5, 7, 10, 11, 13, 16, 20, 21, 22, 23],
        [0, 1, 3, 4, 6, 8, 10, 12, 14, 17, 20, 21, 22, 23],
        [0, 2, 3, 5, 6, 9, 11, 12, 15, 18, 20, 21, 22],
        [1, 2, 3, 7, 8, 9, 13, 14, 15, 19, 20, 21, 23],
        [4, 5, 6, 7, 8, 9, 16, 17, 18, 19, 20, 22, 23],
        [10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 21, 22, 23],
    ]
    p = 0
    for i, r in enumerate(rows):
        x = 0
        for j in r:
            x ^= b[j]
        p |= x << i
    return p


def crc(data):
    c = 0xFFFF
    for byte in data:
        for i in range(8):
            bit = (c ^ (byte >> i)) & 1
            c >>= 1
            if bit:
                c ^= 0x8408
    return c


def bits_of(byte):
    return [(byte >> i) & 1 for i in range(8)]


SYNC = [0] * 8 + bits_of(0xB8)


def has_sync(bits):
    return any(bits[i:i + 16] == SYNC for i in range(len(bits) - 15))


class Gen:
    def __init__(self, n, lp, seed):
        self.n = n
        self.lp = lp
        self.rng = random.Random(seed)
        self.expect = []

    def idle(self, length, fake):
        """LP period as the HS receiver sees it: random bits; with fake, a sync pattern plus junk inside"""
        while True:
            b = [1] * 8 + [self.rng.randint(0, 1) for _ in range(length)]
            if not has_sync(b + [0] * 8):
                break
        if fake:
            junk = [self.rng.randint(0, 1) for _ in range(40)]
            b = b[:16] + SYNC + junk + b[16:] + [1] * 8
        return b

    def packet(self, di, wc, payload=None, flip_hdr=(), flip_payload=None, abort_at=None):
        hdr24 = di | (wc << 8)
        e = ecc(hdr24)
        for bit in flip_hdr:
            hdr24 ^= 1 << bit
        hdr = [hdr24 & 0xFF, (hdr24 >> 8) & 0xFF, hdr24 >> 16, e]
        dt = di & 0x3F
        body = []
        if dt >= 0x10:
            pay = list(payload)
            c = crc(pay)
            if flip_payload is not None:
                pay[flip_payload] ^= 0x10
            body = pay + [c & 0xFF, c >> 8]
        n = self.n
        if len(flip_hdr) >= 2:
            self.expect.append("E %06x" % hdr24)
        else:
            self.expect.append("H %d %02x %04x %d" % (di >> 6, dt, wc, 1 if flip_hdr else 0))
            if abort_at is not None:
                self.expect.append("P* A")
            elif dt >= 0x10:
                for i in range(0, wc, n):
                    cnt = min(n, wc - i)
                    v = 0
                    for j in range(cnt):
                        v |= body[i + j] << (8 * j)
                    self.expect.append("P %0*x %d %d" % (2 * n, v, cnt, 1 if i + n >= wc else 0))
                self.expect.append("L %d" % (0 if flip_payload is not None else 1))
        return hdr + body, abort_at


def build(n, lp, seed=1):
    g = Gen(n, lp, seed)
    rng = g.rng

    def pay(k):
        return [rng.randint(1, 255) for _ in range(k)]

    def segment(packets, skew):
        lanes = [[] for _ in range(n)]
        armed = [[] for _ in range(n)]
        for k, (data, abort_at) in enumerate(packets):
            fake = lp and k % 3 == 1
            idle = g.idle(rng.randint(24, 60), fake)
            zeros = rng.randint(10, 24)
            trail = rng.randint(8, 16)
            per = []
            for l in range(n):
                s = list(idle) + [0] * zeros + bits_of(0xB8)
                for b in data[l::n]:
                    s += bits_of(b)
                per.append(s)
            m = max(len(x) for x in per) + trail
            arm_start = len(idle) - 4 if lp else 0
            arm_end = m + 6 if lp else m
            if lp and abort_at is not None:
                # the burst ends inside the payload, around payload byte abort_at
                arm_end = len(idle) + zeros + 8 + 8 * ((4 + abort_at) // n)
            for l in range(n):
                s = per[l]
                s += [1 - s[-1]] * (m - len(s))
                lanes[l].append(s)
                armed[l].append([(not lp) or arm_start <= i < arm_end for i in range(m)])
        out_bits, out_arm = [], []
        for l in range(n):
            b = [1] * skew[l]
            a = [not lp] * skew[l]
            for s, arm in zip(lanes[l], armed[l]):
                b += s
                a += arm
            out_bits.append(b)
            out_arm.append(a)
        return out_bits, out_arm

    skews = ([0] * n, [k % 6 for k in range(n)], [6 + (k * 3) % 7 for k in range(n)], [7 - k for k in range(n)])
    segs = []
    for skew in skews:
        pk = [
            g.packet(0x00, 1),
            g.packet(0x1E, 8, pay(8)),
            g.packet(0x1E, 7, pay(7)),
            g.packet(0x2A, 1, pay(1)),
            g.packet(0x1E, 6, pay(6), flip_hdr=(3,)),
            g.packet(0x1E, 6, pay(6), flip_hdr=(3, 9)),
            g.packet(0x1E, 10, pay(10), flip_payload=4),
            g.packet(0x2B, 5, pay(5)),
            g.packet(0x1E, 64, pay(64)),
        ]
        if lp:
            pk.append(g.packet(0x1E, 64, pay(64), abort_at=30))
        pk.append(g.packet(0x01, 1))
        segs.append(segment(pk, skew))

    lanes = [[] for _ in range(n)]
    arms = [[] for _ in range(n)]
    for bits, arm in segs:
        m = max(len(x) for x in bits)
        m = (m + 7) // 8 * 8 + 16
        for l in range(n):
            lanes[l] += bits[l] + [1] * (m - len(bits[l]))
            arms[l] += arm[l] + [not lp] * (m - len(arm[l]))
    words = []
    for j in range(len(lanes[0]) // 8):
        w = 0
        for l in range(n):
            v = 0
            for i in range(8):
                v |= lanes[l][8 * j + i] << i
            w |= v << (8 * l)
            w |= (1 if arms[l][8 * j] else 0) << (32 + l)
        words.append(w)
    assert len(words) <= WORDS, len(words)
    idle_arm = 0 if lp else ((1 << n) - 1) << 32
    words += [idle_arm | 0xFFFFFFFF] * (WORDS - len(words))
    return words, g.expect


REMAP = {"L4m2": (4, 2, [2, 0], 0b0101)}


def remap(words2, m, phys, lane_map, invert, seed):
    rng = random.Random(seed)
    out = []
    for w in words2:
        v = 0
        for p in range(phys):
            v |= rng.randint(0, 255) << (8 * p) if rng.random() < 0.7 else (0x00 if rng.random() < 0.5 else 0xB8) << (8 * p)
            v |= rng.randint(0, 1) << (32 + p)
        for l in range(m):
            p = lane_map[l]
            b = (w >> (8 * l)) & 0xFF
            if invert >> p & 1:
                b ^= 0xFF
            v &= ~((0xFF << (8 * p)) | (1 << (32 + p)))
            v |= b << (8 * p) | ((w >> (32 + l)) & 1) << (32 + p)
        out.append(v)
    return out


def rx_scenario(seed=5):
    g = Gen(2, False, seed)
    rng = g.rng

    def pay(k):
        return [rng.randint(1, 255) for _ in range(k)]

    pk = [g.packet(0x00, 1), g.packet(0x12, 4, pay(4))]
    pk += [g.packet(0x2B, 6, pay(6)) for _ in range(3)]
    pk += [g.packet(0x08, 0x1234), g.packet(0x01, 1)]
    pk += [g.packet(0x40, 7), g.packet(0x6B, 6, pay(6)), g.packet(0x41, 7)]
    pk += [g.packet(0x00, 2), g.packet(0x2B, 6, pay(6)), g.packet(0x2B, 8, pay(8)), g.packet(0x01, 2), g.packet(0x01, 3)]
    lanes = [[], []]
    for data, _ in pk:
        idle = g.idle(rng.randint(24, 60), False)
        zeros = rng.randint(10, 24)
        per = []
        for l in range(2):
            s = list(idle) + [0] * zeros + bits_of(0xB8)
            for b in data[l::2]:
                s += bits_of(b)
            per.append(s)
        m = max(len(x) for x in per) + rng.randint(8, 16)
        for l in range(2):
            lanes[l] += per[l] + [1 - per[l][-1]] * (m - len(per[l]))
    words = []
    for j in range(len(lanes[0]) // 8):
        w = 0
        for l in range(2):
            for i in range(8):
                w |= lanes[l][8 * j + i] << (i + 8 * l)
        words.append(w)
    words += [0xFFFF] * (4096 - len(words))
    return words


def write_all(outdir):
    outdir = Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    (outdir / "csi2_rx.hex").write_text("".join("%04x\n" % w for w in rx_scenario()))
    for n in (1, 2, 4):
        for mode in ("free", "lp"):
            words, expect = build(n, mode == "lp", seed=n * 10 + (mode == "lp"))
            stem = outdir / ("csi2_L%d_%s" % (n, mode))
            stem.with_suffix(".hex").write_text("".join("%010x\n" % w for w in words))
            stem.with_suffix(".txt").write_text("\n".join(expect) + "\n")
            print("L%d %-4s: %d events" % (n, mode, len(expect)))
            for name, (phys, m, lane_map, invert) in REMAP.items():
                if m == n:
                    rw = remap(words, m, phys, lane_map, invert, seed=n * 100 + (mode == "lp"))
                    (outdir / ("csi2_%s_%s.hex" % (name, mode))).write_text("".join("%010x\n" % w for w in rw))


def check(log):
    here = Path(__file__).resolve().parent / "data"
    phases = {}
    cur = None
    n = None
    passed = False
    for line in Path(log).read_text().splitlines():
        line = line.strip()
        passed = passed or line.startswith("PASS")
        if line.startswith("LANES "):
            n = int(line.split()[1])
        elif line.startswith("PHASE "):
            cur = line.split()[1]
            phases[cur] = []
        elif cur and (line[:2] in ("H ", "P ", "L ", "E ") or line in ("T", "A")):
            phases[cur].append(line)
    name = Path(log).parent.name
    if n is None:
        print("%s: %s" % (name, "PASS" if passed else "FAIL, no PASS in the log"))
        sys.exit(0 if passed else 1)
    ok = True
    for mode in ("free", "lp"):
        exp = (here / ("csi2_L%d_%s.txt" % (n, mode))).read_text().split("\n")[:-1]
        got = phases.get(mode, [])
        gi = 0
        for ei, e in enumerate(exp):
            if e == "P* A":
                while gi < len(got) and got[gi].startswith("P "):
                    gi += 1
                e = "A"
            if gi >= len(got) or got[gi] != e:
                print("%s %s: MISMATCH at expected event %d: got '%s' expected '%s'" % (name, mode, ei, got[gi] if gi < len(got) else "<end>", e))
                ok = False
                break
            gi += 1
        else:
            if gi != len(got):
                print("%s %s: MISMATCH: %d extra events, first '%s'" % (name, mode, len(got) - gi, got[gi]))
                ok = False
            else:
                print("%s %s: PASS, %d events" % (name, mode, len(exp)))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[1] == "--check":
        check(sys.argv[2])
    else:
        write_all(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent / "data")
