// tb_gb_top_loader.sv
// Whole-system test of uploading games over the serial cable: the testbench
// plays the part of scripts/loadgame.ps1 and sends several different games, one
// after another, into a gb_top that starts with NO game. Each game is a tiny
// program (hand assembled below) that reads bank-switched ROM and cartridge
// RAM and stores what it saw in work RAM, where the testbench checks it.
//
// GAMES (in this order, so each upload must replace the one before)
//   1  no chip, 32 KB       ROM-only: bank writes do nothing, no cartridge RAM
//   2  MBC3, 128 KB, 32 KB RAM   banks 7/4, 9 wraps to 1, RAM banks 0 and 1
//   3  MBC1, 64 KB, 32 KB RAM    banks 2/3, 5 wraps to 1, 0 reads as 1;
//                                cartridge RAM must have been CLEARED by the upload
//   4  MBC5, 256 KB (the maximum), 32 KB RAM   bank 15, 9, 0 and RAM bank 3
//   5  the ROM-only game again   RAM from game 4 must no longer be visible
// Then a game that is too big is refused with 'E' and the running game goes on.
//
// WHAT EACH PROGRAM STORES (work RAM C000...):
//   C000 + n : the byte read at 7000 after selecting a ROM bank. Every bank's
//              byte at offset 3000 is marker(bank), so it says which bank the
//              CPU really saw.
//   C0F0, C0F1 : cartridge RAM readings
//   C0FF     : DD when the program is done
//
// Run from sim/ (scripts\clean_sim.bat removes the output):
//   xvlog -sv <rtl files, as in scripts/run_blargg.bat> tb_gb_top_loader.sv
//   xelab tb_gb_top_loader -s tb_gb_top_loader_sim
//   xsim tb_gb_top_loader_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_gb_top_loader;

    localparam int CLKS_PER_BIT = 6;       // fast serial line to keep the simulation short
    localparam int MAX_BYTES    = 262144;  // 16 banks

    logic        clk    = 1'b0;
    logic        resetn = 1'b0;
    logic [15:0] sw     = 16'h0000;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;
    logic        aud_pwm, aud_sd;
    logic        pc_tx = 1'b1;     // what the PC sends (the board's UART_TXD_IN)
    logic        fpga_tx;          // what the board answers

    always #5 clk = ~clk;

    gb_top #(
        .ROM_INIT_FILE     ("no_rom_file.mem"),
        .VRAM_INIT_FILE    (""),
        .CE_DIV            (16),
        .UART_CLKS_PER_BIT (CLKS_PER_BIT)
    ) dut (
        .CLK100MHZ    (clk),
        .CPU_RESETN   (resetn),
        .SW           (sw),
        .BTNU         (1'b0),
        .BTND         (1'b0),
        .BTNL         (1'b0),
        .BTNR         (1'b0),
        .BTNC         (1'b0),
        .PS2_CLK      (1'b1),
        .PS2_DATA     (1'b1),
        .UART_TXD_IN  (pc_tx),
        .UART_RXD_OUT (fpga_tx),
        .LED          (led),
        .VGA_R        (vga_r),
        .VGA_G        (vga_g),
        .VGA_B        (vga_b),
        .VGA_HS       (vga_hs),
        .VGA_VS       (vga_vs),
        .AUD_PWM      (aud_pwm),
        .AUD_SD       (aud_sd)
    );

    // ---- What the board says back ----
    logic       ans_valid;
    logic [7:0] ans_data;
    logic [7:0] answers [$];

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_ans (
        .clk(clk), .rst(1'b0), .rx(fpga_tx), .valid(ans_valid), .data(ans_data)
    );
    always @(posedge clk) if (ans_valid) answers.push_back(ans_data);

    // ---- Checking ----
    int errors = 0;
    int checks = 0;

    task automatic check(input string what, input int got, input int exp);
        checks++;
        if (got !== exp) begin
            errors++;
            if (errors <= 20) $display("  FAIL %s: got %02h, expected %02h", what, got, exp);
        end
    endtask

    function automatic logic [7:0] wram(input int i);
        return dut.u_bus.wram_i.mem[i];
    endfunction

    // ---- Sending a game, the way loadgame.ps1 does ----
    task automatic send_byte(input logic [7:0] b);
        pc_tx = 1'b0;
        repeat (CLKS_PER_BIT) @(posedge clk);
        for (int i = 0; i < 8; i++) begin
            pc_tx = b[i];
            repeat (CLKS_PER_BIT) @(posedge clk);
        end
        pc_tx = 1'b1;
        repeat (CLKS_PER_BIT) @(posedge clk);
    endtask

    logic [7:0] img [0:MAX_BYTES-1];
    int         pc;                      // where the next program byte goes

    task automatic send_header(input int len);
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'((len >> 16) & 255));
        send_byte(8'((len >> 8) & 255));
        send_byte(8'(len & 255));
    endtask

    task automatic wait_answer(output logic [7:0] a);
        int t = 0;
        while (answers.size() == 0 && t < 200000) begin @(posedge clk); t++; end
        if (answers.size() == 0) begin
            errors++; $display("  FAIL: the board did not answer");
            a = 8'h00;
        end else begin
            a = answers.pop_front();
        end
    endtask

    // ---- Building a game ----
    function automatic logic [7:0] marker(input int bank);
        return 8'h40 + 8'(bank * 3);
    endfunction

    task automatic new_game(input int len, input logic [7:0] ctype, input logic [7:0] ramcode);
        for (int i = 0; i < len; i++) img[i] = 8'h00;
        for (int b = 0; b < len / 16384; b++) img[b * 16384 + 16'h3000] = marker(b);
        img[16'h0100] = 8'h00;                     // nop
        img[16'h0101] = 8'hC3;                     // jp 0150
        img[16'h0102] = 8'h50;
        img[16'h0103] = 8'h01;
        img[16'h0147] = ctype;
        img[16'h0148] = 8'h00;
        img[16'h0149] = ramcode;
        pc = 16'h0150;
    endtask

    task automatic op(input logic [7:0] b);  img[pc] = b; pc++; endtask
    task automatic ld_a(input logic [7:0] n);          op(8'h3E); op(n); endtask
    task automatic st_a(input logic [15:0] addr);      op(8'hEA); op(addr[7:0]); op(addr[15:8]); endtask
    task automatic ld_a_mem(input logic [15:0] addr);  op(8'hFA); op(addr[7:0]); op(addr[15:8]); endtask

    // select a ROM bank, read the marker, store at C000 + idx
    task automatic rd_bank(input logic [7:0] bank, input int idx);
        ld_a(bank); st_a(16'h2000);
        ld_a_mem(16'h7000); st_a(16'hC000 + 16'(idx));
    endtask
    task automatic ram_on();   ld_a(8'h0A); st_a(16'h0000); endtask
    task automatic finish();
        ld_a(8'hDD); st_a(16'hC0FF);
        op(8'h18); op(8'hFE);                      // jr $
    endtask

    // Send the image, expect 'K', wait for the program to finish
    task automatic upload_and_run(input string name, input int len);
        logic [7:0] a;
        int t;
        for (int i = 0; i < 256; i++) dut.u_bus.wram_i.mem[i] = 8'h00;
        answers.delete();
        send_header(len);
        fork
            begin
                for (int i = 0; i < len; i++) send_byte(img[i]);
            end
            begin
                // part way through, the Game Boy must be held in reset
                repeat (CLKS_PER_BIT * 10 * 20) @(posedge clk);
                check({name, ": loading is high mid-upload"}, dut.loading, 1);
            end
        join
        wait_answer(a);
        check({name, ": answer is K"}, a, 8'h4B);
        check({name, ": loading is low after upload"}, dut.loading, 0);
        t = 0;
        while (wram(16'h00FF) !== 8'hDD && t < 4000000) begin @(posedge clk); t++; end
        check({name, ": program finished"}, wram(16'h00FF), 8'hDD);
    endtask

    initial begin
        for (int i = 0; i < MAX_BYTES; i++) img[i] = 8'h00;
        repeat (10) @(posedge clk);
        #1 resetn = 1'b1;
        repeat (50) @(posedge clk);

        // ---------------- game 1: no chip ----------------
        $display("GAME 1: ROM only, 32 KB, no RAM");
        new_game(32768, 8'h00, 8'h00);
        ld_a_mem(16'h7000); st_a(16'hC000);               // bank 1 (always)
        ld_a(8'h02); st_a(16'h2000);                       // writing a bank number does nothing
        ld_a_mem(16'h7000); st_a(16'hC001);
        ld_a_mem(16'h3000); st_a(16'hC002);                // bank 0
        ram_on();
        ld_a(8'h5A); st_a(16'hA000);                       // no RAM: goes nowhere
        ld_a_mem(16'hA000); st_a(16'hC0F0);
        finish();
        upload_and_run("game 1", 32768);
        check("game 1: 7000 is bank 1",         wram(0),   marker(1));
        check("game 1: bank write ignored",     wram(1),   marker(1));
        check("game 1: 3000 is bank 0",         wram(2),   marker(0));
        check("game 1: no cartridge RAM (FF)",  wram(16'hF0), 8'hFF);

        // ---------------- game 2: MBC3 ----------------
        $display("GAME 2: MBC3, 128 KB, 32 KB RAM");
        new_game(131072, 8'h13, 8'h03);
        rd_bank(8'd7, 0);
        rd_bank(8'd4, 1);
        rd_bank(8'd9, 2);                                  // 9 & 7 = 1
        ram_on();
        ld_a(8'h01); st_a(16'h4000);                       // RAM bank 1
        ld_a(8'h11); st_a(16'hA000);
        ld_a(8'h00); st_a(16'h4000);                       // RAM bank 0
        ld_a(8'h22); st_a(16'hA000);
        ld_a_mem(16'hA000); st_a(16'hC0F0);                // 22
        ld_a(8'h01); st_a(16'h4000);
        ld_a_mem(16'hA000); st_a(16'hC0F1);                // 11
        finish();
        upload_and_run("game 2", 131072);
        check("game 2: bank 7",              wram(0), marker(7));
        check("game 2: bank 4",              wram(1), marker(4));
        check("game 2: bank 9 wraps to 1",   wram(2), marker(1));
        check("game 2: RAM bank 0",          wram(16'hF0), 8'h22);
        check("game 2: RAM bank 1",          wram(16'hF1), 8'h11);

        // ---------------- game 3: MBC1, RAM must have been cleared ----------------
        $display("GAME 3: MBC1, 64 KB, 32 KB RAM");
        new_game(65536, 8'h03, 8'h03);
        ram_on();
        ld_a_mem(16'hA000); st_a(16'hC0F1);                // game 2 left 22 here: must read 00
        ld_a(8'h5A); st_a(16'hA000);
        ld_a_mem(16'hA000); st_a(16'hC0F0);
        rd_bank(8'd2, 0);
        rd_bank(8'd3, 1);
        rd_bank(8'd5, 2);                                  // 5 & 3 = 1
        rd_bank(8'd0, 3);                                  // 0 reads as 1
        finish();
        upload_and_run("game 3", 65536);
        check("game 3: RAM was cleared by the upload", wram(16'hF1), 8'h00);
        check("game 3: RAM works",           wram(16'hF0), 8'h5A);
        check("game 3: bank 2",              wram(0), marker(2));
        check("game 3: bank 3",              wram(1), marker(3));
        check("game 3: bank 5 wraps to 1",   wram(2), marker(1));
        check("game 3: bank 0 reads as 1",   wram(3), marker(1));

        // ---------------- game 4: MBC5, the biggest game ----------------
        $display("GAME 4: MBC5, 256 KB, 32 KB RAM");
        new_game(262144, 8'h1B, 8'h03);
        rd_bank(8'd15, 0);
        rd_bank(8'd9,  1);
        rd_bank(8'd0,  2);                                 // MBC5 can map bank 0 at 4000
        rd_bank(8'd1,  3);
        ram_on();
        ld_a(8'h03); st_a(16'h4000);                       // RAM bank 3
        ld_a_mem(16'hA000); st_a(16'hC0F1);                // game 3 wrote 5A in bank 0, not bank 3: 00
        ld_a(8'h77); st_a(16'hA000);
        ld_a_mem(16'hA000); st_a(16'hC0F0);
        finish();
        upload_and_run("game 4", 262144);
        check("game 4: bank 15 (last)",      wram(0), marker(15));
        check("game 4: bank 9",              wram(1), marker(9));
        check("game 4: bank 0 at 4000",      wram(2), marker(0));
        check("game 4: bank 1",              wram(3), marker(1));
        check("game 4: RAM bank 3 was clear", wram(16'hF1), 8'h00);
        check("game 4: RAM bank 3 works",    wram(16'hF0), 8'h77);

        // ---------------- game 5: back to no chip ----------------
        $display("GAME 5: ROM only again");
        new_game(32768, 8'h00, 8'h00);
        ld_a(8'h0A); st_a(16'h0000);
        ld_a_mem(16'hA000); st_a(16'hC0F0);                // no RAM now: FF
        rd_bank(8'd3, 0);                                  // ignored: still bank 1
        finish();
        upload_and_run("game 5", 32768);
        check("game 5: no cartridge RAM (FF)", wram(16'hF0), 8'hFF);
        check("game 5: bank write ignored",    wram(0), marker(1));

        // ---------------- a game that is too big ----------------
        $display("TOO BIG: refused, the game keeps running");
        begin
            logic [7:0] a;
            for (int i = 0; i < 256; i++) dut.u_bus.wram_i.mem[i] = 8'h00;
            answers.delete();
            send_header(MAX_BYTES + 1);
            wait_answer(a);
            check("too big: answer is E", a, 8'h45);
            check("too big: not left loading", dut.loading, 0);
            // game 5 is still there and still running (it re-ran nothing, but is alive)
            repeat (2000) @(posedge clk);
            check("too big: the old game is untouched", dut.u_bus.rom.mem[16'h0101], 8'hC3);
        end

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS: games uploaded over the serial cable run correctly");
        else             $display("FAIL: loader system test");
        $finish;
    end

    // safety net
    initial begin
        #1_500_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule
