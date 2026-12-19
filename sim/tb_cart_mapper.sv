// tb_cart_mapper.sv
// Self-checking testbench for the cartridge: rtl/bus/cart_mapper.sv (MBC1, MBC3,
// MBC5), rtc.sv (the MBC3 clock), cart_rom.sv and cart_ram.sv, tested through
// bus_system the way the CPU sees them.
//
// The same test (mbc_case) runs on nine cartridges:
//   A  MBC1, 2 MB ROM, 32 KB RAM     every bank bit in use
//   B  MBC1, 64 KB ROM, no RAM       Super Mario Land: bank numbers wrap
//   C  no mapper, 32 KB              Tetris: writes to ROM do nothing
//   D  MBC1, 256 KB ROM, 16 KB RAM
//   E  MBC1, 512 KB ROM, 8 KB RAM
//   F  MBC3, 2 MB ROM, 32 KB RAM     plus the clock
//   G  MBC3, 128 KB ROM, no RAM      the clock still works
//   H  MBC5, 8 MB ROM, 128 KB RAM    9-bit ROM bank, 16 RAM banks
//   I  MBC5, 128 KB ROM, 32 KB RAM
//
// Each ROM byte depends on its bank, so reading the wrong bank gives the
// wrong value. What is checked:
//   1. Power-on state: bank 0 at 0000, bank 1 at 4000, RAM off
//   2. Directed cases with the bank numbers worked out by hand from each
//      chip's rules (zero-bank remap, MBC1 modes, MBC5 bank 0 and bit 8, ...)
//   3. Cartridge RAM: off until enabled, banking rules of each chip
//   4. MBC3 clock: set, latch, count, roll over, halt, stale until latched
//   5. Reset puts the mapper back to the power-on state
//   6. 4000 random operations compared with a model of the rules, then a
//      sweep of every bank number
//
// The clock runs at 64 "clocks per second" here so seconds pass quickly.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/bus/*.sv tb_cart_mapper.sv
//   xelab tb_cart_mapper -s tb_cart_mapper_sim
//   xsim tb_cart_mapper_sim -runall
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module mbc_case #(
    parameter string NAME      = "case",
    parameter int    MBC_TYPE  = 1,
    parameter int    ROM_BANKS = 128,
    parameter int    RAM_BANKS = 4
)(
    output int   errors,
    output int   tests,
    output logic done
);

    localparam int CLK_HZ = 64;         // clock cycles per RTC second

    logic        clk   = 1'b0;
    logic        rst   = 1'b1;
    logic [15:0] addr  = 16'h0000;
    logic        valid = 1'b0;
    logic        wr    = 1'b0;
    logic [7:0]  wdata = 8'h00;
    logic [7:0]  rdata;

    always #5 clk = ~clk;

    bus_system #(
        .ROM_INIT_FILE ("no_rom_file.mem"),
        .ROM_BANKS     (ROM_BANKS),
        .RAM_BANKS     (RAM_BANKS),
        .CLK_HZ        (CLK_HZ)
    ) dut (
        .clk            (clk),
        .rst            (rst),
        .master_addr    (addr),
        .master_valid   (valid),
        .master_wr      (wr),
        .master_wdata   (wdata),
        .master_rdata   (rdata),
        .ppu_vram_addr  (13'd0),
        .ppu_vram_rdata (),
        .ppu_oam_addr   (8'd0),
        .ppu_oam_rdata  (),
        .dma_oam_we     (1'b0),
        .dma_oam_addr   (8'd0),
        .dma_oam_wdata  (8'd0),
        .io_addr        (),
        .io_we          (),
        .io_wdata       (),
        .io_rdata       (8'hFF),
        .ie_we          (),
        .ie_wdata       (),
        .ie_rdata       (8'hFF),
        .cfg_mbc_type    (3'(MBC_TYPE)),
        .cfg_rom_mask    (9'(ROM_BANKS - 1)),
        .cfg_ram_present (RAM_BANKS > 0),
        .cfg_ram_mask    (RAM_BANKS > 0 ? 4'(RAM_BANKS - 1) : 4'd0),
        .load_we         (1'b0),
        .load_addr       ('0),
        .load_data       (8'h00),
        .ram_clear       (1'b0),
        .decode_error   ()
    );

    // ---------------- ROM contents: every byte tells its bank ----------------
    function automatic logic [7:0] rom_byte(input int bank, input int off);
        return 8'(bank * 41 + (bank >> 8) * 97 + off * 7 + (off >> 6));
    endfunction

    // ---------------- Model of the mappers (written from the chips' documented rules) ----------------
    int m_b1, m_b2, m_mode;            // MBC1
    int m_b3;                          // MBC3 ROM bank
    int m_b5;                          // MBC5 ROM bank
    int m_ramsel;                      // MBC3 / MBC5 RAM bank register
    bit m_ram_en;
    byte unsigned ram_model [int];

    task automatic model_reset();
        m_b1 = 1; m_b2 = 0; m_mode = 0; m_b3 = 1; m_b5 = 1; m_ramsel = 0; m_ram_en = 0;
    endtask

    task automatic model_write(input logic [15:0] a, input logic [7:0] d);
        case (MBC_TYPE)
            1: case (a[14:13])
                2'd0: m_ram_en = (d[3:0] == 4'hA);
                2'd1: m_b1     = (d[4:0] == 0) ? 1 : int'(d[4:0]);
                2'd2: m_b2     = int'(d[1:0]);
                2'd3: m_mode   = int'(d[0]);
            endcase
            3: begin
                if      (a < 16'h2000) m_ram_en = (d[3:0] == 4'hA);
                else if (a < 16'h4000) m_b3     = (d[6:0] == 0) ? 1 : int'(d[6:0]);
                else if (a < 16'h6000) m_ramsel = int'(d[3:0]);
            end
            5: begin
                if      (a < 16'h2000) m_ram_en = (d == 8'h0A);
                else if (a < 16'h3000) m_b5     = (m_b5 & 9'h100) | int'(d);
                else if (a < 16'h4000) m_b5     = (m_b5 & 9'h0FF) | (int'(d[0]) << 8);
                else if (a < 16'h6000) m_ramsel = int'(d[3:0]);
            end
            default: ;
        endcase
    endtask

    // ROM bank seen at CPU address a (0000-7FFF)
    function automatic int exp_bank(input int a);
        int b;
        case (MBC_TYPE)
            1:       b = (a < 16'h4000) ? (m_mode ? m_b2 * 32 : 0) : m_b2 * 32 + m_b1;
            3:       b = (a < 16'h4000) ? 0 : m_b3;
            5:       b = (a < 16'h4000) ? 0 : m_b5;
            default: b = (a < 16'h4000) ? 0 : 1;
        endcase
        return b & (ROM_BANKS - 1);
    endfunction

    function automatic int ram_index(input int a);     // a = A000-BFFF
        int b;
        case (MBC_TYPE)
            1:       b = m_mode ? m_b2 : 0;
            default: b = m_ramsel;
        endcase
        return (b * 8192 + (a - 16'hA000)) % (RAM_BANKS * 8192);
    endfunction

    // ---------------- Bus access like the CPU ----------------
    task automatic cpu_write(input logic [15:0] a, input logic [7:0] d);
        addr = a; wdata = d; valid = 1'b1; wr = 1'b1;
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0;
        if (a < 16'h8000) model_write(a, d);
    endtask

    task automatic cpu_read(input logic [15:0] a, output logic [7:0] d);
        addr = a; valid = 1'b1; wr = 1'b0;
        @(posedge clk); #1;
        d = rdata;
        valid = 1'b0;
    endtask

    task automatic idle(input int n);
        repeat (n) @(posedge clk);
        #1;
    endtask

    // ---------------- Checking ----------------
    int n_tests, n_errors;

    task automatic fail(input string msg);
        n_errors++;
        if (n_errors <= 8) $display("FAIL [%s] %s", NAME, msg);
    endtask

    // Read a ROM address and compare with the byte of `bank` (worked out by hand)
    task automatic expect_rom(input string what, input logic [15:0] a, input int bank);
        logic [7:0] got, exp;
        exp = rom_byte(bank & (ROM_BANKS - 1), a & 16'h3FFF);
        cpu_read(a, got);
        n_tests++;
        if (got !== exp)
            fail($sformatf("%s: read %04h gave %02h, bank %0d should give %02h", what, a, got, bank, exp));
    endtask

    task automatic check_rom_model(input string what, input logic [15:0] a);
        logic [7:0] got, exp;
        exp = rom_byte(exp_bank(a), a & 16'h3FFF);
        cpu_read(a, got);
        n_tests++;
        if (got !== exp)
            fail($sformatf("%s: read %04h gave %02h, model says bank %0d = %02h", what, a, got, exp_bank(a), exp));
    endtask

    task automatic expect_ram(input string what, input logic [15:0] a, input logic [7:0] exp);
        logic [7:0] got;
        cpu_read(a, got);
        n_tests++;
        if (got !== exp)
            fail($sformatf("%s: read %04h gave %02h, expected %02h", what, a, got, exp));
    endtask

    // RAM access with the model keeping track
    task automatic ram_write(input logic [15:0] a, input logic [7:0] d);
        cpu_write(a, d);
        if (RAM_BANKS > 0 && m_ram_en) ram_model[ram_index(a)] = d;
    endtask

    task automatic ram_check(input string what, input logic [15:0] a);
        logic [7:0] exp;
        if (RAM_BANKS == 0 || !m_ram_en)         exp = 8'hFF;
        else if (ram_model.exists(ram_index(a))) exp = ram_model[ram_index(a)];
        else                                     exp = 8'h00;
        expect_ram(what, a, exp);
    endtask

    // Sample addresses spread over a bank
    localparam logic [15:0] OFFS [6] = '{16'h0000, 16'h0001, 16'h1234, 16'h2FFF, 16'h3FFE, 16'h3FFF};

    task automatic check_window_models(input string what);
        foreach (OFFS[i]) begin
            check_rom_model({what, " low"},  OFFS[i]);
            check_rom_model({what, " high"}, 16'h4000 + OFFS[i]);
        end
    endtask

    // ---------------- MBC3 clock helpers ----------------
    task automatic rtc_wr(input int r, input logic [7:0] v);
        cpu_write(16'h4000, 8'(8 + r));
        cpu_write(16'hA000, v);
    endtask

    task automatic rtc_expect(input string what, input int r, input logic [7:0] exp);
        cpu_write(16'h4000, 8'(8 + r));
        expect_ram(what, 16'hA000, exp);
    endtask

    task automatic rtc_latch();
        cpu_write(16'h6000, 8'h00);
        cpu_write(16'h6000, 8'h01);
    endtask

    // Check all five latched registers: seconds, minutes, hours, day low, flags
    task automatic rtc_expect_all(input string what, input logic [7:0] s, input logic [7:0] m,
                                  input logic [7:0] h, input logic [7:0] dl, input logic [7:0] dh);
        rtc_expect({what, ": seconds"}, 0, s);
        rtc_expect({what, ": minutes"}, 1, m);
        rtc_expect({what, ": hours"},   2, h);
        rtc_expect({what, ": day low"}, 3, dl);
        rtc_expect({what, ": flags"},   4, dh);
    endtask

    // ---------------- The test ----------------
    initial begin
        int a, r;
        logic [7:0] s0;
        done = 1'b0;
        n_tests = 0; n_errors = 0;
        model_reset();

        #1;
        for (int i = 0; i < ROM_BANKS * 16384; i++)
            dut.rom.mem[i] = rom_byte(i / 16384, i % 16384);

        repeat (3) @(posedge clk);
        #1 rst = 1'b0;

        // ===== 1. Power-on state =====
        expect_rom("power-on: bank 0 at 0000", 16'h0000, 0);
        expect_rom("power-on: bank 0 at 3FFF", 16'h3FFF, 0);
        expect_rom("power-on: bank 1 at 4000", 16'h4000, 1);
        expect_rom("power-on: bank 1 at 7FFF", 16'h7FFF, 1);
        expect_ram("power-on: RAM off reads FF", 16'hA000, 8'hFF);

        // ===== 2. Directed bank switching =====
        if (MBC_TYPE == 0) begin
            // No mapper: writes to ROM space do nothing
            cpu_write(16'h2000, 8'h05);
            cpu_write(16'h4000, 8'h02);
            cpu_write(16'h6000, 8'h01);
            cpu_write(16'h0000, 8'h0A);
            expect_rom("no mapper: 4000 is still bank 1", 16'h4000, 1);
            expect_rom("no mapper: 0000 is still bank 0", 16'h0000, 0);
            expect_ram("no mapper: RAM not enabled", 16'hA000, 8'hFF);
        end

        if (MBC_TYPE == 1) begin
            cpu_write(16'h2000, 8'h05);
            expect_rom("MBC1 BANK1 = 5",              16'h4000, 5);
            expect_rom("MBC1 BANK1 = 5 (7FFF)",       16'h7FFF, 5);
            expect_rom("MBC1 bank 0 stays at 0000",   16'h0123, 0);
            cpu_write(16'h2000, 8'h00);
            expect_rom("MBC1 BANK1 = 0 acts as 1",    16'h4000, 1);
            cpu_write(16'h2000, 8'h1F);
            expect_rom("MBC1 BANK1 = 1F",             16'h4000, 31);
            cpu_write(16'h2000, 8'h20);
            expect_rom("MBC1 BANK1 = 20: low 5 bits are 0, acts as 1", 16'h4000, 1);
            cpu_write(16'h2000, 8'hE5);
            expect_rom("MBC1 BANK1 = E5: only 5 bits used", 16'h4000, 5);
            cpu_write(16'h2000, 8'h07);
            cpu_write(16'h3FFF, 8'h03);            // any address in 2000-3FFF
            expect_rom("MBC1 BANK1 via 3FFF",         16'h4000, 3);
            cpu_write(16'h2000, 8'h07);
            cpu_write(16'h4000, 8'h02);            // BANK2 = 2, mode 0
            expect_rom("MBC1 BANK2 = 2: bank 64 + 7", 16'h4000, 71);
            expect_rom("MBC1 mode 0: 0000 stays bank 0", 16'h0000, 0);
            cpu_write(16'h6000, 8'h01);            // mode 1
            expect_rom("MBC1 mode 1: 0000 is bank 64", 16'h0000, 64);
            expect_rom("MBC1 mode 1: 3FFF is bank 64", 16'h3FFF, 64);
            expect_rom("MBC1 mode 1: 4000 still 64 + 7", 16'h4000, 71);
            cpu_write(16'h4000, 8'h03);
            expect_rom("MBC1 mode 1, BANK2 = 3: 0000 is bank 96", 16'h0000, 96);
            cpu_write(16'h2000, 8'h00);
            expect_rom("MBC1 BANK1 = 0, BANK2 = 3: bank 97 (not 96)", 16'h4000, 97);
            cpu_write(16'h6000, 8'h00);            // mode 0
            expect_rom("MBC1 mode 0 again: 0000 is bank 0", 16'h0000, 0);
            cpu_write(16'h6FFF, 8'hFE);            // mode = bit 0 = 0
            expect_rom("MBC1 MODE uses bit 0 only", 16'h0000, 0);
            cpu_write(16'h5ABC, 8'h00);
            cpu_write(16'h2000, 8'h02);
            expect_rom("MBC1 BANK2 = 0, BANK1 = 2",   16'h4000, 2);
            cpu_write(16'h1000, 8'h12);            // RAM-enable area: no bank effect
            expect_rom("MBC1 RAM-enable write leaves banks alone", 16'h4000, 2);
        end

        if (MBC_TYPE == 3) begin
            cpu_write(16'h2000, 8'h05);
            expect_rom("MBC3 bank 5",                16'h4000, 5);
            expect_rom("MBC3 bank 0 stays at 0000",  16'h0123, 0);
            cpu_write(16'h2000, 8'h00);
            expect_rom("MBC3 bank 0 acts as 1",      16'h4000, 1);
            cpu_write(16'h2000, 8'h7F);
            expect_rom("MBC3 bank 7F (127)",         16'h4000, 127);
            cpu_write(16'h2000, 8'h80);
            expect_rom("MBC3 bank 80: low 7 bits are 0, acts as 1", 16'h4000, 1);
            cpu_write(16'h2000, 8'h85);
            expect_rom("MBC3 bank 85: only 7 bits used", 16'h4000, 5);
            cpu_write(16'h3FFF, 8'h03);
            expect_rom("MBC3 bank via 3FFF",         16'h4000, 3);
            cpu_write(16'h4000, 8'h02);
            expect_rom("MBC3 RAM bank register leaves ROM alone", 16'h4000, 3);
            cpu_write(16'h6000, 8'h01);
            expect_rom("MBC3 latch write leaves ROM alone", 16'h4000, 3);
            cpu_write(16'h4000, 8'h00);
        end

        if (MBC_TYPE == 5) begin
            cpu_write(16'h2000, 8'h05);
            expect_rom("MBC5 bank 5",                16'h4000, 5);
            expect_rom("MBC5 bank 0 stays at 0000",  16'h0123, 0);
            cpu_write(16'h2000, 8'h00);
            expect_rom("MBC5 bank 0 is allowed at 4000 (no change to 1)", 16'h4000, 0);
            cpu_write(16'h2000, 8'h12);
            cpu_write(16'h3000, 8'h01);
            expect_rom("MBC5 bank 112 (bit 8 set)", 16'h4000, 274);
            expect_rom("MBC5 bank 112: 0000 still bank 0", 16'h0000, 0);
            cpu_write(16'h3000, 8'h00);
            expect_rom("MBC5 bit 8 cleared: bank 12", 16'h4000, 18);
            cpu_write(16'h3000, 8'hFE);
            expect_rom("MBC5 bit 8 uses bit 0 only (FE -> 0)", 16'h4000, 18);
            cpu_write(16'h3FFF, 8'hFF);
            expect_rom("MBC5 bit 8 set by FF at 3FFF", 16'h4000, 274);
            cpu_write(16'h2FFF, 8'h34);
            expect_rom("MBC5 low byte via 2FFF: bank 134", 16'h4000, 308);
            cpu_write(16'h3000, 8'h00);
            expect_rom("MBC5 low byte 34: bank 34", 16'h4000, 52);
            cpu_write(16'h4000, 8'h05);
            expect_rom("MBC5 RAM bank register leaves ROM alone", 16'h4000, 52);
            cpu_write(16'h2000, 8'h01);
            cpu_write(16'h4000, 8'h00);
        end

        // ===== 3. Cartridge RAM =====
        cpu_write(16'h0000, 8'h00);                // RAM off
        cpu_write(16'h6000, 8'h00);
        cpu_write(16'h4000, 8'h00);
        cpu_write(16'hA000, 8'h55);
        expect_ram("RAM off: reads FF", 16'hA000, 8'hFF);

        if (MBC_TYPE == 1 && RAM_BANKS > 0) begin
            cpu_write(16'h0000, 8'h0A);            // RAM on
            expect_ram("RAM on: the write while off was ignored", 16'hA000, 8'h00);
            ram_write(16'hA000, 8'h11);
            ram_write(16'hBFFF, 8'h22);
            ram_write(16'hB234, 8'h33);
            expect_ram("RAM A000", 16'hA000, 8'h11);
            expect_ram("RAM BFFF", 16'hBFFF, 8'h22);
            expect_ram("RAM B234", 16'hB234, 8'h33);
            cpu_write(16'h0000, 8'h0B);            // off again
            expect_ram("RAM off again reads FF", 16'hA000, 8'hFF);
            cpu_write(16'hA000, 8'h99);            // ignored
            cpu_write(16'h0000, 8'h1A);            // low nibble A turns it on
            expect_ram("RAM keeps its data, enabled by 1A", 16'hA000, 8'h11);

            // Banks: only in mode 1
            cpu_write(16'h4000, 8'h01);            // BANK2 = 1, mode 0: RAM bank stays 0
            expect_ram("MBC1 mode 0: BANK2 does not move the RAM", 16'hA000, 8'h11);
            cpu_write(16'h6000, 8'h01);            // mode 1
            if (RAM_BANKS >= 2) expect_ram("MBC1 mode 1, BANK2 = 1: RAM bank 1 is empty", 16'hA000, 8'h00);
            else                expect_ram("MBC1 one RAM bank: always the same", 16'hA000, 8'h11);
            for (int b = 0; b < 4; b++) begin
                cpu_write(16'h4000, 8'(b));
                ram_write(16'hA010, 8'(8'h40 + b));
            end
            for (int b = 0; b < 4; b++) begin
                cpu_write(16'h4000, 8'(b));
                ram_check($sformatf("MBC1 RAM bank %0d", b), 16'hA010);
            end
            cpu_write(16'h6000, 8'h00);            // mode 0: bank 0 again
            ram_check("MBC1 mode 0 shows bank 0 again", 16'hA010);
            cpu_write(16'h0000, 8'h00);
        end

        if ((MBC_TYPE == 3 || MBC_TYPE == 5) && RAM_BANKS > 0) begin
            if (MBC_TYPE == 5) begin
                cpu_write(16'h0000, 8'h1A);        // MBC5 wants exactly 0A
                cpu_write(16'hA000, 8'h99);
                expect_ram("MBC5: 1A does not enable the RAM", 16'hA000, 8'hFF);
                cpu_write(16'h0000, 8'h0B);
                expect_ram("MBC5: 0B does not enable the RAM", 16'hA000, 8'hFF);
            end
            cpu_write(16'h0000, 8'h0A);
            expect_ram("RAM on: the writes while off were ignored", 16'hA000, 8'h00);
            ram_write(16'hA000, 8'h11);
            ram_write(16'hBFFF, 8'h22);
            expect_ram("RAM A000", 16'hA000, 8'h11);
            expect_ram("RAM BFFF", 16'hBFFF, 8'h22);
            cpu_write(16'h0000, 8'h00);
            expect_ram("RAM off again reads FF", 16'hA000, 8'hFF);
            if (MBC_TYPE == 3) cpu_write(16'h0000, 8'h1A);     // MBC3: low nibble A
            else               cpu_write(16'h0000, 8'h0A);
            expect_ram("RAM keeps its data", 16'hA000, 8'h11);
            // RAM banks work in any mode
            for (int b = 0; b < ((MBC_TYPE == 5) ? 16 : 4); b++) begin
                cpu_write(16'h4000, 8'(b));
                ram_write(16'hA010, 8'(8'h40 + b));
                ram_write(16'hBFF0, 8'(8'h80 + b));
            end
            for (int b = 0; b < ((MBC_TYPE == 5) ? 16 : 4); b++) begin
                cpu_write(16'h4000, 8'(b));
                ram_check($sformatf("RAM bank %0d (low)", b), 16'hA010);
                ram_check($sformatf("RAM bank %0d (high)", b), 16'hBFF0);
            end
            cpu_write(16'h4000, 8'h00);
            expect_ram("RAM bank 0 intact", 16'hA000, 8'h11);
            cpu_write(16'h0000, 8'h00);
        end

        // ===== 4. MBC3 clock =====
        if (MBC_TYPE == 3) begin
            if (RAM_BANKS > 0) begin
                cpu_write(16'h0000, 8'h0A);
                cpu_write(16'h4000, 8'h00);
                ram_write(16'hA000, 8'h77);        // RAM data must survive the clock writes
            end
            cpu_write(16'h0000, 8'h0A);            // RAM + clock on

            // The clock has been running since power-on, so the seconds are
            // whatever they reached; everything else is still 0
            rtc_latch();
            rtc_expect("clock at start: minutes",  1, 8'hC0);
            rtc_expect("clock at start: hours",    2, 8'hE0);
            rtc_expect("clock at start: day low",  3, 8'h00);
            rtc_expect("clock at start: flags",    4, 8'h3E);
            begin
                cpu_write(16'h4000, 8'h08);
                cpu_read(16'hA000, s0);
                n_tests++;
                if (s0[7:6] != 2'b11 || s0[5:0] > 6'd59)
                    fail($sformatf("clock at start: seconds read %02h", s0));
            end

            // Set 10:05:30 on day 0x20; it reads back only after a latch
            rtc_wr(1, 8'd10);
            rtc_wr(2, 8'd5);
            rtc_wr(3, 8'h20);
            rtc_wr(4, 8'h00);
            rtc_wr(0, 8'd30);                      // last: restarts the sub-second count
            rtc_expect("not latched yet: seconds", 0, s0);
            rtc_expect("not latched yet: minutes", 1, 8'hC0);
            rtc_latch();
            rtc_expect_all("after setting", 8'hC0 | 8'd30, 8'hC0 | 8'd10, 8'hE0 | 8'd5, 8'h20, 8'h3E);

            // Three seconds pass
            rtc_wr(0, 8'd30);
            idle(3 * CLK_HZ + 16);
            rtc_expect("running but not latched", 0, 8'hC0 | 8'd30);
            rtc_latch();
            rtc_expect("3 seconds later: seconds", 0, 8'hC0 | 8'd33);
            rtc_expect("3 seconds later: minutes unchanged", 1, 8'hC0 | 8'd10);

            // Latch rules: 00 then 01 only
            rtc_wr(0, 8'd40);
            cpu_write(16'h6000, 8'h00);
            cpu_write(16'h6000, 8'h02);
            cpu_write(16'h6000, 8'h01);            // the 02 in between broke the sequence
            rtc_expect("00, 02, 01 does not latch", 0, 8'hC0 | 8'd33);
            cpu_write(16'h6000, 8'h01);
            cpu_write(16'h6000, 8'h01);
            rtc_expect("01, 01 does not latch", 0, 8'hC0 | 8'd33);
            rtc_latch();
            rtc_expect("00, 01 latches", 0, 8'hC0 | 8'd40);

            // Rollover: seconds -> minutes
            rtc_wr(1, 8'd5);
            rtc_wr(0, 8'd59);
            idle(CLK_HZ + 8);
            rtc_latch();
            rtc_expect_all("59 s rolls into the minute", 8'hC0, 8'hC0 | 8'd6, 8'hE0 | 8'd5, 8'h20, 8'h3E);

            // minutes -> hours
            rtc_wr(1, 8'd59);
            rtc_wr(2, 8'd4);
            rtc_wr(0, 8'd59);
            idle(CLK_HZ + 8);
            rtc_latch();
            rtc_expect_all("59:59 rolls into the hour", 8'hC0, 8'hC0, 8'hE0 | 8'd5, 8'h20, 8'h3E);

            // hours -> days, day 0xFF -> 0x100 sets bit 8
            rtc_wr(1, 8'd59);
            rtc_wr(2, 8'd23);
            rtc_wr(3, 8'hFF);
            rtc_wr(0, 8'd59);
            idle(CLK_HZ + 8);
            rtc_latch();
            rtc_expect_all("23:59:59 rolls into day 100", 8'hC0, 8'hC0, 8'hE0, 8'h00, 8'h3F);

            // day 1FF -> overflow: day 0, carry set (and it stays set)
            rtc_wr(1, 8'd59);
            rtc_wr(2, 8'd23);
            rtc_wr(3, 8'hFF);
            rtc_wr(4, 8'h01);
            rtc_wr(0, 8'd59);
            idle(CLK_HZ + 8);
            rtc_latch();
            rtc_expect_all("day 1FF overflows", 8'hC0, 8'hC0, 8'hE0, 8'h00, 8'hBE);
            idle(2 * CLK_HZ);
            rtc_latch();
            rtc_expect("carry stays set", 4, 8'hBE);
            rtc_wr(4, 8'h00);
            rtc_latch();
            rtc_expect("carry cleared by the game", 4, 8'h3E);

            // Halt
            rtc_wr(4, 8'h40);
            rtc_wr(0, 8'd7);                       // sub-second count restarts at 0
            idle(3 * CLK_HZ + 40);
            rtc_latch();
            rtc_expect("halted: seconds frozen", 0, 8'hC0 | 8'd7);
            rtc_expect("halted: flag reads back", 4, 8'h7E);
            rtc_wr(4, 8'h00);                      // resume: the next tick is a whole second away
            idle(40);
            rtc_latch();
            rtc_expect("halt froze the sub-second count too", 0, 8'hC0 | 8'd7);
            idle(30);
            rtc_latch();
            rtc_expect("running again after halt", 0, 8'hC0 | 8'd8);

            // The clock is only visible while the RAM is enabled
            rtc_wr(0, 8'd1);
            cpu_write(16'h0000, 8'h00);
            cpu_write(16'h4000, 8'h08);
            expect_ram("clock hidden while disabled", 16'hA000, 8'hFF);
            cpu_write(16'hA000, 8'h33);            // must not reach the clock
            cpu_write(16'h0000, 8'h0A);
            rtc_latch();
            rtc_expect("a write while disabled changed nothing", 0, 8'hC0 | 8'd1);

            // The clock registers did not touch the RAM
            cpu_write(16'h4000, 8'h00);
            if (RAM_BANKS > 0) ram_check("RAM untouched by the clock writes", 16'hA000);
            cpu_write(16'h0000, 8'h00);
        end

        // ===== 5. Reset =====
        if (MBC_TYPE != 0) begin
            cpu_write(16'h2000, 8'h09);
            cpu_write(16'h4000, 8'h01);
            cpu_write(16'h0000, 8'h0A);
            if (MBC_TYPE == 1) cpu_write(16'h6000, 8'h01);
            if (MBC_TYPE == 5) cpu_write(16'h3000, 8'h01);
        end
        @(negedge clk); rst = 1'b1;
        @(negedge clk); rst = 1'b0;
        model_reset();
        expect_rom("after reset: bank 0 at 0000", 16'h0000, 0);
        expect_rom("after reset: bank 1 at 4000", 16'h4000, 1);
        expect_ram("after reset: RAM off", 16'hA000, 8'hFF);

        // ===== 6. Random operations against the model =====
        for (int n = 0; n < 4000; n++) begin
            r = $urandom_range(0, 9);
            if (r < 3) begin
                // a write into 0000-7FFF: any register, any data
                a = ($urandom_range(0, 3) << 13) | $urandom_range(0, 8191);
                if (a < 16'h2000 && $urandom_range(0, 1)) cpu_write(16'(a), 8'h0A);
                else if (MBC_TYPE == 3 && a >= 16'h4000 && a < 16'h6000) cpu_write(16'(a), 8'($urandom_range(0, 3)));  // no clock registers
                else                                      cpu_write(16'(a), 8'($urandom));
            end else if (r < 6 || RAM_BANKS == 0) begin
                a = $urandom_range(0, 32767);
                check_rom_model("random", 16'(a));
            end else if (r < 8) begin
                a = 16'hA000 + $urandom_range(0, 8191);
                ram_write(16'(a), 8'($urandom));
            end else begin
                a = 16'hA000 + $urandom_range(0, 8191);
                ram_check("random RAM", 16'(a));
            end
        end

        // Then every bank number, with the sample addresses of both windows
        case (MBC_TYPE)
            1: for (int m = 0; m < 2; m++)
                   for (int b2 = 0; b2 < 4; b2++)
                       for (int b1 = 0; b1 < 32; b1++) begin
                           cpu_write(16'h6000, 8'(m));
                           cpu_write(16'h4000, 8'(b2));
                           cpu_write(16'h2000, 8'(b1));
                           check_window_models("sweep");
                       end
            3: for (int b = 0; b < 128; b++) begin
                   cpu_write(16'h2000, 8'(b));
                   check_window_models("sweep");
               end
            5: for (int b = 0; b < 512; b++) begin
                   cpu_write(16'h2000, 8'(b));
                   cpu_write(16'h3000, 8'(b >> 8));
                   check_window_models("sweep");
               end
            default: ;
        endcase

        errors = n_errors;
        tests  = n_tests;
        done   = 1'b1;
    end

endmodule


module tb_cart_mapper;

    localparam int N = 9;
    int   err [N], tst [N];
    logic dn  [N];

    mbc_case #(.NAME("A MBC1 2MB +32K RAM"),    .MBC_TYPE(1), .ROM_BANKS(128), .RAM_BANKS(4))  ca (err[0], tst[0], dn[0]);
    mbc_case #(.NAME("B MBC1 64KB (SML)"),      .MBC_TYPE(1), .ROM_BANKS(4),   .RAM_BANKS(0))  cb (err[1], tst[1], dn[1]);
    mbc_case #(.NAME("C no mapper 32KB"),       .MBC_TYPE(0), .ROM_BANKS(2),   .RAM_BANKS(0))  cc (err[2], tst[2], dn[2]);
    mbc_case #(.NAME("D MBC1 256KB +16K RAM"),  .MBC_TYPE(1), .ROM_BANKS(16),  .RAM_BANKS(2))  cd (err[3], tst[3], dn[3]);
    mbc_case #(.NAME("E MBC1 512KB +8K RAM"),   .MBC_TYPE(1), .ROM_BANKS(32),  .RAM_BANKS(1))  ce (err[4], tst[4], dn[4]);
    mbc_case #(.NAME("F MBC3 2MB +32K RAM"),    .MBC_TYPE(3), .ROM_BANKS(128), .RAM_BANKS(4))  cf (err[5], tst[5], dn[5]);
    mbc_case #(.NAME("G MBC3 128KB no RAM"),    .MBC_TYPE(3), .ROM_BANKS(8),   .RAM_BANKS(0))  cg (err[6], tst[6], dn[6]);
    mbc_case #(.NAME("H MBC5 8MB +128K RAM"),   .MBC_TYPE(5), .ROM_BANKS(512), .RAM_BANKS(16)) ch (err[7], tst[7], dn[7]);
    mbc_case #(.NAME("I MBC5 128KB +32K RAM"),  .MBC_TYPE(5), .ROM_BANKS(8),   .RAM_BANKS(4))  ci (err[8], tst[8], dn[8]);

    initial begin
        int total_err, total_tests;
        total_err = 0; total_tests = 0;
        wait (dn[0] && dn[1] && dn[2] && dn[3] && dn[4] && dn[5] && dn[6] && dn[7] && dn[8]);
        for (int i = 0; i < N; i++) begin
            total_err   += err[i];
            total_tests += tst[i];
        end
        $display("tb_cart_mapper: %0d tests, %0d errors", total_tests, total_err);
        if (total_err == 0) $display("PASS");
        else                $display("FAIL");
        $finish;
    end

    initial begin
        #2_000_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
