# How the Kria, the board sensing and the robot talk

Draft, 2026-11-28 (Paul). Focus: how board readings get from the sensing microcontroller to
the Kria. The gantry link follows `robotics/docs/gantry-guide.tex` and is only summarized here.
Nothing in the sensing protocol is agreed with the robotics team yet; open questions are at
the bottom.

## The decision: the Kria is the hub

The sensing microcontroller (STM32 L432KC) and the gantry controller each talk only to the
Kria, never to each other.

- Only the Kria holds the game state, so only it can decide what a scan means or which move
  to make.
- One thing is in charge, so there is never a question of which side decides "scan now" or
  "the move failed".
- Every message passes through one place, so the Kria can log the whole game.
- Speed is not a reason for a direct link: a move takes seconds, a hop through the Kria takes
  milliseconds.
- Exception: the E-stop cuts the gantry's 24 V power through a physical switch, not a message.

```mermaid
flowchart LR
  btn["Turn button"] --> mcu
  mux["64 squares<br/>4 x CD74HC4067"] --> mcu
  mcu["STM32 L432KC<br/>board sensing"]
  kria["Kria KR260<br/>chess engine"]
  robot["Gantry<br/>SKR Mini E3 V3 + Marlin"]

  kria -->|"USB serial: SCAN"| mcu
  mcu -->|"USB serial: BTN, S readings"| kria
  kria -->|"USB serial: G-code"| robot
  robot -->|"USB serial: ok"| kria
```

## Board sensing: from a square to the Kria

### 1. On the board

Each square is a voltage divider: 3.3 V, then the piece's resistor, then the sense node, then
a 10 kΩ reference resistor to ground. No piece means no top resistor, so the node reads 0 V.
The 12 pieces give 12 levels about 0.25 V apart, from 0.254 V (white pawn) to 3.050 V (black
king). The table is in `robotics/docs/dimensions.tex`.

### 2. Into the L432

- The 64 sense nodes go into four CD74HC4067 16:1 analog muxes, 16 squares each.
- The four muxes share their select lines S0 to S3 (4 GPIO outputs on the L432). Each mux has
  its own enable pin (4 more GPIOs, active low), and their outputs are tied to one ADC input.
  To read square n, the L432 enables mux n / 16, sets S0 to S3 to n % 16, waits for the
  voltage to settle, and converts.
- The L432's ADC is 12-bit on a 3.3 V reference, so a reading is 0 to 4095. One 0.25 V step
  between levels is about 310 counts.
- The divider's source impedance is around 10 kΩ, so the ADC needs a long sampling time, and
  a short settle delay after each mux switch. The L432 reads each square a few times and sends
  the average.
- The button goes to one more GPIO with a pull-up. The L432 debounces it (about 20 ms).

### 3. Over USB to the Kria

The Nucleo-L432KC's ST-LINK USB port doubles as a serial port (virtual COM port, wired to the
L432's USART2). Plugged into the Kria or a laptop, it shows up as `/dev/ttyACM0` or similar.
No drivers or Vivado changes are needed.

- 115200 baud, 8 data bits, no parity, 1 stop bit.
- Plain-text ASCII lines ending in `\n`, one message per line.
- Both the L432 and the gantry show up as `/dev/ttyACM*`. The Kria opens each by its stable
  name under `/dev/serial/by-id/` so they never swap.

### 4. Messages

| Direction | Line | Meaning |
| --- | --- | --- |
| L432 to Kria | `READY L432 1` | Sent once at power-up. `1` is the protocol version |
| Kria to L432 | `PING` | Is anyone there? |
| L432 to Kria | `PONG` | Reply to `PING` |
| L432 to Kria | `BTN` | The turn button was pressed. Sent on its own, at any time |
| Kria to L432 | `SCAN` | Read all 64 squares now |
| L432 to Kria | `S r0 r1 ... r63` | 64 readings, decimal 0 to 4095, separated by spaces |
| L432 to Kria | `ERR text` | Something went wrong on the L432 side |

- Square order: index 0 is a1, 1 is b1, ... 7 is h1, 8 is a2, ... 63 is h8 (rank × 8 + file).
  This is the same numbering `python-chess` uses, so no remapping is needed on the Kria.
- Example (start position, trimmed):
  `S 1279 620 952 1575 1861 952 620 1279 315 315 ... 0 0 ... 2250 2250 ... 3149 2528 ...`
- A full reply is at most about 330 characters, which takes about 30 ms at 115200 baud. The
  scan itself takes about 1 ms.
- The L432 sends raw ADC counts, not piece names. Turning counts into pieces happens in Python
  on the Kria (`engine/sensing.py`), so recalibrating never means reflashing the L432.

### 5. On the Kria

1. Count to voltage: `v = r * 3.3 / 4095`.
2. Voltage to piece: snap to the nearest of the 13 levels (empty plus 12 pieces). If it is more
   than about 0.09 V from every level, mark the square unreadable. Never guess.
3. Compare the 64 squares with the last known position to find the human's move, and check it
   is legal.

### 6. When something goes wrong

- No `S` line within about 1 s of `SCAN`: send `SCAN` again. After 3 tries, stop and ask the
  human to check the cable.
- An `S` line that doesn't have exactly 64 numbers from 0 to 4095: throw it away and rescan.
- Any square unreadable, or the change on the board isn't one legal move: rescan once (a hand
  may still be on a piece), then ask the human to fix the board and press the button again.
- `READY` arriving mid-game means the L432 rebooted. Nothing is lost, since the Kria holds the
  game state; just carry on.

## One turn

```mermaid
sequenceDiagram
  participant MCU as STM32 L432KC
  participant K as Kria
  participant R as Gantry (Marlin)

  MCU->>K: BTN
  K->>MCU: SCAN
  MCU->>K: S r0 ... r63
  Note over K: detect and check human move,<br/>pick reply on accelerator
  loop each G-code line
    K->>R: G-code line
    R->>K: ok
  end
  K->>R: M400 (wait for motion to finish)
  R->>K: ok
  K->>MCU: SCAN
  MCU->>K: S r0 ... r63
  Note over K: check robot move,<br/>retry once if wrong
```

## The gantry link (summary)

The gantry is a BTT SKR Mini E3 V3 running Marlin, on USB serial at 115200. The Kria sends
G-code one line at a time and waits for `ok` before the next. A line starting `Error`, or no
`ok` before the timeout, stops the game and asks the human for help. Details are in
`robotics/docs/gantry-guide.tex`.

## Open questions for the robotics team

1. Are the four mux outputs tied to one ADC pin (as above), or wired to four separate ADC
   pins? Four pins means no enable lines, but four ADC channels.
2. Which L432 pins go to the mux select lines, the enables, the ADC input and the button?
3. Is the board's 3.3 V divider supply the same 3.3 V as the L432's ADC reference? If not,
   readings drift with the supply.
4. Does anything else need to go over the sensing link (LEDs, a second button)?
