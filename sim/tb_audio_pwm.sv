// tb_audio_pwm.sv
// Tests audio_pwm.sv: the mono PWM output and the stereo Pmod DAC output, with the
// siren test tone (code taken from the provided siren example).
//
// WHAT IS CHECKED
//   1. The DAC clocks: MCLK = 12.5 MHz (8 clocks), SCLK = 1.5625 MHz (64 clocks),
//      LRCK = 48.83 kHz (2048 clocks).
//   2. SDIN only changes on a falling edge of SCLK.
//   3. The words the DAC would receive. The testbench plays the part of the DAC:
//      it samples SDIN on every rising SCLK edge, and a word is complete at the
//      first rising edge after LRCK changes (I2S: the LSB comes one SCLK after
//      the LRCK edge). Left and right words must be the APU level * 64 for
//      many different level pairs, including left and right being different.
//   4. Test tone mode: the words must be the triangle wave the siren should make
//      (the testbench has its own model of it), left = right, and the pitch must
//      sweep up to 688 and down to 344, turning around at both ends.
//   5. Going back to the game's sound after the test tone.
//   6. The PWM output: it is high for `level` clocks out of every 512.
//
// Run from sim/ (scripts\clean_sim.bat removes the output):
//   xvlog -sv ../rtl/audio/audio_pwm.sv tb_audio_pwm.sv
//   xelab tb_audio_pwm -s tb_audio_pwm_sim
//   xsim tb_audio_pwm_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_audio_pwm;

    localparam int WAIL_BITS = 12;           // siren steps every 4096 clocks here (47.7 Hz on the board)

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic [8:0] level_l = 9'd0;
    logic [8:0] level_r = 9'd0;
    logic       test_tone = 1'b0;
    logic [8:0] level   = 9'd0;
    logic       pwm;
    logic       dac_mclk, dac_lrck, dac_sclk, dac_sdin;

    audio_pwm #(.WAIL_BITS(WAIL_BITS)) dut (
        .clk       (clk),
        .level     (level),
        .pwm       (pwm),
        .level_l   (level_l),
        .level_r   (level_r),
        .test_tone (test_tone),
        .dac_mclk  (dac_mclk),
        .dac_lrck  (dac_lrck),
        .dac_sclk  (dac_sclk),
        .dac_sdin  (dac_sdin)
    );

    int errors = 0;
    int checks = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 15) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    // ---------------------------------------------------------------
    // The triangle the siren should make (closed form, own model)
    // ---------------------------------------------------------------
    function automatic int triangle(input int ph);
        int p;
        p = ph & 16'hFFFF;
        if      (p < 16384) return p;
        else if (p < 32768) return 32767 - p;
        else if (p < 49152) return 32768 - p;
        else                return p - 65535;
    endfunction

    // ---------------------------------------------------------------
    // Model of the phase counter inside the siren, and what the DAC should be sent
    // ---------------------------------------------------------------
    int phase_model = 0;
    int exp_l = 0;
    int exp_r = 0;

    always @(posedge clk) begin
        if (dut.sample_ce) phase_model <= (phase_model + int'(dut.curr_pitch)) & 16'hFFFF;
        if (dut.load_l)    exp_l <= test_tone ? triangle(phase_model) : int'({level_l, 6'b000000});
        if (dut.load_r)    exp_r <= test_tone ? triangle(phase_model) : int'({level_r, 6'b000000});
    end

    // ---------------------------------------------------------------
    // 1. Clock periods
    // ---------------------------------------------------------------
    realtime t_mclk = 0, t_sclk = 0, t_lrck = 0;
    int      n_mclk = 0, n_sclk = 0, n_lrck = 0;

    always @(posedge dac_mclk) begin
        if (t_mclk != 0) begin n_mclk++; if ($time - t_mclk != 80)    fail($sformatf("MCLK period %0t, expected 80 ns", $time - t_mclk)); end
        t_mclk = $time;
    end
    always @(posedge dac_sclk) begin
        if (t_sclk != 0) begin n_sclk++; if ($time - t_sclk != 640)   fail($sformatf("SCLK period %0t, expected 640 ns", $time - t_sclk)); end
        t_sclk = $time;
    end
    always @(posedge dac_lrck) begin
        if (t_lrck != 0) begin n_lrck++; if ($time - t_lrck != 20480) fail($sformatf("LRCK period %0t, expected 20480 ns", $time - t_lrck)); end
        t_lrck = $time;
    end

    // ---------------------------------------------------------------
    // 2. SDIN only changes on a falling SCLK edge
    // ---------------------------------------------------------------
    logic sclk_q = 1'b0, sdin_q = 1'b0;
    logic started = 1'b0;
    int   sdin_bad = 0;
    int   sdin_changes = 0;

    always @(posedge clk) begin
        sclk_q <= dac_sclk;
        sdin_q <= dac_sdin;
        if (started && dac_sdin !== sdin_q) begin
            sdin_changes++;
            if (!(sclk_q === 1'b1 && dac_sclk === 1'b0)) sdin_bad++;
        end
    end

    // ---------------------------------------------------------------
    // 3. The DAC's side: rebuild the words from SDIN
    // ---------------------------------------------------------------
    logic        first_after_edge = 1'b0;
    logic [15:0] acc = 16'h0000;
    logic [15:0] nxt;
    int          words_l = 0, words_r = 0;
    int          max_abs = 0;

    always @(dac_lrck) first_after_edge = 1'b1;

    always @(posedge dac_sclk) begin
        nxt = {acc[14:0], dac_sdin};
        if (first_after_edge) begin
            first_after_edge = 1'b0;
            if (started) begin
                // LRCK has just gone high: the word that finished was the LEFT one
                if (dac_lrck) begin
                    words_l++;
                    if ($signed(nxt) !== exp_l) fail($sformatf("left word %0d, expected %0d", $signed(nxt), exp_l));
                end else begin
                    words_r++;
                    if ($signed(nxt) !== exp_r) fail($sformatf("right word %0d, expected %0d", $signed(nxt), exp_r));
                end
                checks++;
                if (test_tone && ($signed(nxt) > max_abs || -$signed(nxt) > max_abs))
                    max_abs = ($signed(nxt) > 0) ? $signed(nxt) : -$signed(nxt);
            end
        end
        acc = nxt;
    end

    // ---------------------------------------------------------------
    // 4. The siren's pitch sweep
    // ---------------------------------------------------------------
    int  pitch_min = 16383, pitch_max = 0;
    int  turns = 0;
    logic reached_lo = 1'b0;
    logic updn_q = 1'b1;

    always @(posedge clk) begin
        if (test_tone && dut.wclk_ce) begin
            if (dut.curr_pitch >= 14'd344) reached_lo = 1'b1;
            if (reached_lo) begin
                if (int'(dut.curr_pitch) < pitch_min) pitch_min = int'(dut.curr_pitch);
                if (int'(dut.curr_pitch) > pitch_max) pitch_max = int'(dut.curr_pitch);
            end
        end
        updn_q <= dut.updn;
        if (test_tone && dut.updn !== updn_q) turns++;
    end

    // ---------------------------------------------------------------
    // 6. The PWM output: high for `level` clocks out of every 512
    // ---------------------------------------------------------------
    int pwm_high = 0;

    task automatic check_pwm(input int lvl);
        #1 level = 9'(lvl);
        repeat (1024) @(posedge clk);             // settle
        pwm_high = 0;
        repeat (512 * 8) begin
            @(posedge clk);
            if (pwm) pwm_high++;
        end
        checks++;
        if (pwm_high != lvl * 8) fail($sformatf("PWM level %0d: %0d high clocks in 8 periods, expected %0d", lvl, pwm_high, lvl * 8));
    endtask

    // ---------------------------------------------------------------
    // The test
    // ---------------------------------------------------------------
    task automatic frames(input int n);
        repeat (n * 2048) @(posedge clk);
    endtask

    task automatic play(input int l, input int r, input int nframes);
        #1;                          // never change an input on the clock edge itself
        level_l = 9'(l);
        level_r = 9'(r);
        frames(nframes);
    endtask

    initial begin
        repeat (3) frames(1);
        started = 1'b1;

        // ---- game sound at many levels ----
        $display("GAME SOUND: stereo levels");
        play(0,   0,   6);
        play(480, 480, 6);
        play(1,   2,   6);
        play(240, 100, 6);          // different left and right: the sides must not be mixed
        play(100, 240, 6);
        play(255, 256, 6);          // bit patterns around the middle
        play(479, 1,   6);
        play(30,  30,  6);
        // levels changing in the middle of frames
        for (int i = 0; i < 40; i++) begin
            #1;
            level_l = 9'((i * 37) % 481);
            level_r = 9'((i * 91 + 13) % 481);
            repeat (1000 + i * 7) @(posedge clk);
        end
        frames(3);

        // ---- the siren ----
        $display("TEST TONE: siren");
        #1;
        test_tone = 1'b1;
        level_l = 9'd300;           // the game's sound must not leak in
        level_r = 9'd10;
        repeat (1_100_000) @(posedge clk);

        // ---- back to the game ----
        $display("BACK TO GAME SOUND");
        #1;
        test_tone = 1'b0;
        play(77, 333, 8);

        // ---- the PWM output ----
        $display("PWM");
        check_pwm(0);
        check_pwm(1);
        check_pwm(100);
        check_pwm(255);
        check_pwm(480);
        check_pwm(511);

        // ---------------- results ----------------
        if (n_mclk < 1000) fail("too few MCLK periods were measured");
        if (n_sclk < 1000) fail("too few SCLK periods were measured");
        if (n_lrck < 50)   fail("too few LRCK periods were measured");
        if (sdin_bad != 0) fail($sformatf("SDIN changed %0d times away from a falling SCLK edge", sdin_bad));
        if (sdin_changes < 100) fail("SDIN hardly changed, the test did not see the data");
        if (words_l < 100 || words_r < 100)
            fail($sformatf("only %0d left and %0d right words were checked", words_l, words_r));
        if (pitch_max != 688) fail($sformatf("siren top pitch is %0d, expected 688", pitch_max));
        if (pitch_min != 344) fail($sformatf("siren bottom pitch is %0d, expected 344", pitch_min));
        if (turns < 3)        fail($sformatf("siren turned around %0d times, expected at least 3", turns));
        if (max_abs < 15000)  fail($sformatf("siren peak is only %0d, expected near 16383", max_abs));

        $display("MCLK/SCLK/LRCK periods measured: %0d / %0d / %0d", n_mclk, n_sclk, n_lrck);
        $display("words checked: %0d left, %0d right; SDIN changes: %0d; siren pitch %0d..%0d, %0d turns",
                 words_l, words_r, sdin_changes, pitch_min, pitch_max, turns);
        $display("tb_audio_pwm: %0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

endmodule
