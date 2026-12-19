// framebuffer.sv
// Written by: Matthew Hodorowski
// References:
//  - https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources
//  - https://docs.amd.com/r/en-US/ug901-vivado-synthesis
// Description: Holds the finished Game Boy picture: 160 x 144 pixels, 2 bits each (a shade from 0, lightest, to 3, darkest). 160 x 144 = 23,040 pixels.
// The address of the pixel at column x, line y is  y * 160 + x.
//
// Two independent ports onto one memory:
// write port: the background renderer draws into it
// read port : the scaler reads it to make the VGA picture
// The read is registered, so data arrives one clock after the address.

// AI Disclosure: GenAI was used for general troubleshooting.

module framebuffer (
    input  logic        clk,

    input  logic        we,
    input  logic [14:0] waddr,
    input  logic [1:0]  wdata,

    input  logic [14:0] raddr,
    output logic [1:0]  rdata
);

    localparam int DEPTH = 160 * 144;

    (* ram_style = "block" *) logic [1:0] mem [0:DEPTH-1];

    // Start blank (shade 0)
    initial begin
        for (int i = 0; i < DEPTH; i++) mem[i] = 2'b00;
    end

    always_ff @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end

endmodule