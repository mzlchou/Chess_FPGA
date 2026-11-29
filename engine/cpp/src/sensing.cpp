#include "sensing.hpp"

#include <algorithm>
#include <cmath>
#include <sstream>

#include "log.hpp"

using namespace chess;

namespace sensing {

const std::array<Level, 13> kLevels = {{
    {0.000, Piece::NONE},
    {0.254, Piece::WHITEPAWN},
    {0.500, Piece::WHITEKNIGHT},
    {0.767, Piece::WHITEBISHOP},
    {1.031, Piece::WHITEROOK},
    {1.269, Piece::WHITEQUEEN},
    {1.500, Piece::WHITEKING},
    {1.813, Piece::BLACKPAWN},
    {2.037, Piece::BLACKKNIGHT},
    {2.308, Piece::BLACKBISHOP},
    {2.538, Piece::BLACKROOK},
    {2.797, Piece::BLACKQUEEN},
    {3.050, Piece::BLACKKING},
}};

double countToVolts(int count) { return count * kVref / kAdcMax; }

int voltsToCount(double v) {
    return std::clamp(static_cast<int>(std::lround(v * kAdcMax / kVref)), 0, kAdcMax);
}

int pieceToCount(Piece p) {
    for (const auto& lv : kLevels)
        if (lv.piece == p) return voltsToCount(lv.volts);
    throw std::invalid_argument("no level for piece");
}

Reading classify(int count) {
    const double v = countToVolts(count);
    const Level* best = &kLevels[0];
    for (const auto& lv : kLevels)
        if (std::abs(lv.volts - v) < std::abs(best->volts - v)) best = &lv;
    if (std::abs(best->volts - v) <= kMaxSnapV) return best->piece;
    return std::nullopt;
}

Readings classifyAll(const Counts& counts) {
    Readings r;
    for (int i = 0; i < 64; ++i) r[i] = classify(counts[i]);
    return r;
}

Counts parseScanLine(const std::string& line) {
    std::istringstream ss(line);
    std::string tag;
    if (!(ss >> tag) || tag != "S") throw std::invalid_argument("not a scan line");
    std::vector<std::string> parts;
    for (std::string p; ss >> p;) parts.push_back(p);
    if (parts.size() != 64)
        throw std::invalid_argument("scan has " + std::to_string(parts.size()) + " readings, want 64");
    Counts c{};
    for (int i = 0; i < 64; ++i) {
        const auto& p = parts[i];
        if (p.empty() || p.size() > 4 || !std::all_of(p.begin(), p.end(), ::isdigit))
            throw std::invalid_argument("bad reading '" + p + "'");
        c[i] = std::stoi(p);
        if (c[i] > kAdcMax) throw std::invalid_argument("reading out of range 0..4095");
    }
    return c;
}

std::vector<int> mismatches(const Board& board, const Readings& r) {
    std::vector<int> out;
    for (int sq = 0; sq < 64; ++sq)
        if (!r[sq] || board.at(Square(sq)) != *r[sq]) out.push_back(sq);
    return out;
}

Detection detectMove(const Board& board, const Readings& r) {
    Detection d{Seen::NO_CHANGE, Move::NO_MOVE, {}};
    for (int sq = 0; sq < 64; ++sq)
        if (!r[sq]) d.squares.push_back(sq);
    if (!d.squares.empty()) {
        d.kind = Seen::UNREADABLE;
        return d;
    }
    d.squares = mismatches(board, r);
    if (d.squares.empty()) return d;  // NO_CHANGE

    Movelist ml;
    movegen::legalmoves(ml, board);
    for (const auto& m : ml) {
        Board b = board;
        b.makeMove(m);
        if (matches(b, r)) return Detection{Seen::MOVE, m, {}};
    }
    d.kind = Seen::NOT_A_MOVE;
    return d;
}

std::string squareNames(const std::vector<int>& squares) {
    std::string s;
    for (int sq : squares) {
        if (!s.empty()) s += ' ';
        s += static_cast<std::string>(Square(sq));
    }
    return s;
}

// ---------------------------------------------------------------------------
// Serial link

void SensingLink::send(const std::string& line) {
    logx::debug("-> L432 " + line);
    port_.writeLine(line);
}

std::optional<std::string> SensingLink::recv() {
    auto line = port_.readLine();
    if (line) {
        while (!line->empty() && std::isspace(static_cast<unsigned char>(line->back()))) line->pop_back();
        logx::debug("<- L432 " + (line->size() > 80 ? line->substr(0, 80) + "..." : *line));
    }
    return line;
}

void SensingLink::other(const std::string& line, const char* waiting_for) {
    if (line.rfind("READY", 0) == 0) logx::warn("L432 sent READY (rebooted?); carrying on");
    else if (line.rfind("ERR", 0) == 0) logx::warn("L432 error: " + line.substr(3));
    else if (line == "PONG") {}  // a late answer to an earlier PING
    else if (line == "BTN") logx::info(std::string("ignored button press while waiting for ") + waiting_for);
    else if (!line.empty()) logx::warn(std::string("unexpected line while waiting for ") + waiting_for + ": " + line);
}

void SensingLink::hello() {
    for (int t = 0; t < tries_; ++t) {
        send("PING");
        while (auto line = recv()) {
            if (*line == "PONG") return;
            if (line->rfind("READY", 0) == 0) {
                logx::info("L432 says " + *line);
                continue;
            }
            other(*line, "PONG");
        }
    }
    throw SensingError("no answer from the L432 (check the USB cable)");
}

Counts SensingLink::scan() {
    for (int attempt = 1; attempt <= tries_; ++attempt) {
        send("SCAN");
        bool timed_out = true;
        while (auto line = recv()) {
            if (line->rfind("S ", 0) == 0) {
                try {
                    return parseScanLine(*line);
                } catch (const std::invalid_argument& e) {
                    logx::warn("bad scan (try " + std::to_string(attempt) + "): " + e.what());
                    timed_out = false;
                    break;
                }
            }
            other(*line, "scan");
        }
        if (timed_out) logx::warn("scan timed out (try " + std::to_string(attempt) + ")");
    }
    throw SensingError("no good scan after " + std::to_string(tries_) + " tries (check the USB cable)");
}

void SensingLink::waitButton() {
    while (true) {
        auto line = recv();
        if (line && *line == "BTN") return;
        if (line) other(*line, "button");
    }
}

}  // namespace sensing
