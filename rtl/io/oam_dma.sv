// oam_dma.sv
// Written by: Ryan Paradine and Matthew Hodorowski
// References:
//  - https://gbdev.io/pandocs/single.html#oam-dma-transfer
//  - https://gbdev.io/pandocs/single.html#object-attribute-memory-oam
//
// Description: Copies 160 bytes into sprite memory when a game writes FF46. It uses bus cycles the CPU isn't using, so the CPU never waits.
//
// AI Disclosure: GenAI was used to help me figure out how I should have gone about implementing this (sources were confusing for me) and for general troubleshooting.

module oam_dma (
    input logic clk,
    input logic rst,        // Active high
    input logic tick,       // One pulse per machine cycle: one byte per tick

    // Watch the I/O bus for a write to FF46 (from bus_system)
    input logic [6:0]  io_addr,
    input logic        io_we,
    input logic [7:0]  io_wdata,

    // Read port on the main bus (used only when the CPU is not using it)
    input  logic        bus_busy,     // cpu_rd | cpu_wr this clock
    output logic        bus_rd,       // The DMA drives the bus this clock
    output logic [15:0] bus_addr,
    input  logic [7:0]  bus_rdata,    // Data for bus_addr, one clock later

    // OAM write port
    output logic        oam_we,
    output logic [7:0]  oam_addr,     // 0 - 159
    output logic [7:0]  oam_wdata,

    output logic active               // Indicates if a copy is in progress
);

    // FF46 is the DMA register, and OAM holds 160 bytes (40 sprites with 4 bytes each)
    localparam logic [6:0] DMA_REG   = 7'h46;   // FF46
    localparam logic [7:0] OAM_BYTES = 8'd160;

    // State for the copy in progress
    logic       running;      // Bytes left to read
    logic [7:0] src_page;     // XX of XX00
    logic [7:0] idx;          // Next byte to read, 0 - 159
    logic       due;          // A tick has come and its byte is not read yet
    logic       rd_q;         // A read was issued on the previous clock
    logic [7:0] rd_idx;       // Which byte that read was

    // A write to FF46 starts a new copy
    wire start = io_we && (io_addr == DMA_REG);

    // Reads the next source byte only when a tick is waiting and the CPU is not using the bus
    assign bus_rd   = running && due && !bus_busy;
    assign bus_addr = {src_page, idx};
    assign active   = running || rd_q || oam_we;

    // Handles starting a copy, reading the source bytes, and writing them into OAM one clock later
    always_ff @(posedge clk) begin
        if (rst) begin
            // Zero it out
            running   <= 1'b0;
            src_page  <= 8'h00;
            idx       <= 8'd0;
            due       <= 1'b0;
            rd_q      <= 1'b0;
            rd_idx    <= 8'd0;
            oam_we    <= 1'b0;
            oam_addr  <= 8'd0;
            oam_wdata <= 8'h00;
        end else begin
            // Data from last clock's read goes into OAM
            oam_we <= rd_q;
            if (rd_q) begin
                oam_addr  <= rd_idx;
                oam_wdata <= bus_rdata;
            end

            if (start) begin
                // E0-FF are mirrors of C0-DF on the DMG
                src_page <= (io_wdata >= 8'hE0) ? io_wdata - 8'h20 : io_wdata;
                idx      <= 8'd0;
                running  <= 1'b1;
                due      <= 1'b0;
                rd_q     <= 1'b0;            // Drop a read from the old copy
            end else begin
                rd_q <= bus_rd;
                // Marks a byte as due on each tick, and clears it once the DMA gets to read it
                due  <= (due && !bus_rd) || (tick && running);

                // Moves on to the next byte after each read, and stops after the 160th
                if (bus_rd) begin
                    rd_idx <= idx;
                    idx    <= idx + 8'd1;
                    if (idx == OAM_BYTES - 8'd1) running <= 1'b0;
                end
            end
        end
    end

endmodule