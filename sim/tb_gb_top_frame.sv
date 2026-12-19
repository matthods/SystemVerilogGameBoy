// tb_gb_top_frame.sv
// Runs the whole design with the Game Boy screen switched on (SW[2] = 1) and
// saves one complete VGA frame as frame.ppm, a plain-text image you can open
// in an image viewer (GIMP, IrfanView, Photoshop, or convert it to PNG online).
// It is a way to SEE what the monitor would show without the board.
//
// FRAME_TO_DUMP counts VGA frames from reset (each is 16.8 ms). The Game Boy
// picture needs one frame to be drawn first, so use 2 or more.
// The simulation takes a minute or so in Vivado.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_gb_top_frame;

    localparam int FRAME_TO_DUMP = 3;

    logic        clk = 1'b0;
    always #5 clk = ~clk;

    logic        resetn = 1'b0;
    logic [3:0]  sw     = 4'b0100;        // show the Game Boy screen, green palette
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    gb_top #(.ROM_INIT_FILE("D:/VivadoProjects/SystemVerilogGameBoy/roms/mem/demo_scroll.mem"), .VRAM_INIT_FILE("D:/VivadoProjects/SystemVerilogGameBoy/roms/mem/demo_vram.mem")) dut (
        .CLK100MHZ  (clk),
        .CPU_RESETN (resetn),
        .SW         ({12'h000, sw}),
        .BTNU       (1'b0), // not pressed
        .BTND       (1'b0),
        .BTNL       (1'b0),
        .BTNR       (1'b0),
        .BTNC       (1'b0),
        .PS2_CLK    (1'b1), // keyboard idle
        .PS2_DATA   (1'b1),
        .UART_TXD_IN (1'b1),      // serial cable idle (no game being loaded)
        .LED        (led),
        .VGA_R      (vga_r),
        .VGA_G      (vga_g),
        .VGA_B      (vga_b),
        .VGA_HS     (vga_hs),
        .VGA_VS     (vga_vs)
    );

    // Collect the visible pixels. The color pins show the PREVIOUS pixel position,
    // so remember the position when the pixel is clocked in and store the color
    // one clock later.
    logic [11:0] img [0:640*480-1];
    logic        pend  = 1'b0;
    int          x_q   = 0;
    int          y_q   = 0;
    int          frame = 0;

    always @(posedge clk) begin
        if (pend) img[y_q * 640 + x_q] = {vga_r, vga_g, vga_b};
        pend <= dut.pix_ce && dut.v_active;
        x_q  <= int'(dut.vx);
        y_q  <= int'(dut.vy);
        if (dut.pix_ce && dut.vx == 10'd799 && dut.vy == 10'd524) frame <= frame + 1;
    end

    int fd;

    initial begin
        repeat (10) @(posedge clk);
        #1 resetn = 1'b1;

        wait (frame == FRAME_TO_DUMP);
        repeat (8) @(posedge clk);

        fd = $fopen("frame.ppm", "w");
        $fdisplay(fd, "P3");
        $fdisplay(fd, "640 480");
        $fdisplay(fd, "15");
        for (int i = 0; i < 640 * 480; i++)
            $fdisplay(fd, "%0d %0d %0d", img[i][11:8], img[i][7:4], img[i][3:0]);
        $fclose(fd);

        $display("Saved frame.ppm (VGA frame %0d). Program counter (LEDs) = %04h", FRAME_TO_DUMP, led);
        $display("DONE");
        $finish;
    end

    initial begin
        #500_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule