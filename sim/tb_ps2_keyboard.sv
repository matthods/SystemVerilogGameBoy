// tb_ps2_keyboard.sv
// Self-checking testbench for rtl/io/ps2_keyboard.sv (and ps2_rx.sv inside it).
// A model keyboard sends scan codes at real PS/2 speed (about 16 kHz), plus
// bad frames: wrong parity, bad stop bit, a byte cut short, clock spikes.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/io/ps2_rx.sv ../rtl/io/ps2_keyboard.sv tb_ps2_keyboard.sv
//   xelab tb_ps2_keyboard -s tb_ps2_keyboard_sim
//   xsim tb_ps2_keyboard_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_ps2_keyboard;
    logic       clk      = 1'b0;
    logic       rst      = 1'b1;
    logic       ps2_clk  = 1'b1;
    logic       ps2_data = 1'b1;
    logic [7:0] buttons;

    ps2_keyboard dut (.*);

    always #5 clk = ~clk;                  // 100 MHz

    // Button bits: {Start, Select, B, A, Down, Up, Left, Right}
    localparam logic [7:0] RIGHT = 8'h01, LEFT = 8'h02, UP = 8'h04, DOWN = 8'h08;
    localparam logic [7:0] A     = 8'h10, B    = 8'h20, SELECT = 8'h40, START = 8'h80;

    localparam time HALF = 30us;            // half of a PS/2 clock period

    // Bytes the receiver accepted (counted inside the design)
    int rx_bytes = 0;
    always @(posedge clk) if (dut.rx_valid) rx_bytes++;

    // ---------------- Model keyboard ----------------
    // Sends one frame. Options make it a bad frame:
    //   bad_parity : flip the parity bit
    //   bad_stop   : stop bit 0
    //   nbits      : stop after this many bits (11 = whole frame)
    //   glitch_bit : put a 200 ns low spike on the clock while this bit is high
    task automatic send_frame(input logic [7:0] b,
                              input bit bad_parity = 0, input bit bad_stop = 0,
                              input int nbits = 11, input int glitch_bit = -1);
        logic [10:0] frame;
        frame = {~bad_stop, ~^b ^ bad_parity, b, 1'b0};   // stop, odd parity, data, start
        for (int i = 0; i < nbits; i++) begin
            ps2_data = frame[i];                           // data changes while the clock is high
            if (i == glitch_bit) begin
                #(HALF/4) ps2_clk = 1'b0;
                #200ns    ps2_clk = 1'b1;
                #(HALF/4 - 200ns);
            end else begin
                #(HALF/2);
            end
            ps2_clk = 1'b0;                                // receiver reads on this edge
            #HALF;
            ps2_clk = 1'b1;
            #(HALF/2);
        end
        ps2_data = 1'b1;
        #(HALF*2);                                         // gap between bytes
    endtask

    task automatic send(input logic [7:0] codes[$]);
        foreach (codes[i]) send_frame(codes[i]);
        repeat (10) @(posedge clk);
    endtask

    // ---------------- Checks ----------------
    int tests = 0, errors = 0;

    task automatic check(input string what, input logic [7:0] got, input logic [7:0] exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-40s got=%02h exp=%02h", what, got, exp);
        end
    endtask

    // Press and release one key; check only that button lights up
    task automatic key(input string name, input logic [7:0] code[$], input logic [7:0] bit_);
        logic [7:0] rel[$];
        send(code);
        check({name, " pressed"}, buttons, bit_);
        // Release: F0 goes after the E0 (if any): E0 F0 75
        rel = code;
        rel.insert(rel.size() - 1, 8'hF0);
        send(rel);
        check({name, " released"}, buttons, 8'h00);
    endtask

    initial begin
        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (5) @(posedge clk);
        check("idle: nothing pressed", buttons, 8'h00);

        // ---- Every mapped key ----
        key("Up",           '{8'hE0, 8'h75}, UP);
        key("Down",         '{8'hE0, 8'h72}, DOWN);
        key("Left",         '{8'hE0, 8'h6B}, LEFT);
        key("Right",        '{8'hE0, 8'h74}, RIGHT);
        key("X (A)",        '{8'h22},        A);
        key("Z (B)",        '{8'h1A},        B);
        key("Space (Sel)",  '{8'h29},        SELECT);
        key("Enter (Start)",'{8'h5A},        START);
        key("Keypad Enter", '{8'hE0, 8'h5A}, START);

        // ---- Several keys at once ----
        send('{8'hE0, 8'h75});                   // Up
        send('{8'h22});                          // X
        send('{8'h5A});                          // Enter
        check("Up + X + Enter held", buttons, UP | A | START);
        send('{8'hF0, 8'h22});
        check("release X, others held", buttons, UP | START);
        send('{8'hE0, 8'hF0, 8'h75});
        send('{8'hF0, 8'h5A});
        check("all released", buttons, 8'h00);

        // ---- Holding a key repeats its code ----
        send('{8'h1A, 8'h1A, 8'h1A, 8'h1A});
        check("Z repeating: still held", buttons, B);
        send('{8'hF0, 8'h1A});
        check("Z released after repeats", buttons, 8'h00);

        // ---- Keys that are not ours ----
        send('{8'h1C});                          // A key
        send('{8'h75});                          // number pad 8 (no E0)
        send('{8'hE0, 8'h1A});                   // E0 + Z code
        send('{8'hE0, 8'h12, 8'hE0, 8'h7C});     // Print Screen
        check("unmapped keys ignored", buttons, 8'h00);

        // E0 applies only to the next code
        send('{8'hE0, 8'h75});                   // Up
        send('{8'hF0, 8'h75});                   // release number pad 8: not Up
        check("keypad 8 release leaves Up held", buttons, UP);
        send('{8'hE0, 8'hF0, 8'h75});
        check("Up released", buttons, 8'h00);

        // ---- Status bytes from the keyboard ----
        send('{8'hAA, 8'hFA, 8'hEE, 8'h00, 8'hFF});
        check("status bytes ignored", buttons, 8'h00);
        send('{8'h22});
        check("key works after status bytes", buttons, A);
        send('{8'hF0, 8'h22});

        // ---- Bad frames are dropped ----
        rx_bytes = 0;
        send_frame(8'h22, .bad_parity(1));
        repeat (10) @(posedge clk);
        check("bad parity: byte dropped", rx_bytes, 0);
        check("bad parity: X not pressed", buttons, 8'h00);

        send_frame(8'h22, .bad_stop(1));
        repeat (10) @(posedge clk);
        check("bad stop bit: byte dropped", rx_bytes, 0);

        // A dropped F0 turns a release into a press: the key stays held
        send('{8'h1A});
        send_frame(8'hF0, .bad_parity(1));
        send('{8'h1A});
        check("dropped F0: Z still held", buttons, B);
        send('{8'hF0, 8'h1A});
        check("Z released", buttons, 8'h00);

        // ---- A byte cut short is thrown away after the timeout ----
        rx_bytes = 0;
        send_frame(8'h22, .nbits(5));
        #500us;
        send('{8'h29});
        check("after cut-short byte: Space pressed", buttons, SELECT);
        check("after cut-short byte: 1 byte received", rx_bytes, 1);
        send('{8'hF0, 8'h29});

        // ---- Short spikes on the clock are filtered out ----
        rx_bytes = 0;
        send_frame(8'h5A, .glitch_bit(4));
        repeat (10) @(posedge clk);
        check("clock spike mid-byte: Enter pressed", buttons, START);
        check("clock spike mid-byte: 1 byte received", rx_bytes, 1);
        send('{8'hF0, 8'h5A});

        // ---- Reset releases everything ----
        send('{8'hE0, 8'h72});
        check("Down held before reset", buttons, DOWN);
        @(negedge clk) rst = 1'b1;
        @(negedge clk) rst = 1'b0;
        check("reset clears buttons", buttons, 8'h00);

        $display("tb_ps2_keyboard: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
