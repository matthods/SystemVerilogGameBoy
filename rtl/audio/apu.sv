// apu.sv
// The Game Boy's sound hardware: four channels, the frame sequencer that
// times their length / sweep / envelope units, and the mixer.
//
//   FF10-FF14  channel 1  square with sweep   apu_square (HAS_SWEEP = 1)
//   FF15-FF19  channel 2  square              apu_square
//   FF1A-FF1E  channel 3  wave                apu_wave
//   FF1F-FF23  channel 4  noise               apu_noise
//   FF24       NR50  master volume:  -LLL -RRR  (the VIN bits are ignored)
//   FF25       NR51  panning: bits 7-4 = channels 4-1 to the left,
//                             bits 3-0 = channels 4-1 to the right
//   FF26       NR52  P--- 4321  power, and which channels are playing
//   FF30-FF3F  wave RAM
//
// While NR52 bit 7 is 0 the whole block is off: its registers read 0 and
// writes are ignored (except to NR52 and wave RAM).
//
// MIXING: each channel makes a 4-bit level. A side's level is the sum of the
// channels sent to it, times its master volume (1-8). The board has one
// speaker output, so `sample` is the average of the left and right sides:
// 0 - 480.
//
// TIMING: everything runs from dot_ce (the 4.19 MHz dot clock).
//   frame sequencer: a step every 8192 dots (512 Hz)
//     step 0,2,4,6: length    step 2,6: sweep    step 7: envelope
//
// io_rdata is registered (valid one clock after io_addr), like the other
// I/O blocks. Reset state: power on, NR50 = 77, NR51 = F3, channels silent.

module apu (
    input  logic       clk,
    input  logic       rst,
    input  logic       dot_ce,

    // I/O bus (the full address 0 = FF00 ... 7F = FF7F; only FF10-FF3F is used)
    input  logic [6:0] io_addr,
    input  logic       io_we,
    input  logic [7:0] io_wdata,
    output logic [7:0] io_rdata,

    output logic [8:0] sample,         // mono output level, 0 - 480
    output logic [3:0] ch_on           // channels playing (also readable in NR52)
);

    // ---------------------------------------------------------------
    // Address decode
    // ---------------------------------------------------------------
    wire ch1_hit  = (io_addr >= 7'h10) && (io_addr <= 7'h14);
    wire ch2_hit  = (io_addr >= 7'h15) && (io_addr <= 7'h19);
    wire ch3_hit  = (io_addr >= 7'h1A) && (io_addr <= 7'h1E);
    wire ch4_hit  = (io_addr >= 7'h1F) && (io_addr <= 7'h23);
    wire nr50_hit = (io_addr == 7'h24);
    wire nr51_hit = (io_addr == 7'h25);
    wire nr52_hit = (io_addr == 7'h26);
    wire wave_hit = (io_addr >= 7'h30) && (io_addr <= 7'h3F);

    // ---------------------------------------------------------------
    // Master registers
    // ---------------------------------------------------------------
    logic       power;
    logic [7:0] nr50, nr51;

    always_ff @(posedge clk) begin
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

    // ---------------------------------------------------------------
    // Frame sequencer
    // ---------------------------------------------------------------
    logic [12:0] fs_cnt;
    logic [2:0]  fs_step;               // the step the next pulse performs
    wire         frame_tick = dot_ce && (fs_cnt == 13'h1FFF);

    always_ff @(posedge clk) begin
        if (rst || !power) begin
            fs_cnt  <= 13'd0;
            fs_step <= 3'd0;
        end else if (dot_ce) begin
            fs_cnt <= fs_cnt + 13'd1;
            if (fs_cnt == 13'h1FFF) fs_step <= fs_step + 3'd1;
        end
    end

    wire len_tick   = frame_tick && (fs_step[0] == 1'b0);
    wire sweep_tick = frame_tick && (fs_step == 3'd2 || fs_step == 3'd6);
    wire env_tick   = frame_tick && (fs_step == 3'd7);

    // ---------------------------------------------------------------
    // Channels
    // ---------------------------------------------------------------
    wire wr_ok = io_we && power;

    logic [7:0] ch1_rd, ch2_rd, ch3_rd, ch4_rd, wave_rd;
    logic [3:0] ch1_out, ch2_out, ch3_out, ch4_out;
    logic       ch1_en, ch2_en, ch3_en, ch4_en;

    apu_square #(.HAS_SWEEP(1'b1)) u_ch1 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch1_hit), .reg_sel (3'(io_addr - 7'h10)), .wdata (io_wdata), .rdata (ch1_rd),
        .len_tick (len_tick), .env_tick (env_tick), .sweep_tick (sweep_tick),
        .enabled (ch1_en), .out (ch1_out)
    );

    apu_square #(.HAS_SWEEP(1'b0)) u_ch2 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch2_hit), .reg_sel (3'(io_addr - 7'h15)), .wdata (io_wdata), .rdata (ch2_rd),
        .len_tick (len_tick), .env_tick (env_tick), .sweep_tick (1'b0),
        .enabled (ch2_en), .out (ch2_out)
    );

    apu_wave u_ch3 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch3_hit), .reg_sel (3'(io_addr - 7'h1A)), .wdata (io_wdata), .rdata (ch3_rd),
        .ram_wr (io_we && wave_hit), .ram_addr (io_addr[3:0]),
        .ram_wdata (io_wdata), .ram_rdata (wave_rd),
        .len_tick (len_tick),
        .enabled (ch3_en), .out (ch3_out)
    );

    apu_noise u_ch4 (
        .clk (clk), .rst (rst), .dot_ce (dot_ce), .power (power),
        .wr  (wr_ok && ch4_hit), .reg_sel (3'(io_addr - 7'h1F)), .wdata (io_wdata), .rdata (ch4_rd),
        .len_tick (len_tick), .env_tick (env_tick),
        .enabled (ch4_en), .out (ch4_out)
    );

    assign ch_on = {ch4_en, ch3_en, ch2_en, ch1_en};

    // ---------------------------------------------------------------
    // Read data (registered)
    // ---------------------------------------------------------------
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

    // ---------------------------------------------------------------
    // Mixer
    // ---------------------------------------------------------------
    logic [5:0] left_sum, right_sum;     // 0 - 60

    always_comb begin
        left_sum  = (nr51[4] ? {2'b00, ch1_out} : 6'd0) + (nr51[5] ? {2'b00, ch2_out} : 6'd0)
                  + (nr51[6] ? {2'b00, ch3_out} : 6'd0) + (nr51[7] ? {2'b00, ch4_out} : 6'd0);
        right_sum = (nr51[0] ? {2'b00, ch1_out} : 6'd0) + (nr51[1] ? {2'b00, ch2_out} : 6'd0)
                  + (nr51[2] ? {2'b00, ch3_out} : 6'd0) + (nr51[3] ? {2'b00, ch4_out} : 6'd0);
    end

    wire [3:0] left_vol  = {1'b0, nr50[6:4]} + 4'd1;     // 1 - 8
    wire [3:0] right_vol = {1'b0, nr50[2:0]} + 4'd1;
    wire [9:0] left_mix  = left_sum  * left_vol;         // 0 - 480
    wire [9:0] right_mix = right_sum * right_vol;
    wire [10:0] mono_sum = {1'b0, left_mix} + {1'b0, right_mix};

    always_ff @(posedge clk) sample <= mono_sum[9:1];

endmodule
