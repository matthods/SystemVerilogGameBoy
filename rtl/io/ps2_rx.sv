// ps2_rx.sv
// Receives bytes from a PS/2 keyboard (receive only; nothing is sent back).
//
// On the Nexys A7 a USB keyboard plugs into the USB HOST port. A small chip on
// the board talks USB to the keyboard and passes the keys on to the FPGA as an
// ordinary PS/2 keyboard on two pins, PS2_CLK and PS2_DATA.
//
// PS/2 FRAME: the keyboard drives the clock (10 - 16.7 kHz). Each byte is 11
// bits, read on the FALLING edge of the clock:
//   start (0), 8 data bits (least significant first), odd parity, stop (1)
// A byte with a bad start, stop, or parity bit is dropped.
//
// CLEAN-UP:
//   - Both pins pass through a 2-flip-flop synchronizer.
//   - The clock must hold a new level for FILTER_CLKS clocks before it counts,
//     so short spikes on the slow PS/2 clock are ignored.
//   - If the clock stops halfway through a byte for TIMEOUT_US, the partial
//     byte is thrown away and the next falling edge starts a new byte.
//
// OUTPUT: rx_valid pulses for one clock with the byte in rx_data.

module ps2_rx #(
    parameter int CLK_HZ      = 100_000_000,
    parameter int FILTER_CLKS = 64,          // 0.64 us at 100 MHz; PS/2 clock levels last >= 30 us
    parameter int TIMEOUT_US  = 200          // longest gap allowed between bits of one byte
)(
    input  logic       clk,
    input  logic       rst,          // active high
    input  logic       ps2_clk,      // straight from the pin
    input  logic       ps2_data,     // straight from the pin

    output logic       rx_valid,     // one-clock pulse
    output logic [7:0] rx_data
);

    localparam int TIMEOUT_CLKS = CLK_HZ / 1_000_000 * TIMEOUT_US;

    // ---------------------------------------------------------------
    // Synchronizers (the lines idle high)
    // ---------------------------------------------------------------
    logic [1:0] clk_sync  = 2'b11;
    logic [1:0] data_sync = 2'b11;

    always_ff @(posedge clk) begin
        clk_sync  <= {clk_sync[0],  ps2_clk};
        data_sync <= {data_sync[0], ps2_data};
    end

    // ---------------------------------------------------------------
    // Clock filter: the filtered clock follows the pin only after the pin
    // has held its new level for FILTER_CLKS clocks
    // ---------------------------------------------------------------
    logic                           clk_filt;
    logic [$clog2(FILTER_CLKS)-1:0] filt_cnt;
    logic                           fall;          // falling edge of the filtered clock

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
            fall     <= clk_filt;                  // it was 1, now 0
        end else begin
            filt_cnt <= filt_cnt + 1'b1;
        end
    end

    // ---------------------------------------------------------------
    // Shift in the 11 bits
    // ---------------------------------------------------------------
    logic [3:0]                      bit_cnt;      // bits received so far in this byte
    logic [9:0]                      shift;        // bits arrive at [9]; before the stop bit, [9:1] = {parity, data}
    logic [$clog2(TIMEOUT_CLKS)-1:0] idle_cnt;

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
                // Start bit: must be 0, otherwise stay waiting
                if (data_sync[1] == 1'b0) bit_cnt <= 4'd1;
            end else begin
                shift <= {data_sync[1], shift[9:1]};   // LSB first: shift in from the top
                if (bit_cnt == 4'd10) begin
                    // This was the stop bit. shift[9:1] = {parity, data}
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
            // Partway through a byte: give up if the clock stops
            if (idle_cnt == TIMEOUT_CLKS - 1) begin
                bit_cnt  <= 4'd0;
                idle_cnt <= '0;
            end else begin
                idle_cnt <= idle_cnt + 1'b1;
            end
        end
    end

endmodule
