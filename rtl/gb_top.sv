// gb_top.sv
// Top level: connects the CPU, the memory system, the PPU, and the VGA output.
//
//   CPU  <-->  bus_system (decoder + ROM with MBC1/3/5 bank switching, cartridge RAM, VRAM, WRAM, OAM, HRAM)  <-->  io_router --> PPU registers
//                                                                          \-> io_misc (joypad, timer, serial, IF, IE)
//   apu (inside io_misc): FF10-FF3F, four sound channels --> audio_pwm --> AUD_PWM
//   PPU --> ppu_render (bg_fetch, then sprite_engine) --> framebuffer --> scaler --> VGA
//   oam_dma: FF46 copies the sprite list into OAM, sharing the bus with the CPU
//
// SWITCHES
//   SW[2] = 0 : VGA shows the test pattern chosen by SW[1:0]
//   SW[2] = 1 : VGA shows the Game Boy screen (160x144, scaled 3x, centered)
//   SW[3] = 1 : gray palette instead of Game Boy green
//   SW[5:4]   : sound volume  00 = quarter (default), 01 = half, 10 = full, 11 = off
// LEDs show the CPU's program counter. The red CPU RESET button restarts.
//
// GAME BOY BUTTONS (the board and a keyboard both work, at the same time)
//   Game Boy   board          USB keyboard (USB HOST port)
//   D-pad      BTNU/D/L/R     arrow keys
//   A          BTNC           X
//   B          SW[13]         Z
//   Select     SW[14]         Space
//   Start      SW[15]         Enter
// B, Select and Start are switches because the board has only 5 push
// buttons: flip them on and back off for a press.
//
// One 100 MHz clock drives everything. Slower rates come from clock
// ENABLES (one-cycle pulses), the same idea as the VGA pixel enable:
//   cpu_ce : every 48 clocks = 2.083 MHz. The CPU does about two steps
//            per real Game Boy machine cycle (1.049 MHz), so this runs it
//            at about real speed (0.7% slow).
//   dot_ce : every 24 clocks = 4.167 MHz, the Game Boy "dot" clock the PPU
//            uses (real: 4.194 MHz).

module gb_top #(
    // THE BUILT-IN GAME: the board plays this until another one is sent over the
    // USB cable (scripts/loadgame.ps1). INIT_* describe it (what cart_config.sv
    // would work out from its header):
    //   game              ROM_INIT_FILE        INIT_ROM_BANKS  INIT_MBC_TYPE  INIT_RAM_BANKS
    //   Tetris            tetris.mem           2               0              0
    //   Super Mario Land  SuperMarioLand.mem   4               1              0
    // INIT_ROM_BANKS = the .gb file size / 16 KB.
    // INIT_MBC_TYPE comes from the cartridge type byte at 0147 in the ROM header:
    //   00 -> 0 (none)   01-03 -> 1 (MBC1)   0F-13 -> 3 (MBC3, with clock)   19-1E -> 5 (MBC5)
    // INIT_RAM_BANKS comes from the RAM size byte at 0149: 00 -> 0, 01-02 -> 1,
    //   03 -> 4, 05 -> 8, 04 -> 16 (banks of 8 KB).
    parameter string ROM_INIT_FILE  = "tetris.mem",
    parameter string VRAM_INIT_FILE = "",                  // optional picture preloaded into video RAM
    parameter int    INIT_ROM_BANKS = 2,
    parameter int    INIT_MBC_TYPE  = 0,
    parameter int    INIT_RAM_BANKS = 0,
    // THE SIZE OF THE MEMORIES (what a loaded game has to fit in). A byte-wide
    // ROM takes 4 KB per block RAM and the board has 135, so 16 banks (256 KB)
    // is the practical maximum; a game bigger than ROM_BANKS * 16 KB is refused.
    parameter int    ROM_BANKS      = 16,     // 256 KB of cartridge ROM
    parameter int    RAM_BANKS      = 4,      // 32 KB of cartridge RAM
    parameter int    UART_CLKS_PER_BIT = 100,  // 100 MHz / 1,000,000 baud
    // Simulation speed-ups (leave the defaults for the board):
    parameter int    CE_DIV         = 48,     // clocks per cpu_ce; must be even
    parameter int    SERIAL_TICKS   = 4096    // machine cycles per serial byte
)(
    input  logic        CLK100MHZ,
    input  logic        CPU_RESETN,    // red button, active low
    input  logic [15:0] SW,            // [3:0] display, [5:4] volume, [15:13] Start/Select/B
    input  logic        BTNU,          // D-pad
    input  logic        BTND,
    input  logic        BTNL,
    input  logic        BTNR,
    input  logic        BTNC,          // A
    input  logic        PS2_CLK,       // USB keyboard, passed on as PS/2 by the board
    input  logic        PS2_DATA,
    output logic [15:0] LED,
    output logic [3:0]  VGA_R,
    output logic [3:0]  VGA_G,
    output logic [3:0]  VGA_B,
    output logic        VGA_HS,
    output logic        VGA_VS,
    output logic        AUD_PWM,       // sound: PWM into the board's filter and amplifier
    output logic        AUD_SD,        // amplifier on
    input  logic        UART_TXD_IN,   // USB serial cable, from the PC (named for the PC's side)
    output logic        UART_RXD_OUT   // ... and back to the PC
);

    // ---------------------------------------------------------------
    // Reset and switch synchronizers (2 flip-flops in a row)
    // ---------------------------------------------------------------
    logic [1:0] rst_sync = 2'b11;
    logic [5:0] sw_meta  = 6'b000000;
    logic [5:0] sw_sync  = 6'b000000;
    logic       rst_btn;       // the reset button, synchronized
    logic       rst;           // the whole Game Boy's reset: the button, or a game loading
    logic       loading;       // the ROM loader is storing a game (rom_loader.sv)

    always_ff @(posedge CLK100MHZ) begin
        rst_sync <= {rst_sync[0], ~CPU_RESETN};
        sw_meta  <= SW[5:0];
        sw_sync  <= sw_meta;
    end
    assign rst_btn = rst_sync[1];
    assign rst     = rst_btn | loading;   // the Game Boy is held in reset while a game loads

    // ---------------------------------------------------------------
    // Clock enables
    // ---------------------------------------------------------------
    // With CE_DIV = 48: counts 0 .. 47, cpu_ce on 47, dot_ce on 23 and 47.
    // A smaller CE_DIV runs everything faster but keeps the same ratios.
    logic [$clog2(CE_DIV)-1:0] ce_cnt = '0;
    logic cpu_ce, dot_ce;

    always_ff @(posedge CLK100MHZ)
        ce_cnt <= (ce_cnt == CE_DIV - 1) ? '0 : ce_cnt + 1'b1;

    assign cpu_ce = (ce_cnt == CE_DIV - 1);
    assign dot_ce = (ce_cnt == CE_DIV / 2 - 1) || (ce_cnt == CE_DIV - 1);

    // ---------------------------------------------------------------
    // CPU
    // ---------------------------------------------------------------
    logic [15:0] cpu_addr;
    logic [7:0]  cpu_wdata, cpu_rdata;
    logic        cpu_rd, cpu_wr;
    logic [4:0]  irq_pending, irq_ack;
    logic        cpu_halted;
    logic [15:0] cpu_pc;

    // ---------------------------------------------------------------
    // Game loader: a game sent over the USB serial cable replaces the one in
    // ROM memory, and cart_config works out its mapper, size and RAM from the
    // header, so no rebuild is needed to change game.
    // ---------------------------------------------------------------
    localparam int LOAD_AW = $clog2(ROM_BANKS) + 14;

    logic                load_we;
    logic [LOAD_AW-1:0]  load_addr;
    logic [7:0]          load_data;
    logic [23:0]         load_len;

    rom_loader #(
        .CLKS_PER_BIT (UART_CLKS_PER_BIT),
        .ADDR_W       (LOAD_AW),
        .ROM_BYTES    (ROM_BANKS * 16384)
    ) u_loader (
        .clk       (CLK100MHZ),
        .rst       (rst_btn),
        .rx        (UART_TXD_IN),
        .tx        (UART_RXD_OUT),
        .loading   (loading),
        .rom_len   (load_len),
        .rom_we    (load_we),
        .rom_waddr (load_addr),
        .rom_wdata (load_data)
    );

    logic [2:0] cfg_mbc_type;
    logic [8:0] cfg_rom_mask;
    logic       cfg_ram_present;
    logic [3:0] cfg_ram_mask;

    cart_config #(
        .ADDR_W         (LOAD_AW),
        .INIT_MBC_TYPE  (INIT_MBC_TYPE),
        .INIT_ROM_BANKS (INIT_ROM_BANKS),
        .INIT_RAM_BANKS (INIT_RAM_BANKS)
    ) u_cart_cfg (
        .clk         (CLK100MHZ),
        .load_we     (load_we),
        .load_addr   (load_addr),
        .load_data   (load_data),
        .rom_len     (load_len),
        .mbc_type    (cfg_mbc_type),
        .rom_mask    (cfg_rom_mask),
        .ram_present (cfg_ram_present),
        .ram_mask    (cfg_ram_mask)
    );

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
    logic [6:0]  io_addr;
    logic        io_we;
    logic [7:0]  io_wdata, io_rdata;
    logic        ie_we;
    logic [7:0]  ie_wdata, ie_rdata;
    logic        bus_error;
    logic [12:0] ren_vram_addr;          // the renderer's read port into video RAM
    logic [7:0]  ren_vram_rdata;

    // The OAM DMA shares the bus with the CPU. It only reads on clocks where
    // the CPU is not using the bus (see oam_dma.sv), so the CPU never waits.
    logic        dma_bus_rd;
    logic [15:0] dma_bus_addr;
    logic        dma_oam_we;
    logic [7:0]  dma_oam_addr, dma_oam_wdata;
    logic [7:0]  ren_oam_addr, ren_oam_rdata;   // the sprite engine's read port into OAM

    bus_system #(
        .ROM_INIT_FILE  (ROM_INIT_FILE),
        .VRAM_INIT_FILE (VRAM_INIT_FILE),
        .ROM_BANKS      (ROM_BANKS),
        .RAM_BANKS      (RAM_BANKS),
        .CLK_HZ         (100_000_000)
    ) u_bus (
        .clk            (CLK100MHZ),
        .rst            (rst),
        .master_addr    (dma_bus_rd ? dma_bus_addr : cpu_addr),
        .master_valid   (cpu_rd | cpu_wr | dma_bus_rd),
        .master_wr      (cpu_wr),
        .master_wdata   (cpu_wdata),
        .master_rdata   (cpu_rdata),          // the DMA reads these wires too
        .ppu_vram_addr  (ren_vram_addr),
        .ppu_vram_rdata (ren_vram_rdata),
        .ppu_oam_addr   (ren_oam_addr),
        .ppu_oam_rdata  (ren_oam_rdata),
        .dma_oam_we     (dma_oam_we),
        .dma_oam_addr   (dma_oam_addr),
        .dma_oam_wdata  (dma_oam_wdata),
        .io_addr        (io_addr),
        .io_we          (io_we),
        .io_wdata       (io_wdata),
        .io_rdata       (io_rdata),
        .ie_we          (ie_we),
        .ie_wdata       (ie_wdata),
        .ie_rdata       (ie_rdata),
        .cfg_mbc_type    (cfg_mbc_type),
        .cfg_rom_mask    (cfg_rom_mask),
        .cfg_ram_present (cfg_ram_present),
        .cfg_ram_mask    (cfg_ram_mask),
        .load_we         (load_we),
        .load_addr       (load_addr),
        .load_data       (load_data),
        .ram_clear       (loading),
        .decode_error   (bus_error)
    );

    // ---------------------------------------------------------------
    // I/O router: FF40-FF4B goes to the PPU, the rest to the I/O block
    // ---------------------------------------------------------------
    logic [3:0] ppu_reg_addr;
    logic       ppu_reg_we;
    logic [7:0] ppu_reg_rdata;
    logic [6:0] misc_addr;
    logic       misc_we;
    logic [7:0] misc_rdata;

    io_router u_router (
        .clk        (CLK100MHZ),
        .io_addr    (io_addr),
        .io_we      (io_we),
        .io_rdata   (io_rdata),
        .ppu_addr   (ppu_reg_addr),
        .ppu_we     (ppu_reg_we),
        .ppu_rdata  (ppu_reg_rdata),
        .misc_addr  (misc_addr),
        .misc_we    (misc_we),
        .misc_rdata (misc_rdata)
    );

    // ---------------------------------------------------------------
    // PPU (timing, registers, interrupts)
    // ---------------------------------------------------------------
    logic       vblank_irq, stat_irq;
    logic [7:0] ppu_ly, ppu_lcdc, ppu_scy, ppu_scx, ppu_bgp, ppu_obp0, ppu_obp1, ppu_wy, ppu_wx;
    logic [8:0] ppu_dot;
    logic [1:0] ppu_mode;

    ppu u_ppu (
        .clk        (CLK100MHZ),
        .rst        (rst),
        .dot_ce     (dot_ce),
        .reg_addr   (ppu_reg_addr),
        .reg_we     (ppu_reg_we),
        .reg_wdata  (io_wdata),
        .reg_rdata  (ppu_reg_rdata),
        .vblank_irq (vblank_irq),
        .stat_irq   (stat_irq),
        .ly         (ppu_ly),
        .dot_x      (ppu_dot),
        .mode       (ppu_mode),
        .lcdc       (ppu_lcdc),
        .scy        (ppu_scy),
        .scx        (ppu_scx),
        .bgp        (ppu_bgp),
        .obp0       (ppu_obp0),
        .obp1       (ppu_obp1),
        .wy         (ppu_wy),
        .wx         (ppu_wx)
    );

    // ---------------------------------------------------------------
    // Game Boy buttons: board buttons/switches OR the keyboard
    // (1 = pressed: {Start, Select, B, A, Down, Up, Left, Right})
    // joypad.sv synchronizes the board inputs.
    // ---------------------------------------------------------------
    logic [7:0] board_buttons, kbd_buttons, gb_buttons;

    assign board_buttons = {SW[15], SW[14], SW[13], BTNC, BTND, BTNU, BTNL, BTNR};

    ps2_keyboard u_kbd (
        .clk      (CLK100MHZ),
        .rst      (rst),
        .ps2_clk  (PS2_CLK),
        .ps2_data (PS2_DATA),
        .buttons  (kbd_buttons)
    );

    assign gb_buttons = board_buttons | kbd_buttons;

    // ---------------------------------------------------------------
    // Other I/O registers and interrupts: joypad, serial,
    // timer, IF and IE
    // ---------------------------------------------------------------
    logic       mcycle_tick;            // one pulse per Game Boy machine cycle
    logic [8:0] audio_sample;           // mono sound level from the APU
    logic       serial_tx_valid;        // bytes sent out of the serial port
    logic [7:0] serial_tx_data;         // (testbenches print these)

    io_misc #(
        .SERIAL_TICKS (SERIAL_TICKS)
    ) u_io (
        .clk             (CLK100MHZ),
        .rst             (rst),
        .dot_ce          (dot_ce),
        .tick            (mcycle_tick),
        .io_addr         (misc_addr),
        .io_we           (misc_we),
        .io_wdata        (io_wdata),
        .io_rdata        (misc_rdata),
        .ie_we           (ie_we),
        .ie_wdata        (ie_wdata),
        .ie_rdata        (ie_rdata),
        .vblank_irq      (vblank_irq),
        .stat_irq        (stat_irq),
        .irq_pending     (irq_pending),
        .irq_ack         (irq_ack),
        .buttons         (gb_buttons),
        .serial_tx_valid (serial_tx_valid),
        .serial_tx_data  (serial_tx_data),
        .audio_sample    (audio_sample)
    );

    // ---------------------------------------------------------------
    // Sound output: the APU's level, scaled by SW[5:4], as a PWM pin
    // ---------------------------------------------------------------
    logic [8:0] audio_level;

    always_comb begin
        case (sw_sync[5:4])
            2'd0:    audio_level = audio_sample >> 2;
            2'd1:    audio_level = audio_sample >> 1;
            2'd2:    audio_level = audio_sample;
            default: audio_level = 9'd0;
        endcase
    end

    audio_pwm u_audio_pwm (
        .clk   (CLK100MHZ),
        .level (audio_level),
        .pwm   (AUD_PWM)
    );

    assign AUD_SD = 1'b1;

    // ---------------------------------------------------------------
    // OAM DMA: a write to FF46 copies XX00-XX9F into OAM (the sprite list)
    // ---------------------------------------------------------------
    logic dma_active;

    oam_dma u_dma (
        .clk       (CLK100MHZ),
        .rst       (rst),
        .tick      (mcycle_tick),
        .io_addr   (io_addr),
        .io_we     (io_we),
        .io_wdata  (io_wdata),
        .bus_busy  (cpu_rd | cpu_wr),
        .bus_rd    (dma_bus_rd),
        .bus_addr  (dma_bus_addr),
        .bus_rdata (cpu_rdata),
        .oam_we    (dma_oam_we),
        .oam_addr  (dma_oam_addr),
        .oam_wdata (dma_oam_wdata),
        .active    (dma_active)
    );

    // ---------------------------------------------------------------
    // Renderer: background and window (bg_fetch), then sprites (sprite_engine) on
    // each line, into the framebuffer that the scaler reads
    // ---------------------------------------------------------------
    logic [14:0] fb_raddr;
    logic [1:0]  fb_rdata;
    logic        ren_busy;

    ppu_render u_render (
        .clk        (CLK100MHZ),
        .rst        (rst),
        .mode       (ppu_mode),
        .ly         (ppu_ly),
        .lcdc       (ppu_lcdc),
        .scy        (ppu_scy),
        .scx        (ppu_scx),
        .bgp        (ppu_bgp),
        .obp0       (ppu_obp0),
        .obp1       (ppu_obp1),
        .wy         (ppu_wy),
        .wx         (ppu_wx),
        .vram_addr  (ren_vram_addr),
        .vram_rdata (ren_vram_rdata),
        .oam_addr   (ren_oam_addr),
        .oam_rdata  (ren_oam_rdata),
        .fb_raddr   (fb_raddr),
        .fb_rdata   (fb_rdata),
        .busy       (ren_busy)
    );

    // ---------------------------------------------------------------
    // LEDs show the program counter
    // ---------------------------------------------------------------
    assign LED = cpu_pc;

    // ---------------------------------------------------------------
    // VGA: timing, then either the test pattern or the Game Boy screen
    // ---------------------------------------------------------------
    logic [1:0] pix_div = 2'd0;
    logic       pix_ce;

    always_ff @(posedge CLK100MHZ) pix_div <= pix_div + 2'd1;
    assign pix_ce = (pix_div == 2'd3);          // 25 MHz pixel rate

    logic [9:0] vx, vy;
    logic       v_active, v_hs, v_vs;
    logic [3:0] pat_r, pat_g, pat_b;            // test pattern colors
    logic [3:0] gb_r,  gb_g,  gb_b;             // Game Boy screen colors
    logic [3:0] out_r, out_g, out_b;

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
        .sel (sw_sync[1:0]),
        .r   (pat_r),
        .g   (pat_g),
        .b   (pat_b)
    );

    scaler u_scaler (
        .clk          (CLK100MHZ),
        .x            (vx),
        .y            (vy),
        .palette_gray (sw_sync[3]),
        .fb_raddr     (fb_raddr),
        .fb_rdata     (fb_rdata),
        .r            (gb_r),
        .g            (gb_g),
        .b            (gb_b)
    );

    assign out_r = sw_sync[2] ? gb_r : pat_r;
    assign out_g = sw_sync[2] ? gb_g : pat_g;
    assign out_b = sw_sync[2] ? gb_b : pat_b;

    always_ff @(posedge CLK100MHZ) begin
        if (pix_ce) begin
            VGA_R  <= v_active ? out_r : 4'h0;
            VGA_G  <= v_active ? out_g : 4'h0;
            VGA_B  <= v_active ? out_b : 4'h0;
            VGA_HS <= v_hs;
            VGA_VS <= v_vs;
        end
    end

endmodule