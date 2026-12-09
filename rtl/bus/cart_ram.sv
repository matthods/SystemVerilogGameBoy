// cart_ram.sv
// RAM on the cartridge (A000-BFFF), in 8 KB banks. Games use it for save
// data; the real cartridge keeps it alive with a battery. Here it is plain
// block RAM, so its contents are lost when the FPGA is reconfigured.
//
// RAM_BANKS = 0 means the cartridge has none: reads give FF, writes do
// nothing. Otherwise RAM_BANKS is 1, 2, 4, 8 or 16 (up to 128 KB, as on MBC5).
//
// The mapper (cart_mapper.sv) switches it on with `en`; while it is off, reads
// give FF and writes are ignored. Only as many low bits of `bank` are used as
// the RAM has banks. Reads take one clock, like the other memories.

module cart_ram #(
    parameter int RAM_BANKS = 0
)(
    input  logic        clk,
    input  logic        we,
    input  logic        en,          // RAM enabled by the mapper
    input  logic [3:0]  bank,
    input  logic [12:0] addr,        // 0 - 1FFF
    input  logic [7:0]  wdata,
    output logic [7:0]  rdata
);

    generate
        if (RAM_BANKS == 0) begin : none
            assign rdata = 8'hFF;
        end else begin : present
            localparam int DEPTH = RAM_BANKS * 8192;

            (* ram_style = "block" *) logic [7:0] mem [0:DEPTH-1];

            initial for (int i = 0; i < DEPTH; i++) mem[i] = 8'h00;

            wire [16:0] full = {bank, addr};
            wire [$clog2(DEPTH)-1:0] index = full[$clog2(DEPTH)-1:0];

            always_ff @(posedge clk) begin
                if (we && en) mem[index] <= wdata;
                rdata <= en ? mem[index] : 8'hFF;
            end
        end
    endgenerate

endmodule
