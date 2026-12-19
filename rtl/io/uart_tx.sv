// uart_tx.sv
// Written by: Matthew Hodorowski
// References:
//  - https://nandland.com/uart-serial-port-module/
//  - https://digilent.com/reference/programmable-logic/nexys-a7/reference-manual
//
// Description: Sends one byte at a time on a serial line (8N1), with a “busy” flag.
//
// AI Disclosure: GenAI was used for general troubleshooting.

module uart_tx #(
    parameter int CLKS_PER_BIT = 100
)(
    input  logic       clk,
    input  logic       rst,

    input  logic       send,
    input  logic [7:0] data,
    output logic       busy,

    output logic       tx
);

    localparam logic [15:0] FULL_BIT = 16'(CLKS_PER_BIT - 1);

    logic [9:0]  frame;       // stop bit, 8 data bits, start bit (sent from the right)
    logic [15:0] cnt;
    logic [3:0]  bits_left;

    assign busy = (bits_left != 4'd0);
    assign tx   = busy ? frame[0] : 1'b1;

    always_ff @(posedge clk) begin
        if (rst) begin
            bits_left <= 4'd0;
            cnt       <= 16'd0;
        end else if (!busy) begin
            if (send) begin
                frame     <= {1'b1, data, 1'b0};
                bits_left <= 4'd10;
                cnt       <= 16'd0;
            end
        end else begin
            if (cnt == FULL_BIT) begin
                cnt       <= 16'd0;
                frame     <= {1'b1, frame[9:1]};
                bits_left <= bits_left - 4'd1;
            end else begin
                cnt <= cnt + 16'd1;
            end
        end
    end

endmodule