// uart_rx.sv
// Written by: Matthew Hodorowski
// References:
//  - https://nandland.com/uart-serial-port-module/
//  - https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual
//
// Description: Receives bytes on a serial line (8N1) and it samples each bit in the middle of its time slot.
//
// AI Disclosure: GenAI was used for general troubleshooting.

module uart_rx #(
    parameter int CLKS_PER_BIT = 100
)(
    input logic clk,
    input logic rst,
    input logic rx,                  // the serial line (from outside the chip)

    output logic valid,              // one-clock pulse: a byte has arrived
    output logic [7:0] data
);

    localparam logic [15:0] HALF_BIT = 16'(CLKS_PER_BIT / 2 - 1);
    localparam logic [15:0] FULL_BIT = 16'(CLKS_PER_BIT - 1);

    typedef enum logic [1:0] {S_IDLE, S_START, S_BITS, S_STOP} state_t;
    state_t state;

    // The outside signal is not tied to our clock, so pass it through two
    // flip-flops first to avoid glitches (a "2-flop synchronizer").
    logic rx_meta, rx_sync;
    always_ff @(posedge clk) begin
        rx_meta <= rx;
        rx_sync <= rx_meta;
    end

    logic [15:0] cnt;
    logic [2:0]  bit_i;
    logic [7:0]  shift;

    always_ff @(posedge clk) begin
        valid <= 1'b0;

        if (rst) begin
            state <= S_IDLE;
            cnt   <= 16'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    cnt <= 16'd0;
                    if (!rx_sync) state <= S_START;          // falling edge: start bit
                end

                S_START: begin                               // go to the middle of the start bit
                    if (cnt == HALF_BIT) begin
                        cnt <= 16'd0;
                        if (!rx_sync) begin                  // still low: a real start bit
                            bit_i <= 3'd0;
                            state <= S_BITS;
                        end else begin
                            state <= S_IDLE;                 // a glitch, ignore it
                        end
                    end else begin
                        cnt <= cnt + 16'd1;
                    end
                end

                S_BITS: begin                                // one sample per bit time
                    if (cnt == FULL_BIT) begin
                        cnt   <= 16'd0;
                        shift <= {rx_sync, shift[7:1]};      // lowest bit arrives first
                        if (bit_i == 3'd7) state <= S_STOP;
                        else               bit_i <= bit_i + 3'd1;
                    end else begin
                        cnt <= cnt + 16'd1;
                    end
                end

                S_STOP: begin                                // middle of the stop bit
                    if (cnt == FULL_BIT) begin
                        cnt   <= 16'd0;
                        data  <= shift;
                        valid <= 1'b1;
                        state <= S_IDLE;
                    end else begin
                        cnt <= cnt + 16'd1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule