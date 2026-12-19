// vga_top.sv from LAB
// Used as reference for VGA files
module vga_top (
    input  logic       clk_in,
    output logic [2:0] vga_red,
    output logic [2:0] vga_green,
    output logic [1:0] vga_blue,
    output logic       vga_hsync,
    output logic       vga_vsync
);

    logic pxl_clk;

    // Internal signals
    logic [1:0]  S_red;
    logic        S_green;
    logic        S_blue;
    logic        S_vsync;
    logic [10:0] S_pixel_row;
    logic [10:0] S_pixel_col;

    // VGA driver only drives MSB of each color channel
    assign vga_red[0]   = 1'b0;
    assign vga_green[1:0] = 2'b00;
    assign vga_blue[0]    = 1'b0;
    
    vga_sync vga_driver (
        .pixel_clk(pxl_clk),
        .red_in   (S_red),
        .green_in (S_green),
        .blue_in  (S_blue),
        .red_out  (vga_red[2:1]),
        .green_out(vga_green[2]),
        .blue_out (vga_blue[1]),
        .hsync    (vga_hsync),
        .vsync    (S_vsync),
        .pixel_row(S_pixel_row),
        .pixel_col(S_pixel_col)
    );

    assign vga_vsync = S_vsync; //connect output vsync
    
    clk_wiz_0 clk_wiz_0_inst (
        .clk_in1 (clk_in),
        .clk_out1(pxl_clk)
    );

endmodule