// rtc.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/MBC3.html
//  - https://gbdev.io/pandocs/single.html#0147--cartridge-type
// The real-time clock on MBC3 cartridges (Pokemon Gold/Silver/Crystal use it
// for the day/night cycle). It counts seconds, minutes, hours and days.
//
// The game does not read the running clock. It writes 00 then 01 to
// 6000-7FFF ("latch"), which copies the clock into five latched registers,
// and then reads those, so the numbers cannot change mid-read:
//
//   reg  address   contents                          read as
//    0     08      seconds 0-59                      bits 7:6 = 1
//    1     09      minutes 0-59                      bits 7:6 = 1
//    2     0A      hours   0-23                      bits 7:5 = 1
//    3     0B      day counter, low 8 bits           all 8 bits
//    4     0C      bit 0 = day counter bit 8         bits 5:1 = 1
//                  bit 6 = halt (clock stopped)
//                  bit 7 = day counter overflowed (stays until the game clears it)
//
// The game sets the time by writing the live registers (while that register
// is selected). Writing the seconds also restarts the sub-second count.
//
// CLK_HZ is the clock frequency; the clock ticks once every CLK_HZ clocks.
// Lower it in simulation.
//
// The clock is NOT reset by the reset button (the real one has its own
// battery) and starts at 0 when the FPGA is configured. A game sets the time
// itself, as it would after the battery ran out.

module rtc #(
    parameter int CLK_HZ = 100_000_000
)(
    input  logic       clk,

    // Write the live registers
    input  logic       wr,
    input  logic [2:0] wr_sel,       // 0 = seconds ... 4 = day high / flags
    input  logic [7:0] wdata,

    // Copy the live clock into the latched registers
    input  logic       latch,

    // Read the latched registers
    input  logic [2:0] rd_sel,
    output logic [7:0] rdata
);

    localparam int PRE_BITS = $clog2(CLK_HZ);

    logic [PRE_BITS-1:0] pre   = '0;       // clocks into the current second
    logic [5:0]  sec   = 6'd0;
    logic [5:0]  min   = 6'd0;
    logic [4:0]  hour  = 5'd0;
    logic [8:0]  day   = 9'd0;
    logic        halt  = 1'b0;
    logic        carry = 1'b0;

    logic [5:0]  l_sec   = 6'd0;
    logic [5:0]  l_min   = 6'd0;
    logic [4:0]  l_hour  = 5'd0;
    logic [8:0]  l_day   = 9'd0;
    logic        l_halt  = 1'b0;
    logic        l_carry = 1'b0;

    wire second_tick = !halt && (pre == PRE_BITS'(CLK_HZ - 1));

    always_ff @(posedge clk) begin
        // ---- the running clock ----
        if (!halt) pre <= second_tick ? '0 : pre + 1'b1;

        if (second_tick) begin
            if (sec != 6'd59) begin
                sec <= sec + 6'd1;
            end else begin
                sec <= 6'd0;
                if (min != 6'd59) begin
                    min <= min + 6'd1;
                end else begin
                    min <= 6'd0;
                    if (hour != 5'd23) begin
                        hour <= hour + 5'd1;
                    end else begin
                        hour <= 5'd0;
                        if (day == 9'd511) begin
                            day   <= 9'd0;
                            carry <= 1'b1;
                        end else begin
                            day <= day + 9'd1;
                        end
                    end
                end
            end
        end

        // ---- the game sets the time (wins over counting) ----
        if (wr) begin
            case (wr_sel)
                3'd0: begin sec <= wdata[5:0]; pre <= '0; end
                3'd1: min  <= wdata[5:0];
                3'd2: hour <= wdata[4:0];
                3'd3: day[7:0] <= wdata;
                3'd4: begin
                    day[8] <= wdata[0];
                    halt   <= wdata[6];
                    carry  <= wdata[7];
                end
                default: ;
            endcase
        end

        // ---- latch ----
        if (latch) begin
            l_sec   <= sec;
            l_min   <= min;
            l_hour  <= hour;
            l_day   <= day;
            l_halt  <= halt;
            l_carry <= carry;
        end
    end

    always_comb begin
        case (rd_sel)
            3'd0:    rdata = {2'b11, l_sec};
            3'd1:    rdata = {2'b11, l_min};
            3'd2:    rdata = {3'b111, l_hour};
            3'd3:    rdata = l_day[7:0];
            3'd4:    rdata = {l_carry, l_halt, 5'b11111, l_day[8]};
            default: rdata = 8'hFF;
        endcase
    end

endmodule
