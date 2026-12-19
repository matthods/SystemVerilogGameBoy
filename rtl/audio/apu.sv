// apu.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#audio-overview
//  - https://gbdev.io/pandocs/Audio_Registers.html
//  - https://gbdev.gg8.se/wiki/articles/Gameboy_sound_hardware
//
// Description: This is the top of the sound hardware. It decodes the sound registers (FF10-FF3F, including master volume, panning and the power bit) and holds wave RAM. It runs the frame sequencer that times the length, sweep and envelope units, and mixes the four channels into one 0-480 sample
//
// AI Disclosure: GenAI was used to help with some of the register readback logic, and general troubleshooting. The rest of the code was written by me or taken from the available code from Lab 5.

module apu (
    input  logic       clk,
    input  logic       rst,
    input  logic       dot_ce,

    // I/O bus (only FF10-FF3F is used)
    input  logic [6:0] io_addr,
    input  logic       io_we,
    input  logic [7:0] io_wdata,
    output logic [7:0] io_rdata,

    output logic [8:0] sample,         // Mono output level, 0 - 480
    output logic [8:0] sample_l,       // Left output level, 0 - 480
    output logic [8:0] sample_r,       // Right output level, 0 - 480
    output logic [3:0] ch_on           // Channels playing (also readable in NR52)
);

    // Address decode
    wire ch1_hit  = (io_addr >= 7'h10) && (io_addr <= 7'h14);
    wire ch2_hit  = (io_addr >= 7'h15) && (io_addr <= 7'h19);
    wire ch3_hit  = (io_addr >= 7'h1A) && (io_addr <= 7'h1E);
    wire ch4_hit  = (io_addr >= 7'h1F) && (io_addr <= 7'h23);
    wire nr50_hit = (io_addr == 7'h24);
    wire nr51_hit = (io_addr == 7'h25);
    wire nr52_hit = (io_addr == 7'h26);
    wire wave_hit = (io_addr >= 7'h30) && (io_addr <= 7'h3F);


    // Master registers
    logic       power;          // NR52 (bit 7 turns the APU on/off and bits 3:0 are the read-only channel flags)
    logic [7:0] nr50;           // NR50 handles master volume (left [6:4], right [2:0])
    logic [7:0] nr51;           // NR51 handles panning (one bit per channel, left [7:4], right [3:0])

    // Writes to NR50 and NR51 only work while the APU is on, and turning it off clears both
    always_ff @(posedge clk) begin
        // I'm not sure if these are the real hardware's reset values, but it seems to work fine.
        if (rst) begin
            power <= 1'b1;
            nr50  <= 8'h77;
            nr51  <= 8'hF3;
        end else if (io_we) begin
            if (nr52_hit) power <= io_wdata[7];
            if (power) begin
                if (nr50_hit) nr50 <= io_wdata;
                if (nr51_hit) nr51 <= io_wdata;
            end
        end
        if (!rst && !power) begin
            nr50 <= 8'h00;
            nr51 <= 8'h00;
        end
    end


    // Frame sequencer
    logic [12:0] fs_cnt;
    logic [2:0]  fs_step;               // The step the next pulse performs
    wire frame_tick = dot_ce && (fs_cnt == 13'h1FFF);   // 8192 dots per step is 512 Hz

    // Counts 8192 dots per step and cycles through the 8 steps of the frame sequencer
    always_ff @(posedge clk) begin
        if (rst || !power) begin
            fs_cnt  <= 13'd0;
            fs_step <= 3'd0;
        end else if (dot_ce) begin
            fs_cnt <= fs_cnt + 13'd1;
            if (fs_cnt == 13'h1FFF) fs_step <= fs_step + 3'd1;
        end
    end

    // Length ticks on every even step (256 Hz), sweep on steps 2 and 6 (128 Hz), and envelope on step 7 (64 Hz)
    wire len_tick   = frame_tick && (fs_step[0] == 1'b0);
    wire sweep_tick = frame_tick && (fs_step == 3'd2 || fs_step == 3'd6);
    wire env_tick   = frame_tick && (fs_step == 3'd7);

    // Channels
    // Register writes are ignored while the APU is off
    wire wr_ok = io_we && power;

    logic [7:0] ch1_rd, ch2_rd, ch3_rd, ch4_rd, wave_rd;
    logic [3:0] ch1_out, ch2_out, ch3_out, ch4_out;
    logic       ch1_en, ch2_en, ch3_en, ch4_en;

    // Channel 1 (square wave with a frequency sweep)
    apu_square #(.HAS_SWEEP(1'b1)) u_ch1 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch1_hit), .reg_sel (3'(io_addr - 7'h10)), .wdata (io_wdata), .rdata (ch1_rd),
        .len_tick (len_tick), .env_tick (env_tick), .sweep_tick (sweep_tick),
        .enabled (ch1_en), .out (ch1_out)
    );

    // Channel 2 (square wave without a sweep)
    apu_square #(.HAS_SWEEP(1'b0)) u_ch2 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch2_hit), .reg_sel (3'(io_addr - 7'h15)), .wdata (io_wdata), .rdata (ch2_rd),
        .len_tick (len_tick), .env_tick (env_tick), .sweep_tick (1'b0),
        .enabled (ch2_en), .out (ch2_out)
    );

    // Channel 3 (plays the samples stored in wave RAM)
    apu_wave u_ch3 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch3_hit), .reg_sel (3'(io_addr - 7'h1A)), .wdata (io_wdata), .rdata (ch3_rd),
        .ram_wr (io_we && wave_hit), .ram_addr (io_addr[3:0]),
        .ram_wdata (io_wdata), .ram_rdata (wave_rd),
        .len_tick (len_tick),
        .enabled (ch3_en), .out (ch3_out)
    );

    // Channel 4 (noise)
    apu_noise u_ch4 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch4_hit), .reg_sel (3'(io_addr - 7'h1F)), .wdata (io_wdata), .rdata (ch4_rd),
        .len_tick (len_tick), .env_tick (env_tick),
        .enabled (ch4_en), .out (ch4_out)
    );

    // The channel on flags are read back through NR52
    assign ch_on = {ch4_en, ch3_en, ch2_en, ch1_en};


    // Read data (registered)
    always_ff @(posedge clk) begin
        if      (ch1_hit)  io_rdata <= ch1_rd;
        else if (ch2_hit)  io_rdata <= ch2_rd;
        else if (ch3_hit)  io_rdata <= ch3_rd;
        else if (ch4_hit)  io_rdata <= ch4_rd;
        else if (nr50_hit) io_rdata <= nr50;
        else if (nr51_hit) io_rdata <= nr51;
        else if (nr52_hit) io_rdata <= {power, 3'b111, ch_on};
        else if (wave_hit) io_rdata <= wave_rd;
        else               io_rdata <= 8'hFF;
    end

    // Mixer
    logic [5:0] left_sum, right_sum;     // 0 - 60

    // Adds up the channels that NR51 routes to each side (left uses bits 7:4, right uses bits 3:0)
    always_comb begin
        left_sum  = (nr51[4] ? {2'b00, ch1_out} : 6'd0) + (nr51[5] ? {2'b00, ch2_out} : 6'd0)
                  + (nr51[6] ? {2'b00, ch3_out} : 6'd0) + (nr51[7] ? {2'b00, ch4_out} : 6'd0);
        right_sum = (nr51[0] ? {2'b00, ch1_out} : 6'd0) + (nr51[1] ? {2'b00, ch2_out} : 6'd0)
                  + (nr51[2] ? {2'b00, ch3_out} : 6'd0) + (nr51[3] ? {2'b00, ch4_out} : 6'd0);
    end

    // Volume control and final output
    // Multiplies each side by its NR50 volume, and the mono sample is the average of both sides
    wire [3:0] left_vol  = {1'b0, nr50[6:4]} + 4'd1;     // 1 - 8
    wire [3:0] right_vol = {1'b0, nr50[2:0]} + 4'd1;
    wire [9:0] left_mix  = left_sum  * left_vol;         // 0 - 480
    wire [9:0] right_mix = right_sum * right_vol;
    wire [10:0] mono_sum = {1'b0, left_mix} + {1'b0, right_mix};

    // Mono audio mostly works, but I haven't been able to fully test the stereo output yet
    always_ff @(posedge clk) begin
        sample   <= mono_sum[9:1];
        sample_l <= left_mix[8:0];
        sample_r <= right_mix[8:0];
    end

endmodule
