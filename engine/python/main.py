"""The turn state machine: runs a whole game, from setup to checkmate.

    START ──> WAIT_HUMAN ──BTN──> SCAN_HUMAN ──legal move──> THINK ──> EXECUTE ──> VERIFY ──ok──> WAIT_HUMAN
                  ^                   │ bad twice                                     │ bad twice
                  │                   v                                               v
                  └──────────────  ASK_HUMAN (fix the board, press the button)  <─────┘
    Any move that ends the game goes to GAME_OVER.

Run (real L432, robot moves made by hand for now):
    python main.py --sensing /dev/serial/by-id/usb-STM...   (from engine/python/)
"""

from __future__ import annotations

import argparse
import logging
from dataclasses import dataclass
from enum import Enum, auto
from typing import Protocol

import chess

import sensing
from game import Game
from motion import DummyGantry, Gantry, MotionError
from policy import Policy, make_policy
from sensing import Detection, Seen, SensingError, SensingLink

log = logging.getLogger("engine")

SCAN_RETRIES = 1  # rescan this many times before asking the human (a hand may be in the way)


class State(Enum):
    START = auto()
    WAIT_HUMAN = auto()
    SCAN_HUMAN = auto()
    THINK = auto()
    EXECUTE = auto()
    VERIFY = auto()
    ASK_HUMAN = auto()
    GAME_OVER = auto()


class Operator(Protocol):
    """How the engine talks to the person at the board (console now; screen or speaker later)."""

    def say(self, text: str) -> None: ...

    def ask_fix(self, reason: str, expected: chess.Board, then_move: bool) -> None:
        """Ask them to set the board to `expected`, make their move if `then_move`, and press
        the button. Returns at once; the engine then waits for BTN."""
        ...


class ConsoleOperator:
    def say(self, text: str) -> None:
        print(text, flush=True)

    def ask_fix(self, reason: str, expected: chess.Board, then_move: bool) -> None:
        print(f"\n*** {reason}")
        print("Please set the board to:\n")
        print(expected.unicode(borders=True, empty_square="·", orientation=chess.WHITE))
        print("\nthen make your move and press the button." if then_move
              else "\nthen press the button.", flush=True)


@dataclass
class AskHuman:
    reason: str
    expected: chess.Board
    then_move: bool
    resume: State


class Engine:
    def __init__(self, game: Game, link: SensingLink, policy: Policy, gantry: Gantry,
                 operator: Operator, max_plies: int | None = None):
        self.game = game
        self.link = link
        self.policy = policy
        self.gantry = gantry
        self.operator = operator
        self.max_plies = max_plies
        self.state = State.START
        self.retries = 0  # rescans used in the current SCAN_HUMAN / VERIFY
        self.pending: chess.Move | None = None  # robot move being carried out
        self.ask: AskHuman | None = None
        self.transitions: list[State] = []  # for tests and the log

    # ------------------------------------------------------------------------
    def run(self) -> chess.Outcome | None:
        while self.state is not State.GAME_OVER:
            self.step()
        return self.game.outcome()

    def step(self) -> None:
        handler = getattr(self, "_" + self.state.name.lower())
        try:
            nxt = handler()
        except SensingError as e:
            nxt = self._ask(str(e), self._expected_now(), then_move=False, resume=self.state)
        if nxt is not self.state:
            log.debug("%s -> %s", self.state.name, nxt.name)
        if nxt in (State.SCAN_HUMAN, State.VERIFY) and nxt is not self.state:
            self.retries = 0
        self.state = nxt
        self.transitions.append(nxt)

    # States -----------------------------------------------------------------
    def _start(self) -> State:
        self.link.hello()
        self.gantry.home()
        squares = self.link.read_board()
        if not sensing.matches(self.game.board, squares):
            bad = sensing.mismatches(self.game.board, squares)
            return self._ask(f"board isn't set up ({_names(bad)})", self.game.board,
                             then_move=False, resume=State.START)
        self.operator.say(f"Ready. Robot plays {'White' if self.game.robot_color else 'Black'}.")
        return self._next_turn()

    def _wait_human(self) -> State:
        self.operator.say("Your move. Press the button when done.")
        self.link.wait_button()
        return State.SCAN_HUMAN

    def _scan_human(self) -> State:
        det = sensing.detect_move(self.game.board, self.link.read_board())
        if det.kind is Seen.MOVE:
            assert det.move is not None
            self.operator.say(f"You played {self.game.board.san(det.move)}.")
            self.game.push(det.move)
            return self._next_turn()
        log.info("human scan: %s", det.describe())
        if self.retries < SCAN_RETRIES:
            self.retries += 1
            return State.SCAN_HUMAN
        return self._ask(_human_reason(det), self.game.board, then_move=True,
                         resume=State.SCAN_HUMAN)

    def _think(self) -> State:
        move = self.policy.choose_move(self.game)
        if not self.game.is_legal(move):
            raise RuntimeError(f"policy {self.policy.name} returned illegal {move.uci()}")
        self.pending = move
        return State.EXECUTE

    def _execute(self) -> State:
        assert self.pending is not None
        self.operator.say(f"Robot plays {self.game.board.san(self.pending)}.")
        try:
            self.gantry.execute(self.game.board, self.pending)
        except MotionError as e:
            return self._ask(f"robot failed: {e}", self.game.after(self.pending),
                             then_move=False, resume=State.VERIFY)
        return State.VERIFY

    def _verify(self) -> State:
        assert self.pending is not None
        expected = self.game.after(self.pending)
        squares = self.link.read_board()
        if sensing.matches(expected, squares):
            self.game.push(self.pending)
            self.pending = None
            return self._next_turn()
        bad = sensing.mismatches(expected, squares)
        log.info("robot move check failed on %s", _names(bad))
        if self.retries < SCAN_RETRIES:
            self.retries += 1
            return State.VERIFY
        return self._ask(f"robot move didn't come out right ({_names(bad)})", expected,
                         then_move=False, resume=State.VERIFY)

    def _ask_human(self) -> State:
        assert self.ask is not None
        a, self.ask = self.ask, None
        self.operator.ask_fix(a.reason, a.expected, a.then_move)
        self.link.wait_button()
        return a.resume

    def _game_over(self) -> State:  # never called; run() stops first
        return State.GAME_OVER

    # Helpers ----------------------------------------------------------------
    def _next_turn(self) -> State:
        o = self.game.outcome()
        if o is not None:
            self.operator.say(f"Game over: {o.termination.name.lower()}, {o.result()}.")
            return State.GAME_OVER
        if self.max_plies is not None and len(self.game.board.move_stack) >= self.max_plies:
            self.operator.say(f"Stopping after {self.max_plies} plies.")
            return State.GAME_OVER
        return State.THINK if self.game.robot_to_move else State.WAIT_HUMAN

    def _ask(self, reason: str, expected: chess.Board, then_move: bool, resume: State) -> State:
        self.ask = AskHuman(reason, expected.copy(stack=False), then_move, resume)
        return State.ASK_HUMAN

    def _expected_now(self) -> chess.Board:
        return self.game.after(self.pending) if self.pending else self.game.board


def _names(squares: list[int]) -> str:
    return " ".join(chess.square_name(s) for s in squares)


def _human_reason(det: Detection) -> str:
    if det.kind is Seen.NO_CHANGE:
        return "no move seen"
    if det.kind is Seen.UNREADABLE:
        return f"can't read {_names(det.squares)}"
    return f"that isn't a legal move (changed: {_names(det.squares)})"


# ---------------------------------------------------------------------------
# CLI


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Run a game of robotic chess.")
    ap.add_argument("--sensing", metavar="PORT", required=True, help="L432 serial port")
    ap.add_argument("--robot", choices=["white", "black"], default="black")
    ap.add_argument("--policy", default="random")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--max-plies", type=int)
    ap.add_argument("--pgn", metavar="FILE", help="write the game here at the end")
    ap.add_argument("-v", "--verbose", action="count", default=0)
    args = ap.parse_args(argv)

    logging.basicConfig(level=[logging.WARNING, logging.INFO, logging.DEBUG][min(args.verbose, 2)],
                        format="%(asctime)s %(name)s %(levelname)s %(message)s")

    game = Game(robot_color=chess.WHITE if args.robot == "white" else chess.BLACK)
    policy = make_policy(args.policy, seed=args.seed)

    port = sensing.open_serial(args.sensing)
    engine = Engine(game, SensingLink(port), policy, DummyGantry(), ConsoleOperator(),
                    max_plies=args.max_plies)
    engine.run()
    print(game.pgn())
    if args.pgn:
        with open(args.pgn, "w") as f:
            f.write(game.pgn() + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
