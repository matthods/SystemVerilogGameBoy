// tb_rom_loader.sv
// Self-checking testbench for the serial ROM loader (uart_rx, uart_tx, rom_loader).
// It plays the PC: it sends bytes on the serial line the same way scripts/load.ps1
// does, and checks that the ROM memory ends up with the right contents, that
// `loading` is high only while a load is in progress, and that the loader answers
// 'K' (ok) or 'E' (refused).
//
// To keep the simulation short the baud rate is faster than on the board
// (CLKS_PER_BIT = 10 here, 100 on the board). The logic is the same.
//
// What it tests:
//   1. A normal load of 1,000 bytes, bytes sent back to back
//   2. Line noise before the start marker is ignored, even a stray A5
//   3. A size that is too big, and a size of zero: 'E', nothing stored, no reset
//   4. A load that stops half way: it gives up after the timeout and recovers
//   5. A second load replaces the first
//   6. The very last address of the ROM memory can be written
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_rom_loader;

    localparam int CLKS_PER_BIT = 10;
    localparam int ADDR_W       = 12;
    localparam int ROM_BYTES    = 3000;
    localparam int TIMEOUT_CLKS = 3000;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic rst = 1'b1;

    // The serial line the PC drives (idle = 1)
    logic pc_tx = 1'b1;
    // The serial line the FPGA drives
    logic fpga_tx;

    logic              loading;
    logic [23:0]       rom_len;
    logic              rom_we;
    logic [ADDR_W-1:0] rom_waddr;
    logic [7:0]        rom_wdata;

    rom_loader #(
        .CLKS_PER_BIT (CLKS_PER_BIT),
        .ADDR_W       (ADDR_W),
        .ROM_BYTES    (ROM_BYTES),
        .TIMEOUT_CLKS (TIMEOUT_CLKS)
    ) dut (
        .clk       (clk),
        .rst       (rst),
        .rx        (pc_tx),
        .tx        (fpga_tx),
        .loading   (loading),
        .rom_len   (rom_len),
        .rom_we    (rom_we),
        .rom_waddr (rom_waddr),
        .rom_wdata (rom_wdata)
    );

    // ---- Model of the ROM memory (what the write port would fill) ----
    logic [7:0] rom_model [0:ROM_BYTES-1];
    int         writes = 0;

    always @(posedge clk) begin
        if (rom_we) begin
            rom_model[rom_waddr] <= rom_wdata;
            writes++;
        end
    end

    // ---- Receiver for what the FPGA says back ----
    logic       ans_valid;
    logic [7:0] ans_data;
    logic [7:0] answers [$];

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_ans (
        .clk   (clk),
        .rst   (rst),
        .rx    (fpga_tx),
        .valid (ans_valid),
        .data  (ans_data)
    );

    always @(posedge clk) if (ans_valid) answers.push_back(ans_data);

    // ---- Helpers ----
    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    // Send one byte: start bit, 8 data bits (lowest first), stop bit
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

    // The 5 header bytes the PC script sends
    task automatic send_header(input int len);
        send_byte(8'hA5);
        send_byte(8'h5A);
        send_byte(8'((len >> 16) & 255));
        send_byte(8'((len >> 8) & 255));
        send_byte(8'(len & 255));
    endtask

    function automatic logic [7:0] data_byte(input int i, input int salt);
        logic [31:0] v;
        v = i * 37 + salt * 101 + 11;
        return v[7:0] ^ v[15:8];
    endfunction

    task automatic wait_clks(input int n);
        repeat (n) @(posedge clk);
    endtask

    task automatic expect_answer(input logic [7:0] exp, input string what);
        wait_clks(CLKS_PER_BIT * 14);              // time for a byte to come back
        if (answers.size() == 0)         fail($sformatf("%s: no answer from the loader", what));
        else if (answers[0] !== exp)     fail($sformatf("%s: answer %02h, expected %02h", what, answers[0], exp));
        answers.delete();
    endtask

    int writes_before;
    logic loading_seen_mid;

    initial begin
        for (int i = 0; i < ROM_BYTES; i++) rom_model[i] = 8'h00;
        repeat (5) @(posedge clk);
        #1 rst = 1'b0;
        wait_clks(20);

        // ---- Test 1: a normal load ----
        $display("TEST 1: normal load of 1000 bytes");
        fork
            begin
                send_header(1000);
                for (int i = 0; i < 1000; i++) send_byte(data_byte(i, 1));
            end
            begin
                // Midway through, loading must be high
                wait_clks(CLKS_PER_BIT * 10 * 500);
                loading_seen_mid = loading;
            end
        join
        if (!loading_seen_mid) fail("loading should be 1 in the middle of a load");
        if (rom_len !== 24'd1000) fail($sformatf("rom_len = %0d, expected 1000", rom_len));
        expect_answer(8'h4B, "load of 1000 bytes");
        if (loading) fail("loading should be 0 after the load");
        for (int i = 0; i < 1000; i++)
            if (rom_model[i] !== data_byte(i, 1))
                fail($sformatf("ROM[%0d] = %02h, expected %02h", i, rom_model[i], data_byte(i, 1)));
        if (writes != 1000) fail($sformatf("%0d writes, expected 1000", writes));

        // ---- Test 2: noise before the marker ----
        $display("TEST 2: noise before the marker");
        send_byte(8'h12); send_byte(8'hA5); send_byte(8'h77);   // a lone A5, then junk
        send_byte(8'hA5); send_byte(8'hA5);                      // A5 A5 5A is still a valid start
        send_byte(8'h5A);
        send_byte(8'h00); send_byte(8'h00); send_byte(8'd20);
        for (int i = 0; i < 20; i++) send_byte(data_byte(i, 2));
        expect_answer(8'h4B, "load after noise");
        if (rom_len !== 24'd20) fail($sformatf("rom_len = %0d after second load, expected 20", rom_len));
        for (int i = 0; i < 20; i++)
            if (rom_model[i] !== data_byte(i, 2))
                fail($sformatf("after noise: ROM[%0d] = %02h, expected %02h", i, rom_model[i], data_byte(i, 2)));

        // ---- Test 3: refused sizes ----
        $display("TEST 3: size too big, size zero");
        writes_before = writes;
        send_header(ROM_BYTES + 1);
        wait_clks(CLKS_PER_BIT * 2);
        if (loading) fail("loading went high for a size that is too big");
        expect_answer(8'h45, "size too big");
        send_header(0);
        wait_clks(CLKS_PER_BIT * 2);
        if (loading) fail("loading went high for size zero");
        expect_answer(8'h45, "size zero");
        if (writes != writes_before) fail("bytes were stored for a refused load");

        // ---- Test 4: a load that stops half way ----
        $display("TEST 4: data stops half way");
        send_header(100);
        for (int i = 0; i < 10; i++) send_byte(data_byte(i, 3));
        wait_clks(50);
        if (!loading) fail("loading should be 1 while waiting for data");
        wait_clks(TIMEOUT_CLKS + 200);
        if (loading) fail("the loader should give up after the timeout");
        // and it still works afterwards
        send_header(30);
        for (int i = 0; i < 30; i++) send_byte(data_byte(i, 4));
        expect_answer(8'h4B, "load after a timeout");
        for (int i = 0; i < 30; i++)
            if (rom_model[i] !== data_byte(i, 4))
                fail($sformatf("after timeout: ROM[%0d] = %02h, expected %02h", i, rom_model[i], data_byte(i, 4)));

        // ---- Test 5: a second load replaces the first ----
        $display("TEST 5: second load replaces the first");
        send_header(1000);
        for (int i = 0; i < 1000; i++) send_byte(data_byte(i, 5));
        expect_answer(8'h4B, "second load");
        for (int i = 0; i < 1000; i++)
            if (rom_model[i] !== data_byte(i, 5)) begin
                fail($sformatf("second load: ROM[%0d] = %02h, expected %02h", i, rom_model[i], data_byte(i, 5)));
                break;
            end

        // ---- Test 6: a load that fills the whole memory ----
        $display("TEST 6: load that fills the whole ROM memory");
        send_header(ROM_BYTES);
        for (int i = 0; i < ROM_BYTES; i++) send_byte(data_byte(i, 6));
        expect_answer(8'h4B, "full-size load");
        for (int i = 0; i < ROM_BYTES; i++)
            if (rom_model[i] !== data_byte(i, 6)) begin
                fail($sformatf("full load: ROM[%0d] = %02h, expected %02h", i, rom_model[i], data_byte(i, 6)));
                break;
            end

        if (errors == 0) $display("PASS: ROM loader works");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule