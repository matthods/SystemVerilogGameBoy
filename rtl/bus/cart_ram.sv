// cart_ram.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#0149--ram-size
//  - https://gbdev.io/pandocs/single.html#mbcs
//  - https://docs.amd.com/r/en-US/ug901-vivado-synthesis
// RAM on the cartridge (A000-BFFF), in 8 KB banks. Games use it for save
// data; the real cartridge keeps it alive with a battery. Here it is plain
// block RAM, so its contents are lost when the FPGA is reconfigured or loses
// power (but not when the reset button is pressed).
//
// RAM_BANKS is the SIZE OF THE MEMORY: 0 means none is built (reads give FF,
// writes do nothing), otherwise 1, 2, 4, 8 or 16 banks of 8 KB. What the
// current game has is set by two inputs from cart_config.sv:
//   present   the game has cartridge RAM at all (header byte 0149 is not 0)
//   ram_mask  number of banks in the game - 1; bank numbers wrap around it
// A game with more RAM than RAM_BANKS shares the banks it can (mirrored).
//
// The mapper (cart_mapper.sv) switches it on with `en`; while it is off or the
// game has none, reads give FF and writes are ignored. Reads take one clock,
// like the other memories.
//
// `clear` zeroes the whole RAM, one byte per clock, for as long as it is held
// high. gb_top holds it while a new game loads, so one game's save data is not
// left behind for the next (a game looking for its save would find garbage).

module cart_ram #(
    parameter int RAM_BANKS = 0
)(
    input  logic        clk,
    input  logic        we,
    input  logic        en,          // RAM enabled by the mapper
    input  logic        present,     // the game has RAM
    input  logic [3:0]  ram_mask,    // banks in the game - 1
    input  logic        clear,
    input  logic [3:0]  bank,
    input  logic [12:0] addr,        // 0 - 1FFF
    input  logic [7:0]  wdata,
    output logic [7:0]  rdata
);

    generate
        if (RAM_BANKS == 0) begin : none
            assign rdata = 8'hFF;
        end else begin : present_ram
            localparam int DEPTH = RAM_BANKS * 8192;
            localparam int AW    = $clog2(DEPTH);

            (* ram_style = "block" *) logic [7:0] mem [0:DEPTH-1];

            initial for (int i = 0; i < DEPTH; i++) mem[i] = 8'h00;

            wire [3:0]  b     = bank & ram_mask;
            wire [16:0] full  = {b, addr};
            wire [AW-1:0] index = full[AW-1:0];

            wire active = en && present;

            logic [AW-1:0] clr_addr = '0;

            always_ff @(posedge clk) begin
                if (clear) begin
                    mem[clr_addr] <= 8'h00;
                    clr_addr      <= clr_addr + 1'b1;
                end else begin
                    clr_addr <= '0;
                    if (we && active) mem[index] <= wdata;
                end
                rdata <= active ? mem[index] : 8'hFF;
            end
        end
    endgenerate

endmodule
