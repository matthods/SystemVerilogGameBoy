// cart_config.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#0147--cartridge-type
//  - https://gbdev.io/pandocs/single.html#0148--rom-size
//  - https://gbdev.io/pandocs/single.html#0149--ram-size
// Works out what kind of cartridge the game in ROM memory is, so a game sent
// over the serial cable (rom_loader.sv) gets the right bank-switching chip,
// ROM size and RAM size without rebuilding the FPGA design.
//
// It watches the bytes the loader writes into ROM memory and picks out the
// ROM header fields:
//   0147  cartridge type  -> which bank-switching chip (mbc_type)
//   0149  RAM size code   -> whether the game has RAM, and how many banks
// and it takes the size of the game from rom_len (what the PC announced):
//   rom_mask = banks in the game - 1, rounded up to a power of 2
//
// BEFORE ANY GAME IS LOADED it reports the game built into the design
// (ROM_INIT_FILE in gb_top.sv), described by the INIT_* parameters.
//
//   header 0147                        mbc_type
//     00                               0  none
//     01 02 03                         1  MBC1
//     0F 10 11 12 13                   3  MBC3 (0F and 10 have the clock)
//     19 1A 1B 1C 1D 1E                5  MBC5
//     anything else (MBC2, MBC6 ...)   0  not supported: treated as no chip
//
//   header 0149   RAM        ram_present  ram_mask (banks - 1)
//     00          none       0            -
//     01          2 KB       1            0
//     02          8 KB       1            0
//     03          32 KB      1            3
//     05          64 KB      1            7
//     04          128 KB     1            15
//
// (cart_ram.sv only has as many banks as RAM_BANKS in gb_top.sv; a game with
// more RAM shares them.)

module cart_config #(
    parameter int ADDR_W         = 18,    // loader address width
    parameter int INIT_MBC_TYPE  = 0,     // the built-in game: 0, 1, 3 or 5
    parameter int INIT_ROM_BANKS = 2,     // ... its size in 16 KB banks
    parameter int INIT_RAM_BANKS = 0      // ... its RAM in 8 KB banks (0 = none)
)(
    input  logic              clk,

    // What the loader writes into ROM memory
    input  logic              load_we,
    input  logic [ADDR_W-1:0] load_addr,
    input  logic [7:0]        load_data,
    input  logic [23:0]       rom_len,         // size of the game being loaded, in bytes

    output logic [2:0]        mbc_type,
    output logic [8:0]        rom_mask,
    output logic              ram_present,
    output logic [3:0]        ram_mask
);

    logic        loaded      = 1'b0;                       // a game has been loaded
    logic [2:0]  type_q      = 3'(INIT_MBC_TYPE);
    logic        ram_pres_q  = (INIT_RAM_BANKS != 0);
    logic [3:0]  ram_mask_q  = (INIT_RAM_BANKS > 1) ? 4'(INIT_RAM_BANKS - 1) : 4'd0;

    // ---- header byte 0147: cartridge type ----
    function automatic logic [2:0] decode_type(input logic [7:0] t);
        if      (t == 8'h00)                  return 3'd0;
        else if (t >= 8'h01 && t <= 8'h03)    return 3'd1;
        else if (t >= 8'h0F && t <= 8'h13)    return 3'd3;
        else if (t >= 8'h19 && t <= 8'h1E)    return 3'd5;
        else                                  return 3'd0;
    endfunction

    always_ff @(posedge clk) begin
        if (load_we) begin
            loaded <= 1'b1;
            // The first byte of a new game: forget the last game's chip and RAM,
            // so a tiny game that never reaches the header is "no chip, no RAM".
            if (load_addr == '0) begin
                type_q     <= 3'd0;
                ram_pres_q <= 1'b0;
                ram_mask_q <= 4'd0;
            end
            if (load_addr == (ADDR_W)'(16'h0147)) type_q <= decode_type(load_data);
            if (load_addr == (ADDR_W)'(16'h0149)) begin
                case (load_data)
                    8'h01, 8'h02: begin ram_pres_q <= 1'b1; ram_mask_q <= 4'd0;  end
                    8'h03:        begin ram_pres_q <= 1'b1; ram_mask_q <= 4'd3;  end
                    8'h05:        begin ram_pres_q <= 1'b1; ram_mask_q <= 4'd7;  end
                    8'h04:        begin ram_pres_q <= 1'b1; ram_mask_q <= 4'd15; end
                    default:      begin ram_pres_q <= 1'b0; ram_mask_q <= 4'd0;  end
                endcase
            end
        end
    end

    // ---- size of the game: banks - 1, rounded up to 2^n - 1, at least 1 ----
    logic [9:0] banks;        // 16 KB banks, rounded up
    logic [9:0] m;

    always_comb begin
        banks = 10'((rom_len + 24'd16383) >> 14);
        m     = (banks == 10'd0) ? 10'd0 : banks - 10'd1;
        m     = m | (m >> 1);
        m     = m | (m >> 2);
        m     = m | (m >> 4);
        m     = m | (m >> 8);
        m     = m | 10'd1;                       // a game is at least 2 banks
    end

    assign mbc_type    = type_q;
    assign rom_mask    = loaded ? m[8:0] : 9'(INIT_ROM_BANKS - 1);
    assign ram_present = ram_pres_q;
    assign ram_mask    = ram_mask_q;

endmodule
