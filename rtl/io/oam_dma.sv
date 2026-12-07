// oam_dma.sv
// OAM DMA: copies the 160-byte sprite list into OAM (FE00-FE9F).
//
// Writing XX to FF46 copies XX00-XX9F to FE00-FE9F, one byte per machine
// cycle, so a copy takes 160 machine cycles (as on the real Game Boy). Games
// do this once per frame. Source pages E0-FF read from C0-DF, as on the DMG.
// Writing FF46 again during a copy starts over.
//
// FF46 itself lives in the PPU's registers (io_router sends FF40-FF4B there),
// so this module only WATCHES the I/O bus for a write to FF46. Reading FF46
// is the PPU's job.
//
// SHARING THE BUS (cycle stealing): the CPU only uses the bus on the clocks
// where cpu_rd or cpu_wr is 1 (one clock in every CE_DIV). The DMA reads its
// source on a clock where the CPU is NOT using the bus, so the CPU never
// waits and never sees DMA data. In gb_top:
//
//   master_addr  = dma_bus_rd ? dma_bus_addr : cpu_addr
//   master_valid = cpu_rd | cpu_wr | dma_bus_rd
//   master_wr    = cpu_wr
//   bus_busy     = cpu_rd | cpu_wr
//   bus_rdata    = master_rdata      (the same wires the CPU reads)
//
// Unlike the real Game Boy, the CPU can still use every address during a
// copy. Games wait in HRAM until the copy is done, so that does not matter.
//
// OAM WRITE PORT: oam_we / oam_addr / oam_wdata are registered and go to the
// OAM memory's write port (shared with CPU writes to FE00-FE9F; the CPU and
// the DMA never write in the same clock unless the game writes OAM by hand
// during a copy, which games do not do).

module oam_dma (
    input  logic        clk,
    input  logic        rst,          // active high
    input  logic        tick,         // one pulse per machine cycle: one byte per tick

    // Watch the I/O bus for a write to FF46 (from bus_system)
    input  logic [6:0]  io_addr,      // 0 = FF00 ... 7F = FF7F
    input  logic        io_we,
    input  logic [7:0]  io_wdata,

    // Read port on the main bus (used only when the CPU is not using it)
    input  logic        bus_busy,     // cpu_rd | cpu_wr this clock
    output logic        bus_rd,       // the DMA drives the bus this clock
    output logic [15:0] bus_addr,
    input  logic [7:0]  bus_rdata,    // data for bus_addr, one clock later

    // OAM write port
    output logic        oam_we,
    output logic [7:0]  oam_addr,     // 0 - 159
    output logic [7:0]  oam_wdata,

    output logic        active        // a copy is in progress
);

    localparam logic [6:0] DMA_REG   = 7'h46;   // FF46
    localparam logic [7:0] OAM_BYTES = 8'd160;

    logic       running;      // bytes left to read
    logic [7:0] src_page;     // XX of XX00
    logic [7:0] idx;          // next byte to read, 0 - 159
    logic       due;          // a tick has come and its byte is not read yet
    logic       rd_q;         // a read was issued on the previous clock
    logic [7:0] rd_idx;       // which byte that read was

    wire start = io_we && (io_addr == DMA_REG);

    assign bus_rd   = running && due && !bus_busy;
    assign bus_addr = {src_page, idx};
    assign active   = running || rd_q || oam_we;

    always_ff @(posedge clk) begin
        if (rst) begin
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
                rd_q     <= 1'b0;            // drop a read from the old copy
            end else begin
                rd_q <= bus_rd;
                due  <= (due && !bus_rd) || (tick && running);

                if (bus_rd) begin
                    rd_idx <= idx;
                    idx    <= idx + 8'd1;
                    if (idx == OAM_BYTES - 8'd1) running <= 1'b0;
                end
            end
        end
    end

endmodule
