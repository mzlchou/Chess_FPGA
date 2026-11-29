# engine/python

Python version of the engine (3.10+).

```sh
cd engine/python
pip install -r requirements.txt
python -m pytest                      # sensing tests
python main.py --sensing /dev/serial/by-id/usb-STMicro...   # macOS: /dev/cu.usbmodem*
```

Options: `--robot white|black`, `--policy random`, `--seed N`, `--max-plies N`,
`--pgn FILE`, `-v` / `-vv`.

| File | What |
| --- | --- |
| `main.py` | The turn state machine (`Engine`) and the command line |
| `game.py` | Position, rules, history (python-chess); the one source of truth |
| `sensing.py` | L432 serial protocol, ADC counts to pieces, finding the human's move |
| `policy.py` | `Policy.choose_move(game)`; only a random dummy for now |
| `motion.py` | Gantry interface; a dummy that asks you to make the robot's move by hand |
