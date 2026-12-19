// tb_bus_system.sv
// Self-checking testbench for rtl/bus/bus_system.sv.
// The testbench acts like a CPU: it puts an address on the bus and, one
// clock later, looks at the data that comes back.
//
// Needs a file named rom.mem (the ROM contents) where the simulator can
// find it. The one in roms/mem/ holds 256 bytes where byte i = (i*7 + 3) mod 256.
//
// What it tests:
//   1. ROM reads, and that writes to ROM addresses are ignored
//   2. Work RAM, including echo RAM (E000-FDFF mirrors C000-DDFF)
//   3. High RAM and video RAM, plus the PPU's second port into VRAM
//   4. Memories do not overwrite each other
//   5. Back-to-back reads (one new address every clock)
//   6. Missing devices read 0xFF
//   7. I/O (FF00-FF7F) and IE (FFFF) signals leaving the module
//   8. OAM: CPU reads and writes, the PPU's port, and the DMA's write port
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_bus_system;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    // CPU side
    logic [15:0] addr  = 16'h0000;
    logic        valid = 1'b0;
    logic        wr    = 1'b0;
    logic [7:0]  wdata = 8'h00;
    logic [7:0]  rdata;

    // PPU side
    logic [12:0] ppu_addr = 13'h0000;
    logic [7:0]  ppu_rdata;

    // OAM: PPU read port and DMA write port
    logic [7:0]  ppu_oam_addr  = 8'd0;
    logic [7:0]  ppu_oam_rdata;
    logic        dma_we        = 1'b0;
    logic [7:0]  dma_addr      = 8'd0;
    logic [7:0]  dma_wdata     = 8'h00;

    // I/O and IE blocks (stand-ins: they just return a fixed byte)
    logic [6:0]  io_addr;
    logic        io_we;
    logic [7:0]  io_wdata;
    logic [7:0]  io_rdata = 8'h5A;
    logic        ie_we;
    logic [7:0]  ie_wdata;
    logic [7:0]  ie_rdata = 8'hA5;

    logic        err;

    bus_system #(.ROM_INIT_FILE("D:/VivadoProjects/SystemVerilogGameBoy/roms/mem/rom.mem")) dut (
        .clk            (clk),
        .rst            (1'b0),
        .master_addr    (addr),
        .master_valid   (valid),
        .master_wr      (wr),
        .master_wdata   (wdata),
        .master_rdata   (rdata),
        .ppu_vram_addr  (ppu_addr),
        .ppu_vram_rdata (ppu_rdata),
        .ppu_oam_addr   (ppu_oam_addr),
        .ppu_oam_rdata  (ppu_oam_rdata),
        .dma_oam_we     (dma_we),
        .dma_oam_addr   (dma_addr),
        .dma_oam_wdata  (dma_wdata),
        .io_addr        (io_addr),
        .io_we          (io_we),
        .io_wdata       (io_wdata),
        .io_rdata       (io_rdata),
        .ie_we          (ie_we),
        .ie_wdata       (ie_wdata),
        .ie_rdata       (ie_rdata),
        .cfg_mbc_type    (3'd0),          // plain 32 KB cartridge
        .cfg_rom_mask    (9'd1),
        .cfg_ram_present (1'b0),
        .cfg_ram_mask    (4'd0),
        .load_we         (1'b0),
        .load_addr       ('0),
        .load_data       (8'h00),
        .ram_clear       (1'b0),
        .decode_error   (err)
    );

    // ---------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------
    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    // Expected ROM byte i
    function automatic logic [7:0] rom_byte(input int i);
        logic [31:0] v;
        v = i * 7 + 3;
        return v[7:0];
    endfunction

    // Write: address and data are held for one clock edge.
    task automatic cpu_write(input logic [15:0] a, input logic [7:0] d);
        addr = a; wdata = d; valid = 1'b1; wr = 1'b1;
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0;
    endtask

    // Read: address goes out in cycle N, data is looked at in cycle N+1.
    task automatic cpu_read(input logic [15:0] a, output logic [7:0] d);
        addr = a; valid = 1'b1; wr = 1'b0;
        @(posedge clk); #1;
        d = rdata;
        valid = 1'b0;
    endtask

    task automatic expect_read(input logic [15:0] a, input logic [7:0] exp, input string what);
        logic [7:0] got;
        cpu_read(a, got);
        if (got !== exp)
            fail($sformatf("%s: read %04h gave %02h, expected %02h", what, a, got, exp));
    endtask

    // decode_error should never fire with the standard memory map
    always @(posedge clk) if (err === 1'b1) fail("decode_error fired");

    // ---------------------------------------------------------------
    // Tests
    // ---------------------------------------------------------------
    initial begin
        repeat (2) @(posedge clk);
        #1;

        // ---- Test 1: ROM ----
        $display("TEST 1: ROM reads, writes ignored");
        for (int i = 0; i < 256; i++)
            expect_read(i[15:0], rom_byte(i), "ROM");
        cpu_write(16'h0010, 8'hEE);                        // should do nothing
        expect_read(16'h0010, rom_byte(16), "ROM after write attempt");

        // ---- Test 2: work RAM and echo RAM ----
        $display("TEST 2: work RAM and echo RAM");
        cpu_write(16'hC000, 8'h11);
        cpu_write(16'hDDFF, 8'h22);
        expect_read(16'hC000, 8'h11, "WRAM start");
        expect_read(16'hE000, 8'h11, "echo of C000");
        expect_read(16'hDDFF, 8'h22, "WRAM near end");
        expect_read(16'hFDFF, 8'h22, "echo of DDFF");
        cpu_write(16'hD000, 8'h44);                        // second 4 KB of work RAM
        expect_read(16'hD000, 8'h44, "WRAM D000");
        expect_read(16'hF000, 8'h44, "echo of D000");
        cpu_write(16'hE123, 8'h33);                        // write THROUGH the echo
        expect_read(16'hC123, 8'h33, "write via echo, read from WRAM");

        // ---- Test 3: HRAM, VRAM, PPU port ----
        $display("TEST 3: high RAM, video RAM, PPU port");
        cpu_write(16'hFF80, 8'h55);
        cpu_write(16'hFFFE, 8'h66);
        expect_read(16'hFF80, 8'h55, "HRAM start");
        expect_read(16'hFFFE, 8'h66, "HRAM end");

        cpu_write(16'h8000, 8'h77);
        cpu_write(16'h9FFF, 8'h88);
        expect_read(16'h8000, 8'h77, "VRAM start");
        expect_read(16'h9FFF, 8'h88, "VRAM end");

        ppu_addr = 13'h0000;
        @(posedge clk); #1;
        if (ppu_rdata !== 8'h77) fail("PPU port: VRAM 0000 should be 77");
        ppu_addr = 13'h1FFF;
        @(posedge clk); #1;
        if (ppu_rdata !== 8'h88) fail("PPU port: VRAM 1FFF should be 88");

        // ---- Test 4: memories are independent ----
        $display("TEST 4: memories do not overwrite each other");
        cpu_write(16'hC000, 8'hA1);                        // all three at offset 0
        cpu_write(16'hFF80, 8'hA2);
        cpu_write(16'h8000, 8'hA3);
        expect_read(16'hC000, 8'hA1, "WRAM");
        expect_read(16'hFF80, 8'hA2, "HRAM");
        expect_read(16'h8000, 8'hA3, "VRAM");

        // ---- Test 5: back-to-back reads, a new address every clock ----
        $display("TEST 5: back-to-back reads");
        valid = 1'b1; wr = 1'b0;
        addr = 16'hC000; @(posedge clk); #1;
        if (rdata !== 8'hA1) fail("back-to-back: first read should be A1");
        addr = 16'hFF80; @(posedge clk); #1;
        if (rdata !== 8'hA2) fail("back-to-back: second read should be A2");
        addr = 16'h8000; @(posedge clk); #1;
        if (rdata !== 8'hA3) fail("back-to-back: third read should be A3");
        addr = 16'h0005; @(posedge clk); #1;
        if (rdata !== rom_byte(5)) fail("back-to-back: fourth read should be ROM byte 5");
        valid = 1'b0;

        // ---- Test 6: devices not built yet read as FF ----
        $display("TEST 6: missing devices read FF");
        expect_read(16'hA000, 8'hFF, "cartridge RAM");
        expect_read(16'hFEA0, 8'hFF, "unusable area");
        cpu_write(16'hA000, 8'h12);                        // must not disturb anything
        expect_read(16'hC000, 8'hA1, "WRAM after write to cartridge RAM");

        // ---- Test 7: I/O and IE signals ----
        $display("TEST 7: I/O and IE signals");
        addr = 16'hFF42; wdata = 8'hC4; valid = 1'b1; wr = 1'b1; #1;
        if (io_we !== 1'b1 || io_addr !== 7'h42 || io_wdata !== 8'hC4)
            fail("write to FF42 should drive io_we, io_addr = 42, io_wdata = C4");
        if (ie_we !== 1'b0) fail("write to FF42 should not touch IE");
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0;

        addr = 16'hFFFF; wdata = 8'h1F; valid = 1'b1; wr = 1'b1; #1;
        if (ie_we !== 1'b1 || ie_wdata !== 8'h1F || io_we !== 1'b0)
            fail("write to FFFF should drive ie_we and ie_wdata, not io_we");
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0;

        addr = 16'hC000; wdata = 8'h99; valid = 1'b1; wr = 1'b1; #1;
        if (io_we !== 1'b0 || ie_we !== 1'b0)
            fail("write to WRAM should not drive io_we or ie_we");
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0;

        expect_read(16'hFF00, 8'h5A, "I/O read returns io_rdata");
        expect_read(16'hFFFF, 8'hA5, "IE read returns ie_rdata");

        // ---- Test 8: OAM ----
        $display("TEST 8: OAM (CPU, PPU port, DMA port)");
        expect_read(16'hFE00, 8'h00, "OAM starts as zeros");
        for (int i = 0; i < 160; i++)
            cpu_write(16'hFE00 + i[15:0], 8'(i * 3 + 1));
        for (int i = 0; i < 160; i++)
            expect_read(16'hFE00 + i[15:0], 8'(i * 3 + 1), "OAM CPU read");
        expect_read(16'hC000, 8'h99, "WRAM after OAM writes (99 from test 7)");

        // PPU port: data one clock after the address
        for (int i = 0; i < 160; i += 37) begin
            ppu_oam_addr = i[7:0];
            @(posedge clk); #1;
            if (ppu_oam_rdata !== 8'(i * 3 + 1))
                fail($sformatf("OAM PPU port: byte %0d gave %02h", i, ppu_oam_rdata));
        end

        // DMA port writes OAM; the CPU reads it back
        dma_we = 1'b1; dma_addr = 8'd5; dma_wdata = 8'hD5;
        @(posedge clk); #1;
        dma_we = 1'b0;
        expect_read(16'hFE05, 8'hD5, "OAM byte written by DMA");

        // CPU and DMA write in the same clock: the DMA wins
        addr = 16'hFE06; wdata = 8'hC6; valid = 1'b1; wr = 1'b1;
        dma_we = 1'b1; dma_addr = 8'd6; dma_wdata = 8'hD6;
        @(posedge clk); #1;
        valid = 1'b0; wr = 1'b0; dma_we = 1'b0;
        expect_read(16'hFE06, 8'hD6, "OAM same-clock writes: DMA wins");

        // The unusable area right after OAM still reads FF
        expect_read(16'hFEA0, 8'hFF, "unusable area after OAM");

        // ---- Summary ----
        if (errors == 0) $display("PASS: all tests passed");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #1_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule