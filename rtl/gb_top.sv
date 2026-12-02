// gb_top.sv
// Top level: connects the CPU, the memory system, and the VGA output.
//
//   CPU  <-->  bus_system (decoder + ROM, VRAM, WRAM, HRAM)  <-->  io_temp
//
// STATUS: PPU not built yet, so the VGA output still shows the test pattern
// (SW[1:0] chooses it). The 16 LEDs show the CPU's program counter.
//
// One 100 MHz clock drives everything. Slower rates come from clock
// ENABLES (one-cycle pulses), the same idea as the VGA pixel enable:
//   cpu_ce : every 48 clocks = 2.083 MHz. The CPU does about two steps
//            per real Game Boy machine cycle (1.049 MHz), so this runs it
//            at about real speed (0.7% slow).
//   dot_ce : every 24 clocks = 4.167 MHz, the Game Boy "dot" clock the PPU
//            and timer will use (real: 4.194 MHz). Unused until they exist.

module gb_top #(
    parameter string ROM_INIT_FILE = "test_program.mem"
)(
    input  logic        CLK100MHZ,
    input  logic        CPU_RESETN,    // red button, active low
    input  logic [1:0]  SW,
    output logic [15:0] LED,
    output logic [3:0]  VGA_R,
    output logic [3:0]  VGA_G,
    output logic [3:0]  VGA_B,
    output logic        VGA_HS,
    output logic        VGA_VS
);

    // ---------------------------------------------------------------
    // Reset and switch synchronizers (2 flip-flops in a row)
    // ---------------------------------------------------------------
    logic [1:0] rst_sync = 2'b11;
    logic [1:0] sw_meta  = 2'b00;
    logic [1:0] sw_sync  = 2'b00;
    logic       rst;

    always_ff @(posedge CLK100MHZ) begin
        rst_sync <= {rst_sync[0], ~CPU_RESETN};
        sw_meta  <= SW;
        sw_sync  <= sw_meta;
    end
    assign rst = rst_sync[1];

    // ---------------------------------------------------------------
    // Clock enables
    // ---------------------------------------------------------------
    logic [5:0] ce_cnt = 6'd0;           // counts 0 .. 47
    logic       cpu_ce, dot_ce;

    always_ff @(posedge CLK100MHZ)
        ce_cnt <= (ce_cnt == 6'd47) ? 6'd0 : ce_cnt + 6'd1;

    assign cpu_ce = (ce_cnt == 6'd47);
    assign dot_ce = (ce_cnt == 6'd23) || (ce_cnt == 6'd47);   // not used yet

    // ---------------------------------------------------------------
    // CPU
    // ---------------------------------------------------------------
    logic [15:0] cpu_addr;
    logic [7:0]  cpu_wdata, cpu_rdata;
    logic        cpu_rd, cpu_wr;
    logic [4:0]  irq_pending, irq_ack;
    logic        cpu_halted;
    logic [15:0] cpu_pc;

    cpu u_cpu (
        .clk         (CLK100MHZ),
        .rst         (rst),
        .ce          (cpu_ce),
        .addr        (cpu_addr),
        .wdata       (cpu_wdata),
        .rdata       (cpu_rdata),
        .rd          (cpu_rd),
        .wr          (cpu_wr),
        .irq_pending (irq_pending),
        .irq_ack     (irq_ack),
        .halted      (cpu_halted),
        .dbg_pc      (cpu_pc)
    );

    // ---------------------------------------------------------------
    // Memory system
    // ---------------------------------------------------------------
    logic [6:0] io_addr;
    logic       io_we;
    logic [7:0] io_wdata, io_rdata;
    logic       ie_we;
    logic [7:0] ie_wdata, ie_rdata;
    logic       bus_error;

    bus_system #(
        .ROM_INIT_FILE (ROM_INIT_FILE)
    ) u_bus (
        .clk            (CLK100MHZ),
        .master_addr    (cpu_addr),
        .master_valid   (cpu_rd | cpu_wr),
        .master_wr      (cpu_wr),
        .master_wdata   (cpu_wdata),
        .master_rdata   (cpu_rdata),
        .ppu_vram_addr  (13'd0),          // PPU not built yet
        .ppu_vram_rdata (),
        .io_addr        (io_addr),
        .io_we          (io_we),
        .io_wdata       (io_wdata),
        .io_rdata       (io_rdata),
        .ie_we          (ie_we),
        .ie_wdata       (ie_wdata),
        .ie_rdata       (ie_rdata),
        .decode_error   (bus_error)
    );

    // ---------------------------------------------------------------
    // I/O registers and interrupts (TEMPORARY: replace with the real blocks)
    // ---------------------------------------------------------------
    io_temp u_io (
        .clk         (CLK100MHZ),
        .rst         (rst),
        .io_addr     (io_addr),
        .io_we       (io_we),
        .io_wdata    (io_wdata),
        .io_rdata    (io_rdata),
        .ie_we       (ie_we),
        .ie_wdata    (ie_wdata),
        .ie_rdata    (ie_rdata),
        .irq_req     (5'b00000),          // VBlank, STAT, timer, serial, joypad: none yet
        .irq_pending (irq_pending),
        .irq_ack     (irq_ack)
    );

    // ---------------------------------------------------------------
    // LEDs show the program counter
    // ---------------------------------------------------------------
    assign LED = cpu_pc;

    // ---------------------------------------------------------------
    // VGA test pattern (replaced by the PPU's picture later)
    // ---------------------------------------------------------------
    logic [1:0] pix_div = 2'd0;
    logic       pix_ce;

    always_ff @(posedge CLK100MHZ) pix_div <= pix_div + 2'd1;
    assign pix_ce = (pix_div == 2'd3);          // 25 MHz pixel rate

    logic [9:0] vx, vy;
    logic       v_active, v_hs, v_vs;
    logic [3:0] pat_r, pat_g, pat_b;

    vga_timing u_vga_timing (
        .clk    (CLK100MHZ),
        .rst    (rst),
        .pix_ce (pix_ce),
        .x      (vx),
        .y      (vy),
        .active (v_active),
        .hsync  (v_hs),
        .vsync  (v_vs)
    );

    vga_test_pattern u_vga_pattern (
        .x   (vx),
        .y   (vy),
        .sel (sw_sync),
        .r   (pat_r),
        .g   (pat_g),
        .b   (pat_b)
    );

    always_ff @(posedge CLK100MHZ) begin
        if (pix_ce) begin
            VGA_R  <= v_active ? pat_r : 4'h0;
            VGA_G  <= v_active ? pat_g : 4'h0;
            VGA_B  <= v_active ? pat_b : 4'h0;
            VGA_HS <= v_hs;
            VGA_VS <= v_vs;
        end
    end

endmodule