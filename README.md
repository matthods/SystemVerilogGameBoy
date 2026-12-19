# ArtixBoy
ArtixBoy is a Nintendo Game Boy FPGA implementation written from scratch in SystemVerilog. It runs on a Digilent Nexys A7-100T FPGA board and was created by Matthew Hodorowski and Ryan Paradine for our Digital System Design (CPE 487-A) final project.

The design includes the Sharp SM83 CPU, the pixel processing unit, the timer, joypad, serial port and interrupt logic, the four-channel sound hardware, and the cartridge bank switching (MBC1, MBC3 and MBC5). The picture is sent out over VGA, and the game is played with the board's buttons and switches or a USB keyboard. We tested the CPU with Blargg's test ROMs, and the photo below shows Tetris running on the board.

![Tetris running on the Nexys A7 and displayed on a monitor](docs/images/tetris_demo.jpg)

## Expected Behavior
Simply put, the ArtixBoy is expected to play most original Game Boy games. When the board is programmed, the Game Boy starts running with whatever ROM is specified in the top code (set to Tetris for now). The picture appears on a VGA monitor, the sound plays through the board's audio output, and the game is controlled with the board's buttons and switches or a USB keyboard. A different game can also be sent to the board over the USB cable while it is running, so the design doesn't need to be rebuilt for every game.

![System block diagram of ArtixBoy](docs/images/block_diagram.png)

### What it does
- Runs Game Boy programs on our own SM83 CPU at about the original speed (~0.7% slower than real hardware).
- Draws the background, window and sprites, then scales the 160x144 picture up 3x to 480x432 and centers it on a 640x480 VGA screen. The colors can be switched between Game Boy green and gray.
- Supports games that use no mapper, MBC1, MBC3, or MBC5.
- Plays all four sound channels (two square waves, wave, and noise) through the board's audio output.
- Runs from one 100 MHz clock, so everything else is timed with clock enables.
- Loads a game either from a `.mem` file at build time or from the PC over UART while the board is running.

### What it can't do
- It only supports the original Game Boy, not any Game Boy Color games or features.
- ROMs can be at most 256 KB, and cartridge RAM at most 32 KB, because they are stored in the FPGA's block RAM. MBC2 and other mappers are not supported.
- Saved games are not kept when the board loses power, since cartridge RAM lives in the FPGA.
- The link cable is not supported. The serial port works, but nothing is connected to it.
- Each scanline is drawn all at once, so effects that change the video registers in the middle of a line are not reproduced.
- Sound has not been truly verified against a real Game Boy, and the PWM output is mono (the Game Boy speaker is mono, but if you plugged in headphones, it is capable of stereo audio).

### What you need to run it
- A Digilent Nexys A7-100T board and a micro-USB cable (for power, programming, and sending games).
- A VGA monitor and cable.
- Vivado, to build the project and program the board.
- A Game Boy ROM, either as a `.mem` file for the build or as a `.gb` file to send over UART with `scripts/loadgame.ps1`.
- A USB keyboard (optional, since the board's buttons and switches also work as controls).
- Headphones or speakers for the audio jack (optional).

## How to Run it
### 1. Clone the repository
Open PowerShell and run:

    git clone <https://github.com/matthods/SystemVerilogGameBoy>
    cd systemverilogGameBoy

### 2. Add a game
The project loads the game from a `.mem` file, which is a plain-text version of the ROM that Vivado can put into the FPGA's block RAM. Convert your `.gb` file with the included script:

    python scripts/rom2mem.py roms/yourgame.gb roms/yourgame.mem

The ROM must be 256 KB or smaller and use no mapper, MBC1, MBC3, or MBC5 (see "What it can't do" above).

Point the project at your game by setting the `.mem` file path used by the gb_top module. If you would rather not rebuild every time you change games, you can skip this step and send a `.gb` file over UART later (see "Switching games without rebuilding").

### 3. Create the Vivado project
Open Vivado, then use **Tools → Run Tcl Script…** and select `scripts/create_project.tcl`. You can also run this from a terminal:

    vivado -mode batch -source scripts/create_project.tcl

This builds a Vivado project with all of the source files, the constraints file, and the Nexys A7-100T part already set up.

### 4. Generate the bitstream
In Vivado, click **Generate Bitstream** in the Flow Navigator on the left. Vivado will run synthesis, implementation, and bitstream generation in order. This can take several minutes (for us, about 30). When it finishes, you will have a `.bit` file, which is the configuration data the FPGA loads.

### 5. Program the board
1. Plug the Nexys A7 into your PC with the micro-USB cable and switch the board on.
2. Connect the VGA monitor.
3. Optionally connect mono audio out to a speaker
4. In Vivado, open **Hardware Manager → Open Target → Auto Connect**.
5. Click **Program Device** and select the generated `.bit` file.

### 6. Turn on SW2
Flip switch **SW2** up (on). The Game Boy starts running your game and the picture appears on the VGA monitor.

### Switching games without rebuilding (optional)
With the board programmed, you can send a different ROM from the PC over UART:

    .\scripts\loadgame.ps1 roms\othergame.gb

## Inputs and Outputs
All of the top-level ports are in `gb_top.sv`, and their pins are assigned in `constraints/nexys_a7_100t.xdc`.

### Ports
| Port | Direction | Board part | Purpose |
|---|---|---|---|
| `CLK100MHZ` | Input | 100 MHz clock | The one clock that runs the whole design |
| `CPU_RESETN` | Input | Red CPU RESET button (active low) | Resets the Game Boy |
| `SW[1:0]` | Input | Slide switches | Picks the test pattern shown when `SW[2]` is off |
| `SW[2]` | Input | Slide switch | Off shows the test pattern, on shows the Game Boy picture |
| `SW[3]` | Input | Slide switch | Off is Game Boy green, on is gray |
| `SW[5:4]` | Input | Slide switches | Volume: 00 is 25%, 01 is 50%, 10 is 100%, 11 is mute |
| `SW[6]` | Input | Slide switch | Plays a siren test tone on the Pmod DAC instead of the game |
| `SW[15:13]` | Input | Slide switches | Game Boy Start, Select and B buttons |
| `BTNU`, `BTND`, `BTNL`, `BTNR` | Input | Up, down, left and right push buttons | Game Boy D-pad |
| `BTNC` | Input | Center push button | Game Boy A button |
| `PS2_CLK`, `PS2_DATA` | Input | USB HID host (appears as PS/2) | Keyboard input |
| `UART_TXD_IN` | Input | USB-UART (micro-USB port) | Receives games sent from the PC |
| `UART_RXD_OUT` | Output | USB-UART (micro-USB port) | Sends a `K` (success) or `E` (error) reply back to the PC |
| `VGA_R[3:0]`, `VGA_G[3:0]`, `VGA_B[3:0]` | Output | VGA connector | 12-bit color to the monitor |
| `VGA_HS`, `VGA_VS` | Output | VGA connector | Horizontal and vertical sync |
| `AUD_PWM` | Output | Mono audio jack (PWM amplifier) | Game Boy sound as a PWM signal |
| `AUD_SD` | Output | Mono audio jack (PWM amplifier) | Always on, so the audio amplifier is enabled |
| `DAC_MCLK`, `DAC_LRCK`, `DAC_SCLK`, `DAC_SDIN` | Output | Pmod header JA, pins 1-4 | Stereo digital audio to an optional Pmod DAC |
| `LED[15:0]` | Output | 16 LEDs | Shows the CPU's program counter |

### Game Boy controls

| Game Boy button | Nexys A7 | Keyboard |
|---|---|---|
| D-pad up | `BTNU` | Up arrow |
| D-pad down | `BTND` | Down arrow |
| D-pad left | `BTNL` | Left arrow |
| D-pad right | `BTNR` | Right arrow |
| A | `BTNC` | X |
| B | `SW[13]` | Z |
| Select | `SW[14]` | Space |
| Start | `SW[15]` | Enter |

### Example lines from the .xdc file
```tcl
set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports { CLK100MHZ }];
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports {CLK100MHZ}];
set_property -dict { PACKAGE_PIN N17 IOSTANDARD LVCMOS33 } [get_ports { BTNC }];
```
The first line connects the `CLK100MHZ` port to pin E3, which is the board's 100 MHz oscillator. The second line tells Vivado that this clock has a 10 ns period (100 MHz), so timing analysis knows what speed to check. The third line connects the `BTNC` port to pin N17, the center push button.

## Project in Action
### Tetris
https://github.com/user-attachments/assets/f174874e-ef37-4254-b2b2-bbba5a82e05a
### The Amazing Spider-Man 3
https://github.com/user-attachments/assets/51dd534f-54f2-4d6a-b859-eeb99d60185a


## How We Built It
We split the Game Boy into two halves that meet at the system bus. Ryan built the CPU, the I/O registers and the sound hardware, and Matt built the memory, the bus, the PPU and the video output. We worked from mostly from the Pan Docs and the VerilogBoy project (other sources listed in references), got help from Claude to write very thorough self-checking testbenches for each module in Vivado's simulator (xsim), and joined our parts through `gb_top.sv` once each one passed its tests. GenAI was used in this project to provide some starter coder and help with troubleshooting in certain files. These files contain an AI disclosure at the top to describe what GenAI was used for and while it did help rewrite certain sections of code, it did not complete the project for us, or completely write your repo's content for us.

### Ryan's work (`rtl/cpu/`, `rtl/io/`, `rtl/audio/`)

The first subsection I started to work on was the CPU. While I am not experienced with the SM83 architecture, I am very familiar with the WDC 65C02 microprocessor and have made an implementation of it in C++. That skillset that I learned from the 65C02 implementation project was very helpful in the SystemVerilog implementation of the SM83 CPU. I decided to work on the ALU first (`alu.sv`), then the register file (`regfile.sv`), and then the instruction decoder (`decoder.sv`).

The ALU is purely combinational, and one big `case` on the operation computes the 8-bit result and the new Z, N, H and C flags for every 8-bit operation. These operations include add and subtract (with or without carry), AND, OR, XOR, compare, increment and decrement, rotates, shifts, SWAP, bit operations (BIT, SET and RES), and the A-register operations DAA, CPL, SCF and CCF. Add and subtract are done 9 bits wide so the top bit becomes the carry, and the half-carry is worked out separately from the low 4 bits. DAA uses the N, H and C flags to pick a correction value (0x06, 0x60 or both) that turns A back into a valid BCD number after an add or subtract. DAA gave me a lot of trouble on my 65C02 implementation, but thankfully not on the SM83.

The register file holds the seven 8-bit registers (A, B, C, D, E, H and L), the flags, and the 16-bit SP and PC. It has separate 8-bit and 16-bit read and write ports, so the CPU can use B and C on their own or together as the pair BC, and an 8-bit write wins if both happen in the same clock. On reset the registers are loaded with the values the real boot ROM leaves behind, so games can start at 0x0100 without needing a boot ROM.

The decoder is purely combinational, and it splits each opcode into an x field (bits 7-6), a y field (bits 5-3) and a z field (bits 2-0). The x field picks one of four blocks where 0x40-0x7F are all `LD r,r` or `HALT`, 0x80-0xBF are ALU operations where y picks the operation and z picks the register, and in the other two blocks z picks a family of instructions while y picks the one inside it. The decoder outputs an instruction group plus everything the CPU needs to run it (ALU operation, source and destination registers, register pair, and branch condition), so `cpu.sv` never has to look at the opcode bits itself.

`cpu.sv` ties these together with a state machine that fetches, decodes and executes one instruction at a time, using one machine cycle per memory access which matches the instruction timing on the real SM83 CPU. Interrupt handling (`HALT`, `EI`/`DI`, and the jump to the interrupt vectors) was added once the interrupt controller existed in the I/O subsystem.

Next, I worked on the I/O implementation which involves the registers in FF00-FF7F that the CPU talks to. These registers include the interrupt controller (`interrupt_ctrl.sv`), the timer and divider (`timer.sv`), the serial port (`serial.sv`), and the joypad (`joypad.sv`). `io_misc.sv` collects all of them and makes the machine-cycle tick they count on. The board buttons and a USB keyboard (`ps2_rx.sv` and `ps2_keyboard.sv`, since the Nexys A7 passes a USB keyboard to the FPGA as PS/2) both feed the joypad. I also added OAM DMA (`oam_dma.sv`), which copies the sprite table into OAM by borrowing the bus on the clocks the CPU isn't using it, and helped connect the sprite engine and the window layer to the PPU with help from Matt. Later, I added the MBC3 real-time clock (`rtc.sv`) and the cartridge header decoding (`cart_config.sv`) to expand game support.

The timer is built around a 14-bit counter that goes up by one every machine cycle. DIV (FF04) is just the top 8 bits of that counter, so it counts at 16384 Hz, and writing to DIV clears the whole counter. TIMA (FF05) counts up on each falling edge of one counter bit, where TAC (FF07) bits 1-0 pick which bit (giving 4096, 262144, 65536 or 16384 Hz) and bit 2 turns the timer on or off. When TIMA overflows past 0xFF, it reloads from TMA (FF06) and raises the timer interrupt. While this doesn't sound super complicated when breaking it down like this, all of the acronyms and specific number values made this painful for me. Counting on a falling edge instead of a separate counter matches how the real hardware is wired, so clearing DIV or changing TAC can cause an extra TIMA count, just like on a real Game Boy.

The joypad is the P1 register (FF00) and its eight buttons are first passed through two flip-flops to synchronize them to the clock, since they come from switches, buttons and the keyboard. The Game Boy reads its buttons as a 2x4 grid where the game writes bits 5-4 to select the direction row or the action row or both (0 means selected), and then reads bits 3-0, where each bit is 0 if a button in a selected row is pressed. The joypad interrupt is raised whenever any of bits 3-0 changes from 1 to 0, which happens when a button in a selected row is pressed.

To check the CPU against a real Game Boy, `sim/tb_blargg.sv` runs Blargg's `cpu_instrs` test ROMs on the whole system in simulation. The test ROMs print their results through the serial port, so the testbench watches the serial output and reports PASSED or FAILED. `scripts/run_blargg.bat` runs one test or all eleven, and all 11 tests pass (`sim/blargg_summary.txt`). This was extremely helpful as this provided an additional way to confirm the implementation of the CPU and I/O subsystems without the use of AI assistance and was more thorough in its checks (generally).

Once I got the CPU and I/O subsystems done, Matt was still implementing his video code so I decided to take a shot at an audio implementation. The four sound channels follow Pan Docs for reference which include `apu_square.sv` (channels 1 and 2, with the volume envelope and channel 1's frequency sweep), `apu_wave.sv` (channel 3, which plays wave RAM) and `apu_noise.sv` (channel 4, a 15-bit LFSR). `apu.sv` is the top of the sound hardware and it decodes the sound register addresses (FF10-FF3F) and passes each write on to the right channel, and it holds the master registers NR50 (volume), NR51 (panning) and NR52 (power), where turning the power off clears the other registers. It also runs the frame sequencer, a counter that ticks every 8192 dots (512 Hz) and steps through 8 steps to time the length counters (256 Hz), the sweep (128 Hz) and the envelopes (64 Hz). Finally, it mixes the four 4-bit channel outputs by adding the ones NR51 sends to each side and multiplying each side by its NR50 volume, which gives left and right levels from 0 to 480.

`audio_pwm.sv` turns those levels into sound. It has a PWM output for the board's mono audio jack, and an output for a Pmod I2S DAC based on the Lab 5 siren code (`siren.sv`, `wail.sv`, `tone.sv` and `dac_if.sv`). Lab 5 was built as four separate modules:
- `siren.sv` runs a counter on a 50 MHz clock and uses its bits as the DAC's master clock (MCLK), bit clock (SCLK) and left/right clock (LRCK), along with load pulses for the left and right samples.
- `wail.sv` sweeps the pitch up and down between a low and a high limit.
- `tone.sv` turns the pitch into a 16-bit triangle wave by adding the pitch to a phase counter every sample.
- `dac_if.sv` is a 16-bit shift register that sends each sample to the DAC one bit at a time, MSB first.

Some of their lines were moved into `audio_pwm.sv` and marked with `// Taken from <file>` comments. Three changes were needed to make them fit this project:
1. The lab code runs parts of the design on slower clocks made from counter bits. This project uses only the 100 MHz clock, so those clocks were replaced with enable signals that pulse once at the same moment.
2. The lab ran at 50 MHz and this project runs at 100 MHz, so every counter bit was moved up by one to keep the DAC clocks and sample rate the same as in the lab.
3. Each channel's sample is now the APU's left or right level (0 to 480) scaled up to a 16-bit value, so the DAC plays the game in stereo. The siren is kept as a test tone: turning on `SW[6]` sends the siren to the DAC instead of the game, which is an easy way to check the DAC wiring without running a game.

The main challenge of the audio subsystem was verification and troubleshooting. I didn't think this subsystem would have been too difficult considering that the Lab 5 code did some of the heavy lifting, but getting it to actually sound like the Game Boy was difficult. It also isn't something that you can simply write a testbench for (specifically referring to verifying the sound from the FPGA board to a real Game Boy) and the Blargg tests don't cover audio, so there was a lot of synthesizing, implementing, and generating involved at my apartment while hooked up to my speakers. The audio implementation seems mostly sound (haha), but the pitch still sounds lower than how it should sound on real hardware.

### Matt's work (`rtl/bus/`, `rtl/ppu/`, `rtl/video/`)

I took the "B side" of the project, which was the memory, the video, and everything that gets pixels onto a monitor. I started with the bus because the CPU can't do anything without somewhere to read and write, then did the VGA output next so I could show something on the screen early, and then built the PPU.

The bus starts with `bus_decoder.sv`, which is purely combinational. It looks at the 16-bit address coming from the CPU and decides which part of the Game Boy memory map is being accessed: cartridge ROM (0x0000-0x7FFF), video RAM (0x8000-0x9FFF), cartridge RAM (0xA000-0xBFFF), work RAM (0xC000-0xDFFF) and its echo copy (0xE000-0xFDFF), OAM (0xFE00-0xFE9F), the I/O registers (0xFF00-0xFF7F), high RAM (0xFF80-0xFFFE), and the interrupt enable register (0xFFFF). `bus_system.sv` ties the decoder to the memories themselves: `cart_ram`, `cart_rom`, `vram`, `wram` and `hram`. All of these are block RAMs inside the FPGA, which is why the ROM and cartridge RAM size limits exist. Each one has its own testbench, and `tb_bus_system` writes and reads every region to make sure an access only ever reaches the memory it is supposed to.

For the VGA output, I started from Lab 6 using VGA_top and VGA_sync as references. VGA at 640x480 needs a 25 MHz pixel clock, but this project only uses the single 100 MHz clock, so I replaced the clock with an enable that pulses every fourth clock. The sync module counts pixels and lines to make the horizontal and vertical sync pulses and a "visible area" flag. Before any of the Game Boy was involved, I ran a test pattern on the Nexys A7 to prove the VGA wiring and timing were correct. Seeing it display correctly was a nice milestone, since the monitor confirmed everything was working.

The Game Boy screen is 160x144, which is much smaller than 640x480. The scaler (`scaler.sv`) makes every Game Boy pixel a 3x3 block, giving 480x432, and centers that image on the screen with a black border (80 pixels on the left and right, 24 on the top and bottom). Scaling by exactly 3 means no pixel is stretched unevenly. The picture is read out of a framebuffer (`framebuffer.sv`) that holds the 2-bit color of each of the 160x144 pixels in block RAM. The PPU writes to it as lines are drawn, and the VGA side reads from it at its own pace.

The PPU (`ppu.sv`) was the biggest piece. I built it in stages so that each one could be tested before adding the next. The first stage was only timing, registers, and interrupts. A Game Boy frame is 154 lines of 456 dots each, which is 70,224 dots in total. Lines 0-143 are visible, and lines 144-153 are VBlank. Each visible line goes through OAM scan (mode 2), drawing (mode 3), and HBlank (mode 0). The PPU keeps the LY line counter, the LCDC and STAT registers, and raises the VBlank and STAT interrupts at the right moments. I tested this by running the CPU against it in simulation (`tb_ppu` and `tb_gb_top_ppu`), where the CPU program waited for LY to reach 144 and checked the VBlank flag in IF.

The second stage was the background renderer, which fetches tile numbers from the tile map and tile data from VRAM, handles SCX and SCY scrolling and the two tile addressing modes picked by LCDC, and applies the BGP palette. After that, I added the window layer and the sprites, with Ryan's help connecting the sprite engine to the PPU. As mentioned earlier, each line is drawn all at once, which is why effects that change registers in the middle of a line are not reproduced. Doing it this way kept the renderer much simpler.

## Process Summary
This table is based on the `Written by:` line at the top of each RTL file.

| Area | Ryan | Matt | Both |
|---|---|---|---|
| CPU (`rtl/cpu/`) | `alu.sv` | | `cpu.sv`, `decoder.sv`, `regfile.sv` |
| I/O (`rtl/io/`) | `io_misc.sv`, `joypad.sv`, `serial.sv`, `ps2_rx.sv`, `ps2_keyboard.sv` | `io_router.sv`, `uart_rx.sv`, `uart_tx.sv` | `interrupt_ctrl.sv`, `timer.sv`, `oam_dma.sv`, `rom_loader.sv` |
| Sound (`rtl/audio/`) | `apu.sv`, `apu_square.sv`, `apu_wave.sv`, `apu_noise.sv`, `audio_pwm.sv` | | |
| Memory and bus (`rtl/bus/`) | `cart_config.sv`, `cart_mapper.sv`, `cart_ram.sv`, `oam.sv`, `rtc.sv` | `bus_decoder.sv`, `hram.sv`, `vram.sv`, `wram.sv` | `bus_system.sv`, `cart_rom.sv` |
| PPU (`rtl/ppu/`) | | `ppu.sv`, `sprite_engine.sv` | `bg_fetch.sv`, `ppu_render.sv` |
| Video (`rtl/video/`) | | `framebuffer.sv`, `scaler.sv`, `vga_timing.sv`, `vga_test_pattern.sv`, `vga_test_top.sv` | |
| Top level | | | `gb_top.sv`, `gb_pkg.sv` |
| Testing and scripts | Blargg test setup (`tb_blargg.sv`, `run_blargg.bat`), register file, I/O, sound, cartridge and DMA testbenches | ALU, CPU, bus, PPU and video testbenches, `create_project.tcl`, `rom2mem.py`, `loadgame.ps1` | |

### Problems we ran into

#### Incorrect half carry flag behavior in ALU (Ryan)
The half carry flag (H) is set when an add carries out of bit 3 into bit 4, or when a subtract has to borrow from bit 4. ADC and SBC also add or subtract the carry flag, so the carry has to be included when working out the half carry, not just in the final result. My first version of the ALU computed H using only the low 4 bits of the two operands and left out the carry flag. The 8-bit result was still correct, but H was wrong whenever the extra carry was what pushed the low 4 bits over the edge. For example, ADC with A = 0x0E, B = 0x01 and C = 1 gives 0x10, which should set H, but the ALU left it clear because 0xE + 0x1 on its own doesn't carry.

This ended up getting caught by the ALU testbench (`sim/tb_alu.sv`). After troubleshooting the failures with GenAI, the fix was to add the carry flag into the 4-bit half carry calculation for ADC and SBC, the same way it's added into the full 8-bit sum. In `alu.sv`, H is now `(a[3:0] + b[3:0] + carry) > 15` for adds and `a[3:0] < (b[3:0] + carry)` for subtracts, where `carry` is the carry flag for ADC and SBC and 0 for ADD, SUB and CP. After the fix, the ALU testbench passed, and when the rest of the CPU and I/O subsystems were implemented, I also ran all 11 of Blargg's `cpu_instrs` tests.

#### Mismatching instructions in decoder implementation (Ryan)
The decoder has to match all 256 opcodes and 256 CB-prefixed opcodes, to the right instruction group, operation, registers and condition. The first time around, a number of opcodes were matched up incorrectly. The SM83 encoding has several spots where this is easy to get screwed up. One example is the register code 6 means the memory at (HL) instead of a register, however 0x76 is `HALT` even though it sits in the middle of the `LD r,r` block. Another example is that the same 2-bit field means SP in most 16-bit instructions but AF in `PUSH` and `POP`, and a single bit is often all that separates two instructions, like `INC rr` and `DEC rr`.

These mistakes were hard to find because a wrong match doesn't cause an error. The CPU just runs a different instruction, or the right instruction on the wrong register, and the problem only shows up later as a wrong value in a register or in memory. The CPU testbench (`sim/tb_cpu.sv`) runs short programs and checks the registers and memory afterwards, so each failure had to be traced back from the wrong value to the instruction that caused it, and then to the decoder case that matched it.

To fix them, I went through the decoder one block at a time and compared each case against the opcode table (gbdev.io's `gb-opcodes`), using the x, y and z fields to check that whole groups of opcodes were handled the same way instead of checking one opcode at a time. I still ended up not catching all of them, so I also had GenAI help me troubleshoot this. It took a lot of fixes before the CPU testbench came back clean, and once the rest of the system was working, Blargg's `cpu_instrs` tests were used to confirm that every instruction was decoded correctly.


#### Fitting the Lab 5 siren into a single-clock design (Ryan)
The Lab 5 siren code (`siren.sv`, `wail.sv`, `tone.sv` and `dac_if.sv`) was written for a 50 MHz clock, and it ran parts of the design on their own slower clocks. `wail` and `tone` were clocked by counter bits, and `dac_if` shifted on the falling edge of SCLK. The Game Boy design runs everything from a single 100 MHz clock, so the lab code couldn't be copied in its original form.

This came up while moving the lab code into `audio_pwm.sv`. Comparing the lab's counter bits against the 100 MHz clock showed that every DAC clock would come out at double its intended frequency, and the `posedge`/`negedge` blocks on counter bits stood out because nothing else in the project uses a clock other than `CLK100MHZ`.

Every counter bit was moved up by one (MCLK from `tcount[2]`, SCLK from `tcount[5]` and LRCK from `tcount[10]`), which keeps the lab's 12.5 MHz MCLK, 1.56 MHz SCLK and 48.8 kHz sample rate. Each derived clock was replaced with an enable signal that pulses for one 100 MHz clock at the same moment the old clock edge happened, so all of the siren and DAC logic now runs on `CLK100MHZ`. `sim/tb_audio_pwm.sv` checks the result by measuring the DAC clock periods, confirms SDIN only changes on SCLK's falling edge, decodes the left and right samples sent to the DAC, and follows the siren's pitch sweep.

#### Fitting the Game Boy's clock into a 100 MHz design (Matt)
The Game Boy runs on a 4,194,304 Hz clock, and the Nexys A7 only has a 100 MHz clock. Dividing one by the other gives about 23.84, which is not a whole number, so there is no way to make an exact Game Boy clock from the board clock using a normal clock divider. Because everything in this project runs on `CLK100MHZ` with clock enables, the timing of the CPU, the PPU, the timer and the sound all depend on how this ratio is handled.

In `gb_top.sv` a single counter (`ce_cnt`) counts from 0 to `CE_DIV - 1` and creates both enables. With `CE_DIV = 48`, `dot_ce` pulses twice per count (at 23 and 47), which makes one Game Boy dot every 24 board clocks, and `cpu_ce` pulses once per count. Rounding 23.84 to 24 was the closest whole number. A divider of 23 would run about 3.7% fast, while 24 runs about 0.66% slow. Another option could have been to actively change between 23 and 24 to try to average out the exact ratio.

This makes everything run about 0.66% slower than a real Game Boy. A frame takes about 16.85 ms instead of 16.74 ms (59.3 Hz instead of 59.7 Hz), Since the CPU, the PPU, the timer and the audio frame sequencer all count from the same enables, they stay in sync with each other, so a game sees the same relative timing it would on real hardware, only slightly slower.

`CE_DIV` is a parameter, so simulations can use a smaller value to run faster while keeping the same ratio of CPU to dot rate. The board build leaves it at 48.

#### Block RAM reads arrive one clock late (Matt)
The memories in the Game Boy (ROM, video RAM, work RAM, OAM and high RAM) are all block RAMs in the FPGA, and a block RAM returns its data one clock after it is given the address. The CPU holds an address in cycle N and expects the data by cycle N+1. This is the timing rule written at the top of `bus_system.sv`: reads take one clock cycle, and every device on the bus has to follow it.

The memories inside `bus_system.sv` follow this rule on their own because a block RAM registers its output. The hard part was the devices outside the module. `io_rdata` and `ie_rdata` come from Ryan's I/O blocks, and if either one is a combinational read of its address, it returns the data for the address on the current clock, while the bus decoder is still selecting the device from the previous clock. The CPU then gets the wrong byte, and no error is raised. The fix was a rule instead of a patch. The timing rule is written in the header of `bus_system.sv`, and both `io_rdata` and `ie_rdata` are marked "must be registered" on the ports. The I/O side registers its read data, so it lines up with the address from the previous clock, the same as the block RAMs. `tb_bus_system` checks that every region returns the correct byte one clock after the read.
