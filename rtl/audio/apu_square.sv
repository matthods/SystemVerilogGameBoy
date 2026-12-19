// apu_square.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/Audio_Registers.html
//  - https://gbdev.gg8.se/wiki/articles/Gameboy_sound_hardware
//  - https://gbdev.io/pandocs/single.html#audio-overview
//  - https://github.com/zephray/VerilogBoy/blob/refactor/rtl/sound_square.v
//
// Description: Handles channels 1 and 2 which are square waves with a volume envelope and a length timer. Channel 1 also has a frequency sweep, selected by the HAS_SWEEP parameter.
//
// AI Disclosure: GenAI was used to create the period and duty_bit functions, help with some of the register readback logic, and general troubleshooting. The rest of the code was written by me.

module apu_square #(
    parameter bit HAS_SWEEP = 1'b0
)(
    input  logic       clk,
    input  logic       rst,
    input  logic       dot_ce,
    input  logic       power,

    // Register access (one-clock write pulse)
    input  logic       wr,
    input  logic [2:0] reg_sel,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,

    // Frame sequencer pulses
    input  logic       len_tick,
    input  logic       env_tick,
    input  logic       sweep_tick,

    output logic       enabled,        // Shown in NR52
    output logic [3:0] out             // DAC input, 0 - 15
);

    // Channel 1 and 2 registers (NR10 - NR14 for channel 1, NR21 - NR24 for channel 2)
    logic [2:0]  sw_pace;
    logic        sw_neg;
    logic [2:0]  sw_shift;
    logic [1:0]  duty;
    logic [3:0]  vol_init;
    logic        env_dir;
    logic [2:0]  env_pace;
    logic [10:0] freq;
    logic        len_en;

    // Internal state for the frequency timer, duty position, envelope, and sweep
    logic [6:0]  len_cnt;              // Counts down from 64
    logic [13:0] tcnt;                 // Dots left until the next wave step
    logic [2:0]  duty_pos;
    logic [3:0]  vol;
    logic [2:0]  env_cnt;
    logic [10:0] shadow;               // the sweep unit's copy of the frequency
    logic [3:0]  sw_cnt;
    logic        sw_enable;

    // The DAC is on if the initial volume or the envelope direction is set
    wire dac_on = |{vol_init, env_dir};

    // Number of dots to wait before moving to the next step of the duty pattern
    function automatic logic [13:0] period(input logic [10:0] f);
        logic [13:0] n;
        n = 14'd2048 - {3'b000, f};
        return n << 2;                                      // (2048 - f) * 4
    endfunction

    // Returns the current bit of the selected duty pattern (12.5%, 25%, 50%, or 75%)
    function automatic logic duty_bit(input logic [1:0] d, input logic [2:0] p);
        logic [7:0] pat;
        case (d)
            2'd0:    pat = 8'b00000001;     // 12.5 %
            2'd1:    pat = 8'b10000001;     // 25 %
            2'd2:    pat = 8'b10000111;     // 50 %
            default: pat = 8'b01111110;     // 75 %
        endcase
        return pat[3'd7 - p];
    endfunction

    // Calculates the next sweep frequency by shifting the shadow frequency and then adding or subtracting it
    wire [10:0] sw_delta = shadow >> sw_shift;
    wire [11:0] sw_new   = sw_neg ? {1'b0, shadow} - {1'b0, sw_delta}
                                  : {1'b0, shadow} + {1'b0, sw_delta};

    // The same check one step further on, done right after a frequency change
    wire [10:0] sw_delta2 = sw_new[10:0] >> sw_shift;
    wire [11:0] sw_new2   = sw_neg ? {1'b0, sw_new[10:0]} - {1'b0, sw_delta2}
                                   : {1'b0, sw_new[10:0]} + {1'b0, sw_delta2};

    // The check made when the channel is triggered (uses the frequency being written)
    wire [10:0] trig_freq  = {wdata[2:0], freq[7:0]};
    wire [10:0] trig_delta = trig_freq >> sw_shift;
    wire [11:0] trig_new   = sw_neg ? {1'b0, trig_freq} - {1'b0, trig_delta}
                                    : {1'b0, trig_freq} + {1'b0, trig_delta};

    // Register readback (unused bits read as 1)
    always_comb begin
        case (reg_sel)
            3'd0:    rdata = HAS_SWEEP ? {1'b1, sw_pace, sw_neg, sw_shift} : 8'hFF;
            3'd1:    rdata = {duty, 6'h3F};
            3'd2:    rdata = {vol_init, env_dir, env_pace};
            3'd4:    rdata = {1'b1, len_en, 6'h3F};
            default: rdata = 8'hFF;
        endcase
    end

    // Outputs the envelope volume while the duty pattern is high, and 0 if the channel is off
    assign out = (enabled && dac_on && duty_bit(duty, duty_pos)) ? vol : 4'd0;

    // Handles the frequency timer, length counter, envelope, sweep, and register writes
    always_ff @(posedge clk) begin
        if (rst || !power) begin
            sw_pace   <= 3'd0;  sw_neg   <= 1'b0;  sw_shift <= 3'd0;
            duty      <= 2'd0;
            vol_init  <= 4'd0;  env_dir  <= 1'b0;  env_pace <= 3'd0;
            freq      <= 11'd0; len_en   <= 1'b0;
            len_cnt   <= 7'd0;
            tcnt      <= 14'd1;
            duty_pos  <= 3'd0;
            vol       <= 4'd0;
            env_cnt   <= 3'd0;
            shadow    <= 11'd0;
            sw_cnt    <= 4'd0;
            sw_enable <= 1'b0;
            enabled   <= 1'b0;
        end else begin
            // When the timer runs out, reload it and move to the next step of the duty pattern
            if (dot_ce) begin
                if (tcnt <= 14'd1) begin
                    tcnt     <= period(freq);
                    duty_pos <= duty_pos + 3'd1;
                end else begin
                    tcnt <= tcnt - 14'd1;
                end
            end

            // The length counter turns the channel off when it reaches 0
            if (len_tick && len_en && len_cnt != 7'd0) begin
                len_cnt <= len_cnt - 7'd1;
                if (len_cnt == 7'd1) enabled <= 1'b0;
            end

            // The envelope raises or lowers the volume every env_pace envelope ticks
            if (env_tick && env_pace != 3'd0) begin
                if (env_cnt <= 3'd1) begin
                    env_cnt <= env_pace;
                    if (env_dir) begin
                        if (vol != 4'd15) vol <= vol + 4'd1;
                    end else begin
                        if (vol != 4'd0)  vol <= vol - 4'd1;
                    end
                end else begin
                    env_cnt <= env_cnt - 3'd1;
                end
            end

            // The sweep changes the frequency every sw_pace sweep ticks, and turns the channel off if it would go past 2047
            if (HAS_SWEEP && sweep_tick) begin
                if (sw_cnt <= 4'd1) begin
                    sw_cnt <= (sw_pace == 3'd0) ? 4'd8 : {1'b0, sw_pace};
                    if (sw_enable && sw_pace != 3'd0) begin
                        if (sw_new[11]) begin
                            enabled <= 1'b0;                 // would go past 2047
                        end else if (sw_shift != 3'd0) begin
                            freq   <= sw_new[10:0];
                            shadow <= sw_new[10:0];
                            if (sw_new2[11]) enabled <= 1'b0;
                        end
                    end
                end else begin
                    sw_cnt <= sw_cnt - 4'd1;
                end
            end

            // Register writes from the CPU (these win over the counters above)
            if (wr) begin
                case (reg_sel)
                    3'd0: if (HAS_SWEEP) {sw_pace, sw_neg, sw_shift} <= wdata[6:0];
                    3'd1: begin
                        duty    <= wdata[7:6];
                        len_cnt <= 7'd64 - {1'b0, wdata[5:0]};
                    end
                    3'd2: begin
                        vol_init <= wdata[7:4];
                        env_dir  <= wdata[3];
                        env_pace <= wdata[2:0];
                        if (wdata[7:3] == 5'd0) enabled <= 1'b0;     // DAC off
                    end
                    3'd3: freq[7:0] <= wdata;
                    3'd4: begin
                        freq[10:8] <= wdata[2:0];
                        len_en     <= wdata[6];
                        if (wdata[7]) begin                           // trigger
                            if (dac_on) enabled <= 1'b1;
                            if (len_cnt == 7'd0) len_cnt <= 7'd64;
                            tcnt    <= period(trig_freq);
                            vol     <= vol_init;
                            env_cnt <= env_pace;
                            if (HAS_SWEEP) begin
                                shadow    <= trig_freq;
                                sw_cnt    <= (sw_pace == 3'd0) ? 4'd8 : {1'b0, sw_pace};
                                sw_enable <= (sw_pace != 3'd0) || (sw_shift != 3'd0);
                                if (sw_shift != 3'd0 && trig_new[11]) enabled <= 1'b0;
                            end
                        end
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule
