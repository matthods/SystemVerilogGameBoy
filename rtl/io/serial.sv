// serial.sv
//
// Game Boy serial port, with nothing on the other end of the cable. Two registers:
//   0xFF01  SB  serial data
//   0xFF02  SC  bit 7 = transfer in progress / start, bit 0 = 1 for internal clock
//
// A game starts a transfer by writing 0x81 to SC. After 8 bits (8192 Hz, about
// 4096 machine cycles) the transfer ends: bit 7 of SC clears, `serial_irq` pulses,
// and SB holds 0xFF, which is what a missing partner sends back.
//
// With the external clock (SC bit 0 = 0) a transfer never finishes, because no
// other Game Boy supplies a clock.

module serial #(
    parameter int TRANSFER_TICKS = 4096    // machine cycles per transfer
) (
    input  logic       clk,
    input  logic       rst,          // synchronous, active high
    input  logic       tick,         // one-clock pulse per machine cycle

    // ---- Bus ----
    input  logic       sb_sel,       // address is 0xFF01
    input  logic       sc_sel,       // address is 0xFF02
    input  logic       we,           // CPU is writing this cycle
    input  logic [7:0] wdata,
    output logic [7:0] rdata,        // valid one cycle after the select

    // ---- Interrupt ----
    output logic       serial_irq,   // one-clock pulse when a transfer ends

    // ---- Transmitted bytes ----
    output logic       tx_valid,     // one-clock pulse
    output logic [7:0] tx_data
);

    logic [7:0]  sb;
    logic        sc_start;           // SC bit 7: transfer in progress
    logic        sc_clock;           // SC bit 0: internal clock
    logic [12:0] count;              // machine cycles into the transfer

    // ---- Registers and transfer ----
    always_ff @(posedge clk) begin
        if (rst) begin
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

    // ---- Bus read (one cycle latency) ----
    always_ff @(posedge clk) begin
        if      (sb_sel) rdata <= sb;
        else if (sc_sel) rdata <= {sc_start, 6'b111111, sc_clock};   // unused bits read as 1
        else             rdata <= 8'hFF;
    end

endmodule
