// scaler.sv
// Turns the VGA position (x, y) into a color from the Game Boy framebuffer.
//
// The Game Boy picture is 160 x 144. Each Game Boy pixel becomes a 3 x 3
// block of screen pixels, so the picture is 480 x 432 and sits centered on
// the 640 x 480 screen, starting at (80, 24):
//
//     screen x 80..559  ->  Game Boy column (x - 80) / 3   = 0..159
//     screen y 24..455  ->  Game Boy line   (y - 24) / 3   = 0..143
//
// Around the picture there is a 3-pixel white outline, and dark gray outside.
//
// TIMING: x and y change once per VGA pixel (every 4 clocks in gb_top).
// The address is registered, then the framebuffer adds one more clock, so
// the color is ready two clocks after x and y change.
//
// palette_gray = 0: Game Boy greens   palette_gray = 1: grays

module scaler (
    input  logic        clk,
    input  logic [9:0]  x,
    input  logic [9:0]  y,
    input  logic        palette_gray,

    output logic [14:0] fb_raddr,
    input  logic [1:0]  fb_rdata,

    output logic [3:0]  r,
    output logic [3:0]  g,
    output logic [3:0]  b
);

    localparam logic [9:0] BOX_X0 = 10'd80;
    localparam logic [9:0] BOX_X1 = 10'd560;    // one past the last column
    localparam logic [9:0] BOX_Y0 = 10'd24;
    localparam logic [9:0] BOX_Y1 = 10'd456;    // one past the last line
    localparam logic [9:0] EDGE   = 10'd3;      // outline thickness

    wire in_box = (x >= BOX_X0) && (x < BOX_X1) && (y >= BOX_Y0) && (y < BOX_Y1);
    wire near   = (x >= BOX_X0 - EDGE) && (x < BOX_X1 + EDGE) &&
                  (y >= BOX_Y0 - EDGE) && (y < BOX_Y1 + EDGE);

    wire [9:0] rx = x - BOX_X0;
    wire [9:0] ry = y - BOX_Y0;
    wire [7:0] gx = 8'(rx / 10'd3);             // Game Boy column
    wire [7:0] gy = 8'(ry / 10'd3);             // Game Boy line

    wire [14:0] addr = {gy, 7'b0} + {2'b0, gy, 5'b0} + {7'b0, gx};   // gy * 160 + gx

    logic in_box_q, near_q;

    always_ff @(posedge clk) begin
        in_box_q <= in_box;
        near_q   <= near;
        fb_raddr <= in_box ? addr : 15'd0;      // stay inside the memory
    end

    always_comb begin
        if (in_box_q) begin
            if (palette_gray) begin
                case (fb_rdata)
                    2'd0:    {r, g, b} = 12'hFFF;
                    2'd1:    {r, g, b} = 12'hAAA;
                    2'd2:    {r, g, b} = 12'h555;
                    default: {r, g, b} = 12'h000;
                endcase
            end else begin
                case (fb_rdata)
                    2'd0:    {r, g, b} = 12'h9B0;   // lightest green
                    2'd1:    {r, g, b} = 12'h8A0;
                    2'd2:    {r, g, b} = 12'h363;
                    default: {r, g, b} = 12'h030;   // darkest green
                endcase
            end
        end else if (near_q) begin
            {r, g, b} = 12'hFFF;                    // outline
        end else begin
            {r, g, b} = 12'h222;                    // background
        end
    end

endmodule