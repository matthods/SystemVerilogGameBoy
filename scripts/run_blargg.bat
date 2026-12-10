@echo off
rem run_blargg.bat
rem Runs Blargg's cpu_instrs tests on the whole Game Boy (sim\tb_blargg.sv).
rem The individual test ROMs go in roms\tests\ (01-special.gb ... 11-op a,(hl).gb).
rem
rem Usage:
rem   scripts\run_blargg.bat 01       run one test (by its number)
rem   scripts\run_blargg.bat all      run all 11 and print a summary
rem
rem Needs xvlog / xelab / xsim on the PATH and Python (the "py" launcher).
rem Output files land in sim\; scripts\clean_sim.bat removes them.

setlocal
if "%~1"=="" (
    echo usage: run_blargg.bat ^<test number, e.g. 01^> ^| all
    exit /b 1
)

cd /d "%~dp0..\sim"

rem ---- Compile once ----
set RTL=../rtl/gb_pkg.sv ../rtl/cpu/alu.sv ../rtl/cpu/regfile.sv ../rtl/cpu/decoder.sv ../rtl/cpu/cpu.sv
set RTL=%RTL% ../rtl/bus/bus_decoder.sv ../rtl/bus/bus_system.sv ../rtl/bus/rtc.sv ../rtl/bus/cart_config.sv ../rtl/bus/cart_mapper.sv ../rtl/bus/cart_rom.sv ../rtl/bus/cart_ram.sv
set RTL=%RTL% ../rtl/bus/vram.sv ../rtl/bus/wram.sv ../rtl/bus/oam.sv ../rtl/bus/hram.sv ../rtl/io/oam_dma.sv
set RTL=%RTL% ../rtl/io/io_router.sv ../rtl/io/interrupt_ctrl.sv ../rtl/io/timer.sv
set RTL=%RTL% ../rtl/io/uart_rx.sv ../rtl/io/uart_tx.sv ../rtl/io/rom_loader.sv ../rtl/io/serial.sv ../rtl/io/joypad.sv ../rtl/io/ps2_rx.sv ../rtl/io/ps2_keyboard.sv
set RTL=%RTL% ../rtl/audio/apu_square.sv ../rtl/audio/apu_wave.sv ../rtl/audio/apu_noise.sv ../rtl/audio/apu.sv ../rtl/audio/audio_pwm.sv
set RTL=%RTL% ../rtl/io/io_misc.sv ../rtl/ppu/ppu.sv ../rtl/ppu/bg_fetch.sv
set RTL=%RTL% ../rtl/ppu/sprite_engine.sv ../rtl/ppu/ppu_render.sv
set RTL=%RTL% ../rtl/video/framebuffer.sv ../rtl/video/scaler.sv
set RTL=%RTL% ../rtl/video/vga_timing.sv ../rtl/video/vga_test_pattern.sv ../rtl/gb_top.sv

echo Compiling...
call xvlog -sv %RTL% tb_blargg.sv > nul
if errorlevel 1 (
    type xvlog.log
    exit /b 1
)

if /i "%~1"=="all" (
    if exist blargg_summary.txt del blargg_summary.txt
    for %%N in (01 02 03 04 05 06 07 08 09 10 11) do call :run %%N
    echo.
    echo ======== Summary ========
    type blargg_summary.txt
) else (
    call :run %~1
)
exit /b 0

rem ---- Convert, elaborate and simulate one test ----
:run
set N=%1
set ROM=
for %%F in ("..\roms\tests\%N%-*.gb") do set "ROM=%%~F"
if not defined ROM (
    echo No ROM matching roms\tests\%N%-*.gb
    exit /b 1
)

echo.
echo ======== %ROM% ========
py ..\scripts\rom2mem.py -i "%ROM%" -o blargg_%N%.mem -w 1 > nul
if errorlevel 1 exit /b 1

call xelab tb_blargg -s tb_blargg_%N% -generic_top "ROM_FILE=\"blargg_%N%.mem\"" > nul
if errorlevel 1 (
    type xelab.log
    exit /b 1
)

rem Hide the simulator's banner, keep the ROM's text and the result
call xsim tb_blargg_%N% -runall | findstr /v /r /c:"^ *\*\*" /c:"^source" /c:"^#" /c:"^run " /c:"^run:"/c:"^Time res" /c:"^exit" /c:"^INFO" /c:"^\$finish"

for /f "delims=" %%L in ('findstr /c:"tb_blargg: PASSED" /c:"tb_blargg: FAILED" /c:"tb_blargg: TIMEOUT" xsim.log') do (
    echo %N%  %%L>> blargg_summary.txt
)
exit /b 0
