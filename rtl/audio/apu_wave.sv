// apu_wave.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/Audio_Registers.html
//  - https://gbdev.io/pandocs/single.html#ff30ff3f--wave-pattern-ram
//  - https://gbdev.gg8.se/wiki/articles/Gameboy_sound_hardware
//  - https://github.com/zephray/VerilogBoy/blob/refactor/rtl/sound_wave.v
//
// Description: Handles channels 1 and 2 which are square waves with a volume envelope and a length timer. Channel 1 also has a frequency sweep, selected by the HAS_SWEEP parameter.
//
// AI Disclosure: GenAI was used to create the period function, help with some of the register readback logic, and general troubleshooting. The rest of the code was written by me.

module apu_wave (
    input  logic       clk,
    input  logic       rst,
    input  logic       dot_ce,
    input  logic       power,

    // Register access
    input  logic       wr,
    input  logic [2:0] reg_sel,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,

    // Wave RAM access from the CPU
    input  logic       ram_wr,
    input  logic [3:0] ram_addr,
    input  logic [7:0] ram_wdata,
    output logic [7:0] ram_rdata,

    input  logic       len_tick,

    output logic       enabled,
    output logic [3:0] out
);

    // Channel 3 registers (NR30 - NR34)
    logic        dac_en;
    logic [1:0]  level;
    logic [10:0] freq;
    logic        len_en;
    logic [8:0]  len_cnt;   // counts down from 256
    logic [12:0] tcnt;
    logic [4:0]  pos;

    // Wave RAM holds 32 4-bit samples (16 bytes) that the CPU can read and write
    logic [7:0] ram [0:15];
    initial for (int i = 0; i < 16; i++) ram[i] = 8'h00;

    always_ff @(posedge clk) if (ram_wr) ram[ram_addr] <= ram_wdata;
    assign ram_rdata = ram[ram_addr];

    // Number of dots to wait before moving to the next sample
    function automatic logic [12:0] period(input logic [10:0] f);
        logic [12:0] n;
        n = 13'd2048 - {2'b00, f};
        return n << 1;                                      // (2048 - f) * 2
    endfunction

    // The sample being played
    wire [7:0] cur_byte = ram[pos[4:1]];
    wire [3:0] nibble   = pos[0] ? cur_byte[3:0] : cur_byte[7:4];

    // Scales the sample by the output level (mute, 100%, 50%, or 25%) and outputs 0 if the channel is off
    always_comb begin
        case (level)
            2'd0:    out = 4'd0;
            2'd1:    out = nibble;
            2'd2:    out = nibble >> 1;
            default: out = nibble >> 2;
        endcase
        if (!enabled || !dac_en) out = 4'd0;
    end

    // Register readback (unused bits read as 1)
    always_comb begin
        case (reg_sel)
            3'd0:    rdata = {dac_en, 7'h7F};
            3'd2:    rdata = {1'b1, level, 5'h1F};
            3'd4:    rdata = {1'b1, len_en, 6'h3F};
            default: rdata = 8'hFF;
        endcase
    end

    // Handles the sample timer, the length counter, and the register writes
    always_ff @(posedge clk) begin
        if (rst || !power) begin
            // I pray that these values are correct
            dac_en  <= 1'b0;
            level   <= 2'd0;
            freq    <= 11'd0;
            len_en  <= 1'b0;
            len_cnt <= 9'd0;
            tcnt    <= 13'd1;
            pos     <= 5'd0;
            enabled <= 1'b0;
        end else begin
            if (dot_ce) begin
                // When the timer runs out, reload it and move to the next sample
                if (tcnt <= 13'd1) begin
                    tcnt <= period(freq);
                    pos  <= pos + 5'd1;
                end else begin
                    tcnt <= tcnt - 13'd1;
                end
            end

            // The length counter turns the channel off when it reaches 0
            if (len_tick && len_en && len_cnt != 9'd0) begin
                len_cnt <= len_cnt - 9'd1;
                if (len_cnt == 9'd1) enabled <= 1'b0;
            end

            // Register writes from the CPU
            if (wr) begin
                case (reg_sel)
                    3'd0: begin
                        dac_en <= wdata[7];
                        if (!wdata[7]) enabled <= 1'b0;
                    end
                    3'd1: len_cnt <= 9'd256 - {1'b0, wdata};
                    3'd2: level   <= wdata[6:5];
                    3'd3: freq[7:0] <= wdata;
                    3'd4: begin
                        freq[10:8] <= wdata[2:0];
                        len_en     <= wdata[6];
                        if (wdata[7]) begin             // Trigger
                            if (dac_en) enabled <= 1'b1;
                            if (len_cnt == 9'd0) len_cnt <= 9'd256;
                            tcnt <= period({wdata[2:0], freq[7:0]});
                            pos  <= 5'd0;
                        end
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule
