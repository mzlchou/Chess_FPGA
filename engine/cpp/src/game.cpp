#include "game.hpp"

#include <ctime>
#include <sstream>
#include <stdexcept>

using namespace chess;

Game::Game(Color robot_color, const std::string& fen)
    : board_(fen), robot_(robot_color), start_fen_(fen), positions_{board_} {}

Movelist Game::legalMoves() const {
    Movelist ml;
    movegen::legalmoves(ml, board_);
    return ml;
}

bool Game::isLegal(const Move& m) const {
    Movelist ml = legalMoves();
    for (const auto& x : ml)
        if (x == m) return true;
    return false;
}

void Game::push(const Move& m) {
    if (!isLegal(m))
        throw std::invalid_argument("illegal move " + uci::moveToUci(m) + " in " + board_.getFen());
    board_.makeMove(m);
    moves_.push_back(m);
    positions_.push_back(board_);
}

Board Game::after(const Move& m) const {
    Board b = board_;
    b.makeMove(m);
    return b;
}

std::string Game::san(const Move& m) const { return uci::moveToSan(board_, m); }

std::optional<Outcome> Game::outcome() const {
    const bool white_to_move = board_.sideToMove() == Color::WHITE;
    if (!movegen::anylegalmoves(board_)) {
        if (board_.inCheck()) return Outcome{"checkmate", white_to_move ? "0-1" : "1-0"};
        return Outcome{"stalemate", "1/2-1/2"};
    }
    if (board_.isInsufficientMaterial()) return Outcome{"insufficient_material", "1/2-1/2"};
    if (board_.halfMoveClock() >= 150) return Outcome{"seventyfive_moves", "1/2-1/2"};
    if (board_.isRepetition(4)) return Outcome{"fivefold_repetition", "1/2-1/2"};
    return std::nullopt;
}

std::vector<Board> Game::history(int n) const {
    std::vector<Board> out;
    for (int i = static_cast<int>(positions_.size()) - 1; i >= 0 && static_cast<int>(out.size()) < n; --i)
        out.push_back(positions_[i]);
    return out;
}

std::string Game::pgn() const {
    std::time_t t = std::time(nullptr);
    char date[16];
    std::strftime(date, sizeof date, "%Y.%m.%d", std::localtime(&t));
    const bool robot_white = robot_ == Color::WHITE;
    auto o = outcome();
    const std::string result = o ? o->result : "*";

    std::ostringstream ss;
    ss << "[Event \"Robotic chess\"]\n[Date \"" << date << "\"]\n"
       << "[White \"" << (robot_white ? "Robot" : "Human") << "\"]\n"
       << "[Black \"" << (robot_white ? "Human" : "Robot") << "\"]\n"
       << "[Result \"" << result << "\"]\n";
    if (start_fen_ != std::string(constants::STARTPOS))
        ss << "[SetUp \"1\"]\n[FEN \"" << start_fen_ << "\"]\n";
    ss << "\n";
    Board b(start_fen_);
    for (size_t i = 0; i < moves_.size(); ++i) {
        if (b.sideToMove() == Color::WHITE) ss << b.fullMoveNumber() << ". ";
        else if (i == 0) ss << b.fullMoveNumber() << "... ";
        ss << uci::moveToSan(b, moves_[i]) << " ";
        b.makeMove(moves_[i]);
    }
    ss << result << "\n";
    return ss.str();
}
