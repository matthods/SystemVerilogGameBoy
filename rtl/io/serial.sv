// serial.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#serial-data-transfer-link-cable
//  - https://gbdev.io/pandocs/single.html#interrupt-sources
//
// Description: The serial port registers (SB and SC) with nothing connected. A transfer on the internal clock finishes after about 4096 machine cycles with an interrupt, and SB reads 0xFF. This is not a complete implementation and really only works with the Blargg CPU tests
//
// AI Disclosure: GenAI was used to assist in the creation of the module definition and for general troubleshooting

module serial #(
    parameter int TRANSFER_TICKS = 4096    // Machine cycles per transfer
) (
    input  logic       clk,
    input  logic       rst,          // Synchronous, active high
    input  logic       tick,         // One-clock pulse per machine cycle

    // Bus
    input  logic       sb_sel,       // Address is 0xFF01
    input  logic       sc_sel,       // Address is 0xFF02
    input  logic       we,           // CPU is writing this cycle
    input  logic [7:0] wdata,
    output logic [7:0] rdata,        // Valid one cycle after the select

    // Interrupt
    output logic       serial_irq,   // One-clock pulse when a transfer ends

    // Transmitted bytes
    output logic       tx_valid,     // One-clock pulse
    output logic [7:0] tx_data
);

    // SB (FF01) holds the data byte and SC (FF02) holds the transfer control bits
    logic [7:0]  sb;
    logic        sc_start;           // SC bit 7 (transfer in progress)
    logic        sc_clock;           // SC bit 0 (internal clock)
    logic [12:0] count;              // Machine cycles into the transfer

    // Handles the register writes and counts the machine cycles until a transfer ends
    always_ff @(posedge clk) begin
        if (rst) begin
            // Zero it out
            sb         <= 8'h00;
            sc_start   <= 1'b0;
            sc_clock   <= 1'b0;
            count      <= '0;
            serial_irq <= 1'b0;
            tx_valid   <= 1'b0;
            tx_data    <= 8'h00;
        end else begin
            serial_irq <= 1'b0;
            tx_valid   <= 1'b0;

            // A running internal-clock transfer ends after TRANSFER_TICKS
            if (sc_start && sc_clock && tick) begin
                if (count == 13'(TRANSFER_TICKS - 1)) begin
                    sc_start   <= 1'b0;
                    sb         <= 8'hFF;
                    serial_irq <= 1'b1;
                    tx_valid   <= 1'b1;
                end
                count <= count + 13'd1;
            end

            // The CPU can write the byte to send into SB
            if (we && sb_sel) sb <= wdata;

            // Writing SC wins over the update above. Writing bit 7 = 0 aborts.
            if (we && sc_sel) begin
                sc_start <= wdata[7];
                sc_clock <= wdata[0];
                count    <= '0;
                tx_data  <= sb;      // the byte being sent is the one in SB now
            end
        end
    end

    // Register readback (one cycle latency)
    always_ff @(posedge clk) begin
        if (sb_sel) rdata <= sb;
        else if (sc_sel) rdata <= {sc_start, 6'b111111, sc_clock};   // Unused bits read as 1
        else rdata <= 8'hFF;
    end

endmodule
