// ps2_rx.sv
// Written by: Ryan Paradine
// References:
//  - https://github.com/jovan-vukic/ps2-keyboard-interface/tree/main
//  - https://www.burtonsys.com/ps2_chapweske.htm
//  - https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual
//
// Description: Receives bytes from the keyboard on the PS/2 pins (a USB keyboard appears as PS/2 on the board). It synchronizes and filters the signals and checks the parity.
//
// AI Disclosure: GenAI was used to help with PS/2 filtering and general troubleshooting.

module ps2_rx #(
    parameter int CLK_HZ      = 100_000_000,
    parameter int FILTER_CLKS = 64,          // Maybe set this at 60?
    parameter int TIMEOUT_US  = 200          // Max gap to allow between bits
)(
    input  logic       clk,
    input  logic       rst,          // Active high
    input  logic       ps2_clk,      // Straight from the pin
    input  logic       ps2_data,     // Straight from the pin

    output logic       rx_valid,     // One-clock pulse
    output logic [7:0] rx_data
);

    // Converts the timeout from microseconds to clock cycles
    localparam int TIMEOUT_CLKS = CLK_HZ / 1_000_000 * TIMEOUT_US;

    // Syncs both PS/2 lines to the clock using 2 flip-flops each (the lines idle high)
    logic [1:0] clk_sync  = 2'b11;
    logic [1:0] data_sync = 2'b11;

    always_ff @(posedge clk) begin
        clk_sync  <= {clk_sync[0],  ps2_clk};
        data_sync <= {data_sync[0], ps2_data};
    end

    // Filters the PS/2 clock so it only follows the pin after the pin has held its new level for FILTER_CLKS clocks
    logic clk_filt;
    logic [$clog2(FILTER_CLKS)-1:0] filt_cnt;   // clog2 is a cool way to get value of log_2(x) (evaluated during compilation)
    logic fall;          // falling edge of the filtered clock

    // Counts how long the pin has held a new level, and pulses fall when the filtered clock goes from 1 to 0
    always_ff @(posedge clk) begin
        fall <= 1'b0;
        if (rst) begin
            clk_filt <= 1'b1;
            filt_cnt <= '0;
        end else if (clk_sync[1] == clk_filt) begin
            filt_cnt <= '0;
        end else if (filt_cnt == FILTER_CLKS - 1) begin
            filt_cnt <= '0;
            clk_filt <= clk_sync[1];
            fall     <= clk_filt;                  // It was 1, now 0
        end else begin
            filt_cnt <= filt_cnt + 1'b1;
        end
    end

    // Shifts in the 11 bits of each byte (start bit, 8 data bits, parity bit, and stop bit)
    logic [3:0] bit_cnt;      // Bits received so far in this byte
    logic [9:0] shift;
    logic [$clog2(TIMEOUT_CLKS)-1:0] idle_cnt;

    // Reads one bit on each falling edge of the PS/2 clock, and only outputs the byte if the stop bit and the parity are correct
    always_ff @(posedge clk) begin
        rx_valid <= 1'b0;

        if (rst) begin
            bit_cnt  <= 4'd0;
            shift    <= '0;
            idle_cnt <= '0;
            rx_data  <= 8'h00;
        end else if (fall) begin
            idle_cnt <= '0;

            if (bit_cnt == 4'd0) begin
                // Start bit (must be 0, otherwise stay waiting)
                if (data_sync[1] == 1'b0) bit_cnt <= 4'd1;
            end else begin
                shift <= {data_sync[1], shift[9:1]};   // LSB first (shift in from the top)
                if (bit_cnt == 4'd10) begin
                    // This was the stop bit (shift[9:1] = {parity, data})
                    bit_cnt <= 4'd0;
                    if (data_sync[1] == 1'b1 && ^shift[9:1] == 1'b1) begin
                        rx_valid <= 1'b1;
                        rx_data  <= shift[8:1];
                    end
                end else begin
                    bit_cnt <= bit_cnt + 4'd1;
                end
            end
        end else if (bit_cnt != 4'd0) begin
            // Partway through a byte (give up if the clock stops)
            if (idle_cnt == TIMEOUT_CLKS - 1) begin
                bit_cnt  <= 4'd0;
                idle_cnt <= '0;
            end else begin
                idle_cnt <= idle_cnt + 1'b1;
            end
        end
    end

endmodule
