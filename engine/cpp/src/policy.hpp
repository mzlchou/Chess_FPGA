// Move choice behind one interface, so backends can be swapped without touching the game loop.
//
// Backends to add later (not here yet): Maia-3 float on the laptop, the integer reference from
// model/, the FPGA through accelerator/sw/accel.py on the Kria, CPU/DPU baselines. They all
// turn 4,352 logits (64 x 68) into a move. That mapping, and the mirroring for Black, must copy
// the Maia-3 code exactly (github.com/CSSLab/maia3 at commit 1e13597). Don't guess it.
#pragma once

#include <algorithm>
#include <memory>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

#include "game.hpp"

class Policy {
   public:
    virtual ~Policy() = default;
    virtual std::string name() const = 0;
    // A legal move for the side to move. game.history() has the last 8 positions.
    virtual chess::Move chooseMove(const Game& game) = 0;
};

// Dummy: a uniformly random legal move. Seeded so games are repeatable.
class RandomPolicy : public Policy {
   public:
    explicit RandomPolicy(unsigned seed = 0) : rng_(seed) {}
    std::string name() const override { return "random"; }
    chess::Move chooseMove(const Game& game) override {
        std::vector<chess::Move> moves;
        for (const auto& m : game.legalMoves()) moves.push_back(m);
        std::sort(moves.begin(), moves.end(), [](const chess::Move& a, const chess::Move& b) {
            return chess::uci::moveToUci(a) < chess::uci::moveToUci(b);
        });
        std::uniform_int_distribution<size_t> pick(0, moves.size() - 1);
        return moves.at(pick(rng_));
    }

   private:
    std::mt19937 rng_;
};

inline std::unique_ptr<Policy> makePolicy(const std::string& name, unsigned seed) {
    if (name == "random") return std::make_unique<RandomPolicy>(seed);
    throw std::invalid_argument("unknown policy '" + name + "'; have: random");
}
