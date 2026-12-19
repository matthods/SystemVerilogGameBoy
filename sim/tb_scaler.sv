// tb_scaler.sv
// Checks the scaler: for every VGA position (0-799, 0-524) the color must be
//   - inside the 480x432 box starting at (80, 24): the palette color of the
//     framebuffer pixel ((y-24)/3, (x-80)/3)
//   - in the 3-pixel ring around it: white
//   - anywhere else: dark gray
// A fake framebuffer stands in for the real one, returning a shade that is
// a known function of the address, with the same one-clock read delay.
// Each position is held for 4 clocks, like the real VGA pixel rate.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_scaler;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic [9:0]  x = 10'd0, y = 10'd0;
    logic        palette_gray = 1'b0;
    logic [14:0] fb_raddr;
    logic [1:0]  fb_rdata;
    logic [3:0]  r, g, b;

    scaler dut (
        .clk          (clk),
        .x            (x),
        .y            (y),
        .palette_gray (palette_gray),
        .fb_raddr     (fb_raddr),
        .fb_rdata     (fb_rdata),
        .r            (r),
        .g            (g),
        .b            (b)
    );

    function automatic logic [1:0] fake_shade(input int a);
        return 2'((a * 5 + (a >> 7)) % 4);
    endfunction

    // Same one-clock read delay as the real framebuffer
    always_ff @(posedge clk) fb_rdata <= fake_shade(int'(fb_raddr));

    function automatic logic [11:0] exp_color(input int xx, input int yy, input bit gray);
        int gx, gy;
        logic [1:0] sh;
        if (xx >= 80 && xx < 560 && yy >= 24 && yy < 456) begin
            gx = (xx - 80) / 3;
            gy = (yy - 24) / 3;
            sh = fake_shade(gy * 160 + gx);
            if (gray) begin
                case (sh)
                    2'd0:    return 12'hFFF;
                    2'd1:    return 12'hAAA;
                    2'd2:    return 12'h555;
                    default: return 12'h000;
                endcase
            end else begin
                case (sh)
                    2'd0:    return 12'h9B0;
                    2'd1:    return 12'h8A0;
                    2'd2:    return 12'h363;
                    default: return 12'h030;
                endcase
            end
        end else if (xx >= 77 && xx < 563 && yy >= 21 && yy < 459) begin
            return 12'hFFF;
        end else begin
            return 12'h222;
        end
    endfunction

    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    task automatic check_point(input int xx, input int yy, input bit gray);
        logic [11:0] got, exp;
        x = xx[9:0]; y = yy[9:0];
        repeat (4) @(posedge clk); #1;
        got = {r, g, b};
        exp = exp_color(xx, yy, gray);
        if (got !== exp)
            fail($sformatf("(%0d,%0d) gray=%0b: color %03h, expected %03h", xx, yy, gray, got, exp));
    endtask

    initial begin
        repeat (3) @(posedge clk);
        #1;

        $display("TEST 1: green palette, every position");
        palette_gray = 1'b0;
        for (int yy = 0; yy < 525; yy++) begin
            for (int xx = 0; xx < 800; xx++) begin
                check_point(xx, yy, 1'b0);
                if (errors > 10) break;
            end
            if (errors > 10) break;
        end

        $display("TEST 2: gray palette, every 5th position, plus the box corners");
        palette_gray = 1'b1;
        for (int yy = 0; yy < 525; yy += 5)
            for (int xx = 0; xx < 800; xx += 5)
                check_point(xx, yy, 1'b1);
        check_point(80, 24, 1'b1);   check_point(559, 24, 1'b1);
        check_point(80, 455, 1'b1);  check_point(559, 455, 1'b1);
        check_point(79, 24, 1'b1);   check_point(560, 455, 1'b1);

        if (errors == 0) $display("PASS: scaler output matches the model");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule