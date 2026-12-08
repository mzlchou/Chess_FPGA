@echo off
rem ============================================================================
rem check.bat
rem One check: simulate a testbench in xsim, or synthesize a module out of
rem context. Any parameters, written NAME=VALUE (no quotes).
rem Owner: Michael
rem
rem   scripts\check.bat sim   tb_mme
rem   scripts\check.bat sim   tb_exp_lut
rem   scripts\check.bat synth weight_mem RD_LAT=8
rem   scripts\check.bat synth mac_array COLS=16
rem
rem Output (vivado\ is git-ignored):
rem   vivado\checks\<mode>_<name>[_NAME-VALUE...].txt   full log of this run (overwritten)
rem   vivado\checks\summary.txt                          one line per run, never overwritten
rem Set VIVADO_SETTINGS first if Vivado is not in C:\Xilinx\Vivado\2023.2.
rem ============================================================================
setlocal EnableDelayedExpansion
cd /d "%~dp0.."
set "ACC=%CD%"

if "%~2"=="" goto usage
set "MODE=%~1"
set "TOP=%~2"
if /i not "%MODE%"=="sim" if /i not "%MODE%"=="synth" goto usage
shift
shift

rem ---- parameters: cmd splits NAME=VALUE into NAME and VALUE, so take them in pairs
set "GEN_SYN="
set "GEN_SIM="
set "TAG="
set "PTXT="
:args
if "%~1"=="" goto argsdone
if "%~2"=="" (
  echo Parameter %~1 has no value. Write NAME=VALUE, without quotes.
  exit /b 1
)
set "GEN_SYN=!GEN_SYN! %~1=%~2"
set "GEN_SIM=!GEN_SIM! -generic_top "%~1=%~2""
set "TAG=!TAG!_%~1-%~2"
set "PTXT=!PTXT! %~1=%~2"
shift
shift
goto args
:argsdone

rem ---- Vivado environment (skipped if this window already has it)
if not defined XILINX_VIVADO (
  if not defined VIVADO_SETTINGS set "VIVADO_SETTINGS=C:\Xilinx\Vivado\2023.2\settings64.bat"
  if not exist "!VIVADO_SETTINGS!" (
    echo Cannot find !VIVADO_SETTINGS!. Set VIVADO_SETTINGS to your settings64.bat.
    exit /b 1
  )
  call "!VIVADO_SETTINGS!"
)

set "OUT=%ACC%\vivado\checks"
if not exist "%OUT%" mkdir "%OUT%"
set "LOG=%OUT%\%MODE%_%TOP%!TAG!.txt"
set "SUM=%OUT%\summary.txt"

rem ---- which code this ran on
set "COMMIT=nogit"
for /f %%h in ('git rev-parse --short HEAD 2^>nul') do set "COMMIT=%%h"
git diff --quiet HEAD >nul 2>&1 || set "COMMIT=!COMMIT!+changes"

echo ==== check %MODE% %TOP%!PTXT! on %DATE% %TIME% > "%LOG%"
echo commit !COMMIT! >> "%LOG%"
git status --short >> "%LOG%" 2>&1
echo. >> "%LOG%"
echo [%MODE%] %TOP%!PTXT! ... log: %LOG%

if /i "%MODE%"=="sim" goto sim

rem ---- synth: scripts\synth_ooc.tcl prints a SUMMARY: line.
rem Vivado runs from a folder outside the repo, so its .Xil temp files are not in C:\chess.
set "SWORK=%TEMP%\chess_synth"
if not exist "!SWORK!" mkdir "!SWORK!"
set "TCL=%ACC%\scripts\synth_ooc.tcl"
set "TCL=!TCL:\=/!"
rem A Vivado process that fails at startup (cannot read its own files) keeps failing, so a
rem startup failure relaunches Vivado, up to 3 launches in all.
set "TRY=0"
:synth_try
set /a TRY+=1
pushd "!SWORK!"
call vivado -mode batch -nojournal -nolog -source "!TCL!" -tclargs %TOP% !GEN_SYN! >> "%LOG%" 2>&1
popd
set "RES=FAILED before synthesis, see the log"
for /f "tokens=1* delims= " %%a in ('findstr /b /c:"SUMMARY:" "%LOG%"') do set "RES=%%b"
if not "!RES:at startup=!"=="!RES!" if !TRY! lss 3 (
  echo RELAUNCH: Vivado failed at startup, launch !TRY! of 3, starting a new Vivado >> "%LOG%"
  echo     Vivado failed at startup, relaunching, try !TRY! of 3
  goto synth_try
)
if !TRY! gtr 1 set "RES=!RES! [Vivado launch !TRY!]"
goto report

:sim
rem ---- sim: compile the package, all RTL, and tb\<name>.sv; run in vivado\sim\<name>
if not exist "%ACC%\tb\%TOP%.sv" (
  echo No testbench tb\%TOP%.sv
  exit /b 1
)
set "WORK=%ACC%\vivado\sim\%TOP%"
if not exist "%WORK%" mkdir "%WORK%"
copy /y "%ACC%\rtl\sfu\*.mem" "%WORK%\" >nul 2>&1
rem ---- test vectors: if scripts\ref\<testbench name without tb_>.py exists, it writes its
rem      vectors into the run folder first (expected values come from the Python reference)
set "GEN=%TOP:tb_=%"
if exist "%ACC%\scripts\ref\!GEN!.py" (
  set "PY=python"
  where python >nul 2>&1 || set "PY=py -3"
  echo ---- vectors: scripts\ref\!GEN!.py >> "%LOG%"
  !PY! "%ACC%\scripts\ref\!GEN!.py" --vectors "%WORK%" >> "%LOG%" 2>&1
  if errorlevel 1 (
    set "RES=FAILED: vector generator scripts\ref\!GEN!.py, is Python installed? See the log"
    goto report
  )
)
set "SRC="
for %%f in ("%ACC%\rtl\core\*.sv" "%ACC%\rtl\sfu\*.sv" "%ACC%\rtl\io\*.sv") do set "SRC=!SRC! "%%~ff""
pushd "%WORK%"
call xvlog -sv "%ACC%\rtl\common\accel_pkg.sv" !SRC! "%ACC%\tb\%TOP%.sv" >> "%LOG%" 2>&1
call xelab -debug off --O0 %TOP% -s %TOP% !GEN_SIM! >> "%LOG%" 2>&1
call xsim %TOP% -R >> "%LOG%" 2>&1
popd
set "RES=NO PASS/FAIL LINE (compile or elaboration error), see the log"
for /f "delims=" %%l in ('findstr /b /c:"PASS:" /c:"FAIL:" "%LOG%"') do set "RES=%%l"

:report
echo %DATE% %TIME% ; !COMMIT! ; %MODE% %TOP%!PTXT! ; !RES!>> "%SUM%"
echo     !RES!
exit /b 0

:usage
echo Usage:
echo   scripts\check.bat sim   ^<testbench^> [NAME=VALUE ...]
echo   scripts\check.bat synth ^<module^>    [NAME=VALUE ...]
echo Examples:
echo   scripts\check.bat sim tb_mme
echo   scripts\check.bat synth weight_mem RD_LAT=8
exit /b 1
