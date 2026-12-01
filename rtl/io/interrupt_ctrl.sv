// interrupt_ctrl.sv
//
// Game Boy interrupt controller: manages the interrupt enable (IE) (0xFFFF) and
// interrupt flag (IF) (0xFF0F) registers, and provides the CPU with the pending
// interrupts and acknowledgment signals

module interrupt_ctrl (
    input logic clk,
    input logic rst,

    // ---- Bus ----
    input logic         if_sel,
    input logic         ie_sel,
    input logic         we,
    input logic  [7:0]  wdata,
    output logic [7:0]  rdata,

    // ---- Interrupt Sources ----
    input logic vblank_irq,             // Bit 0 from PPU
    input logic stat_irq,               // Bit 1 from PPU
    input logic timer_irq,              // Bit 2 from timer
    input logic serial_irq,             // Bit 3 will be tied to 0 for now
    input logic joypad_irq,             // Bit 4 from joypad

    // ---- CPU ----
    input logic  [4:0] irq_ack,
    output logic [4:0] irq_pending
);

    logic [4:0] if_reg;
    logic [7:0] ie_reg;

    logic [4:0] requests;               // this cycle's pulses, in IF bit order
    logic [4:0] if_base;                // IF value before ack and requests

    assign requests = {joypad_irq, serial_irq, timer_irq, stat_irq, vblank_irq};
    assign if_base  = (we && if_sel) ? wdata[4:0] : if_reg;

    assign irq_pending = ie_reg[4:0] & if_reg;

    // ---- Registers ----
    always_ff @(posedge clk) begin
        if (rst) begin
            if_reg <= 5'b00000;
            ie_reg <= 8'h00;
        end else begin
            // A new request wins over an ack or a CPU write, so it is never lost
            if_reg <= (if_base & ~irq_ack) | requests;

            if (we && ie_sel) ie_reg <= wdata;
        end
    end

    // ---- Bus read (one cycle latency) ----
    always_ff @(posedge clk) begin
        if      (if_sel) rdata <= {3'b111, if_reg};   // unused bits read as 1
        else if (ie_sel) rdata <= ie_reg;
        else             rdata <= 8'hFF;
    end

endmodule