// rom_loader.sv
// Written by: Matthew Hodorowski and Ryan Paradine
// References:
//  - https://nandland.com/uart-serial-port-module/
//  - https://gbdev.io/pandocs/single.html#the-cartridge-header
//  - https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources
//
// Description: Receives a game from the PC over the cable and writes it into ROM memory, holding the Game Boy in reset while it loads. It answers K on success or E if the size is zero or too big.
//
// AI Disclosure: GenAI was used to troubleshoot issues in this file as well as the ROM transfer process.

module rom_loader #(
    // DO NOT TOUCH THESE VALUES!!!
    parameter int CLKS_PER_BIT = 100,           // 100 MHz / 1,000,000 baud
    parameter int ADDR_W       = 19,            // address bits of the ROM memory
    parameter int ROM_BYTES    = 524288,        // size of the ROM memory in bytes
    parameter int TIMEOUT_CLKS = 50_000_000     // 0.5 s at 100 MHz
)(
    input  logic              clk,
    input  logic              rst,

    input  logic              rx,                // Serial line from the PC
    output logic              tx,                // Serial line to the PC

    output logic              loading,
    output logic [23:0]       rom_len,           // Size of the game being loaded, in bytes
    output logic              rom_we,            // One-clock write pulses
    output logic [ADDR_W-1:0] rom_waddr,
    output logic [7:0]        rom_wdata
);

    // The largest length the loader accepts, and the number of clocks of silence before it gives up on a transfer
    localparam logic [23:0] MAX_LEN = 24'(ROM_BYTES);
    localparam logic [31:0] TIMEOUT = 32'(TIMEOUT_CLKS);

    // Receives the bytes sent by the PC
    logic       rx_valid;
    logic [7:0] rx_data;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk   (clk),
        .rst   (rst),
        .rx    (rx),
        .valid (rx_valid),
        .data  (rx_data)
    );

    // Sends the 'K' or 'E' reply back to the PC (K = ok / E = error)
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

    // The loader goes through the start marker, then the length, then the data, then the reply
    typedef enum logic [2:0] {
        S_M0,       // waiting for A5
        S_M1,       // waiting for 5A
        S_L2,       // length, high byte
        S_L1,       // length, middle byte
        S_L0,       // length, low byte
        S_DATA,     // storing the ROM
        S_FINISH    // last byte stored: acknowledge
    } state_t;

    // State for the transfer in progress
    state_t      state;
    logic [23:0] len;
    logic [23:0] count;
    logic [31:0] idle_cnt;

    wire [23:0] len_full = {len[23:8], rx_data};   // valid in S_L0

    // Tells cart_config how big the loaded game is
    assign rom_len = len;

    // Steps through the transfer one received byte at a time and writes each data byte into ROM memory
    always_ff @(posedge clk) begin
        tx_send <= 1'b0;
        rom_we  <= 1'b0;

        if (rst) begin
            state   <= S_M0;
            loading <= 1'b0;
        end else begin
            case (state)
                // Looks for the A5 5A start marker (any other byte sends it back to the start)
                S_M0: if (rx_valid && rx_data == 8'hA5) state <= S_M1;

                S_M1: if (rx_valid) begin
                    if      (rx_data == 8'h5A) state <= S_L2;
                    else if (rx_data == 8'hA5) state <= S_M1;     // another A5 may start the marker
                    else                       state <= S_M0;
                end

                // Reads the 3 length bytes (high byte first)
                S_L2: if (rx_valid) begin len[23:16] <= rx_data; state <= S_L1; end
                S_L1: if (rx_valid) begin len[15:8]  <= rx_data; state <= S_L0; end

                // Once the last length byte arrives, either refuses the game or starts loading it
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

                // Writes each received byte to the next ROM address, and gives up if the PC stops sending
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
                        loading <= 1'b0;                          // It's over
                        state   <= S_M0;
                    end
                end

                S_FINISH: begin                                   // The last write happened last clock
                    loading <= 1'b0;                              // Release the Game Boy
                    tx_send <= 1'b1;
                    tx_data <= 8'h4B;                             // 'K' status
                    state   <= S_M0;
                end

                default: state <= S_M0;
            endcase
        end
    end

endmodule