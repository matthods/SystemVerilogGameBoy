// apu_noise.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/Audio_Registers.html
//  - https://gbdev.gg8.se/wiki/articles/Gameboy_sound_hardware
//
// Description: Handles channel 4 which plays noise from a 15-bit shift register (with an optional 7-bit mode), plus a volume envelope and a length timer.
//
// AI Disclosure: GenAI was used to create the period function and help with general troubleshooting. The rest of the code was written by me.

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

    // Channel 4 registers (NR41 - NR44)
    logic [3:0]  vol_init;
    logic        env_dir;
    logic [2:0]  env_pace;
    logic [3:0]  clk_shift;
    logic        width7;
    logic [2:0]  div_code;
    logic        len_en;

    // Internal state for the LFSR timer, the LFSR itself, and the envelope
    logic [6:0]  len_cnt;
    logic [19:0] tcnt;
    logic [14:0] lfsr;
    logic [3:0]  vol;
    logic [2:0]  env_cnt;

    // The DAC is on if the initial volume or the envelope direction is set
    wire dac_on = |{vol_init, env_dir};

    // Dots between LFSR steps. The result only matters for shifts up to 13.
    function automatic logic [19:0] period(input logic [2:0] d, input logic [3:0] s);
        logic [19:0] base;
        base = (d == 3'd0) ? 20'd8 : {13'd0, d, 4'b0000};
        return base << s;
    endfunction

    // The LFSR stops running for clock shifts of 14 and 15
    wire lfsr_run = (clk_shift < 4'd14);
    // The new top bit is the XOR of the bottom two bits
    wire fb = lfsr[0] ^ lfsr[1];

    // Outputs the envelope volume while the LFSR's bottom bit is 0, and 0 if the channel is off
    assign out = (enabled && dac_on && !lfsr[0]) ? vol : 4'd0;

    // Register readback (unused bits read as 1)
    always_comb begin
        case (reg_sel)
            3'd2:    rdata = {vol_init, env_dir, env_pace};
            3'd3:    rdata = {clk_shift, width7, div_code};
            3'd4:    rdata = {1'b1, len_en, 6'h3F};
            default: rdata = 8'hFF;
        endcase
    end

    // Handles the LFSR timer, length counter, envelope, and register writes
    always_ff @(posedge clk) begin
        if (rst || !power) begin
            // Confirm that these values are correct
            vol_init  <= 4'd0;
            env_dir <= 1'b0;
            env_pace <= 3'd0;
            clk_shift <= 4'd0;  
            width7  <= 1'b0;  
            div_code <= 3'd0;
            len_en    <= 1'b0;
            len_cnt   <= 7'd0;
            tcnt      <= 20'd1;
            lfsr      <= 15'h7FFF;
            vol       <= 4'd0;
            env_cnt   <= 3'd0;
            enabled   <= 1'b0;
        end else begin
            // When the timer runs out, reload it and shift the LFSR (also into bit 6 in 7-bit mode)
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

            // Register writes from the CPU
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
                        if (wdata[7]) begin                       // Trigger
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
