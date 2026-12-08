#!/usr/bin/env python3
"""
requant.py
Test vectors for rtl/sfu/requant.sv, computed with fixed.requant (the one reference, N4).

Owner: Michael

Usage (from accelerator/):
  python scripts/ref/requant.py --vectors DIR      write DIR/requant_vectors.mem
  scripts\\check.bat sim tb_requant                  runs this first, automatically

File format ($readmemh, one record per lane, LANES_GEN records per beat, 29 hex digits):
  [115:112] flags: bit 0 = dest32 (same for every lane of a beat), bit 1 = ovf (expected)
  [111:64]  acc, 48-bit two's complement (values fit 40 bits)
  [63:32]   requant word
  [31:0]    expected y, 32-bit two's complement
A testbench with fewer lanes groups the records in its own lane count; dest32 is constant
over each group of 64, so it is constant over any smaller group that divides 64.
"""

import argparse
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fixed import pack_rq, requant  # noqa: E402

LANES_GEN = 64
ACC_W = 40  # accel_pkg MAC_ACC_W


def rand_acc(rng, bits=ACC_W):
    return rng.randrange(-(1 << (bits - 1)), 1 << (bits - 1))


def beats(rng):
    """Yield (dest32, [(acc, word)] * 64). Directed beats first, then random."""
    M_MAX = (1 << 17) - 1
    A_MIN, A_MAX = -(1 << (ACC_W - 1)), (1 << (ACC_W - 1)) - 1

    # Rounding ties of both signs: odd values at sh = 1, +-2 mod 4 at sh = 2 (M = 1, pre = 0)
    for d in (0, 1):
        yield d, [((2 * i + 1) * (1 if i % 2 else -1), pack_rq(0, 1, 1)) for i in range(64)]
        yield d, [((4 * i + 2) * (1 if i % 2 else -1), pack_rq(0, 1, 2)) for i in range(64)]
        # ties after a pre shift and a multiplier: (acc >> 3) * 3, sh = 1
        yield d, [((8 * (2 * i + 1) + rng.randrange(8)) * (1 if i % 2 else -1), pack_rq(3, 3, 1)) for i in range(64)]

    # Saturation rails at 16 and 32 bits, both signs
    for d in (0, 1):
        lanes = []
        for i in range(64):
            big = (1 << 26) - 1 - rng.randrange(1000)
            lanes.append((big if i % 2 else -big - 1, pack_rq(0, M_MAX - rng.randrange(8), rng.randrange(0, 6))))
        yield d, lanes

    # Largest-magnitude accumulators with every pre (pre >= 39 gives 0 or -1)
    for d in (0, 1):
        yield d, [((A_MAX if i % 2 else A_MIN), pack_rq(i, rng.randrange(M_MAX + 1), rng.randrange(64))) for i in range(64)]

    # Every sh 0..63, with extreme products (sh >= 44 must give 0)
    for d in (0, 1):
        lanes = []
        for i in range(64):
            x = rng.choice((-(1 << 26), (1 << 26) - 1, -1, 1))
            lanes.append((x, pack_rq(0, rng.choice((M_MAX, 1, rng.randrange(M_MAX + 1))), i)))
        yield d, lanes

    # Zeros: acc 0, M 0
    yield 0, [(0, pack_rq(rng.randrange(64), rng.randrange(M_MAX + 1), rng.randrange(64))) for _ in range(64)]
    yield 1, [(rand_acc(rng), pack_rq(rng.randrange(64), 0, rng.randrange(64))) for _ in range(64)]

    # Contract violations: acc >> pre does not fit 27 bits (ovf = 1), mixed with legal lanes
    for d in (0, 1):
        lanes = []
        for i in range(64):
            if i % 3 == 0:
                lanes.append(((1 << 27) + rng.randrange(1 << 30), pack_rq(0, rng.randrange(M_MAX + 1), rng.randrange(20, 40))))
            elif i % 3 == 1:
                lanes.append((-(1 << 27) - 1 - rng.randrange(1 << 30), pack_rq(1, rng.randrange(M_MAX + 1), rng.randrange(20, 40))))
            else:
                lanes.append((rand_acc(rng, 26), pack_rq(0, rng.randrange(M_MAX + 1), rng.randrange(20, 40))))
        yield d, lanes

    # One word broadcast to all lanes (per-column requant, the common case)
    for _ in range(40):
        d = rng.randrange(2)
        pre = rng.randrange(0, 14)
        word = pack_rq(pre, rng.randrange(M_MAX + 1), rng.randrange(14, 40))
        yield d, [(rand_acc(rng, 27 + pre), word) for _ in range(64)]

    # Random per-lane words, mostly legal (realistic pre/sh), some anywhere
    for _ in range(160):
        d = rng.randrange(2)
        lanes = []
        for _ in range(64):
            if rng.random() < 0.85:
                pre = rng.randrange(0, 14)
                lanes.append((rand_acc(rng, 27 + pre), pack_rq(pre, rng.randrange(M_MAX + 1), rng.randrange(10, 44))))
            else:
                lanes.append((rand_acc(rng), pack_rq(rng.randrange(64), rng.randrange(M_MAX + 1), rng.randrange(64))))
        yield d, lanes


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--vectors", required=True, help="output folder")
    ap.add_argument("--seed", type=int, default=12345)
    a = ap.parse_args()

    rng = random.Random(a.seed)
    os.makedirs(a.vectors, exist_ok=True)
    path = os.path.join(a.vectors, "requant_vectors.mem")
    n_beats = n_rec = n_ovf = 0
    with open(path, "w") as f:
        f.write(f"// requant vectors from scripts/ref/requant.py, seed {a.seed}, {LANES_GEN} records per beat\n")
        for d, lanes in beats(rng):
            assert len(lanes) == LANES_GEN
            for acc, word in lanes:
                y, ovf = requant(acc, word, 32 if d else 16)
                flags = d | (ovf << 1)
                rec = (flags << 112) | ((acc & ((1 << 48) - 1)) << 64) | (word << 32) | (y & 0xFFFFFFFF)
                f.write(f"{rec:029X}\n")
                n_rec += 1
                n_ovf += ovf
            n_beats += 1
    print(f"requant.py: wrote {path}: {n_beats} beats, {n_rec} records ({n_ovf} with ovf)")


if __name__ == "__main__":
    main()
