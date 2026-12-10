// rom_loader.sv
// Lets the PC replace the game in the cartridge ROM over the USB serial cable,
// without rebuilding the FPGA design. scripts/loadgame.ps1 is the PC side.
//
// PROTOCOL (everything is bytes on the serial line, 1,000,000 baud, 8N1)
//   PC sends:   A5 5A  LL LL LL   <data bytes ...>
//                      ^^^^^^^^ the ROM size in bytes, 24 bits, high byte first
//   FPGA sends: 'K' (4B) when every byte has been stored, or
//               'E' (45) if the size is zero or bigger than the ROM memory
//
// WHILE LOADING, `loading` is 1. gb_top holds the whole Game Boy in reset
// during that time, then releases it, so the new game starts by itself.
//
// If the data stops for about half a second in the middle of a load (cable
// pulled), the load is abandoned and the Game Boy is released again.
// Anything before the A5 5A marker is ignored, so line noise is harmless.
//
// The ROM write port (rom_we / rom_waddr / rom_wdata) goes to a second,
// write-only port on the cartridge ROM memory. rom_len is the size the PC
// announced; it is valid from the first byte stored and cart_config.sv uses it
// (and the header bytes passing through the write port) to set up the mapper.

module rom_loader #(
    parameter int CLKS_PER_BIT = 100,           // 100 MHz / 1,000,000 baud
    parameter int ADDR_W       = 19,            // address bits of the ROM memory
    parameter int ROM_BYTES    = 524288,        // size of the ROM memory in bytes
    parameter int TIMEOUT_CLKS = 50_000_000     // 0.5 s at 100 MHz
)(
    input  logic              clk,
    input  logic              rst,

    input  logic              rx,                // serial line from the PC
    output logic              tx,                // serial line to the PC

    output logic              loading,
    output logic [23:0]       rom_len,           // size of the game being loaded, in bytes
    output logic              rom_we,            // one-clock write pulses
    output logic [ADDR_W-1:0] rom_waddr,
    output logic [7:0]        rom_wdata
);

    localparam logic [23:0] MAX_LEN = 24'(ROM_BYTES);
    localparam logic [31:0] TIMEOUT = 32'(TIMEOUT_CLKS);

    // ---- serial port ----
    logic       rx_valid;
    logic [7:0] rx_data;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk   (clk),
        .rst   (rst),
        .rx    (rx),
        .valid (rx_valid),
        .data  (rx_data)
    );

    logic       tx_send;
    logic [7:0] tx_data;
    logic       tx_busy;

    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk  (clk),
        .rst  (rst),
        .send (tx_send),
        .data (tx_data),
        .busy (tx_busy),
        .tx   (tx)
    );

    // ---- loader state machine ----
    typedef enum logic [2:0] {
        S_M0,       // waiting for A5
        S_M1,       // waiting for 5A
        S_L2,       // length, high byte
        S_L1,       // length, middle byte
        S_L0,       // length, low byte
        S_DATA,     // storing the ROM
        S_FINISH    // last byte stored: acknowledge
    } state_t;

    state_t      state;
    logic [23:0] len;
    logic [23:0] count;
    logic [31:0] idle_cnt;

    wire [23:0] len_full = {len[23:8], rx_data};   // valid in S_L0

    assign rom_len = len;

    always_ff @(posedge clk) begin
        tx_send <= 1'b0;
        rom_we  <= 1'b0;

        if (rst) begin
            state   <= S_M0;
            loading <= 1'b0;
        end else begin
            case (state)
                S_M0: if (rx_valid && rx_data == 8'hA5) state <= S_M1;

                S_M1: if (rx_valid) begin
                    if      (rx_data == 8'h5A) state <= S_L2;
                    else if (rx_data == 8'hA5) state <= S_M1;     // another A5 may start the marker
                    else                       state <= S_M0;
                end

                S_L2: if (rx_valid) begin len[23:16] <= rx_data; state <= S_L1; end
                S_L1: if (rx_valid) begin len[15:8]  <= rx_data; state <= S_L0; end

                S_L0: if (rx_valid) begin
                    len[7:0] <= rx_data;
                    if (len_full == 24'd0 || len_full > MAX_LEN) begin
                        tx_send <= 1'b1;                          // too big or empty: refuse
                        tx_data <= 8'h45;                         // 'E'
                        state   <= S_M0;
                    end else begin
                        loading  <= 1'b1;                         // hold the Game Boy in reset
                        count    <= 24'd0;
                        idle_cnt <= 32'd0;
                        state    <= S_DATA;
                    end
                end

                S_DATA: begin
                    idle_cnt <= idle_cnt + 32'd1;
                    if (rx_valid) begin
                        rom_we    <= 1'b1;
                        rom_waddr <= count[ADDR_W-1:0];
                        rom_wdata <= rx_data;
                        count     <= count + 24'd1;
                        idle_cnt  <= 32'd0;
                        if (count + 24'd1 == len) state <= S_FINISH;
                    end else if (idle_cnt >= TIMEOUT) begin
                        loading <= 1'b0;                          // data stopped: give up
                        state   <= S_M0;
                    end
                end

                S_FINISH: begin                                   // the last write happened last clock
                    loading <= 1'b0;                              // release the Game Boy
                    tx_send <= 1'b1;
                    tx_data <= 8'h4B;                             // 'K'
                    state   <= S_M0;
                end

                default: state <= S_M0;
            endcase
        end
    end

endmodule