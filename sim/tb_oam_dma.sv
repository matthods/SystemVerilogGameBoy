// tb_oam_dma.sv
// Self-checking testbench for rtl/io/oam_dma.sv.
//
// Models the main bus as a 64 KB memory with a one-clock read (like
// bus_system), a CPU that uses the bus on random clocks, and the OAM.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/io/oam_dma.sv tb_oam_dma.sv
//   xelab tb_oam_dma -s tb_oam_dma_sim
//   xsim tb_oam_dma_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_oam_dma;
    logic        clk = 1'b0;
    logic        rst = 1'b1;
    logic        tick = 1'b0;
    logic [6:0]  io_addr = 7'h00;
    logic        io_we = 1'b0;
    logic [7:0]  io_wdata = 8'h00;
    logic        bus_busy = 1'b0;
    logic        bus_rd;
    logic [15:0] bus_addr;
    logic [7:0]  bus_rdata;
    logic        oam_we;
    logic [7:0]  oam_addr;
    logic [7:0]  oam_wdata;
    logic        active;

    oam_dma dut (.*);

    always #5 clk = ~clk;

    // ---------------- Machine cycle tick: every TICK_DIV clocks ----------------
    localparam int TICK_DIV = 8;
    int tick_cnt = 0;

    always @(posedge clk) begin
        tick_cnt <= (tick_cnt == TICK_DIV - 1) ? 0 : tick_cnt + 1;
        tick     <= (tick_cnt == TICK_DIV - 1);
    end

    // ---------------- The CPU: busy on random clocks ----------------
    int busy_pct = 25;      // percent of clocks the CPU uses the bus

    always @(negedge clk) bus_busy = ($urandom_range(99) < busy_pct);

    // ---------------- Main memory: one-clock read ----------------
    logic [7:0] mem [0:65535];

    function automatic logic [7:0] pattern(input logic [15:0] a);
        return a[15:8] ^ (a[7:0] * 8'd7) ^ 8'h5A;
    endfunction

    initial for (int i = 0; i < 65536; i++) mem[i] = pattern(16'(i));

    always @(posedge clk) bus_rdata <= mem[bus_addr];

    // ---------------- OAM ----------------
    logic [7:0] oam [0:159];
    int oam_writes = 0;

    always @(posedge clk) if (oam_we) begin
        oam[oam_addr] <= oam_wdata;
        oam_writes++;
    end

    // ---------------- Checks every clock ----------------
    int tests = 0, errors = 0;
    int collisions = 0;      // the DMA used the bus while the CPU did
    int bad_oam    = 0;      // OAM write address out of range

    always @(posedge clk) begin
        if (bus_rd && bus_busy) collisions++;
        if (oam_we && oam_addr > 8'd159) bad_oam++;
    end

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-36s got=%0d exp=%0d", what, got, exp);
        end
    endtask

    task automatic write_ff46(input logic [7:0] v);
        @(negedge clk);
        io_addr = 7'h46; io_we = 1'b1; io_wdata = v;
        @(negedge clk);
        io_we = 1'b0; io_addr = 7'h00;
    endtask

    task automatic clear_oam();
        for (int i = 0; i < 160; i++) oam[i] = 8'h00;
        oam_writes = 0;
    endtask

    // Wait for the copy to end; return how many ticks it took
    task automatic wait_done(output int ticks);
        ticks = 0;
        while (!active) @(posedge clk);
        while (active) begin
            @(posedge clk);
            if (tick) ticks++;
        end
    endtask

    task automatic check_oam(input string what, input logic [7:0] page);
        int bad = 0;
        for (int i = 0; i < 160; i++)
            if (oam[i] !== pattern({page, 8'(i)})) bad++;
        check({what, ": wrong OAM bytes"}, bad, 0);
    endtask

    // check_time: also check it took about 160 ticks (one byte per machine cycle)
    task automatic run_copy(input string what, input logic [7:0] written, input logic [7:0] page,
                            input bit check_time = 1'b1);
        int ticks;
        clear_oam();
        write_ff46(written);
        wait_done(ticks);
        repeat (2) @(posedge clk);
        check_oam(what, page);
        check({what, ": OAM writes"}, oam_writes, 160);
        if (check_time) begin
            tests++;
            if (ticks < 159 || ticks > 162) begin
                errors++;
                $display("FAIL %-36s took %0d ticks (expect about 160)", what, ticks);
            end
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst = 1'b0;

        // ---- Nothing happens before FF46 is written ----
        repeat (50) @(negedge clk);
        check("idle: not active", active, 0);
        check("idle: no bus reads", bus_rd, 0);

        // ---- Ordinary copies from WRAM, ROM, VRAM ----
        run_copy("copy from C100", 8'hC1, 8'hC1);
        run_copy("copy from 0000", 8'h00, 8'h00);
        run_copy("copy from 8000", 8'h80, 8'h80);

        // ---- Pages E0-FF read from C0-DF ----
        run_copy("copy from E3 (reads C3)", 8'hE3, 8'hC3);
        run_copy("copy from FF (reads DF)", 8'hFF, 8'hDF);

        // ---- A much busier CPU (75% of clocks) may slow the copy but not break it ----
        busy_pct = 75;
        run_copy("copy with busy CPU", 8'hD0, 8'hD0, 1'b0);

        // ---- CPU never off the bus: copy waits, never collides ----
        busy_pct = 100;
        clear_oam();
        write_ff46(8'hC2);
        repeat (TICK_DIV * 20) @(negedge clk);
        check("CPU always busy: no OAM writes", oam_writes, 0);
        check("CPU always busy: still active", active, 1);
        busy_pct = 25;
        begin
            int ticks;
            wait_done(ticks);
        end
        repeat (2) @(posedge clk);
        check_oam("copy after CPU lets go", 8'hC2);

        // ---- Writing FF46 mid-copy starts over from the new page ----
        clear_oam();
        write_ff46(8'hC4);
        repeat (TICK_DIV * 50) @(negedge clk);
        write_ff46(8'hC5);
        begin
            int ticks;
            wait_done(ticks);
        end
        repeat (2) @(posedge clk);
        check_oam("restart mid-copy", 8'hC5);

        // ---- Writes to other I/O registers do not start a copy ----
        clear_oam();
        @(negedge clk);
        io_addr = 7'h47; io_we = 1'b1; io_wdata = 8'hC1;
        @(negedge clk);
        io_we = 1'b0;
        repeat (TICK_DIV * 10) @(negedge clk);
        check("FF47 write: not active", active, 0);
        check("FF47 write: no OAM writes", oam_writes, 0);

        // ---- Reset stops a copy ----
        write_ff46(8'hC1);
        repeat (TICK_DIV * 10) @(negedge clk);
        rst = 1'b1;
        @(negedge clk);
        rst = 1'b0;
        @(negedge clk);
        check("reset: not active", active, 0);

        check("bus collisions with CPU", collisions, 0);
        check("OAM address out of range", bad_oam, 0);

        $display("tb_oam_dma: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
