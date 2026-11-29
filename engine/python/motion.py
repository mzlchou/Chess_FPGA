"""Robot motion. A dummy for now: the gantry code comes once the robotics team fixes the
coordinates (BTT SKR Mini E3 V3 + Marlin, robotics/docs/gantry-guide.tex).

Until then DummyGantry prints the robot's move and waits for someone to make it by hand.
"""

from __future__ import annotations

from typing import Protocol

import chess


class MotionError(Exception):
    """The gantry failed. The game stops and asks the human to fix the board."""


class Gantry(Protocol):
    def home(self) -> None: ...

    def execute(self, board: chess.Board, move: chess.Move) -> None:
        """Carry out `move` (from position `board`) and return when motion has finished."""
        ...


class DummyGantry:
    def home(self) -> None:
        pass

    def execute(self, board: chess.Board, move: chess.Move) -> None:
        input(f"Robot move {board.san(move)} ({move.uci()}): make it by hand, then press Enter... ")
