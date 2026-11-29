// Board sensing: the serial link to the STM32 L432 and raw ADC counts -> pieces -> moves.
//
// Protocol (engine/docs/communication.md): 115200 8N1, ASCII lines ending in "\n".
//   L432 -> Kria: "READY L432 1", "PONG", "BTN", "S r0 ... r63", "ERR text"
//   Kria -> L432: "PING", "SCAN"
// Square index 0 is a1, 7 is h1, 63 is h8: the same numbering chess-library uses.
#pragma once

#include <array>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include "chess.hpp"
#include "serial_port.hpp"

namespace sensing {

constexpr double kVref = 3.3;
constexpr int kAdcMax = 4095;
constexpr int kScanTries = 3;
constexpr double kMaxSnapV = 0.09;  // farther than this from every level -> unreadable

struct Level {
    double volts;
    chess::Piece piece;  // Piece::NONE = empty square
};
// Expected sense-node voltage per piece (robotics/docs/dimensions.tex, 10 k reference).
extern const std::array<Level, 13> kLevels;

class SensingError : public std::runtime_error {
    using std::runtime_error::runtime_error;
};

// One sensed square: a piece, Piece::NONE (empty), or nullopt (unreadable: a hand in the way,
// a bad contact).
using Reading = std::optional<chess::Piece>;
using Readings = std::array<Reading, 64>;
using Counts = std::array<int, 64>;

double countToVolts(int count);
int voltsToCount(double v);
int pieceToCount(chess::Piece p);  // ideal count, for calibration checks and tests
Reading classify(int count);
Readings classifyAll(const Counts& counts);

// "S r0 ... r63" -> 64 counts. Throws std::invalid_argument on anything else.
Counts parseScanLine(const std::string& line);

// Squares where the sensed board differs from `board`.
std::vector<int> mismatches(const chess::Board& board, const Readings& r);
inline bool matches(const chess::Board& board, const Readings& r) { return mismatches(board, r).empty(); }

enum class Seen { MOVE, NO_CHANGE, UNREADABLE, NOT_A_MOVE };

struct Detection {
    Seen kind;
    chess::Move move = chess::Move::NO_MOVE;
    std::vector<int> squares;  // unreadable or changed squares
};

// Find the one legal move that turns `board` into what the sensors see. Each piece type reads
// as its own voltage, so the sensed position pins down the move exactly, castling, en passant
// and promotion included (a promotion needs the spare piece placed on the last rank).
Detection detectMove(const chess::Board& board, const Readings& r);

std::string squareNames(const std::vector<int>& squares);

class SensingLink {
   public:
    explicit SensingLink(Port& port, int tries = kScanTries) : port_(port), tries_(tries) {}

    void hello();         // PING until PONG. Throws SensingError after `tries`.
    Counts scan();        // SCAN with retries on timeout or a bad reply. Throws SensingError.
    Readings readBoard() { return classifyAll(scan()); }
    void waitButton();    // block until BTN

   private:
    void send(const std::string& line);
    std::optional<std::string> recv();
    void other(const std::string& line, const char* waiting_for);  // lines that come any time

    Port& port_;
    int tries_;
};

}  // namespace sensing
