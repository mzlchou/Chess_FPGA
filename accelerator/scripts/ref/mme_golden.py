#!/usr/bin/env python3
"""
mme_golden.py
Golden vectors for tb/tb_mme_golden.sv: real layers of Matthew's model through mme.

Owner: Michael

Usage (from accelerator/):
  python scripts/ref/mme_golden.py --vectors DIR    write DIR/mmeg_*.mem
  scripts\\check.bat sim tb_mme_golden               runs this first, automatically
  --golden DIR   Matthew's golden folder (default: ../Maia3_plain20_s17_RTL/golden)
  --trace NAME   which trace (default: validation_00000)

Inputs are Matthew's own activation codes from the trace and his INT8 weights and bias
codes from packed_constants.bin. Expected values are his accumulators (*.acc, bias
included), not anything computed here, so the test is independent of our Python.
Commands (one trace):
  token_projection          AXW  K 352  N 192  bias
  block 0: qkv              AXW  K 192  N 576
           out_proj         AXW  K 192  N 192
           linear1          AXW  K 192  N 384  bias
           linear2          AXW  K 384  N 192  bias
           QK head 0..3     AXA_QK  K 48  N 64
  block 15: qkv, QK 0..3    (physical block 3: checks the weight aliases)
  policy from.to            AXA_QK  K 192  N 64
Needs numpy and Matthew's folder (gitignored). Without them it exits with an error, and
check.bat reports FAILED: vector generator.

Files ($readmemh, lane 0 / column 0 in the low bits, the same packing as the RTL ports):
  mmeg_a.mem    lane bank words, 64 x INT16          (256 hex digits)
  mmeg_c.mem    column bank words, 64 x INT16        (256 hex digits)
  mmeg_w.mem    weight words, 8 x INT8, pass-major   (16 hex digits)
  mmeg_p.mem    bias words, 8 x INT32, one per pass  (64 hex digits)
  mmeg_cmd.mem  one command per line, 8 x 32 bits:   mode, n_steps, n_cols, a_base,
                c_base, p_base, bias_en, exp_base    (word 0 in the low bits)
  mmeg_exp.mem  expected drain beats, 64 x 40 bits   (640 hex digits)
  mmeg_cnt.mem  counts: a, c, w, p, cmd, exp         (8 hex digits each)
"""

import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GOLDEN_DEFAULT = os.path.normpath(os.path.join(HERE, "..", "..", "..", "Maia3_plain20_s17_RTL", "golden"))

LANES, COLS = 64, 8
ACT_W, WT_W, BIAS_W, ACC_W = 16, 8, 32, 40
MODE_AXW, MODE_AXA_QK = 0, 1


def pack(values, width):
    """Pack a list of signed ints, element 0 in the low bits."""
    mask = (1 << width) - 1
    word = 0
    for i, v in enumerate(values):
        assert -(1 << (width - 1)) <= v < (1 << (width - 1)), (v, width)
        word |= (int(v) & mask) << (i * width)
    return word


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--vectors", required=True, help="output folder")
    ap.add_argument("--golden", default=GOLDEN_DEFAULT, help="Matthew's golden folder")
    ap.add_argument("--trace", default="validation_00000")
    a = ap.parse_args()

    try:
        import numpy as np
    except ImportError:
        sys.exit("mme_golden.py: needs numpy (pip install numpy)")
    model_dir = os.path.dirname(os.path.abspath(a.golden))
    trace_path = os.path.join(a.golden, a.trace + "_trace.npz")
    if not os.path.isfile(trace_path):
        sys.exit(f"mme_golden.py: no trace at {trace_path} (Matthew's folder is gitignored; get it from him)")
    sys.path.insert(0, model_dir)
    from utilities import PackedImage  # Matthew's loader: checks the pinned image hash

    image = PackedImage()
    t = np.load(trace_path)

    A, C, W, P, CMD, EXP = [], [], [], [], [], []
    names = []

    def act_words(x):
        """x [64 squares, K] -> K lane words (feature k for all squares)."""
        assert x.shape[0] == LANES
        return [pack(x[:, k].tolist(), ACT_W) for k in range(x.shape[1])]

    def exp_beats(acc):
        """acc [64 squares, N] -> N beats (column n for all squares)."""
        return [pack(acc[:, n].tolist(), ACC_W) for n in range(acc.shape[1])]

    def axw(name, x, weight, acc, bias=None):
        n, k = weight.shape
        assert x.shape == (LANES, k) and acc.shape == (LANES, n)
        passes = (n + COLS - 1) // COLS
        a_base, c_base, p_base, e_base = len(A), len(W), len(P), len(EXP)
        A.extend(act_words(x))
        wpad = np.zeros((passes * COLS, k), dtype=np.int64)
        wpad[:n] = weight
        for p in range(passes):
            for kk in range(k):
                W.append(pack(wpad[p * COLS:(p + 1) * COLS, kk].tolist(), WT_W))
        if bias is not None:
            bpad = np.zeros(passes * COLS, dtype=np.int64)
            bpad[:n] = bias
            for p in range(passes):
                P.append(pack(bpad[p * COLS:(p + 1) * COLS].tolist(), BIAS_W))
        EXP.extend(exp_beats(acc))
        CMD.append((MODE_AXW, k, n, a_base, c_base, p_base, int(bias is not None), e_base))
        names.append(name)

    def qk(name, q, kmat, acc):
        k = q.shape[1]
        assert q.shape == (LANES, k) and kmat.shape == (LANES, k) and acc.shape == (LANES, LANES)
        a_base, c_base, e_base = len(A), len(C), len(EXP)
        A.extend(act_words(q))
        C.extend(act_words(kmat))
        EXP.extend(exp_beats(acc))
        CMD.append((MODE_AXA_QK, k, LANES, a_base, c_base, 0, 0, e_base))
        names.append(name)

    def tr(key):
        return t[key].astype(np.int64)[0]

    axw("token_projection", tr("token_projection.input.codes"), image.weight("token_projection.weight"),
        tr("token_projection.acc"), image.setup("token_projection.bias_codes"))

    for blk, full in ((0, True), (15, False)):
        p = f"transformer.layers.{blk}"
        a_ = p + ".self_attn"
        x = tr("token_projection.codes") if blk == 0 else tr(f"transformer.layers.{blk - 1}.norm2.output.codes")
        axw(f"block {blk} qkv", x, image.weight(a_ + ".mha.in_proj_weight"), tr(p + ".qkv.acc"))
        if full:
            axw(f"block {blk} out_proj", tr(p + ".av.codes"), image.weight(a_ + ".mha.out_proj.weight"),
                tr(a_ + ".mha.out_proj.acc"))
            axw(f"block {blk} linear1", tr(p + ".norm1.output.codes"), image.weight(p + ".linear1.weight"),
                tr(p + ".linear1.acc"), image.setup(p + ".linear1.bias_codes"))
            axw(f"block {blk} linear2", tr(p + ".gelu.codes"), image.weight(p + ".linear2.weight"),
                tr(p + ".linear2.acc"), image.setup(p + ".linear2.bias_codes"))
        q, kk, s = tr(p + ".Q.operand"), tr(p + ".K.operand"), tr(p + ".QK.acc")
        for h in range(q.shape[0]):
            qk(f"block {blk} QK head {h}", q[h], kk[h], s[h])

    qk("policy from.to", tr("proj_sq_from.codes"), tr("proj_sq_to.codes"), tr("policy.acc"))

    os.makedirs(a.vectors, exist_ok=True)

    def write(fname, words, digits):
        with open(os.path.join(a.vectors, fname), "w") as f:
            for w in words:
                f.write(f"{w:0{digits}X}\n")

    write("mmeg_a.mem", A, LANES * ACT_W // 4)
    write("mmeg_c.mem", C, LANES * ACT_W // 4)
    write("mmeg_w.mem", W, COLS * WT_W // 4)
    write("mmeg_p.mem", P, COLS * BIAS_W // 4)
    write("mmeg_cmd.mem", [sum(f << (32 * i) for i, f in enumerate(c)) for c in CMD], 64)
    write("mmeg_exp.mem", EXP, LANES * ACC_W // 4)
    write("mmeg_cnt.mem", [len(A), len(C), len(W), len(P), len(CMD), len(EXP)], 8)

    print(f"mme_golden.py: {a.trace}: {len(CMD)} commands, {len(EXP)} beats, "
          f"{len(W)} weight words, {len(A)} lane words, {len(C)} column words, {len(P)} bias words")
    for i, (c, n) in enumerate(zip(CMD, names)):
        print(f"  cmd {i:2d}: {n:22s} {'AXW   ' if c[0] == MODE_AXW else 'AXA_QK'} K {c[1]:3d} N {c[2]:3d}"
              f"{'  bias' if c[6] else ''}")


if __name__ == "__main__":
    main()
