// The turn state machine: runs a whole game, from setup to checkmate.
//
//   START ─> WAIT_HUMAN ─BTN─> SCAN_HUMAN ─legal move─> THINK ─> EXECUTE ─> VERIFY ─ok─> WAIT_HUMAN
//                ^                 │ bad twice                                 │ bad twice
//                └────────── ASK_HUMAN (fix the board, press the button) <─────┘
//   Any move that ends the game goes to GAME_OVER.
#pragma once

#include <optional>
#include <string>
#include <vector>

#include "game.hpp"
#include "motion.hpp"
#include "policy.hpp"
#include "sensing.hpp"

enum class State { START, WAIT_HUMAN, SCAN_HUMAN, THINK, EXECUTE, VERIFY, ASK_HUMAN, GAME_OVER };
const char* stateName(State s);

constexpr int kScanRetries = 1;  // rescan this many times before asking the human

// How the engine talks to the person at the board (console now; screen or speaker later).
class Operator {
   public:
    virtual ~Operator() = default;
    virtual void say(const std::string& text) = 0;
    // Ask them to set the board to `expected`, make their move if `then_move`, and press the
    // button. Returns at once; the engine then waits for BTN.
    virtual void askFix(const std::string& reason, const chess::Board& expected, bool then_move) = 0;
};

class ConsoleOperator : public Operator {
   public:
    void say(const std::string& text) override;
    void askFix(const std::string& reason, const chess::Board& expected, bool then_move) override;
};

class Engine {
   public:
    Engine(Game& game, sensing::SensingLink& link, Policy& policy, Gantry& gantry, Operator& op,
           std::optional<int> max_plies = std::nullopt);

    std::optional<Outcome> run();
    void step();
    State state() const { return state_; }
    const std::vector<State>& transitions() const { return transitions_; }

   private:
    State start();
    State waitHuman();
    State scanHuman();
    State think();
    State execute();
    State verify();
    State askHuman();

    State nextTurn();
    State ask(const std::string& reason, const chess::Board& expected, bool then_move, State resume);
    chess::Board expectedNow() const;

    struct AskHuman {
        std::string reason;
        chess::Board expected;
        bool then_move;
        State resume;
    };

    Game& game_;
    sensing::SensingLink& link_;
    Policy& policy_;
    Gantry& gantry_;
    Operator& op_;
    std::optional<int> max_plies_;

    State state_ = State::START;
    int retries_ = 0;                     // rescans used in the current SCAN_HUMAN / VERIFY
    std::optional<chess::Move> pending_;  // robot move being carried out
    std::optional<AskHuman> ask_;
    std::vector<State> transitions_;
};
