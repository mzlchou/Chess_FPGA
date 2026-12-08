#!/usr/bin/env python3
"""
fixed.py
The integer operations of docs/numerics.md, defined once. Every other reference script
imports them from here; never write a second version of any of them (CLAUDE.md rule 3).
Integers only: no floats anywhere in this file.

Owner: Hoang (drafted by Michael, Dec 7, for requant)
Rules:  N2 (rnd_up, round_divide), N3 (sat, usat), N4 (requant, requant word)

Usage (from accelerator/):
  python scripts/ref/fixed.py --test     run the self-tests; exit 1 on any failure
"""

import random
import sys

# ---- N4 requant word: pre [5:0], M [22:6], sh [28:23], upper bits zero -----------
RQ_PRE_W, RQ_M_W, RQ_SH_W = 6, 17, 6
RQ_PRE_LSB, RQ_M_LSB, RQ_SH_LSB = 0, 6, 23
RQ_IN_W = 27     # acc >> pre must fit this many signed bits
RQ_PROD_W = 44   # (acc >> pre) * M, signed


# ---- N3 saturation ---------------------------------------------------------------
def sat(x, n):
    """Clamp x to [-2^(n-1), 2^(n-1) - 1]."""
    lo, hi = -(1 << (n - 1)), (1 << (n - 1)) - 1
    return lo if x < lo else hi if x > hi else x


def usat(x, n):
    """Clamp x to [0, 2^n - 1]."""
    hi = (1 << n) - 1
    return 0 if x < 0 else hi if x > hi else x


def fits(x, n):
    """True if x is representable in n signed bits."""
    return -(1 << (n - 1)) <= x < (1 << (n - 1))


# ---- N2 rounding: two different rules ------------------------------------------------
def rnd_up(x, s):
    """Requant rounding: add half, arithmetic shift right by s. Ties go toward +infinity.
    Python's >> on ints is an arithmetic (floor) shift, which is what N2 means."""
    return x if s == 0 else (x + (1 << (s - 1))) >> s


def round_divide(n, d):
    """sign(n) * ((|n| + d // 2) // d), d > 0. Ties go away from zero."""
    assert d > 0
    q = (abs(n) + d // 2) // d
    return -q if n < 0 else q


# ---- N4 requant -------------------------------------------------------------------
def pack_rq(pre, m, sh):
    """Build a 32-bit requant word."""
    assert 0 <= pre < (1 << RQ_PRE_W) and 0 <= m < (1 << RQ_M_W) and 0 <= sh < (1 << RQ_SH_W)
    return (pre << RQ_PRE_LSB) | (m << RQ_M_LSB) | (sh << RQ_SH_LSB)


def unpack_rq(word):
    """Split a 32-bit requant word into (pre, M, sh). Upper bits must be zero."""
    assert 0 <= word < (1 << 32) and (word >> (RQ_SH_LSB + RQ_SH_W)) == 0, f"bad requant word {word:#x}"
    pre = (word >> RQ_PRE_LSB) & ((1 << RQ_PRE_W) - 1)
    m = (word >> RQ_M_LSB) & ((1 << RQ_M_W) - 1)
    sh = (word >> RQ_SH_LSB) & ((1 << RQ_SH_W) - 1)
    return pre, m, sh


def requant(acc, word, dest_bits):
    """N4. y = sat_dest(rnd_up((acc >> pre) * M, sh)). Returns (y, ovf).

    The exporter guarantees acc >> pre fits 27 signed bits. If it does not, the contract is
    broken: ovf = 1, and x is saturated to 27 bits (the RTL does the same, so the two still
    agree, but the result means nothing).
    """
    pre, m, sh = unpack_rq(word)
    x = acc >> pre
    ovf = 0 if fits(x, RQ_IN_W) else 1
    x = sat(x, RQ_IN_W)
    p = x * m
    assert fits(p, RQ_PROD_W)
    return sat(rnd_up(p, sh), dest_bits), ovf


# ---- self-tests ---------------------------------------------------------------------
def _requant_hw_model(acc, word, dest_bits):
    """The RTL's datapath, written out: 45-bit rounding scratch, and every sh >= 44 gives 0.
    Not a second reference: used only to prove the RTL's shortcut equals requant()."""
    pre, m, sh = unpack_rq(word)
    x = sat(acc >> pre, RQ_IN_W)
    p = x * m
    if sh >= RQ_PROD_W:
        s = 0
    else:
        r = 0 if sh == 0 else 1 << (sh - 1)
        s = p + r
        assert fits(s, RQ_PROD_W + 1)
        s >>= sh
    return sat(s, dest_bits)


def _test():
    fails = 0

    def check(name, got, want):
        nonlocal fails
        if got != want:
            fails += 1
            print(f"FAIL {name}: got {got}, want {want}")

    # N2 table (numerics.md)
    for x, up, rd in [(3, 2, 2), (-3, -1, -2), (5, 3, 3), (-5, -2, -3)]:
        check(f"rnd_up({x},1)", rnd_up(x, 1), up)
        check(f"round_divide({x},2)", round_divide(x, 2), rd)
    for (n, d), want in [((5, 4), 1), ((-6, 4), -2), ((6, 4), 2), ((-31, 64), 0), ((-32, 64), -1), ((32, 64), 1)]:
        check(f"round_divide({n},{d})", round_divide(n, d), want)
    check("rnd_up(7,0)", rnd_up(7, 0), 7)

    # N3 rails
    check("sat hi", sat(1 << 40, 16), 32767)
    check("sat lo", sat(-(1 << 40), 16), -32768)
    check("usat", (usat(-5, 16), usat(70000, 16), usat(5, 16)), (0, 65535, 5))

    # N4 examples (numerics.md)
    check("pre floor", requant(-7, pack_rq(1, 1, 0), 16), (-4, 0))
    check("requant tie -3", requant(-3, pack_rq(0, 1, 1), 16), (-1, 0))
    check("requant tie 3", requant(3, pack_rq(0, 1, 1), 16), (2, 0))
    check("sat16 hi", requant(1 << 26, pack_rq(0, 1, 0), 16)[0], 32767)
    check("sat32 lo", requant(-(1 << 26), pack_rq(0, (1 << 17) - 1, 0), 32)[0], -(1 << 31))
    check("ovf flag", requant(1 << 30, pack_rq(0, 1, 0), 32), ((1 << 26) - 1, 1))
    check("word", unpack_rq(pack_rq(63, (1 << 17) - 1, 63)), (63, (1 << 17) - 1, 63))

    # The RTL shortcut (45-bit scratch, sh >= 44 gives 0) equals the exact rule
    rng = random.Random(1)
    n = 0
    for _ in range(200000):
        acc = rng.randrange(-(1 << 39), 1 << 39)
        word = pack_rq(rng.randrange(64), rng.randrange(1 << 17), rng.randrange(64))
        d = rng.choice((16, 32))
        n += 1
        if _requant_hw_model(acc, word, d) != requant(acc, word, d)[0]:
            fails += 1
            print(f"FAIL shortcut acc={acc} word={word:#x} dest={d}")
            break
    for sh in range(64):  # extremes of p with every shift
        for x in (-(1 << 26), (1 << 26) - 1, -1, 0, 1):
            for m in (0, 1, (1 << 17) - 1):
                w = pack_rq(0, m, sh)
                if _requant_hw_model(x, w, 32) != requant(x, w, 32)[0]:
                    fails += 1
                    print(f"FAIL shortcut x={x} m={m} sh={sh}")

    print(f"fixed.py self-test: {'PASS' if fails == 0 else 'FAIL'}, {fails} failures "
          f"({n} random requant shortcut checks)")
    return fails


if __name__ == "__main__":
    if "--test" in sys.argv:
        sys.exit(1 if _test() else 0)
    print(__doc__)
