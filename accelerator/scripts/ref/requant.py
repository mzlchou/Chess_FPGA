#!/usr/bin/env python3
"""
requant.py
Test vectors for rtl/sfu/requant.sv, computed with fixed.requant (the one reference, N4).

Owner: Michael

Usage (from accelerator/):
  python scripts/ref/requant.py --vectors DIR      write DIR/requant_vectors.mem
  scripts\\check.bat sim tb_requant                  runs this first, automatically
  --golden DIR    Matthew's golden folder (default: ../Maia3_plain20_s17_RTL/golden)
  --no-golden     synthetic vectors only

Two kinds of beats:
  1. Synthetic: directed edge cases (ties, rails, every pre and sh, ovf) and random words.
     Expected y from fixed.requant.
  2. Golden: real requant inputs and outputs from Matthew's 8 integer traces, every
     requant op in the model (16 logical blocks, heads, policy). Per op: the beat with the
     largest |acc >> pre| over all 8 traces, plus one random beat. Linear layers are laid
     out like the mme drain: one beat = one output channel for all 64 squares, one word.
     Expected y is Matthew's own code (independent of fixed.py); the script stops if
     fixed.requant ever disagrees with it. Needs numpy. The golden folder is gitignored,
     so if it or numpy is missing the golden beats are skipped and the script says so.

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

HERE = os.path.dirname(os.path.abspath(__file__))
GOLDEN_DEFAULT = os.path.normpath(os.path.join(HERE, "..", "..", "..", "Maia3_plain20_s17_RTL", "golden"))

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


def golden_beats(golden_dir, rng):
    """Yield (dest32, [(acc, word, y)] * 64) from Matthew's traces. Raises on any problem."""
    import json
    import numpy as np

    model_dir = os.path.dirname(os.path.abspath(golden_dir))
    sys.path.insert(0, model_dir)
    from utilities import PackedImage  # Matthew's loader: checks the pinned image hash

    image = PackedImage()
    ops = json.load(open(os.path.join(model_dir, "layout.json")))["operators"]
    traces = sorted(os.path.join(golden_dir, f) for f in os.listdir(golden_dir) if f.endswith("_trace.npz"))
    if not traces:
        raise FileNotFoundError(f"no *_trace.npz in {golden_dir}")
    loaded = [np.load(t) for t in traces]

    def lanes_of(op_key, t):
        """(acc, words, codes) as [beats, 64] arrays in drain order, or None."""
        base = op_key[:-len(".codes")]
        src = base + ".acc" if base + ".acc" in t.files else base + ".requant_input"
        if src not in t.files or op_key not in t.files:
            return None
        acc = t[src].astype(np.int64)
        y = t[op_key].astype(np.int64)
        pre, m, sh, bits = image.plan(op_key)
        word = (np.asarray(pre, np.int64) | (np.asarray(m, np.int64) << 6) | (np.asarray(sh, np.int64) << 23))
        word = np.broadcast_to(word, acc.shape)
        pre_b = np.broadcast_to(np.asarray(pre, np.int64), acc.shape)
        if acc.ndim == 3 and acc.shape[1] == 64:      # [batch, square, channel] -> channel-major
            acc, y, word, pre_b = (a.transpose(0, 2, 1) for a in (acc, y, word, pre_b))
        acc, y, word, pre_b = (a.reshape(-1) for a in (acc, y, word, pre_b))
        pad = (-len(acc)) % 64
        if pad:                                         # last partial beat: repeat its first lane
            acc, y, word, pre_b = (np.concatenate((a, np.repeat(a[-(64 - pad)], pad))) for a in (acc, y, word, pre_b))
        return acc.reshape(-1, 64), word.reshape(-1, 64), y.reshape(-1, 64), pre_b.reshape(-1, 64), bits

    n_ops = 0
    for op_key, op in ops.items():
        if op["kind"] == "raw_output_scale":
            continue
        cands = [lanes_of(op_key, t) for t in loaded]
        cands = [c for c in cands if c is not None]
        if not cands:
            continue
        n_ops += 1
        bits = cands[0][4]
        # hardest beat: largest |acc >> pre| over every trace
        best = max(((ci, bi) for ci, c in enumerate(cands) for bi in [int(np.abs(c[0] >> c[3]).max(axis=1).argmax())]),
                   key=lambda cb: int(np.abs(cands[cb[0]][0][cb[1]] >> cands[cb[0]][3][cb[1]]).max()))
        ci = rng.randrange(len(cands))
        pick = [best, (ci, rng.randrange(len(cands[ci][0])))]
        for c_i, b_i in pick:
            acc, word, y = (cands[c_i][k][b_i].tolist() for k in (0, 1, 2))
            lanes = list(zip(acc, word, y))
            for a, w, yy in lanes:
                mine, ovf = requant(a, w, bits)
                if mine != yy or ovf:
                    raise SystemExit(f"requant.py: fixed.requant disagrees with Matthew on {op_key}: "
                                     f"acc {a} word {w:#010x} -> ours {mine} (ovf {ovf}), golden {yy}")
            yield (1 if bits == 32 else 0), lanes
    print(f"requant.py: golden: {n_ops} requant ops from {len(traces)} traces in {golden_dir}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--vectors", required=True, help="output folder")
    ap.add_argument("--seed", type=int, default=12345)
    ap.add_argument("--golden", default=GOLDEN_DEFAULT, help="Matthew's golden folder")
    ap.add_argument("--no-golden", action="store_true", help="synthetic vectors only")
    a = ap.parse_args()

    rng = random.Random(a.seed)
    os.makedirs(a.vectors, exist_ok=True)
    path = os.path.join(a.vectors, "requant_vectors.mem")
    n_beats = n_rec = n_ovf = 0
    with open(path, "w") as f:
        f.write(f"// requant vectors from scripts/ref/requant.py, seed {a.seed}, {LANES_GEN} records per beat\n")
        def write(d, lanes):
            nonlocal n_beats, n_rec, n_ovf
            assert len(lanes) == LANES_GEN
            for lane in lanes:
                acc, word = lane[0], lane[1]
                y, ovf = requant(acc, word, 32 if d else 16)
                if len(lane) == 3:
                    y = lane[2]                         # golden: Matthew's code (already checked)
                flags = d | (ovf << 1)
                rec = (flags << 112) | ((acc & ((1 << 48) - 1)) << 64) | (word << 32) | (y & 0xFFFFFFFF)
                f.write(f"{rec:029X}\n")
                n_rec += 1
                n_ovf += ovf
            n_beats += 1

        for d, lanes in beats(rng):
            write(d, lanes)
        n_syn = n_beats
        if a.no_golden:
            print("requant.py: golden: skipped (--no-golden)")
        else:
            try:
                for d, lanes in golden_beats(a.golden, rng):
                    write(d, lanes)
            except (ImportError, FileNotFoundError, OSError, ValueError) as e:
                print(f"requant.py: golden: SKIPPED, synthetic vectors only ({e})")
    print(f"requant.py: wrote {path}: {n_beats} beats ({n_syn} synthetic, {n_beats - n_syn} golden), "
          f"{n_rec} records ({n_ovf} with ovf)")


if __name__ == "__main__":
    main()
