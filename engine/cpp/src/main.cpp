// Run a game of robotic chess against the real L432 board. The robot's moves are made by hand
// for now (DummyGantry).
//
//   ./build/chess_engine --sensing /dev/serial/by-id/usb-STM... [--robot white|black]
//       [--policy random] [--seed N] [--max-plies N] [--pgn FILE] [-v|-vv]
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>

#include "engine.hpp"
#include "log.hpp"
#include "serial_port.hpp"

namespace {
[[noreturn]] void usage(const char* argv0, int code) {
    std::cerr << "usage: " << argv0
              << " --sensing PORT [--robot white|black] [--policy random] [--seed N]\n"
                 "       [--max-plies N] [--pgn FILE] [-v|-vv]\n";
    std::exit(code);
}
}  // namespace

int main(int argc, char** argv) {
    std::string port_path, robot = "black", policy_name = "random", pgn_path;
    unsigned seed = 0;
    std::optional<int> max_plies;

    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        auto value = [&]() -> std::string {
            if (i + 1 >= argc) usage(argv[0], 2);
            return argv[++i];
        };
        if (a == "--sensing") port_path = value();
        else if (a == "--robot") robot = value();
        else if (a == "--policy") policy_name = value();
        else if (a == "--seed") seed = static_cast<unsigned>(std::stoul(value()));
        else if (a == "--max-plies") max_plies = std::stoi(value());
        else if (a == "--pgn") pgn_path = value();
        else if (a == "-v") logx::level() = 1;
        else if (a == "-vv") logx::level() = 2;
        else if (a == "-h" || a == "--help") usage(argv[0], 0);
        else usage(argv[0], 2);
    }
    if (port_path.empty() || (robot != "white" && robot != "black")) usage(argv[0], 2);

    try {
        Game game(robot == "white" ? chess::Color::WHITE : chess::Color::BLACK);
        auto policy = makePolicy(policy_name, seed);
        PosixSerial port(port_path);
        sensing::SensingLink link(port);
        DummyGantry gantry;
        ConsoleOperator op;
        Engine engine(game, link, *policy, gantry, op, max_plies);
        engine.run();

        std::cout << game.pgn();
        if (!pgn_path.empty()) std::ofstream(pgn_path) << game.pgn();
    } catch (const std::exception& e) {
        std::cerr << "error: " << e.what() << "\n";
        return 1;
    }
    return 0;
}
