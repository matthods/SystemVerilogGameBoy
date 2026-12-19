// interrupt_ctrl.sv
// Written by: Ryan Paradine and Matthew Hodorowski
// References:
//  - https://gbdev.io/pandocs/single.html#interrupts
//  - https://gbdev.io/pandocs/single.html#ff0f--if-interrupt-flag
//  - https://gbdev.io/pandocs/single.html#ffff--ie-interrupt-enable
//  - https://gbdev.io/pandocs/single.html#interrupt-sources
//
// Description: Holds both the interrupt flag (FF0F) and interrupt enable (FFFF) registers. This tells the CPU which interrupts are pending and handles its acknowledgement.
//
// AI Disclosure: GenAI was used to assist in the module definition creation and for general troubleshooting.

module interrupt_ctrl (
    input logic clk,
    input logic rst,

    // ---- Bus ----
    input logic         if_we,          // CPU writes 0xFF0F
    input logic         ie_we,          // CPU writes 0xFFFF
    input logic  [7:0]  wdata,
    output logic [7:0]  if_rdata,
    output logic [7:0]  ie_rdata,

    // ---- Interrupt Sources ----
    input logic vblank_irq,             // Bit 0 from PPU
    input logic stat_irq,               // Bit 1 from PPU
    input logic timer_irq,              // Bit 2 from timer
    input logic serial_irq,             // Bit 3 from serial
    input logic joypad_irq,             // Bit 4 from joypad

    // ---- CPU ----
    input logic  [4:0] irq_ack,
    output logic [4:0] irq_pending
);

    // IF (FF0F) holds the pending interrupts and IE (FFFF) holds the ones the game has enabled
    logic [4:0] if_reg;
    logic [7:0] ie_reg;

    logic [4:0] requests;               // This cycle's pulses, in IF bit order
    logic [4:0] if_base;                // IF value before ack and requests

    // Collects the interrupt sources into IF bit order, and uses the CPU's write data as the base if it is writing IF
    assign requests = {joypad_irq, serial_irq, timer_irq, stat_irq, vblank_irq};
    assign if_base  = if_we ? wdata[4:0] : if_reg;

    // An interrupt is pending to the CPU if it is both requested (IF) and enabled (IE)
    assign irq_pending = ie_reg[4:0] & if_reg;

    // Updates IF (clear acknowledged bits, then set new requests) and IE (CPU writes)
    always_ff @(posedge clk) begin
        if (rst) begin
            if_reg <= 5'b00000;
            ie_reg <= 8'h00;
        end else begin
            // A new request wins over an ack or a CPU write, so it is never lost
            if_reg <= (if_base & ~irq_ack) | requests;

            if (ie_we) ie_reg <= wdata;
        end
    end

    // Register readback (one cycle latency)
    always_ff @(posedge clk) begin
        // Recommended to set unused bits to 1. Not sure if its needed, but I did it anyway
        if_rdata <= {3'b111, if_reg};
        ie_rdata <= ie_reg;
    end

endmodule
