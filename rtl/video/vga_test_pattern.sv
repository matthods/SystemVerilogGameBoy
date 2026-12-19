// vga_test_pattern.sv
// Written by: Matthew Hodorowski
// References:
//  - https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual
//  - https://projectf.io/posts/video-timings-vga-720p-1080p/
// Description: Chooses a color for the pixel at (x, y). Four patterns, picked by sel:
//   0  color bars         (confirms all three colors and the full width)
//   1  color gradient     (confirms every bit of every color works)
//   2  checkerboard       (confirms sharp edges and correct spacing)
//   3  Game Boy outline   (shows where the 480x432 Game Boy picture will
//                          sit: 160x144 scaled up 3x, centered)


// AI Disclosure: GenAI was used to assist in the module definition creation and creating the different test patterns

module vga_test_pattern (
    input  logic [9:0] x,
    input  logic [9:0] y,
    input  logic [1:0] sel,
    output logic [3:0] r,
    output logic [3:0] g,
    output logic [3:0] b
);

    // Game Boy picture area when scaled 3x and centered in 640x480
    localparam logic [9:0] GB_X0 = 10'd80;
    localparam logic [9:0] GB_X1 = 10'd559;
    localparam logic [9:0] GB_Y0 = 10'd24;
    localparam logic [9:0] GB_Y1 = 10'd455;
    localparam logic [9:0] EDGE  = 10'd3;      // outline thickness

    logic [2:0] bar;
    logic       inside_gb;
    logic       near_gb;
    logic [3:0] ramp_x;
    logic [3:0] ramp_y;

    assign bar    = 3'(x / 80);          // eight bars, each 80 pixels wide
    assign ramp_x = 4'(x / 40);          // 0..15 across the screen
    assign ramp_y = 4'(y / 30);          // 0..15 down the screen

    assign inside_gb = (x >= GB_X0) && (x <= GB_X1) &&
                       (y >= GB_Y0) && (y <= GB_Y1);

    // within 3 pixels of the Game Boy area (used to draw its outline)
    assign near_gb   = (x >= GB_X0 - EDGE) && (x <= GB_X1 + EDGE) &&
                       (y >= GB_Y0 - EDGE) && (y <= GB_Y1 + EDGE);

    always_comb begin
        {r, g, b} = 12'h000;

        case (sel)
            2'd0: begin   // color bars: white, yellow, cyan, green, magenta, red, blue, black
                case (bar)
                    3'd0:    {r, g, b} = 12'hFFF;
                    3'd1:    {r, g, b} = 12'hFF0;
                    3'd2:    {r, g, b} = 12'h0FF;
                    3'd3:    {r, g, b} = 12'h0F0;
                    3'd4:    {r, g, b} = 12'hF0F;
                    3'd5:    {r, g, b} = 12'hF00;
                    3'd6:    {r, g, b} = 12'h00F;
                    default: {r, g, b} = 12'h000;
                endcase
            end

            2'd1: begin   // red grows left to right, green grows top to bottom
                r = ramp_x;
                g = ramp_y;
                b = ~ramp_x;
            end

            2'd2: begin   // 32x32 pixel checkerboard
                if (x[5] ^ y[5]) {r, g, b} = 12'hFFF;
                else             {r, g, b} = 12'h000;
            end

            default: begin   // Game Boy screen area
                if (inside_gb)    {r, g, b} = 12'h9B0;   // Game Boy green
                else if (near_gb) {r, g, b} = 12'hFFF;   // white outline
                else              {r, g, b} = 12'h222;   // dark gray background
            end
        endcase
    end

endmodule