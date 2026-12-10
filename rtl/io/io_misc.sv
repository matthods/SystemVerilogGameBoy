// io_misc.sv
// Every I/O register except the PPU's (io_router sends FF40-FF4B to the PPU),
// plus the interrupt enable register at FFFF. Replaces io_temp.sv.
//
//   FF00        P1    joypad.sv
//   FF01-FF02   SB SC serial.sv
//   FF04-FF07   DIV TIMA TMA TAC   timer.sv
//   FF0F        IF    interrupt_ctrl.sv
//   FF10-FF3F   sound apu.sv (registers and wave RAM)
//   FFFF        IE    interrupt_ctrl.sv
//   anything else reads 0xFF, writes are ignored
//
// TIMING: io_rdata and ie_rdata are registered (valid the clock after the
// address), as bus_system requires.
//
// MACHINE CYCLE: the timer and serial port count Game Boy machine cycles
// (1.048576 MHz), which is one in every 4 dot_ce pulses.

module io_misc #(
    parameter int SERIAL_TICKS = 4096   // machine cycles per serial byte; lower it in simulation
)(
    input  logic        clk,
    input  logic        rst,             // active high
    input  logic        dot_ce,          // Game Boy dot clock enable (about 4.19 MHz)
    output logic        tick,            // one pulse per machine cycle (for the OAM DMA)

    // From io_router (FF00-FF7F except the PPU registers)
    input  logic [6:0]  io_addr,         // 0 = FF00 ... 7F = FF7F
    input  logic        io_we,
    input  logic [7:0]  io_wdata,
    output logic [7:0]  io_rdata,

    // From bus_system (FFFF)
    input  logic        ie_we,
    input  logic [7:0]  ie_wdata,
    output logic [7:0]  ie_rdata,

    // Interrupts
    input  logic        vblank_irq,      // from the PPU
    input  logic        stat_irq,        // from the PPU
    output logic [4:0]  irq_pending,     // to the CPU
    input  logic [4:0]  irq_ack,         // from the CPU

    // Board buttons, 1 = pressed: {Start, Select, B, A, Down, Up, Left, Right}
    input  logic [7:0]  buttons,

    // Bytes sent out of the serial port (Blargg test results)
    output logic        serial_tx_valid,
    output logic [7:0]  serial_tx_data,

    // Sound: mono level for the PWM output (0 - 480)
    output logic [8:0]  audio_sample
);

    // ---------------------------------------------------------------
    // Machine cycle tick: every 4th dot_ce
    // ---------------------------------------------------------------
    logic [1:0] dot_cnt;

    always_ff @(posedge clk) begin
        if (rst)         dot_cnt <= 2'd0;
        else if (dot_ce) dot_cnt <= dot_cnt + 2'd1;
    end

    assign tick = dot_ce && (dot_cnt == 2'd3);

    // ---------------------------------------------------------------
    // Address decode
    // ---------------------------------------------------------------
    logic p1_hit, sb_hit, sc_hit, timer_hit, if_hit;

    assign p1_hit    = (io_addr == 7'h00);
    assign sb_hit    = (io_addr == 7'h01);
    assign sc_hit    = (io_addr == 7'h02);
    assign timer_hit = (io_addr >= 7'h04) && (io_addr <= 7'h07);
    assign if_hit    = (io_addr == 7'h0F);

    // ---------------------------------------------------------------
    // Joypad
    // ---------------------------------------------------------------
    logic [7:0] p1_rdata;
    logic       joypad_irq;

    joypad u_joypad (
        .clk        (clk),
        .rst        (rst),
        .sel        (p1_hit),
        .we         (io_we),
        .wdata      (io_wdata),
        .rdata      (p1_rdata),
        .buttons    (buttons),
        .joypad_irq (joypad_irq)
    );

    // ---------------------------------------------------------------
    // Serial
    // ---------------------------------------------------------------
    logic [7:0] serial_rdata;
    logic       serial_irq;

    serial #(.TRANSFER_TICKS(SERIAL_TICKS)) u_serial (
        .clk        (clk),
        .rst        (rst),
        .tick       (tick),
        .sb_sel     (sb_hit),
        .sc_sel     (sc_hit),
        .we         (io_we),
        .wdata      (io_wdata),
        .rdata      (serial_rdata),
        .serial_irq (serial_irq),
        .tx_valid   (serial_tx_valid),
        .tx_data    (serial_tx_data)
    );

    // ---------------------------------------------------------------
    // Timer
    // ---------------------------------------------------------------
    logic [7:0] timer_rdata;
    logic       timer_irq;

    timer u_timer (
        .clk       (clk),
        .rst       (rst),
        .tick      (tick),
        .sel       (timer_hit),
        .reg_addr  (io_addr[1:0]),
        .we        (io_we),
        .wdata     (io_wdata),
        .rdata     (timer_rdata),
        .timer_irq (timer_irq)
    );

    // ---------------------------------------------------------------
    // Sound
    // ---------------------------------------------------------------
    logic [7:0] apu_rdata;
    logic [3:0] apu_ch_on;

    apu u_apu (
        .clk      (clk),
        .rst      (rst),
        .dot_ce   (dot_ce),
        .io_addr  (io_addr),
        .io_we    (io_we),
        .io_wdata (io_wdata),
        .io_rdata (apu_rdata),
        .sample   (audio_sample),
        .ch_on    (apu_ch_on)
    );

    // ---------------------------------------------------------------
    // Interrupt controller
    // ---------------------------------------------------------------
    logic [7:0] if_rdata;

    interrupt_ctrl u_irq (
        .clk         (clk),
        .rst         (rst),
        .if_we       (io_we && if_hit),
        .ie_we       (ie_we),
        .wdata       (ie_we ? ie_wdata : io_wdata),
        .if_rdata    (if_rdata),
        .ie_rdata    (ie_rdata),
        .vblank_irq  (vblank_irq),
        .stat_irq    (stat_irq),
        .timer_irq   (timer_irq),
        .serial_irq  (serial_irq),
        .joypad_irq  (joypad_irq),
        .irq_ack     (irq_ack),
        .irq_pending (irq_pending)
    );

    // ---------------------------------------------------------------
    // Read data: every block's data is registered, so pick between them
    // with the address from the previous clock
    // ---------------------------------------------------------------
    logic [6:0] io_addr_q;

    always_ff @(posedge clk) io_addr_q <= io_addr;

    wire apu_hit_q = (io_addr_q >= 7'h10) && (io_addr_q <= 7'h3F);

    always_comb begin
        if (apu_hit_q) io_rdata = apu_rdata;
        else case (io_addr_q)
            7'h00:                     io_rdata = p1_rdata;
            7'h01, 7'h02:              io_rdata = serial_rdata;
            7'h04, 7'h05, 7'h06, 7'h07: io_rdata = timer_rdata;
            7'h0F:                     io_rdata = if_rdata;
            default:                   io_rdata = 8'hFF;
        endcase
    end

endmodule
