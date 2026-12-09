// Sensing and game tests. No framework: each CHECK prints on failure; exit code = failures.
#include <iostream>
#include <string>

#include "game.hpp"
#include "sensing.hpp"

using namespace chess;
using namespace sensing;

static int failures = 0;
#define CHECK(cond)                                                                   \
    do {                                                                              \
        if (!(cond)) {                                                                \
            ++failures;                                                               \
            std::cerr << __FILE__ << ":" << __LINE__ << ": CHECK failed: " #cond "\n"; \
        }                                                                             \
    } while (0)

static Readings readingsOf(const Board& b) {
    Readings r;
    for (int sq = 0; sq < 64; ++sq) r[sq] = b.at(Square(sq));
    return r;
}

static bool throwsInvalid(const std::string& line) {
    try {
        parseScanLine(line);
    } catch (const std::invalid_argument&) {
        return true;
    }
    return false;
}

static void testLevels() {
    for (const auto& lv : kLevels) CHECK(classify(pieceToCount(lv.piece)) == lv.piece);
    int c = pieceToCount(Piece::WHITEQUEEN);
    CHECK(classify(c + 100) == Piece::WHITEQUEEN);
    CHECK(classify(c - 100) == Piece::WHITEQUEEN);
    CHECK(!classify(voltsToCount(1.15)).has_value());  // between levels: unreadable
}

static void testParse() {
    CHECK(throwsInvalid("S 1 2 3"));
    std::string zeros, big, letters, ok;
    for (int i = 0; i < 64; ++i) {
        zeros += " 0";
        big += " 5000";
        letters += " a";
        ok += " " + std::to_string(i);
    }
    CHECK(throwsInvalid("X" + zeros));
    CHECK(throwsInvalid("S" + big));
    CHECK(throwsInvalid("S" + letters));
    CHECK(throwsInvalid("S" + zeros + " 0"));
    Counts c = parseScanLine("S" + ok);
    for (int i = 0; i < 64; ++i) CHECK(c[i] == i);  // index 0 is a1
}

static void checkDetect(const std::string& fen, const std::string& uci) {
    Board b(fen);
    Move m = uci::uciToMove(b, uci);
    Board after = b;
    after.makeMove(m);
    Detection d = detectMove(b, readingsOf(after));
    CHECK(d.kind == Seen::MOVE);
    CHECK(d.move == m);
    if (d.kind != Seen::MOVE) std::cerr << "  for " << uci << " in " << fen << "\n";
}

static int sq(const char* name) { return Square(std::string_view(name)).index(); }

static void testDetect() {
    const std::string start(constants::STARTPOS);
    checkDetect(start, "e2e4");
    checkDetect(start, "g1f3");
    checkDetect("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "e1g1");  // castling: king and rook moved
    checkDetect("r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1", "e8c8");
    checkDetect("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1", "e5d6");  // en passant
    checkDetect("4k3/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7b8q");   // promotion with the spare queen
    checkDetect("4k3/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7b8n");
    checkDetect("rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2", "e4d5");

    Board b;
    Readings r = readingsOf(b);
    CHECK(detectMove(b, r).kind == Seen::NO_CHANGE);

    Readings r2 = r;
    r2[sq("e4")] = std::nullopt;
    Detection d2 = detectMove(b, r2);
    CHECK(d2.kind == Seen::UNREADABLE);
    CHECK(d2.squares == std::vector<int>{sq("e4")});

    Readings r3 = r;
    r3[sq("e5")] = r3[sq("e2")];
    r3[sq("e2")] = Piece::NONE;  // pawn jumps three squares
    Detection d3 = detectMove(b, r3);
    CHECK(d3.kind == Seen::NOT_A_MOVE);
    CHECK(squareNames(d3.squares) == "e2 e5");
}

static void play(Game& g, std::initializer_list<const char*> moves) {
    for (const char* u : moves) g.push(uci::uciToMove(g.board(), u));
}

static void testGame() {
    Game g;  // robot is Black
    CHECK(!g.robotToMove());
    play(g, {"f2f3", "e7e5", "g2g4", "d8h4"});  // fool's mate
    auto o = g.outcome();
    CHECK(o && o->reason == "checkmate" && o->result == "0-1");
    CHECK(g.pgn().find("1. f3 e5 2. g4 Qh4# 0-1") != std::string::npos);
    CHECK(g.history().size() == 5);
    CHECK(g.history()[0].getFen() == g.board().getFen());

    Game rep;  // knights out and back: fivefold repetition ends it, threefold doesn't
    for (int i = 0; i < 2; ++i) play(rep, {"g1f3", "g8f6", "f3g1", "f6g8"});
    CHECK(!rep.isOver());
    for (int i = 0; i < 2; ++i) play(rep, {"g1f3", "g8f6", "f3g1", "f6g8"});
    auto o2 = rep.outcome();
    CHECK(o2 && o2->reason == "fivefold_repetition");
    CHECK(rep.history(8).size() == 8);

    Game bad;
    bool threw = false;
    try {
        bad.push(Move::make(Square::SQ_E2, Square::SQ_E5));
    } catch (const std::invalid_argument&) {
        threw = true;
    }
    CHECK(threw);
}

int main() {
    testLevels();
    testParse();
    testDetect();
    testGame();
    if (failures) std::cerr << failures << " check(s) failed\n";
    else std::cout << "all sensing/game tests passed\n";
    return failures;
}
