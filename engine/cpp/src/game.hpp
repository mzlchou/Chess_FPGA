// Game state: the rules (chess-library), the move history and the position history.
//
// Game is the one source of truth for the position. Sensing and motion compare against it;
// they never change it. Only the state machine in engine.cpp pushes moves.
#pragma once

#include <optional>
#include <string>
#include <vector>

#include "chess.hpp"

constexpr int kHistoryPlies = 8;  // positions the policy gets (the model's input history)

struct Outcome {
    std::string reason;  // "checkmate", "stalemate", "insufficient_material", ...
    std::string result;  // "1-0", "0-1", "1/2-1/2"
};

class Game {
   public:
    explicit Game(chess::Color robot_color = chess::Color::BLACK,
                  const std::string& fen = std::string(chess::constants::STARTPOS));

    const chess::Board& board() const { return board_; }
    chess::Color robotColor() const { return robot_; }
    chess::Color humanColor() const { return ~robot_; }
    bool robotToMove() const { return board_.sideToMove() == robot_; }
    int plies() const { return static_cast<int>(moves_.size()); }
    const std::vector<chess::Move>& moves() const { return moves_; }

    chess::Movelist legalMoves() const;
    bool isLegal(const chess::Move& m) const;
    void push(const chess::Move& m);                 // throws std::invalid_argument if illegal
    chess::Board after(const chess::Move& m) const;  // position after m, game unchanged
    std::string san(const chess::Move& m) const;

    // Checkmate, stalemate, insufficient material, or the 75-move / fivefold rules.
    // Threefold and 50-move draws are claims, so they don't end the game on their own.
    std::optional<Outcome> outcome() const;
    bool isOver() const { return outcome().has_value(); }

    // The last n positions, newest first. Shorter at the start of the game.
    std::vector<chess::Board> history(int n = kHistoryPlies) const;

    std::string pgn() const;

   private:
    chess::Board board_;
    chess::Color robot_;
    std::string start_fen_;
    std::vector<chess::Move> moves_;
    std::vector<chess::Board> positions_;  // positions_[i] = before moves_[i]; back() = now
};
