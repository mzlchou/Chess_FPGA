# engine/cpp

C++17 version of the engine. Needs CMake 3.16+ and a C++17 compiler (Apple clang or g++).
No libraries to install: the chess rules come from `third_party/chess.hpp` (header-only).

```sh
cd engine/cpp
cmake -S . -B build
cmake --build build -j
ctest --test-dir build                # sensing and game tests
./build/chess_engine --sensing /dev/serial/by-id/usb-STMicro...   # macOS: /dev/cu.usbmodem*
```

Options: `--robot white|black` (default black), `--policy random`, `--seed N`,
`--max-plies N`, `--pgn FILE`, `-v` (info) or `-vv` (every serial line).

| File | What |
| --- | --- |
| `src/main.cpp` | Command line, wires everything up |
| `src/engine.hpp/.cpp` | The turn state machine (`Engine`) and the console operator |
| `src/game.hpp/.cpp` | Position, rules, history, game end, PGN; the one source of truth |
| `src/sensing.hpp/.cpp` | L432 protocol, ADC counts to pieces, finding the human's move |
| `src/serial_port.hpp/.cpp` | `Port` interface and `PosixSerial` (termios, 115200 8N1) |
| `src/policy.hpp` | `Policy::chooseMove(game)`; only a random dummy for now |
| `src/motion.hpp` | `Gantry` interface; `DummyGantry` asks you to make the move by hand |
| `src/log.hpp` | Tiny logger for `-v` / `-vv` |
| `tests/test_sensing.cpp` | Tests, no framework needed |
