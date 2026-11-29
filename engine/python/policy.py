"""Move choice behind one interface, so backends can be swapped without touching the game loop.

Backends to add later (not here yet):
  - maia_float:  Maia-3 in PyTorch on the laptop
  - maia_int:    the integer Python reference from model/
  - fpga:        the accelerator through accelerator/sw/accel.py on the Kria
  - cpu / dpu:   baselines
They all turn 4,352 logits (64 x 68) into a move. That mapping, and the mirroring for Black,
must copy the Maia-3 code exactly (github.com/CSSLab/maia3 at commit 1e13597). Don't guess it.
"""

from __future__ import annotations

import random
from typing import Protocol

import chess

from game import Game


class Policy(Protocol):
    name: str

    def choose_move(self, game: Game) -> chess.Move:
        """Return a legal move for the side to move. `game.history()` has the last 8 positions."""
        ...


class RandomPolicy:
    """Dummy: a uniformly random legal move. Seeded so games are repeatable."""

    name = "random"

    def __init__(self, seed: int | None = None):
        self.rng = random.Random(seed)

    def choose_move(self, game: Game) -> chess.Move:
        moves = sorted(game.board.legal_moves, key=chess.Move.uci)
        return self.rng.choice(moves)


class ScriptedPolicy:
    """Plays a fixed list of UCI moves, for tests."""

    name = "scripted"

    def __init__(self, moves: list[str]):
        self.moves = list(moves)

    def choose_move(self, game: Game) -> chess.Move:
        return chess.Move.from_uci(self.moves.pop(0))


BACKENDS = {"random": RandomPolicy}


def make_policy(name: str, **kwargs) -> Policy:
    try:
        return BACKENDS[name](**kwargs)
    except KeyError:
        raise ValueError(f"unknown policy {name!r}; have {sorted(BACKENDS)}") from None
