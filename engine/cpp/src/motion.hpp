// Robot motion. A dummy for now: the gantry code comes once the robotics team fixes the
// coordinates (BTT SKR Mini E3 V3 + Marlin, robotics/docs/gantry-guide.tex).
//
// Until then DummyGantry prints the robot's move and waits for someone to make it by hand.
#pragma once

#include <iostream>
#include <limits>
#include <stdexcept>

#include "chess.hpp"

// The gantry failed. The game stops and asks the human to fix the board.
class MotionError : public std::runtime_error {
    using std::runtime_error::runtime_error;
};

class Gantry {
   public:
    virtual ~Gantry() = default;
    virtual void home() = 0;
    // Carry out `move` (from position `board`) and return when motion has finished.
    virtual void execute(const chess::Board& board, const chess::Move& move) = 0;
};

class DummyGantry : public Gantry {
   public:
    void home() override {}
    void execute(const chess::Board& board, const chess::Move& move) override {
        std::cout << "Robot move " << chess::uci::moveToSan(board, move) << " ("
                  << chess::uci::moveToUci(move) << "): make it by hand, then press Enter... "
                  << std::flush;
        std::cin.ignore(std::numeric_limits<std::streamsize>::max(), '\n');
    }
};
