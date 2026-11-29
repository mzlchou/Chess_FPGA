import chess
import pytest

import sensing
from sensing import UNREADABLE, Seen


def squares_of(board):
    return [board.piece_at(sq) for sq in chess.SQUARES]


def test_every_level_round_trips():
    for _, piece in sensing.LEVELS:
        assert sensing.classify(sensing.piece_to_count(piece)) == piece


def test_noise_within_snap_window_still_classifies():
    wq = chess.Piece(chess.QUEEN, chess.WHITE)
    c = sensing.piece_to_count(wq)
    assert sensing.classify(c + 100) == wq
    assert sensing.classify(c - 100) == wq


def test_between_levels_is_unreadable():
    assert sensing.classify(sensing.volts_to_count(1.15)) is UNREADABLE


@pytest.mark.parametrize("line", ["S 1 2 3", "X " + " 0" * 64, "S" + " 5000" * 64, "S" + " a" * 64])
def test_bad_scan_lines_rejected(line):
    with pytest.raises(ValueError):
        sensing.parse_scan_line(line)


def test_scan_line_order_is_a1_first():
    counts = list(range(64))
    assert sensing.parse_scan_line("S " + " ".join(map(str, counts))) == counts


@pytest.mark.parametrize("fen,uci", [
    (chess.STARTING_FEN, "e2e4"),
    (chess.STARTING_FEN, "g1f3"),
    ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "e1g1"),  # castling: king and rook moved
    ("r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1", "e8c8"),
    ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1", "e5d6"),  # en passant: captured pawn vanishes
    ("4k3/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7b8q"),  # promotion with the spare queen
    ("4k3/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7b8n"),
    ("rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2", "e4d5"),  # capture
])
def test_detect_move(fen, uci):
    board = chess.Board(fen)
    move = chess.Move.from_uci(uci)
    after = board.copy()
    after.push(move)
    det = sensing.detect_move(board, squares_of(after))
    assert det.kind is Seen.MOVE and det.move == move


def test_detect_no_change_unreadable_and_illegal():
    board = chess.Board()
    sq = squares_of(board)
    assert sensing.detect_move(board, sq).kind is Seen.NO_CHANGE

    sq2 = list(sq)
    sq2[chess.E4] = UNREADABLE
    det = sensing.detect_move(board, sq2)
    assert det.kind is Seen.UNREADABLE and det.squares == [chess.E4]

    sq3 = list(sq)
    sq3[chess.E5], sq3[chess.E2] = sq3[chess.E2], None  # pawn jumps three squares
    det = sensing.detect_move(board, sq3)
    assert det.kind is Seen.NOT_A_MOVE and set(det.squares) == {chess.E2, chess.E5}
