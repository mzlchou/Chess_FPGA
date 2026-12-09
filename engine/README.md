# engine

Game logic for the robotic chess board: runs a whole game, reads the board through the
STM32 L432, picks the robot's move, and drives the gantry. Owner: Paul.

The same engine exists twice. Both speak the same L432 protocol and run the same state machine.

| Folder | What |
| --- | --- |
| `cpp/` | C++17 version (CMake, chess-library, termios serial) |
| `python/` | Python version (python-chess, pyserial) |
| `docs/` | `communication.md`: how the Kria, the L432 and the gantry talk |

## One turn

```
START ─> WAIT_HUMAN ─BTN─> SCAN_HUMAN ─legal move─> THINK ─> EXECUTE ─> VERIFY ─ok─> WAIT_HUMAN
             ^                 │ bad twice                                 │ bad twice
             └────────── ASK_HUMAN (fix the board, press the button) <─────┘
```

- **START**: `PING`/`PONG`, home the gantry, scan, check the start position.
- **WAIT_HUMAN**: wait for `BTN` from the L432.
- **SCAN_HUMAN**: tries every legal move and keeps the one whose position matches the scan,
  so castling, en passant and promotion need no special cases. Unreadable or not one legal
  move: rescan once (a hand may still be over the board), then ask the human.
- **THINK**: the policy picks the robot's move (random dummy for now).
- **EXECUTE**: the gantry makes the move (a dummy for now: you make it by hand and press Enter).
- **VERIFY**: the scan must match the expected position exactly. Rescan once, then ask the
  human to fix it.
- **GAME_OVER**: checkmate, stalemate, insufficient material, 75-move or fivefold repetition.

## Not done yet

- Real policy backends (Maia-3 float, integer reference, FPGA via `accelerator/sw/accel.py`).
  The 64 x 68 logit to move mapping and the Black mirroring must follow CSSLab/maia3 at
  commit `1e13597`.
- The real gantry: move to G-code, square to X/Y coordinates, claw, captured pieces.
- Human Elo input and a real operator display.
