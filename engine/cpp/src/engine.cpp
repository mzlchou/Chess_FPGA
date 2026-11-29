#include "engine.hpp"

#include <iostream>

#include "log.hpp"

using namespace chess;
using sensing::Seen;

const char* stateName(State s) {
    switch (s) {
        case State::START: return "START";
        case State::WAIT_HUMAN: return "WAIT_HUMAN";
        case State::SCAN_HUMAN: return "SCAN_HUMAN";
        case State::THINK: return "THINK";
        case State::EXECUTE: return "EXECUTE";
        case State::VERIFY: return "VERIFY";
        case State::ASK_HUMAN: return "ASK_HUMAN";
        case State::GAME_OVER: return "GAME_OVER";
    }
    return "?";
}

// ---------------------------------------------------------------------------
// Console operator

namespace {
char pieceChar(Piece p) {
    return p == Piece::NONE ? '.' : static_cast<std::string>(p)[0];
}
}  // namespace

void ConsoleOperator::say(const std::string& text) { std::cout << text << std::endl; }

void ConsoleOperator::askFix(const std::string& reason, const Board& expected, bool then_move) {
    std::cout << "\n*** " << reason << "\nPlease set the board to (White at the bottom):\n\n";
    for (int rank = 7; rank >= 0; --rank) {
        std::cout << "  " << rank + 1 << "  ";
        for (int file = 0; file < 8; ++file) std::cout << pieceChar(expected.at(Square(rank * 8 + file))) << ' ';
        std::cout << '\n';
    }
    std::cout << "\n     a b c d e f g h\n\n"
              << (then_move ? "then make your move and press the button." : "then press the button.")
              << std::endl;
}

// ---------------------------------------------------------------------------
// Engine

Engine::Engine(Game& game, sensing::SensingLink& link, Policy& policy, Gantry& gantry, Operator& op,
               std::optional<int> max_plies)
    : game_(game), link_(link), policy_(policy), gantry_(gantry), op_(op), max_plies_(max_plies) {}

std::optional<Outcome> Engine::run() {
    while (state_ != State::GAME_OVER) step();
    return game_.outcome();
}

void Engine::step() {
    State next = state_;
    try {
        switch (state_) {
            case State::START: next = start(); break;
            case State::WAIT_HUMAN: next = waitHuman(); break;
            case State::SCAN_HUMAN: next = scanHuman(); break;
            case State::THINK: next = think(); break;
            case State::EXECUTE: next = execute(); break;
            case State::VERIFY: next = verify(); break;
            case State::ASK_HUMAN: next = askHuman(); break;
            case State::GAME_OVER: return;
        }
    } catch (const sensing::SensingError& e) {
        next = ask(e.what(), expectedNow(), false, state_);
    }
    if (next != state_) {
        logx::debug(std::string(stateName(state_)) + " -> " + stateName(next));
        if (next == State::SCAN_HUMAN || next == State::VERIFY) retries_ = 0;
    }
    state_ = next;
    transitions_.push_back(next);
}

State Engine::start() {
    link_.hello();
    gantry_.home();
    auto r = link_.readBoard();
    if (!sensing::matches(game_.board(), r)) {
        auto bad = sensing::mismatches(game_.board(), r);
        return ask("board isn't set up (" + sensing::squareNames(bad) + ")", game_.board(), false, State::START);
    }
    op_.say(std::string("Ready. Robot plays ") + (game_.robotColor() == Color::WHITE ? "White." : "Black."));
    return nextTurn();
}

State Engine::waitHuman() {
    op_.say("Your move. Press the button when done.");
    link_.waitButton();
    return State::SCAN_HUMAN;
}

State Engine::scanHuman() {
    auto det = sensing::detectMove(game_.board(), link_.readBoard());
    if (det.kind == Seen::MOVE) {
        op_.say("You played " + game_.san(det.move) + ".");
        game_.push(det.move);
        return nextTurn();
    }
    std::string reason;
    switch (det.kind) {
        case Seen::NO_CHANGE: reason = "no move seen"; break;
        case Seen::UNREADABLE: reason = "can't read " + sensing::squareNames(det.squares); break;
        default: reason = "that isn't a legal move (changed: " + sensing::squareNames(det.squares) + ")";
    }
    logx::info("human scan: " + reason);
    if (retries_ < kScanRetries) {
        ++retries_;
        return State::SCAN_HUMAN;
    }
    return ask(reason, game_.board(), true, State::SCAN_HUMAN);
}

State Engine::think() {
    Move m = policy_.chooseMove(game_);
    if (!game_.isLegal(m))
        throw std::logic_error("policy " + policy_.name() + " returned illegal " + uci::moveToUci(m));
    pending_ = m;
    return State::EXECUTE;
}

State Engine::execute() {
    op_.say("Robot plays " + game_.san(*pending_) + ".");
    try {
        gantry_.execute(game_.board(), *pending_);
    } catch (const MotionError& e) {
        return ask(std::string("robot failed: ") + e.what(), game_.after(*pending_), false, State::VERIFY);
    }
    return State::VERIFY;
}

State Engine::verify() {
    Board expected = game_.after(*pending_);
    auto r = link_.readBoard();
    if (sensing::matches(expected, r)) {
        game_.push(*pending_);
        pending_.reset();
        return nextTurn();
    }
    auto bad = sensing::squareNames(sensing::mismatches(expected, r));
    logx::info("robot move check failed on " + bad);
    if (retries_ < kScanRetries) {
        ++retries_;
        return State::VERIFY;
    }
    return ask("robot move didn't come out right (" + bad + ")", expected, false, State::VERIFY);
}

State Engine::askHuman() {
    AskHuman a = *ask_;
    ask_.reset();
    op_.askFix(a.reason, a.expected, a.then_move);
    link_.waitButton();
    return a.resume;
}

State Engine::nextTurn() {
    if (auto o = game_.outcome()) {
        op_.say("Game over: " + o->reason + ", " + o->result + ".");
        return State::GAME_OVER;
    }
    if (max_plies_ && game_.plies() >= *max_plies_) {
        op_.say("Stopping after " + std::to_string(*max_plies_) + " plies.");
        return State::GAME_OVER;
    }
    return game_.robotToMove() ? State::THINK : State::WAIT_HUMAN;
}

State Engine::ask(const std::string& reason, const Board& expected, bool then_move, State resume) {
    ask_ = AskHuman{reason, expected, then_move, resume};
    return State::ASK_HUMAN;
}

Board Engine::expectedNow() const { return pending_ ? game_.after(*pending_) : game_.board(); }
