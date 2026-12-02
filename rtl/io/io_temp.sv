// io_temp.sv
// TEMPORARY stand-in for the I/O registers and interrupt controller, so the
// CPU and memory can run before the real io block is finished.
//
// It does just two things:
//   - holds IE (FFFF) and IF (FF0F) and produces irq_pending / irq_ack for the CPU
//   - returns 0xFF for every other I/O address (FF00-FF7F)
//
// When the real io / interrupt_ctrl blocks are ready, swap this instance in
// gb_top.sv for theirs. The ports below are the contract it must match:
//   - io_rdata and ie_rdata are REGISTERED: they hold the value for the
//     address seen in the previous clock (bus_system's one-cycle read rule)
//   - irq_req   : one bit per interrupt, pulsed by the hardware that raises it
//                 (bit 0 VBlank, 1 LCD STAT, 2 Timer, 3 Serial, 4 Joypad)
//   - irq_ack   : pulse from the CPU, clears that bit of IF
//   - irq_pending = IE & IF

module io_temp (
    input  logic        clk,
    input  logic        rst,             // active high

    // From bus_system (FF00-FF7F and FFFF)
    input  logic [6:0]  io_addr,
    input  logic        io_we,
    input  logic [7:0]  io_wdata,
    output logic [7:0]  io_rdata,

    input  logic        ie_we,
    input  logic [7:0]  ie_wdata,
    output logic [7:0]  ie_rdata,

    // Interrupts
    input  logic [4:0]  irq_req,
    output logic [4:0]  irq_pending,
    input  logic [4:0]  irq_ack
);

    logic [4:0] if_reg;   // interrupt flags    (FF0F)
    logic [4:0] ie_reg;   // interrupt enables  (FFFF)

    always_ff @(posedge clk) begin
        if (rst) begin
            if_reg <= 5'b00000;
            ie_reg <= 5'b00000;
        end else begin
            // A request sets its bit; an acknowledge from the CPU clears it
            if_reg <= (if_reg & ~irq_ack) | irq_req;

            // A write from the CPU replaces IF (new requests still win)
            if (io_we && io_addr == 7'h0F) if_reg <= io_wdata[4:0] | irq_req;

            if (ie_we) ie_reg <= ie_wdata[4:0];
        end
    end

    assign irq_pending = if_reg & ie_reg;

    // Registered reads
    always_ff @(posedge clk) begin
        io_rdata <= (io_addr == 7'h0F) ? {3'b111, if_reg} : 8'hFF;
        ie_rdata <= {3'b000, ie_reg};
    end

endmodule