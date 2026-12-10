
// cart_rom.sv
// Dual-port writable Block RAM for Game Boy cartridge ROM.
//
// Port A: Game Boy CPU read interface
// Port B: Runtime ROM loader write interface

module cart_rom #(
    parameter string INIT_FILE = "rom.mem",
    parameter int    ROM_BANKS = 2
)(
    input  logic        clk,

    // Game Boy CPU read interface
    input  logic [14:0] addr,
    input  logic [8:0]  bank_lo,
    input  logic [8:0]  bank_hi,
    output logic [7:0]  rdata,

    // Runtime ROM loader write interface
    input  logic                           load_we,
    input  logic [$clog2(ROM_BANKS)+13:0]  load_addr,
    input  logic [7:0]                     load_data
);

    localparam int BANK_BITS = $clog2(ROM_BANKS);

    // Writable Block RAM
    (* ram_style = "block" *)
    logic [7:0] mem [0:ROM_BANKS * 16384 - 1];

    // Initialize default ROM at FPGA configuration
    initial $readmemh(INIT_FILE, mem);

    // CPU read address calculation
    wire [8:0] bank = addr[14] ? bank_hi : bank_lo;

    wire [BANK_BITS + 13:0] full_addr =
        {bank[BANK_BITS-1:0], addr[13:0]};

    // Port A: Synchronous CPU read
    always_ff @(posedge clk) begin
        rdata <= mem[full_addr];
    end

    // Port B: Runtime ROM loading
    always_ff @(posedge clk) begin
        if (load_we)
            mem[load_addr] <= load_data;
    end

endmodule
