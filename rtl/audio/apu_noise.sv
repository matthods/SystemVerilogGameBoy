// apu_noise.sv
// Game Boy sound channel 4: noise from a 15-bit linear feedback shift
// register (LFSR), with a volume envelope and a length timer.
//
// REGISTERS (reg_sel 1-4 = NR41 ... NR44; there is no NR40)
//   NR41  --LL LLLL   length (write only)
//   NR42  VVVV APPP   start volume, envelope up, envelope pace
//   NR43  SSSS WDDD   clock shift, 7-bit mode, divisor code
//   NR44  TL-- ----   trigger, length enable
//
// The LFSR steps every (divisor * 16, or 8 when the code is 0) << shift dots.
// Shifts 14 and 15 stop it, like the real chip. Each step:
//     x = bit0 XOR bit1;  shift right;  bit 14 = x;  (7-bit mode: bit 6 = x too)
// The output is high while bit 0 is 0.

module apu_noise (
    input  logic       clk,
    input  logic       rst,
    input  logic       dot_ce,
    input  logic       power,

    input  logic       wr,
    input  logic [2:0] reg_sel,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,

    input  logic       len_tick,
    input  logic       env_tick,

    output logic       enabled,
    output logic [3:0] out
);

    logic [3:0]  vol_init;
    logic        env_dir;
    logic [2:0]  env_pace;
    logic [3:0]  clk_shift;
    logic        width7;
    logic [2:0]  div_code;
    logic        len_en;

    logic [6:0]  len_cnt;
    logic [19:0] tcnt;
    logic [14:0] lfsr;
    logic [3:0]  vol;
    logic [2:0]  env_cnt;

    wire dac_on = |{vol_init, env_dir};

    // Dots between LFSR steps. The result only matters for shifts up to 13.
    function automatic logic [19:0] period(input logic [2:0] d, input logic [3:0] s);
        logic [19:0] base;
        base = (d == 3'd0) ? 20'd8 : {13'd0, d, 4'b0000};
        return base << s;
    endfunction

    wire lfsr_run = (clk_shift < 4'd14);
    wire fb       = lfsr[0] ^ lfsr[1];

    assign out = (enabled && dac_on && !lfsr[0]) ? vol : 4'd0;

    always_comb begin
        case (reg_sel)
            3'd2:    rdata = {vol_init, env_dir, env_pace};
            3'd3:    rdata = {clk_shift, width7, div_code};
            3'd4:    rdata = {1'b1, len_en, 6'h3F};
            default: rdata = 8'hFF;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst || !power) begin
            vol_init  <= 4'd0;  env_dir <= 1'b0;  env_pace <= 3'd0;
            clk_shift <= 4'd0;  width7  <= 1'b0;  div_code <= 3'd0;
            len_en    <= 1'b0;
            len_cnt   <= 7'd0;
            tcnt      <= 20'd1;
            lfsr      <= 15'h7FFF;
            vol       <= 4'd0;
            env_cnt   <= 3'd0;
            enabled   <= 1'b0;
        end else begin
            // ---- LFSR clock ----
            if (dot_ce) begin
                if (tcnt <= 20'd1) begin
                    tcnt <= period(div_code, clk_shift);
                    if (lfsr_run) begin
                        lfsr[14:0] <= {fb, lfsr[14:1]};
                        if (width7) lfsr[6] <= fb;
                    end
                end else begin
                    tcnt <= tcnt - 20'd1;
                end
            end

            // ---- length ----
            if (len_tick && len_en && len_cnt != 7'd0) begin
                len_cnt <= len_cnt - 7'd1;
                if (len_cnt == 7'd1) enabled <= 1'b0;
            end

            // ---- envelope ----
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

            // ---- register writes ----
            if (wr) begin
                case (reg_sel)
                    3'd1: len_cnt <= 7'd64 - {1'b0, wdata[5:0]};
                    3'd2: begin
                        vol_init <= wdata[7:4];
                        env_dir  <= wdata[3];
                        env_pace <= wdata[2:0];
                        if (wdata[7:3] == 5'd0) enabled <= 1'b0;
                    end
                    3'd3: begin
                        clk_shift <= wdata[7:4];
                        width7    <= wdata[3];
                        div_code  <= wdata[2:0];
                    end
                    3'd4: begin
                        len_en <= wdata[6];
                        if (wdata[7]) begin                       // trigger
                            if (dac_on) enabled <= 1'b1;
                            if (len_cnt == 7'd0) len_cnt <= 7'd64;
                            tcnt    <= period(div_code, clk_shift);
                            lfsr    <= 15'h7FFF;
                            vol     <= vol_init;
                            env_cnt <= env_pace;
                        end
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule
