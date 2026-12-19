// tb_cart_config.sv
// Tests cart_config.sv: it works out the bank-switching chip, ROM size and RAM
// size of an uploaded game from the ROM header bytes the loader writes and the
// announced length.
//
//   - before any upload it reports the built-in game (INIT_* parameters)
//   - every cartridge-type code in the header maps to the right chip
//   - every RAM-size code maps to the right RAM present / bank mask
//   - ROM sizes from 32 KB to 256 KB (and in-between sizes, which round up)
//   - a second game replaces the first, even a tiny one with no header
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_cart_config;

    localparam int ADDR_W = 18;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic              load_we   = 1'b0;
    logic [ADDR_W-1:0] load_addr = '0;
    logic [7:0]        load_data = 8'h00;
    logic [23:0]       rom_len   = 24'd0;

    logic [2:0] mbc_type;
    logic [8:0] rom_mask;
    logic       ram_present;
    logic [3:0] ram_mask;

    cart_config #(
        .ADDR_W         (ADDR_W),
        .INIT_MBC_TYPE  (1),
        .INIT_ROM_BANKS (4),
        .INIT_RAM_BANKS (4)
    ) dut (
        .clk         (clk),
        .load_we     (load_we),
        .load_addr   (load_addr),
        .load_data   (load_data),
        .rom_len     (rom_len),
        .mbc_type    (mbc_type),
        .rom_mask    (rom_mask),
        .ram_present (ram_present),
        .ram_mask    (ram_mask)
    );

    int errors = 0;
    int checks = 0;

    task automatic expect_cfg(input string what, input int t, input int m,
                              input bit rp, input int rm);
        checks++;
        if (mbc_type !== 3'(t) || rom_mask !== 9'(m) || ram_present !== rp ||
            (rp && ram_mask !== 4'(rm))) begin
            errors++;
            if (errors <= 12)
                $display("  FAIL %s: type=%0d mask=%0d ram=%0b/%0d, expected type=%0d mask=%0d ram=%0b/%0d",
                         what, mbc_type, rom_mask, ram_present, ram_mask, t, m, rp, rm);
        end
    endtask

    task automatic wr(input int a, input logic [7:0] d);
        @(posedge clk); #1;
        load_we = 1'b1; load_addr = ADDR_W'(a); load_data = d;
        @(posedge clk); #1;
        load_we = 1'b0;
    endtask

    // Upload a "game" that only has the header fields that matter
    task automatic upload(input int len, input logic [7:0] ctype, input logic [7:0] ramcode);
        rom_len = 24'(len);                 // announced before the data comes
        wr(0, 8'h00);                       // first byte
        wr(16'h0147, ctype);
        wr(16'h0148, 8'h00);                // ROM-size byte: must be ignored
        wr(16'h0149, ramcode);
        if (len > 16'h014A) wr(len - 1, 8'hAA);   // last byte (a real load writes in address order)
        repeat (2) @(posedge clk);
        #1;
    endtask

    initial begin
        repeat (3) @(posedge clk);
        #1;

        // ---- before any upload: the built-in game ----
        expect_cfg("built-in game", 1, 3, 1, 3);

        // ---- cartridge type codes ----
        for (int c = 0; c < 256; c++) begin
            int exp_t;
            if (c == 0)                       exp_t = 0;
            else if (c >= 1  && c <= 3)       exp_t = 1;
            else if (c >= 15 && c <= 19)      exp_t = 3;
            else if (c >= 25 && c <= 30)      exp_t = 5;
            else                              exp_t = 0;   // MBC2, MBC6, camera ... unsupported
            upload(32768, 8'(c), 8'h00);
            expect_cfg($sformatf("type code %02h", c), exp_t, 1, 1'b0, 0);
        end

        // ---- RAM size codes ----
        for (int c = 0; c < 256; c++) begin
            bit rp; int rm;
            case (c)
                1, 2:    begin rp = 1; rm = 0;  end
                3:       begin rp = 1; rm = 3;  end
                5:       begin rp = 1; rm = 7;  end
                4:       begin rp = 1; rm = 15; end
                default: begin rp = 0; rm = 0;  end
            endcase
            upload(32768, 8'h13, 8'(c));
            expect_cfg($sformatf("ram code %02h", c), 3, 1, rp, rm);
        end

        // ---- ROM sizes ----
        begin
            int lens[$] = '{32768, 32769, 49152, 65536, 65537, 98304, 131072, 131073,
                            200000, 262144, 16384, 20, 1};
            int masks[$] = '{    1,     3,     3,     3,     7,     7,      7,     15,
                                15,     15,     1,  1,  1};
            foreach (lens[i]) begin
                upload(lens[i], 8'h01, 8'h00);
                expect_cfg($sformatf("length %0d", lens[i]), 1, masks[i], 1'b0, 0);
            end
        end

        // ---- a second game replaces the first, even one too small for a header ----
        upload(32768, 8'h1B, 8'h03);
        expect_cfg("MBC5 game", 5, 1, 1'b1, 3);
        rom_len = 24'd20;
        wr(0, 8'h00);
        wr(1, 8'h00);
        repeat (2) @(posedge clk); #1;
        expect_cfg("tiny game after MBC5 game", 0, 1, 1'b0, 0);

        // ---- writes elsewhere in the ROM do not disturb the settings ----
        upload(65536, 8'h13, 8'h03);
        for (int a = 1; a < 2000; a++)
            if (a != 16'h0147 && a != 16'h0149) wr(a, 8'hFF);
        expect_cfg("settings survive data writes", 3, 3, 1'b1, 3);

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS: cart_config works");
        else             $display("FAIL: cart_config");
        $finish;
    end

endmodule
