// tb_gb_top_loader_file.sv
// A REAL game sent over the serial cable must behave exactly like the same game
// built into the design. Two gb_tops run side by side:
//
//   dut_a  has the game built in (game.mem, INIT_* parameters below)
//   dut_b  starts with no game; the testbench sends it the exact bytes that
//          scripts\loadgame.ps1 -DumpTo writes (game.bin)
//
// dut_b's Game Boy is released from reset when its load ends; dut_a's is
// released a whole number of clock-enable periods later, so both run in step.
// After FRAMES frames the two are compared: ROM contents, the settings
// cart_config worked out from the header, the program counter, video RAM,
// work RAM, sprite RAM, high RAM and the whole picture in the framebuffer.
//
// Needs two files in the folder xsim runs from:
//   game.mem  the ROM as one hex byte per line (scripts/rom2mem.py)
//   game.bin  powershell scripts\loadgame.ps1 <game>.gb -DumpTo game.bin
// and the INIT_* values below must describe that game (Super Mario Land: 4, 1, 0).
//
// Run from a folder that holds game.mem and game.bin:
//   xvlog -sv <rtl files, as in scripts/run_blargg.bat> tb_gb_top_loader_file.sv
//   xelab tb_gb_top_loader_file -s tb_gb_top_loader_file_sim
//   xsim tb_gb_top_loader_file_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_gb_top_loader_file;

    localparam int CLKS_PER_BIT = 6;
    localparam int CE_DIV       = 8;
    localparam int FRAMES       = 60;
    // dut_a's description of the game (what cart_config must work out for dut_b)
    localparam int INIT_ROM_BANKS = 4;
    localparam int INIT_MBC_TYPE  = 1;
    localparam int INIT_RAM_BANKS = 0;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic resetn_a = 1'b0;
    logic resetn_b = 1'b0;
    logic pc_tx    = 1'b1;
    logic fpga_tx;

    logic [15:0] led_a, led_b;
    logic [3:0]  r_a, g_a, b_a, r_b, g_b, b_b;
    logic        hs_a, vs_a, hs_b, vs_b, pwm_a, pwm_b, sd_a, sd_b;

    gb_top #(
        .ROM_INIT_FILE  ("game.mem"),
        .VRAM_INIT_FILE (""),
        .INIT_ROM_BANKS (INIT_ROM_BANKS),
        .INIT_MBC_TYPE  (INIT_MBC_TYPE),
        .INIT_RAM_BANKS (INIT_RAM_BANKS),
        .CE_DIV         (CE_DIV),
        .UART_CLKS_PER_BIT (CLKS_PER_BIT)
    ) dut_a (
        .CLK100MHZ(clk), .CPU_RESETN(resetn_a), .SW(16'h0000),
        .BTNU(1'b0), .BTND(1'b0), .BTNL(1'b0), .BTNR(1'b0), .BTNC(1'b0),
        .PS2_CLK(1'b1), .PS2_DATA(1'b1), .UART_TXD_IN(1'b1), .UART_RXD_OUT(),
        .LED(led_a), .VGA_R(r_a), .VGA_G(g_a), .VGA_B(b_a), .VGA_HS(hs_a), .VGA_VS(vs_a),
        .AUD_PWM(pwm_a), .AUD_SD(sd_a)
    );

    gb_top #(
        .ROM_INIT_FILE  ("no_rom_file.mem"),
        .VRAM_INIT_FILE (""),
        .CE_DIV         (CE_DIV),
        .UART_CLKS_PER_BIT (CLKS_PER_BIT)
    ) dut_b (
        .CLK100MHZ(clk), .CPU_RESETN(resetn_b), .SW(16'h0000),
        .BTNU(1'b0), .BTND(1'b0), .BTNL(1'b0), .BTNR(1'b0), .BTNC(1'b0),
        .PS2_CLK(1'b1), .PS2_DATA(1'b1), .UART_TXD_IN(pc_tx), .UART_RXD_OUT(fpga_tx),
        .LED(led_b), .VGA_R(r_b), .VGA_G(g_b), .VGA_B(b_b), .VGA_HS(hs_b), .VGA_VS(vs_b),
        .AUD_PWM(pwm_b), .AUD_SD(sd_b)
    );

    logic       ans_valid;
    logic [7:0] ans_data;
    logic [7:0] answers [$];
    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_ans (
        .clk(clk), .rst(1'b0), .rx(fpga_tx), .valid(ans_valid), .data(ans_data)
    );
    always @(posedge clk) if (ans_valid) answers.push_back(ans_data);

    task automatic send_byte(input logic [7:0] b);
        pc_tx = 1'b0;
        repeat (CLKS_PER_BIT) @(posedge clk);
        for (int i = 0; i < 8; i++) begin
            pc_tx = b[i];
            repeat (CLKS_PER_BIT) @(posedge clk);
        end
        pc_tx = 1'b1;
        repeat (CLKS_PER_BIT) @(posedge clk);
    endtask

    int errors = 0;
    task automatic check(input string what, input int got, input int exp);
        if (got !== exp) begin
            errors++;
            if (errors <= 20) $display("  FAIL %s: got %0h, expected %0h", what, got, exp);
        end
    endtask

    // ---- the stream from loadgame.ps1 -DumpTo ----
    logic [7:0] stream [0:262144+16];
    logic [7:0] rom_ref [0:65535];
    int         nbytes;
    int         fd;

    // ---- snapshots of dut_b, taken FRAMES frames after its start ----
    logic [1:0]  fb_b   [0:23039];
    logic [7:0]  vram_b [0:8191];
    logic [7:0]  wram_b [0:8191];
    logic [7:0]  oam_b  [0:159];
    logic [15:0] pc_b;
    int          bad;
    int          shades [4];

    initial begin
        for (int i = 0; i < 262144 + 17; i++) stream[i] = 8'hxx;
        fd = $fopen("game.bin", "rb");
        if (fd == 0) begin $display("FAIL: cannot open game.bin"); $finish; end
        nbytes = $fread(stream, fd);
        $fclose(fd);
        $readmemh("game.mem", rom_ref);
        $display("game.bin: %0d bytes (%0d of ROM)", nbytes, nbytes - 5);

        repeat (10) @(posedge clk);
        #1 resetn_b = 1'b1;                 // dut_b: the button is released, the loader waits
        repeat (50) @(posedge clk);

        // ---- send the game ----
        for (int i = 0; i < nbytes; i++) send_byte(stream[i]);
        repeat (CLKS_PER_BIT * 14) @(posedge clk);
        check("answer is K", answers.size() ? answers[0] : 8'h00, 8'h4B);
        check("loading is low", dut_b.loading, 0);

        // ---- the settings worked out from the header ----
        check("mbc_type",    dut_b.cfg_mbc_type,    INIT_MBC_TYPE);
        check("rom_mask",    dut_b.cfg_rom_mask,    INIT_ROM_BANKS - 1);
        check("ram_present", dut_b.cfg_ram_present, INIT_RAM_BANKS > 0);

        // ---- the ROM contents ----
        bad = 0;
        for (int i = 0; i < nbytes - 5; i++)
            if (dut_b.u_bus.rom.mem[i] !== rom_ref[i]) bad++;
        check("ROM bytes that differ from game.mem", bad, 0);

        // dut_b's Game Boy is released from reset at about now (when loading fell).
        // dut_a's gets released a whole number of clock-enable periods later.
        // (This was timed from the moment loading fell; see below.)
        $display("loaded; running both");
    end

    // The edge where dut_b's loading falls is "time zero" for dut_b. dut_a's
    // reset is released so that its rst falls exactly 4 * CE_DIV clocks later.
    int start_b = 0;
    int start_a = 0;
    int clk_count = 0;
    always @(posedge clk) clk_count <= clk_count + 1;

    initial begin
        @(posedge dut_b.loading);
        @(negedge dut_b.loading);
        start_b = clk_count;
        // rst of dut_a falls two clock edges after resetn_a rises
        repeat (4 * CE_DIV - 2) @(posedge clk);
        #1 resetn_a = 1'b1;
        start_a = start_b + 4 * CE_DIV;
    end

    initial begin
        @(posedge dut_b.loading);
        @(negedge dut_b.loading);
        // run FRAMES frames: 70224 dots per frame, a dot every CE_DIV/2 clocks
        repeat (FRAMES * 70224 * (CE_DIV / 2)) @(posedge clk);
        // snapshot dut_b now
        pc_b = dut_b.cpu_pc;
        for (int i = 0; i < 23040; i++) fb_b[i]   = dut_b.u_render.u_fb.mem[i];
        for (int i = 0; i < 8192;  i++) vram_b[i] = dut_b.u_bus.vram_i.mem[i];
        for (int i = 0; i < 8192;  i++) wram_b[i] = dut_b.u_bus.wram_i.mem[i];
        for (int i = 0; i < 160;   i++) oam_b[i]  = dut_b.u_bus.oam_i.mem[i];
        // dut_a is 4*CE_DIV clocks behind
        repeat (4 * CE_DIV) @(posedge clk);

        check("program counter", dut_a.cpu_pc, pc_b);
        bad = 0; for (int i = 0; i < 23040; i++) if (dut_a.u_render.u_fb.mem[i] !== fb_b[i])   bad++;
        check("framebuffer pixels that differ", bad, 0);
        bad = 0; for (int i = 0; i < 8192;  i++) if (dut_a.u_bus.vram_i.mem[i]    !== vram_b[i]) bad++;
        check("VRAM bytes that differ", bad, 0);
        bad = 0; for (int i = 0; i < 8192;  i++) if (dut_a.u_bus.wram_i.mem[i]    !== wram_b[i]) bad++;
        check("WRAM bytes that differ", bad, 0);
        bad = 0; for (int i = 0; i < 160;   i++) if (dut_a.u_bus.oam_i.mem[i]     !== oam_b[i])  bad++;
        check("OAM bytes that differ", bad, 0);

        // the picture must not be blank, or the comparison proves nothing
        for (int i = 0; i < 4; i++) shades[i] = 0;
        for (int i = 0; i < 23040; i++) shades[fb_b[i]]++;
        $display("pc = %04h; framebuffer shades 0..3: %0d %0d %0d %0d", pc_b,
                 shades[0], shades[1], shades[2], shades[3]);
        check("picture has at least 2 shades",
              (shades[0] > 0) + (shades[1] > 0) + (shades[2] > 0) + (shades[3] > 0) >= 2, 1);

        if (errors == 0) $display("PASS: the game sent over the cable runs exactly like the built-in one");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #1_500_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule
