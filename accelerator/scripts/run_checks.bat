@echo off
rem ============================================================================
rem run_checks.bat
rem A list of checks, run one after another with scripts\check.bat.
rem Edit the list below to change what runs (never while it is running).
rem Results: one line per check in vivado\checks\summary.txt, full logs beside it.
rem Owner: Michael
rem ============================================================================
setlocal
cd /d "%~dp0.."
if not defined VIVADO_SETTINGS set "VIVADO_SETTINGS=C:\Xilinx\Vivado\2023.2\settings64.bat"
if not exist "%VIVADO_SETTINGS%" (
  echo Cannot find %VIVADO_SETTINGS%. Set VIVADO_SETTINGS to your settings64.bat.
  pause
  exit /b 1
)
call "%VIVADO_SETTINGS%"
if not exist vivado\checks mkdir vivado\checks
echo ==== run_checks %DATE% %TIME% >> vivado\checks\summary.txt

rem ---- the list -----------------------------------------------------------------
rem testbenches
call scripts\check.bat sim tb_pe
call scripts\check.bat sim tb_mac_array
call scripts\check.bat sim tb_mem_bank
call scripts\check.bat sim tb_weight_mem
call scripts\check.bat sim tb_mme
call scripts\check.bat sim tb_mme_golden
call scripts\check.bat sim tb_exp_lut
call scripts\check.bat sim tb_requant
rem synthesis at the accel_pkg defaults
call scripts\check.bat synth weight_mem
call scripts\check.bat synth mme
call scripts\check.bat synth requant
rem ---------------------------------------------------------------------------------

echo.
echo Done. Summary: %CD%\vivado\checks\summary.txt
pause
