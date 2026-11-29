"""Board sensing: the serial link to the STM32 L432 and raw ADC counts -> pieces -> moves.

Protocol (engine/docs/communication.md): 115200 8N1, ASCII lines ending in "\n".
  L432 -> Kria: "READY L432 1", "PONG", "BTN", "S r0 ... r63", "ERR text"
  Kria -> L432: "PING", "SCAN"
Square index 0 is a1, 7 is h1, 63 is h8: the same numbering python-chess uses.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from enum import Enum
from typing import Protocol

import chess

log = logging.getLogger(__name__)

BAUD = 115200
VREF = 3.3
ADC_MAX = 4095
SCAN_TRIES = 3
MAX_SNAP_V = 0.09  # farther than this from every level -> unreadable

# Expected sense-node voltage per piece (robotics/docs/dimensions.tex, 10 k reference).
LEVELS: list[tuple[float, chess.Piece | None]] = [
    (0.000, None),
    (0.254, chess.Piece(chess.PAWN, chess.WHITE)),
    (0.500, chess.Piece(chess.KNIGHT, chess.WHITE)),
    (0.767, chess.Piece(chess.BISHOP, chess.WHITE)),
    (1.031, chess.Piece(chess.ROOK, chess.WHITE)),
    (1.269, chess.Piece(chess.QUEEN, chess.WHITE)),
    (1.500, chess.Piece(chess.KING, chess.WHITE)),
    (1.813, chess.Piece(chess.PAWN, chess.BLACK)),
    (2.037, chess.Piece(chess.KNIGHT, chess.BLACK)),
    (2.308, chess.Piece(chess.BISHOP, chess.BLACK)),
    (2.538, chess.Piece(chess.ROOK, chess.BLACK)),
    (2.797, chess.Piece(chess.QUEEN, chess.BLACK)),
    (3.050, chess.Piece(chess.KING, chess.BLACK)),
]


class SensingError(Exception):
    """The L432 didn't answer, or kept answering garbage."""


# ---------------------------------------------------------------------------
# Counts -> pieces


class Unreadable:
    """A square whose voltage is not close to any level (hand in the way, bad contact)."""

    def __repr__(self) -> str:
        return "?"


UNREADABLE = Unreadable()
Square = chess.Piece | None | Unreadable


def count_to_volts(count: int) -> float:
    return count * VREF / ADC_MAX


def volts_to_count(v: float) -> int:
    return max(0, min(ADC_MAX, round(v * ADC_MAX / VREF)))


def piece_to_count(piece: chess.Piece | None) -> int:
    """The ideal count for a piece. Used for calibration checks and tests."""
    for v, p in LEVELS:
        if p == piece:
            return volts_to_count(v)
    raise ValueError(piece)


def classify(count: int) -> Square:
    v = count_to_volts(count)
    best_v, best_p = min(LEVELS, key=lambda lv: abs(lv[0] - v))
    return best_p if abs(best_v - v) <= MAX_SNAP_V else UNREADABLE


def classify_all(counts: list[int]) -> list[Square]:
    return [classify(c) for c in counts]


def parse_scan_line(line: str) -> list[int]:
    """'S r0 ... r63' -> 64 ints. Raises ValueError on anything else."""
    parts = line.split()
    if not parts or parts[0] != "S":
        raise ValueError(f"not a scan line: {line!r}")
    if len(parts) != 65:
        raise ValueError(f"scan has {len(parts) - 1} readings, want 64")
    counts = [int(p) for p in parts[1:]]
    if any(c < 0 or c > ADC_MAX for c in counts):
        raise ValueError("reading out of range 0..4095")
    return counts


# ---------------------------------------------------------------------------
# Pieces -> move


class Seen(Enum):
    MOVE = "move"  # exactly one legal move explains the board
    NO_CHANGE = "no_change"  # board still matches the last position
    UNREADABLE = "unreadable"  # some squares couldn't be read
    NOT_A_MOVE = "not_a_move"  # the change isn't any one legal move


@dataclass
class Detection:
    kind: Seen
    move: chess.Move | None = None
    squares: list[int] = field(default_factory=list)  # unreadable or mismatched squares

    def describe(self) -> str:
        names = " ".join(chess.square_name(s) for s in self.squares)
        return {
            Seen.MOVE: f"saw {self.move.uci() if self.move else ''}",
            Seen.NO_CHANGE: "no change on the board",
            Seen.UNREADABLE: f"can't read {names}",
            Seen.NOT_A_MOVE: f"not a legal move (changed: {names})",
        }[self.kind]


def mismatches(board: chess.Board, squares: list[Square]) -> list[int]:
    """Squares where the sensed board differs from `board`."""
    return [sq for sq in chess.SQUARES if board.piece_at(sq) != squares[sq]]


def matches(board: chess.Board, squares: list[Square]) -> bool:
    return not mismatches(board, squares)


def detect_move(board: chess.Board, squares: list[Square]) -> Detection:
    """Find the one legal move that turns `board` into what the sensors see.

    Each piece type reads as its own voltage, so the sensed position pins down the move
    exactly, castling, en passant and promotion included (a promotion needs the spare piece
    placed on the last rank). We try every legal move rather than diffing squares by hand.
    """
    bad = [sq for sq in chess.SQUARES if squares[sq] is UNREADABLE]
    if bad:
        return Detection(Seen.UNREADABLE, squares=bad)
    changed = mismatches(board, squares)
    if not changed:
        return Detection(Seen.NO_CHANGE)
    for move in board.legal_moves:
        b = board.copy(stack=False)
        b.push(move)
        if matches(b, squares):
            return Detection(Seen.MOVE, move=move)
    return Detection(Seen.NOT_A_MOVE, squares=changed)


# ---------------------------------------------------------------------------
# Serial link


class Port(Protocol):
    """What we need from a serial port. pyserial's Serial fits.

    readline() returns b"" when the read timeout (1 s) passes with no full line.
    """

    def write(self, data: bytes) -> int | None: ...
    def readline(self) -> bytes: ...


def open_serial(path: str, timeout: float = 1.0) -> Port:
    import serial  # pyserial, only needed on real hardware

    return serial.Serial(path, BAUD, timeout=timeout)


class SensingLink:
    def __init__(self, port: Port, tries: int = SCAN_TRIES):
        self.port = port
        self.tries = tries

    def _send(self, line: str) -> None:
        log.debug("-> L432 %s", line)
        self.port.write((line + "\n").encode("ascii"))

    def _recv(self) -> str | None:
        """One line, or None on timeout."""
        raw = self.port.readline()
        if not raw:
            return None
        line = raw.decode("ascii", errors="replace").strip()
        log.debug("<- L432 %s", line[:80] + ("..." if len(line) > 80 else ""))
        return line

    def _other(self, line: str, waiting_for: str) -> None:
        """Lines that can turn up at any time."""
        if line.startswith("READY"):
            log.warning("L432 sent READY (rebooted?); carrying on")
        elif line.startswith("ERR"):
            log.warning("L432 error: %s", line[3:].strip())
        elif line == "PONG":
            pass  # a late answer to an earlier PING
        elif line == "BTN":
            log.info("ignored button press while waiting for %s", waiting_for)
        elif line:
            log.warning("unexpected line while waiting for %s: %r", waiting_for, line)

    def hello(self) -> None:
        """PING until we get PONG (or READY). Raises SensingError after `tries`."""
        for _ in range(self.tries):
            self._send("PING")
            while (line := self._recv()) is not None:
                if line == "PONG":
                    return
                if line.startswith("READY"):
                    log.info("L432 says %s", line)
                    continue
                self._other(line, "PONG")
        raise SensingError("no answer from the L432 (check the USB cable)")

    def scan(self) -> list[int]:
        """SCAN and return 64 counts. Retries on timeout or a bad reply."""
        for attempt in range(1, self.tries + 1):
            self._send("SCAN")
            while (line := self._recv()) is not None:
                if line.startswith("S "):
                    try:
                        return parse_scan_line(line)
                    except ValueError as e:
                        log.warning("bad scan (try %d): %s", attempt, e)
                        break
                self._other(line, "scan")
            else:
                log.warning("scan timed out (try %d)", attempt)
        raise SensingError(f"no good scan after {self.tries} tries (check the USB cable)")

    def read_board(self) -> list[Square]:
        return classify_all(self.scan())

    def wait_button(self) -> None:
        """Block until the L432 sends BTN."""
        while True:
            line = self._recv()
            if line == "BTN":
                return
            if line is not None:
                self._other(line, "button")
