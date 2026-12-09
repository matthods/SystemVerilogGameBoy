// apu_wave.sv
// Game Boy sound channel 3: plays back 32 four-bit samples stored in wave RAM
// (FF30-FF3F, two samples per byte, high nibble first).
//
// REGISTERS (reg_sel 0-4 = NR30 ... NR34)
//   NR30  E--- ----   DAC on
//   NR31  LLLL LLLL   length (write only)
//   NR32  -VV- ----   volume: 0 = mute, 1 = 100 %, 2 = 50 %, 3 = 25 %
//   NR33  FFFF FFFF   frequency low (write only)
//   NR34  TL-- -FFF   trigger, length enable, frequency high
//
// The sample position advances every (2048 - freq) * 2 dots.
//
// Wave RAM is plain memory here: the CPU can read and write it at any time.
// (On the real chip, access while the channel plays is redirected to the
// byte being played, which games do not rely on.) It is not cleared when the
// sound power is switched off.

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

    logic        dac_en;
    logic [1:0]  level;
    logic [10:0] freq;
    logic        len_en;
    logic [8:0]  len_cnt;              // counts down from 256
    logic [12:0] tcnt;
    logic [4:0]  pos;

    logic [7:0] ram [0:15];
    initial for (int i = 0; i < 16; i++) ram[i] = 8'h00;

    always_ff @(posedge clk) if (ram_wr) ram[ram_addr] <= ram_wdata;
    assign ram_rdata = ram[ram_addr];

    function automatic logic [12:0] period(input logic [10:0] f);
        logic [12:0] n;
        n = 13'd2048 - {2'b00, f};
        return n << 1;                                      // (2048 - f) * 2
    endfunction

    // The sample being played
    wire [7:0] cur_byte = ram[pos[4:1]];
    wire [3:0] nibble   = pos[0] ? cur_byte[3:0] : cur_byte[7:4];

    always_comb begin
        case (level)
            2'd0:    out = 4'd0;
            2'd1:    out = nibble;
            2'd2:    out = nibble >> 1;
            default: out = nibble >> 2;
        endcase
        if (!enabled || !dac_en) out = 4'd0;
    end

    always_comb begin
        case (reg_sel)
            3'd0:    rdata = {dac_en, 7'h7F};
            3'd2:    rdata = {1'b1, level, 5'h1F};
            3'd4:    rdata = {1'b1, len_en, 6'h3F};
            default: rdata = 8'hFF;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst || !power) begin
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
                if (tcnt <= 13'd1) begin
                    tcnt <= period(freq);
                    pos  <= pos + 5'd1;
                end else begin
                    tcnt <= tcnt - 13'd1;
                end
            end

            if (len_tick && len_en && len_cnt != 9'd0) begin
                len_cnt <= len_cnt - 9'd1;
                if (len_cnt == 9'd1) enabled <= 1'b0;
            end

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
                        if (wdata[7]) begin                       // trigger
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
