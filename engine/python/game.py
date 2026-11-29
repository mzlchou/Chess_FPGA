"""Game state: the rules (python-chess), the move history and the position history.

The engine's `Game` is the one source of truth for the position. Sensing and motion
compare against it; they never change it. Only the state machine in `main.py` pushes moves.
"""

from __future__ import annotations

import datetime
from dataclasses import dataclass, field

import chess
import chess.pgn

HISTORY_PLIES = 8  # positions the policy gets (the model's input history)


@dataclass
class Game:
    robot_color: chess.Color = chess.BLACK
    board: chess.Board = field(default_factory=chess.Board)

    @property
    def human_color(self) -> chess.Color:
        return not self.robot_color

    @property
    def robot_to_move(self) -> bool:
        return self.board.turn == self.robot_color

    def is_legal(self, move: chess.Move) -> bool:
        return move in self.board.legal_moves

    def push(self, move: chess.Move) -> None:
        if not self.is_legal(move):
            raise ValueError(f"illegal move {move.uci()} in {self.board.fen()}")
        self.board.push(move)

    def after(self, move: chess.Move) -> chess.Board:
        """The position after `move`, without changing the game."""
        b = self.board.copy(stack=False)
        b.push(move)
        return b

    def outcome(self) -> chess.Outcome | None:
        """Checkmate, stalemate, insufficient material, or the 75-move / fivefold rules.

        Threefold and 50-move draws are claims, so they don't end the game on their own.
        """
        return self.board.outcome(claim_draw=False)

    def is_over(self) -> bool:
        return self.outcome() is not None

    def history(self, n: int = HISTORY_PLIES) -> list[chess.Board]:
        """The last `n` positions, newest first. Shorter at the start of the game."""
        b = self.board.copy()
        out = [b.copy(stack=False)]
        while len(out) < n and b.move_stack:
            b.pop()
            out.append(b.copy(stack=False))
        return out

    def pgn(self) -> str:
        g = chess.pgn.Game.from_board(self.board)
        g.headers["Event"] = "Robotic chess"
        g.headers["Date"] = datetime.date.today().strftime("%Y.%m.%d")
        g.headers["White"] = "Robot" if self.robot_color == chess.WHITE else "Human"
        g.headers["Black"] = "Robot" if self.robot_color == chess.BLACK else "Human"
        o = self.outcome()
        g.headers["Result"] = o.result() if o else "*"
        return str(g)
