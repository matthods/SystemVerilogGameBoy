// tb_apu.sv
// Self-checking testbench for rtl/audio/apu.sv (and the four channels in it).
//
// dot_ce is held at 1, so the sound clock is the simulation clock: one
// "dot" per clock, 8192 clocks per frame-sequencer step.
//
// Frame sequencer timing used below: power-cycling the APU (NR52 = 0, then
// 80) starts it from step 0. A length tick comes every 16384 clocks starting
// at 8192 (steps 0,2,4,6), a sweep tick at 24576 and 57344 (steps 2 and 6),
// and an envelope tick every 65536 clocks starting at 65536 (step 7).
//
// What it tests:
//   1. Reset state and register read masks (unused bits read 1)
//   2. Power off: registers cleared and locked, wave RAM kept
//   3. Channel 1 and 2 tones: frequency and all four duty cycles
//   4. Length counter (and trigger with the counter at 0)
//   5. Volume envelope (up, down, clamping)
//   6. Frequency sweep (add, subtract, overflow disables)
//   7. Wave channel: samples, volume shift, DAC off
//   8. Noise channel: LFSR sequence in 15-bit and 7-bit mode
//   9. Mixer: panning, master volume, sum of channels
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/audio/*.sv tb_apu.sv
//   xelab tb_apu -s tb_apu_sim
//   xsim tb_apu_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_apu;

    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic [6:0] io_addr  = 7'd0;
    logic       io_we    = 1'b0;
    logic [7:0] io_wdata = 8'h00;
    logic [7:0] io_rdata;
    logic [8:0] sample;
    logic [8:0] sample_l, sample_r;
    logic [3:0] ch_on;

    always #5 clk = ~clk;

    apu dut (
        .clk      (clk),
        .rst      (rst),
        .dot_ce   (1'b1),
        .io_addr  (io_addr),
        .io_we    (io_we),
        .io_wdata (io_wdata),
        .io_rdata (io_rdata),
        .sample   (sample),
        .sample_l (sample_l),
        .sample_r (sample_r),
        .ch_on    (ch_on)
    );

    // ---------------- Helpers ----------------
    int tests = 0, errors = 0;

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-46s got=%0d (%0h) exp=%0d (%0h)", what, got, got, exp, exp);
        end
    endtask

    // Write register FF00 + a (a = the low byte)
    task automatic wr(input logic [7:0] a, input logic [7:0] d);
        io_addr = a[6:0]; io_wdata = d; io_we = 1'b1;
        @(posedge clk); #1;
        io_we = 1'b0;
    endtask

    // Read: the data is valid one clock after the address
    task automatic rd(input logic [7:0] a, output logic [7:0] d);
        io_addr = a[6:0];
        @(posedge clk); #1;
        d = io_rdata;
    endtask

    task automatic expect_rd(input string what, input logic [7:0] a, input logic [7:0] exp);
        logic [7:0] d;
        rd(a, d);
        check(what, d, exp);
    endtask

    task automatic run(input int n);
        repeat (n) @(posedge clk);
        #1;
    endtask

    // Switch the sound off and on: every register back to 0, frame sequencer to step 0
    task automatic power_cycle();
        wr(8'h26, 8'h00);
        run(2);
        wr(8'h26, 8'h80);
    endtask

    // Watch `sample` for n clocks: how many clocks at each level, how many rising edges
    int high_clks, edges, hi_seen, other_seen;
    task automatic measure(input int n, input int hi);
        logic [8:0] prev;
        high_clks = 0; edges = 0; hi_seen = 0; other_seen = 0;
        prev = sample;
        for (int i = 0; i < n; i++) begin
            @(posedge clk); #1;
            if (sample == hi) begin high_clks++; hi_seen++; end
            else if (sample != 0) other_seen++;
            if (sample != 0 && prev == 0) edges++;
            prev = sample;
        end
    endtask

    // Start channel 1 or 2 playing a tone: full volume, no envelope
    // freq = 0x7C0 -> a step every (2048-1984)*4 = 256 clocks, a wave every 2048
    task automatic tone1(input logic [7:0] duty_len);
        wr(8'h11, duty_len);
        wr(8'h12, 8'hF0);
        wr(8'h13, 8'hC0);
        wr(8'h14, 8'h87);
    endtask

    task automatic tone2(input logic [7:0] duty_len);
        wr(8'h16, duty_len);
        wr(8'h17, 8'hF0);
        wr(8'h18, 8'hC0);
        wr(8'h19, 8'h87);
    endtask

    // ---------------- Tests ----------------
    logic [7:0] d;

    initial begin
        repeat (3) @(posedge clk);
        #1 rst = 1'b0;

        // ===== 1. Reset state and read masks =====
        $display("TEST 1: reset state and read masks");
        expect_rd("NR52 after reset (power on, no channel)", 8'h26, 8'hF0);
        expect_rd("NR50 after reset",                        8'h24, 8'h77);
        expect_rd("NR51 after reset",                        8'h25, 8'hF3);
        expect_rd("NR10 reads with bit 7 = 1",               8'h10, 8'h80);
        expect_rd("NR11 reads duty only",                    8'h11, 8'h3F);
        expect_rd("NR13 is write only",                      8'h13, 8'hFF);
        expect_rd("NR14 reads length enable only",           8'h14, 8'hBF);
        expect_rd("NR20 does not exist",                     8'h15, 8'hFF);
        expect_rd("NR30 reads DAC bit only",                 8'h1A, 8'h7F);
        expect_rd("NR32 reads level only",                   8'h1C, 8'h9F);
        expect_rd("FF1F does not exist",                     8'h1F, 8'hFF);
        expect_rd("NR41 is write only",                      8'h20, 8'hFF);
        expect_rd("NR44 reads length enable only",           8'h23, 8'hBF);
        expect_rd("FF27 does not exist",                     8'h27, 8'hFF);
        expect_rd("FF2F does not exist",                     8'h2F, 8'hFF);

        wr(8'h12, 8'hA5);  expect_rd("NR12 write/read",   8'h12, 8'hA5);
        wr(8'h10, 8'h7F);  expect_rd("NR10 write/read",   8'h10, 8'hFF);
        wr(8'h10, 8'h15);  expect_rd("NR10 write/read 2", 8'h10, 8'h95);
        wr(8'h11, 8'hC0);  expect_rd("NR11 duty read",    8'h11, 8'hFF);
        wr(8'h14, 8'h40);  expect_rd("NR14 length enable",8'h14, 8'hFF);
        wr(8'h1C, 8'h40);  expect_rd("NR32 level read",   8'h1C, 8'hDF);
        wr(8'h22, 8'hA9);  expect_rd("NR43 write/read",   8'h22, 8'hA9);
        wr(8'h24, 8'h5B);  expect_rd("NR50 write/read",   8'h24, 8'h5B);
        wr(8'h25, 8'h81);  expect_rd("NR51 write/read",   8'h25, 8'h81);

        // ===== 2. Power off =====
        $display("TEST 2: power off");
        wr(8'h30, 8'hAB);
        wr(8'h26, 8'h00);
        expect_rd("NR52 power off reads 70",     8'h26, 8'h70);
        expect_rd("NR12 cleared by power off",   8'h12, 8'h00);
        expect_rd("NR50 cleared by power off",   8'h24, 8'h00);
        expect_rd("NR51 cleared by power off",   8'h25, 8'h00);
        wr(8'h12, 8'hFF);
        expect_rd("NR12 write ignored while off",8'h12, 8'h00);
        wr(8'h24, 8'hFF);
        expect_rd("NR50 write ignored while off",8'h24, 8'h00);
        expect_rd("wave RAM kept through power off", 8'h30, 8'hAB);
        wr(8'h31, 8'hCD);
        expect_rd("wave RAM writable while off", 8'h31, 8'hCD);
        wr(8'h26, 8'h80);
        expect_rd("NR52 power back on",          8'h26, 8'hF0);
        expect_rd("NR12 still 0 after power on", 8'h12, 8'h00);
        expect_rd("wave RAM kept after power on",8'h31, 8'hCD);

        // ===== 3. Tones =====
        $display("TEST 3: channel 1 and 2 tones");
        wr(8'h24, 8'h77);
        wr(8'h25, 8'h11);                        // channel 1 to both sides
        tone1(8'h80);                            // duty 2 = 50 %
        expect_rd("NR52: channel 1 playing", 8'h26, 8'hF1);
        run(100);
        measure(8 * 2048, 120);                  // 8 whole waves; high = 15 * 8
        check("ch1 50 %: clocks high",   high_clks, 4 * 256 * 8);
        check("ch1 50 %: rising edges",  edges, 8);
        check("ch1 50 %: only 0 and 120", other_seen, 0);

        tone1(8'h00);  run(50);  measure(4 * 2048, 120);
        check("ch1 12.5 %: clocks high", high_clks, 1 * 256 * 4);
        tone1(8'h40);  run(50);  measure(4 * 2048, 120);
        check("ch1 25 %: clocks high",   high_clks, 2 * 256 * 4);
        tone1(8'hC0);  run(50);  measure(4 * 2048, 120);
        check("ch1 75 %: clocks high",   high_clks, 6 * 256 * 4);

        // A higher frequency: 0x7E0 -> a step every 128 clocks
        wr(8'h13, 8'hE0);  wr(8'h14, 8'h87);  run(50);
        measure(8 * 1024, 120);
        check("ch1 double frequency: rising edges", edges, 8);

        // Channel 2 (no sweep unit; NR20 at FF15 does nothing)
        wr(8'h15, 8'hFF);
        expect_rd("NR20 write ignored", 8'h15, 8'hFF);
        wr(8'h25, 8'h22);                        // channel 2 only
        wr(8'h12, 8'h00);                        // channel 1 DAC off (silent, also off in NR52)
        tone2(8'h80);
        expect_rd("NR52: channels 2 playing", 8'h26, 8'hF2);
        run(100);
        measure(8 * 2048, 120);
        check("ch2 50 %: clocks high",   high_clks, 4 * 256 * 8);
        check("ch2 50 %: rising edges",  edges, 8);
        expect_rd("NR22 read",  8'h17, 8'hF0);
        expect_rd("NR21 read",  8'h16, 8'hBF);

        // ===== 4. Length =====
        $display("TEST 4: length counter");
        power_cycle();
        wr(8'h24, 8'h77);  wr(8'h25, 8'h11);
        tone1(8'h80);                            // length load 0 -> 64 on trigger, but disabled
        wr(8'h11, 8'hBF);                        // duty 2, length load 63 -> counts 1
        wr(8'h14, 8'hC7);                        // trigger with length enable
        run(100);
        expect_rd("length 1: playing at the start",  8'h26, 8'hF1);
        run(8192 + 100);                         // the first length tick is at 8192
        expect_rd("length 1: stopped by the first tick", 8'h26, 8'hF0);

        // 3 length ticks: counts 3 -> after ticks at 8192, 24576, 40960
        power_cycle();
        wr(8'h24, 8'h77);  wr(8'h25, 8'h11);
        wr(8'h12, 8'hF0);  wr(8'h13, 8'hC0);
        wr(8'h11, 8'hBD);                        // length 61 -> counts 3
        wr(8'h14, 8'hC7);
        run(8192 + 100);
        expect_rd("length 3: still on after 1 tick", 8'h26, 8'hF1);
        run(16384);
        expect_rd("length 3: still on after 2 ticks",8'h26, 8'hF1);
        run(16384);
        expect_rd("length 3: off after 3 ticks",     8'h26, 8'hF0);

        // Retrigger with the counter at 0: reloads 64 and plays again
        wr(8'h14, 8'hC7);
        expect_rd("retrigger after expiry plays",    8'h26, 8'hF1);
        check("retrigger after expiry reloads 64",   dut.u_ch1.len_cnt, 64);

        // Length not enabled: no stopping
        power_cycle();
        wr(8'h12, 8'hF0);  wr(8'h13, 8'hC0);
        wr(8'h11, 8'hBF);                        // counts 1
        wr(8'h14, 8'h87);                        // trigger, length NOT enabled
        run(30000);
        expect_rd("length disabled: keeps playing",  8'h26, 8'hF1);

        // DAC off (NR12 top 5 bits 0) stops the channel
        wr(8'h12, 8'h07);
        expect_rd("DAC off stops the channel",       8'h26, 8'hF0);
        wr(8'h14, 8'h87);
        expect_rd("no trigger with the DAC off",     8'h26, 8'hF0);

        // ===== 5. Envelope =====
        $display("TEST 5: envelope");
        power_cycle();
        wr(8'h24, 8'h77);  wr(8'h25, 8'h11);
        wr(8'h12, 8'hF1);  wr(8'h13, 8'hC0);  wr(8'h11, 8'h80);
        wr(8'h14, 8'h87);                        // volume 15, down, pace 1
        run(65536 - 100);
        check("env down: before the first tick",    dut.u_ch1.vol, 15);
        run(200);
        check("env down: after tick 1",             dut.u_ch1.vol, 14);
        run(2 * 65536);
        check("env down: after tick 3",             dut.u_ch1.vol, 12);
        measure(2048, 96);                          // 12 * 8
        check("env down: output level 12 * 8",      other_seen, 0);
        check("env down: high clocks at level 96",  high_clks, 4 * 256);

        power_cycle();                             // up, pace 2, start 5
        wr(8'h24, 8'h77);  wr(8'h25, 8'h11);
        wr(8'h12, 8'h5A);  wr(8'h13, 8'hC0);  wr(8'h11, 8'h80);
        wr(8'h14, 8'h87);
        run(3 * 65536 + 100);                      // ticks 1-3: one step (at tick 2)
        check("env up pace 2: after 3 ticks",       dut.u_ch1.vol, 6);
        run(2 * 65536);                            // ticks 4,5: tick 4 steps
        check("env up pace 2: after 5 ticks",       dut.u_ch1.vol, 7);

        power_cycle();                             // clamping at 15 and 0
        wr(8'h12, 8'hE9);  wr(8'h13, 8'hC0);  wr(8'h14, 8'h87);   // up from 14, pace 1
        run(4 * 65536 + 100);
        check("env up: stops at 15",                dut.u_ch1.vol, 15);
        power_cycle();
        wr(8'h12, 8'h11);  wr(8'h13, 8'hC0);  wr(8'h14, 8'h87);   // down from 1, pace 1
        run(4 * 65536 + 100);
        check("env down: stops at 0",               dut.u_ch1.vol, 0);
        expect_rd("env at 0 does not stop the channel", 8'h26, 8'hF1);

        power_cycle();                             // pace 0: no envelope
        wr(8'h12, 8'h90);  wr(8'h13, 8'hC0);  wr(8'h14, 8'h87);
        run(3 * 65536);
        check("env pace 0: volume stays",           dut.u_ch1.vol, 9);

        // ===== 6. Sweep =====
        $display("TEST 6: frequency sweep");
        power_cycle();
        wr(8'h10, 8'h11);                          // pace 1, add, shift 1
        wr(8'h12, 8'hF0);  wr(8'h13, 8'h00);  wr(8'h14, 8'h82);   // freq 0x200
        run(100);
        check("sweep add: start frequency",         dut.u_ch1.freq, 16'h0200);
        run(24576 - 100 + 100);                    // sweep tick at step 2
        check("sweep add: after tick 1",            dut.u_ch1.freq, 16'h0300);
        run(57344 - 24576);                        // step 6
        check("sweep add: after tick 2",            dut.u_ch1.freq, 16'h0480);
        expect_rd("sweep add: channel still on",    8'h26, 8'hF1);
        run(57344 - 24576);                        // 0x480 + 0x240 = 0x6C0 and 0x6C0 + 0x360 overflows
        expect_rd("sweep add: overflow stops the channel", 8'h26, 8'hF0);

        power_cycle();                             // subtract
        wr(8'h10, 8'h19);                          // pace 1, subtract, shift 1
        wr(8'h12, 8'hF0);  wr(8'h13, 8'h00);  wr(8'h14, 8'h84);   // freq 0x400
        run(24576 + 100);
        check("sweep sub: after tick 1",            dut.u_ch1.freq, 16'h0200);
        run(57344 - 24576);
        check("sweep sub: after tick 2",            dut.u_ch1.freq, 16'h0100);
        expect_rd("sweep sub: still playing",       8'h26, 8'hF1);

        power_cycle();                             // overflow checked at trigger
        wr(8'h10, 8'h11);
        wr(8'h12, 8'hF0);  wr(8'h13, 8'h00);  wr(8'h14, 8'h86);   // 0x600 + 0x300 > 0x7FF
        expect_rd("sweep: trigger overflow disables", 8'h26, 8'hF0);

        power_cycle();                             // pace 0: no sweep
        wr(8'h10, 8'h01);                          // pace 0, shift 1
        wr(8'h12, 8'hF0);  wr(8'h13, 8'h00);  wr(8'h14, 8'h82);
        run(70000);
        check("sweep pace 0: frequency unchanged",  dut.u_ch1.freq, 16'h0200);

        power_cycle();                             // pace 2: every second sweep tick
        wr(8'h10, 8'h21);
        wr(8'h12, 8'hF0);  wr(8'h13, 8'h00);  wr(8'h14, 8'h82);
        run(24576 + 100);
        check("sweep pace 2: nothing at tick 1",    dut.u_ch1.freq, 16'h0200);
        run(57344 - 24576);
        check("sweep pace 2: changes at tick 2",    dut.u_ch1.freq, 16'h0300);

        // ===== 7. Wave channel =====
        $display("TEST 7: wave channel");
        power_cycle();
        for (int i = 0; i < 16; i++) wr(8'h30 + i[7:0], {4'(2 * i), 4'(2 * i + 1)});
        for (int i = 0; i < 16; i++)
            expect_rd($sformatf("wave RAM byte %0d", i), 8'h30 + i[7:0], {4'(2 * i), 4'(2 * i + 1)});
        wr(8'h24, 8'h77);  wr(8'h25, 8'h44);       // channel 3 to both sides
        wr(8'h1A, 8'h80);                          // DAC on
        wr(8'h1C, 8'h20);                          // volume 100 %
        wr(8'h1D, 8'hF8);  wr(8'h1E, 8'h87);       // freq 0x7F8: a sample every 16 clocks
        expect_rd("NR52: channel 3 playing", 8'h26, 8'hF4);
        run(8);                                    // now in the middle of sample 0
        for (int k = 0; k < 64; k++) begin
            check($sformatf("wave sample %0d", k), sample, (k % 16) * 8);   // nibbles run 0-15 twice
            run(16);
        end

        wr(8'h1C, 8'h40);  wr(8'h1E, 8'h87);  run(8 + 16 * 5);       // 50 %: sample 5 (= 5) >> 1
        check("wave volume 50 %",  sample, (5 >> 1) * 8);
        wr(8'h1C, 8'h60);  wr(8'h1E, 8'h87);  run(8 + 16 * 14);      // 25 %: sample 14 >> 2
        check("wave volume 25 %",  sample, (14 >> 2) * 8);
        wr(8'h1C, 8'h00);  wr(8'h1E, 8'h87);  run(8 + 16 * 14);      // mute
        check("wave volume mute",  sample, 0);
        wr(8'h1C, 8'h20);  wr(8'h1E, 8'h87);  run(8 + 16 * 14);
        check("wave volume 100 % again", sample, 14 * 8);
        wr(8'h1A, 8'h00);
        expect_rd("wave: DAC off stops the channel", 8'h26, 8'hF0);
        run(40);
        check("wave: DAC off is silent", sample, 0);

        // Wave length: 256 - load; load 255 -> 1 tick
        wr(8'h1A, 8'h80);  wr(8'h1B, 8'hFF);  wr(8'h1E, 8'hC7);
        expect_rd("wave length: playing", 8'h26, 8'hF4);
        run(16384 + 100);                          // a length tick comes every 16384 clocks
        expect_rd("wave length: stopped", 8'h26, 8'hF0);
        wr(8'h1E, 8'hC7);
        check("wave retrigger after expiry reloads 256", dut.u_ch3.len_cnt, 256);

        // ===== 8. Noise =====
        $display("TEST 8: noise channel");
        power_cycle();
        wr(8'h24, 8'h77);  wr(8'h25, 8'h88);       // channel 4 to both sides
        wr(8'h21, 8'hF0);                          // volume 15, no envelope
        wr(8'h22, 8'h01);                          // divisor code 1, shift 0: a step every 16 clocks
        wr(8'h23, 8'h80);                          // trigger
        expect_rd("NR52: channel 4 playing", 8'h26, 8'hF8);
        begin
            logic [14:0] model;
            model = 15'h7FFF;
            run(8 - 1);
            for (int k = 0; k < 60; k++) begin
                check($sformatf("noise LFSR after %0d steps", k), dut.u_ch4.lfsr, model);
                check($sformatf("noise output after %0d steps", k), sample, model[0] ? 0 : 15 * 8);
                model = {model[0] ^ model[1], model[14:1]};
                run(16);
            end
        end

        wr(8'h22, 8'h09);                          // 7-bit mode
        wr(8'h23, 8'h80);                          // trigger (divisor 1 again, 16 clocks)
        begin
            logic [14:0] model;
            logic x;
            model = 15'h7FFF;
            run(8 - 1);
            for (int k = 0; k < 60; k++) begin
                check($sformatf("noise 7-bit LFSR after %0d steps", k), dut.u_ch4.lfsr, model);
                x = model[0] ^ model[1];
                model = {x, model[14:1]};
                model[6] = x;
                run(16);
            end
        end

        // A slower clock: shift 2 -> 64 clocks per step
        wr(8'h22, 8'h21);  wr(8'h23, 8'h80);
        run(64 + 8);
        check("noise shift 2: one step after 64 clocks", dut.u_ch4.lfsr, 15'h3FFF);
        // Shift 14 stops the LFSR
        wr(8'h22, 8'hE1);  wr(8'h23, 8'h80);
        run(4000);
        check("noise shift 14: LFSR stopped", dut.u_ch4.lfsr, 15'h7FFF);
        // Noise envelope and length
        power_cycle();
        wr(8'h21, 8'hF1);  wr(8'h22, 8'h01);  wr(8'h20, 8'h3F);  wr(8'h23, 8'hC0);
        run(100);
        expect_rd("noise length 1: playing", 8'h26, 8'hF8);
        run(8192);
        expect_rd("noise length 1: stopped", 8'h26, 8'hF0);
        wr(8'h23, 8'h80);                          // length enable off, retrigger
        run(65536 + 200);
        check("noise envelope: tick 1", dut.u_ch4.vol, 14);

        // ===== 9. Mixer =====
        $display("TEST 9: mixer");
        power_cycle();
        for (int i = 0; i < 16; i++) wr(8'h30 + i[7:0], 8'hFF);   // wave: constant 15
        wr(8'h1A, 8'h80);  wr(8'h1C, 8'h20);  wr(8'h1D, 8'hF8);  wr(8'h1E, 8'h87);
        run(100);
        wr(8'h24, 8'h70);  wr(8'h25, 8'h40);       // left only, left volume 8
        run(4);  check("left only, volume 8: (120 + 0) / 2", sample, 60);
        check("left only: left level 120",                  sample_l, 120);
        check("left only: right level 0",                   sample_r, 0);
        wr(8'h24, 8'h07);  wr(8'h25, 8'h04);       // right only, right volume 8
        run(4);  check("right only, volume 8",              sample, 60);
        check("right only: left level 0",                   sample_l, 0);
        check("right only: right level 120",                sample_r, 120);
        wr(8'h24, 8'h35);  wr(8'h25, 8'h44);       // left volume 4, right volume 6, both
        run(4);  check("both sides: (60 + 90) / 2",         sample, 75);
        check("both sides: left level 60 (15 * 4)",         sample_l, 60);
        check("both sides: right level 90 (15 * 6)",        sample_r, 90);
        wr(8'h24, 8'h00);
        run(4);  check("volume 1 both sides: (15 + 15) / 2",sample, 15);
        check("volume 1: left level 15",                    sample_l, 15);
        check("volume 1: right level 15",                   sample_r, 15);
        wr(8'h25, 8'h00);
        run(4);  check("panning off: silent",               sample, 0);
        check("panning off: left level 0",                  sample_l, 0);
        check("panning off: right level 0",                 sample_r, 0);
        wr(8'h25, 8'h04);
        run(4);  check("right only, volume 1: 15 / 2",      sample, 7);
        check("right only, volume 1: left level 0",         sample_l, 0);
        check("right only, volume 1: right level 15",       sample_r, 15);

        // Sum of two channels: channel 3 (constant 15) and channel 1 (50 % square)
        wr(8'h24, 8'h77);  wr(8'h25, 8'h55);
        tone1(8'h80);
        run(50);
        begin
            int n120, n240, n_other;
            n120 = 0; n240 = 0; n_other = 0;
            for (int i = 0; i < 2048; i++) begin
                @(posedge clk); #1;
                if      (sample == 120) n120++;
                else if (sample == 240) n240++;
                else                    n_other++;
            end
            check("two channels: only 120 and 240", n_other, 0);
            check("two channels: 240 while ch1 is high", n240, 1024);
            check("two channels: 120 while ch1 is low",  n120, 1024);
        end

        // Power off silences everything at once
        wr(8'h26, 8'h00);
        run(10);
        check("power off: no channels", ch_on, 0);
        check("power off: silent",      sample, 0);

        // ===== Summary =====
        $display("tb_apu: %0d tests, %0d errors", tests, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
