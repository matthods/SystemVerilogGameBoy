// tb_gb_top_sound.sv
// Whole-system sound test: a program on the CPU sets up channel 1 through the
// I/O registers, reads some sound registers back, and the testbench measures
// the AUD_PWM pin the board's amplifier would get.
//
// THE PROGRAM (hand assembled, loaded into the ROM at 0x0100):
//   NR52 = 80 (power), NR50 = 77, NR51 = 11 (channel 1 to both sides)
//   NR11 = 80 (50 % duty), NR12 = F0 (volume 15), NR13/NR14 = freq 7C0 + trigger
//   C000 <- NR52 (expect F1: power + channel 1 playing)
//   C001 <- NR11 (expect BF: duty reads back, length does not)
//   wave RAM FF30 <- 5A, C002 <- FF30 (expect 5A)
//   then loops forever at 0x012F
//
// THE TONE: a 50 % square wave, one step every 256 dots = 2048 clocks at
// CE_DIV = 16, so a whole wave every 16384 clocks. The level while high is
// 15 * 8 = 120, scaled by the volume switches SW[5:4]:
//   00 -> 120 / 4 = 30,  10 -> 120,  11 -> 0
// AUD_PWM is high `level` clocks out of every 512 while the wave is high.
// Over 4 whole waves (65536 clocks): 4 * 8192 * level / 512 high clocks.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv <rtl files, as in scripts/run_blargg.bat> tb_gb_top_sound.sv
//   xelab tb_gb_top_sound -s tb_gb_top_sound_sim
//   xsim tb_gb_top_sound_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_gb_top_sound;

    logic        clk    = 1'b0;
    logic        resetn = 1'b0;
    logic [15:0] sw     = 16'h0000;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;
    logic        aud_pwm, aud_sd;
    logic        dac_mclk, dac_lrck, dac_sclk, dac_sdin;   // the Pmod DAC pins

    always #5 clk = ~clk;

    gb_top #(
        .ROM_INIT_FILE  ("no_rom_file.mem"),
        .VRAM_INIT_FILE (""),
        .CE_DIV         (16)
    ) dut (
        .CLK100MHZ  (clk),
        .CPU_RESETN (resetn),
        .SW         (sw),
        .BTNU       (1'b0),
        .BTND       (1'b0),
        .BTNL       (1'b0),
        .BTNR       (1'b0),
        .BTNC       (1'b0),
        .PS2_CLK    (1'b1),
        .PS2_DATA   (1'b1),
        .UART_TXD_IN (1'b1),      // serial cable idle (no game being loaded)
        .LED        (led),
        .VGA_R      (vga_r),
        .VGA_G      (vga_g),
        .VGA_B      (vga_b),
        .VGA_HS     (vga_hs),
        .VGA_VS     (vga_vs),
        .AUD_PWM    (aud_pwm),
        .AUD_SD     (aud_sd),
        .DAC_MCLK   (dac_mclk),
        .DAC_LRCK   (dac_lrck),
        .DAC_SCLK   (dac_sclk),
        .DAC_SDIN   (dac_sdin)
    );

    // ---------------- The program ----------------
    localparam logic [15:0] DONE_PC = 16'h012F;

    logic [7:0] program_code [$] = '{
        8'h3E, 8'h80,               // 0100 ld a,$80
        8'hE0, 8'h26,               // 0102 ldh ($26),a     NR52: sound on
        8'h3E, 8'h77,               // 0104 ld a,$77
        8'hE0, 8'h24,               // 0106 ldh ($24),a     NR50
        8'h3E, 8'h11,               // 0108 ld a,$11
        8'hE0, 8'h25,               // 010A ldh ($25),a     NR51
        8'h3E, 8'h80,               // 010C ld a,$80
        8'hE0, 8'h11,               // 010E ldh ($11),a     NR11: 50 % duty
        8'h3E, 8'hF0,               // 0110 ld a,$F0
        8'hE0, 8'h12,               // 0112 ldh ($12),a     NR12: volume 15
        8'h3E, 8'hC0,               // 0114 ld a,$C0
        8'hE0, 8'h13,               // 0116 ldh ($13),a     NR13: frequency low
        8'h3E, 8'h87,               // 0118 ld a,$87
        8'hE0, 8'h14,               // 011A ldh ($14),a     NR14: trigger, frequency high 7
        8'hF0, 8'h26,               // 011C ldh a,($26)     read NR52
        8'hEA, 8'h00, 8'hC0,        // 011E ld ($C000),a
        8'hF0, 8'h11,               // 0121 ldh a,($11)     read NR11
        8'hEA, 8'h01, 8'hC0,        // 0123 ld ($C001),a
        8'h3E, 8'h5A,               // 0126 ld a,$5A
        8'hE0, 8'h30,               // 0128 ldh ($30),a     wave RAM
        8'hF0, 8'h30,               // 012A ldh a,($30)
        8'hEA, 8'h02, 8'hC0,        // 012C ld ($C002),a
        8'h18, 8'hFE                // 012F jr $012F
    };

    initial begin
        #1;
        for (int i = 0; i < 32768; i++) dut.u_bus.rom.mem[i] = 8'h00;
        foreach (program_code[i]) dut.u_bus.rom.mem[16'h0100 + i] = program_code[i];
    end

    // ---------------- Checks ----------------
    int tests = 0, errors = 0;
    bit reached_end = 0;

    always @(posedge clk) if (led == DONE_PC) reached_end = 1;

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-44s got=%0d (%0h) exp=%0d (%0h)", what, got, got, exp, exp);
        end
    endtask

    // Count the clocks AUD_PWM is high over n clocks
    int pwm_high;
    task automatic count_pwm(input int n);
        pwm_high = 0;
        for (int i = 0; i < n; i++) begin
            @(posedge clk);
            if (aud_pwm) pwm_high++;
        end
    endtask

    // 4 whole waves of high clocks at a given level, allowing +-4 % for the
    // PWM period not lining up with the wave edges
    task automatic check_pwm(input string what, input int level);
        int exp, slack;
        count_pwm(4 * 16384);
        exp   = 4 * 8192 * level / 512;
        slack = exp / 25 + 8;
        tests++;
        if (pwm_high < exp - slack || pwm_high > exp + slack) begin
            errors++;
            $display("FAIL %-44s PWM high %0d clocks, expected about %0d", what, pwm_high, exp);
        end
    endtask

    // ---------------- The Pmod DAC ----------------
    // The testbench plays the part of the DAC: SDIN is sampled on every rising edge
    // of SCLK, and a word is complete at the first rising edge after LRCK changes
    // (I2S: the last bit comes one SCLK after LRCK). Every word the program makes is
    // the square wave's level * 64: 0 while the wave is low, level * 64 while high.
    // The program sends channel 1 to both sides, so left and right behave the same.
    logic        dac_first = 1'b0;
    logic [15:0] dac_acc   = 16'h0000;
    logic [15:0] dac_nxt;
    int          dac_exp_l = 0;          // the high level of each side, as a word
    int          dac_exp_r = 0;
    int          dac_max_l = 0, dac_max_r = 0;
    int          dac_bad   = 0;          // words that are neither 0 nor the high level
    int          dac_zero  = 0;          // words at 0 (the wave is low)
    int          dac_words = 0;

    always @(dac_lrck) dac_first = 1'b1;

    always @(posedge dac_sclk) begin
        dac_nxt = {dac_acc[14:0], dac_sdin};
        if (dac_first) begin
            dac_first = 1'b0;
            dac_words++;
            if ($signed(dac_nxt) == 0) dac_zero++;
            if (dac_lrck) begin                       // LRCK just rose: the LEFT word is complete
                if ($signed(dac_nxt) !== 0 && $signed(dac_nxt) !== dac_exp_l) dac_bad++;
                if ($signed(dac_nxt) > dac_max_l) dac_max_l = $signed(dac_nxt);
            end else begin
                if ($signed(dac_nxt) !== 0 && $signed(dac_nxt) !== dac_exp_r) dac_bad++;
                if ($signed(dac_nxt) > dac_max_r) dac_max_r = $signed(dac_nxt);
            end
        end
        dac_acc = dac_nxt;
    end

    // Words for 4 whole waves (65,536 clocks) after a short settle, with the level each
    // side should reach (0 = that side is silent)
    task automatic check_dac_lr(input string what, input int level_l, input int level_r);
        repeat (2 * 2048) @(posedge clk);
        dac_exp_l = level_l * 64;
        dac_exp_r = level_r * 64;
        dac_max_l = 0;  dac_max_r = 0;  dac_bad = 0;  dac_zero = 0;  dac_words = 0;
        repeat (4 * 16384) @(posedge clk);
        check({what, ": left words reach level * 64"},  dac_max_l, dac_exp_l);
        check({what, ": right words reach level * 64"}, dac_max_r, dac_exp_r);
        check({what, ": no other word values"},         dac_bad,   0);
        check({what, ": enough words were seen"},       dac_words > 60, 1);
    endtask

    // Both sides at the same level (the program sends channel 1 to both)
    task automatic check_dac(input string what, input int level);
        check_dac_lr(what, level, level);
        if (level != 0) check({what, ": the wave's low half is 0"}, dac_zero > 10, 1);
    endtask

    initial begin
        repeat (10) @(posedge clk);
        resetn = 1'b1;

        fork
            wait (reached_end);
            repeat (2_000_000) @(posedge clk);
        join_any
        disable fork;
        repeat (200) @(posedge clk);              // the PC reaches the loop before the last store finishes
        check("program reached the final loop", reached_end, 1);
        check("AUD_SD enables the amplifier", aud_sd, 1);

        check("NR52 read by the CPU: power + channel 1", dut.u_bus.wram_i.mem[13'h0000], 8'hF1);
        check("NR11 read by the CPU: duty only",         dut.u_bus.wram_i.mem[13'h0001], 8'hBF);
        check("wave RAM written and read by the CPU",    dut.u_bus.wram_i.mem[13'h0002], 8'h5A);

        repeat (20000) @(posedge clk);            // settle, then measure
        check_pwm("volume 00 (quarter): level 30", 30);
        check_dac("DAC volume 00 (quarter)", 30);

        sw = 16'h0010;                            // SW[5:4] = 01: half
        repeat (1000) @(posedge clk);
        check_pwm("volume 01 (half):    level 60", 60);
        check_dac("DAC volume 01 (half)", 60);

        sw = 16'h0020;                            // SW[5:4] = 10: full
        repeat (1000) @(posedge clk);
        check_pwm("volume 10 (full):    level 120", 120);
        check_dac("DAC volume 10 (full)", 120);

        // Panning: the program sends channel 1 to both sides. Change NR51 inside the
        // APU to send it to one side only, and the other DAC channel must go silent.
        dut.u_io.u_apu.nr51 = 8'h10;                // channel 1 to the left only
        check_dac_lr("DAC left only", 120, 0);
        dut.u_io.u_apu.nr51 = 8'h01;                // channel 1 to the right only
        check_dac_lr("DAC right only", 0, 120);
        dut.u_io.u_apu.nr51 = 8'h11;                // both sides again

        sw = 16'h0030;                            // SW[5:4] = 11: off
        repeat (1000) @(posedge clk);
        check_pwm("volume 11 (off):     level 0", 0);
        check_dac("DAC volume 11 (off)", 0);

        $display("tb_gb_top_sound: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
