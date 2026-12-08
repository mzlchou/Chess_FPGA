# scripts/: how to use the check tools

Run testbenches and synthesis with Vivado from a normal Windows cmd window. 
Bc I'm lazy and don't want to open the Vivado GUI.

| Tool | What it does |
| --- | --- |
| `check.bat` | Runs **one** check: a testbench (`sim`) or a synthesis (`synth`), with any parameters |
| `run_checks.bat` | Runs a **list** of `check.bat` lines, one after another |
| `synth_ooc.tcl` | The Vivado script behind `check.bat synth`. You normally never call it yourself |

These are batch files: you **run** them. Do not `source` them (`source` is only for `.tcl`
files inside the Vivado Tcl console).

---

## 1. `check.bat`: one check

**Shape:**
```
scripts\check.bat <sim or synth> <name> [NAME=VALUE ...]
```

- `sim`: runs the testbench `tb\<name>.sv` in xsim
- `synth`: synthesizes the module `<name>` by itself (see "What synth means" below)
- `NAME=VALUE`: optional, changes a parameter. Leave it out to use the `accel_pkg` defaults.
  Write it with **no quotes and no spaces**: `RD_LAT=8`, not `"RD_LAT=8"` or `RD_LAT = 8`.

**Examples** (run from anywhere; the script finds the repo itself):
```
:: run the mme testbench
C:\chess\accelerator\scripts\check.bat sim tb_mme

:: run Hoang's exponential-table testbench
C:\chess\accelerator\scripts\check.bat sim tb_exp_lut

:: synthesize weight_mem with the package defaults
C:\chess\accelerator\scripts\check.bat synth weight_mem

:: same, with read latency 8
C:\chess\accelerator\scripts\check.bat synth weight_mem RD_LAT=8

:: the MAC array with 16 columns
C:\chess\accelerator\scripts\check.bat synth mac_array COLS=16

:: two parameters at once
C:\chess\accelerator\scripts\check.bat synth mem_bank DEPTH=192 STYLE=1
```

If you are already in `C:\chess\accelerator`, `scripts\check.bat synth mme` is enough.

**What you see in the window:** one line when it starts and one result line when it ends:
```
[synth] weight_mem RD_LAT=8 ... log: C:\chess\accelerator\vivado\checks\synth_weight_mem_RD_LAT-8.txt
    LUT=292 LUTRAM=44 FF=181 DSP=0 BRAM36=0 URAM=47 WNS=7.215
```
```
[sim] tb_mme ... log: C:\chess\accelerator\vivado\checks\sim_tb_mme.txt
    PASS: 12971 checks, 0 errors
```

**Where the results go** (`vivado\` is git-ignored, so none of this gets committed):

| File | What is in it |
| --- | --- |
| `vivado\checks\summary.txt` | One line per run, added at the end, never erased: time, commit, command, result |
| `vivado\checks\<sim or synth>_<name>[_params].txt` | The full log of the latest run with that exact command (overwritten each time) |
| `vivado\ooc\<module>_util.rpt`, `_timing.rpt` | Vivado's full synthesis reports |
| `vivado\sim\<testbench>\` | xsim's working files |

A summary line looks like:
```
Mon 12/07/2026 19:20:11.42 ; 42a51b7+changes ; synth weight_mem RD_LAT=8 ; LUT=292 LUTRAM=44 FF=181 DSP=0 BRAM36=0 URAM=47 WNS=7.215
```
`+changes` means files were modified since that commit, so the run used uncommitted code.
Each full log starts with the exact `git status`.

**Reading the result:**

- `PASS: N checks, 0 errors`: the testbench passed.
- `FAIL: E errors in N checks`: it ran and found mismatches. Open the log for the `ERROR` lines.
- `NO PASS/FAIL LINE`: it did not compile or elaborate. Open the log and search for `ERROR`.
- `LUT=... URAM=... WNS=...`: how much of the chip the module uses.
  **WNS** is timing slack: positive means it meets the 100 MHz clock, negative means too slow.
- `FAILED ...`: synthesis failed. Open the log and search for `ERROR`.

**Testbenches with Python test vectors** (e.g. `tb_requant`): if
`scripts\ref\<testbench name without tb_>.py` exists (`scripts\ref\requant.py` for
`tb_requant`), `check.bat sim` runs it first. It computes the expected answers with the
Python integer reference (`scripts\ref\fixed.py`) and writes them next to the simulation.
This needs Python 3 on the PATH (`python` or `py`). If it is missing, the result says
`FAILED: vector generator`.

`requant.py` also pulls real requant inputs and outputs from Matthew's golden traces
(`..\Maia3_plain20_s17_RTL\golden`, which is gitignored) and checks them against
Matthew's own codes. That part needs numpy (`pip install numpy`). If the folder or numpy
is missing, the generator prints `golden: SKIPPED` and runs the synthetic vectors only.

`tb_mme_golden` runs real layers of Matthew's model through `mme` (token projection,
block 0 qkv / out_proj / linear1 / linear2 / QK, block 15 qkv / QK, the policy dot) and
checks every drain beat against his accumulators. Its generator `mme_golden.py` needs the
same golden folder and numpy; without them the result is `FAILED: vector generator`.

**What it compiles:**

- `sim`: `rtl\common\accel_pkg.sv`, every `.sv` in `rtl\core`, `rtl\sfu`, `rtl\io`, then
  `tb\<name>.sv`. `.mem` files from `rtl\sfu` are copied next to the simulation so ROMs load.
  If anyone's RTL does not compile, every `sim` fails until it is fixed.
- `synth`: the same RTL folders and `.mem` files, any module as the top.

---

## 2. `run_checks.bat`: a list of checks

It is just a list of `check.bat` lines. Open it in a text editor and change the list:
```
rem ---- the list -----------------------------------------------------------------
rem testbenches
call scripts\check.bat sim tb_pe
call scripts\check.bat sim tb_mac_array
...
rem synthesis at the accel_pkg defaults
call scripts\check.bat synth weight_mem
call scripts\check.bat synth mme
rem ---------------------------------------------------------------------------------
```

As shipped it runs all six testbenches and the two synthesis checks: the one-click check
before a commit. About 30 to 45 minutes; most of it is `tb_mac_array` and the two syntheses.

- Every line must start with `call`, or the list stops after the first line.
- Run it by double-clicking it, or `C:\chess\accelerator\scripts\run_checks.bat`.
- Results: one line per check in `vivado\checks\summary.txt`, under a `==== run_checks` header.
- **Do not edit it while it is running.** cmd reads it line by line as it goes, so saving
  mid-run breaks the run.

---

## What synth means

Vivado turns the RTL into real chip resources (LUTs, flip-flops, DSPs, BRAM, URAM) and
estimates whether it meets the 100 MHz clock.

"OOC" (out of context) means the module is built on its own, as if it were the whole design.
You can measure one block before the rest of the accelerator exists. The numbers are for that
block alone. It does not place and route, so WNS is an estimate; re-check after place and route.

Record new numbers in `docs/synth_log.md`, one row per run.

---

## If something goes wrong

- **"Cannot find ...settings64.bat"**: Vivado is not in `C:\Xilinx\Vivado\2023.2`. Run
  `set VIVADO_SETTINGS=D:\path\to\settings64.bat` in the same window, then the check again.
- **"Parameter X has no value"**: you wrote `X` without `=VALUE`.
- **"No testbench tb\name.sv"**: `sim` takes the testbench name (`tb_mme`), not the module name (`mme`).
- **A Vivado error about reading one of its own files** (for example `couldn't read file
  .../unimacro_verilog.tcl` or `.../rtSynthParallelPrep.tcl`): not our code. `synth` runs
  Vivado as one process from `%TEMP%\chess_synth` (so its `.Xil` temp files stay out of the
  repo) and retries a failure in the first 2 minutes once inside Vivado (`RETRY:` in the log). If
  that fails too, `check.bat` starts a fresh Vivado, up to 3 launches (`RELAUNCH:` in the log,
  `[Vivado launch N]` on the result line). If it still fails, end any
  leftover `vivado.exe` / `loader.exe` in Task Manager, close the Vivado GUI, and run it again.
  If it keeps happening, check antivirus scanning `C:\Xilinx`.
- **Stopping a run:** Ctrl+C in the cmd window, then `Y` at "Terminate batch job".
  Then check Task Manager for a leftover `vivado.exe`.
- **ECHO is off.** lines in a log: printed by Vivado's own batch files. Harmless.
