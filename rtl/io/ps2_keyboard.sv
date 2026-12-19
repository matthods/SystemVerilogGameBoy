// ps2_keyboard.sv
// Written by: Ryan Paradine
// References:
//  - https://github.com/jovan-vukic/ps2-keyboard-interface/tree/main
//  - https://www.burtonsys.com/ps2_chapweske.htm
//  - https://gbdev.io/pandocs/single.html#joypad-input
//
// Description: Turns keyboard scan codes into the eight Game Boy buttons. The arrow keys are the D-pad, X is A, Z is B, Space is Select, and Enter is Start.
//
// AI Disclosure: GenAI was used to help implement "extended" key support (arrow keys) and for general troubleshooting.

module ps2_keyboard #(
    parameter int CLK_HZ = 100_000_000
)(
    input  logic       clk,
    input  logic       rst,          // Active high
    input  logic       ps2_clk,      // Straight from the pin
    input  logic       ps2_data,     // Straight from the pin
    output logic [7:0] buttons
);

    // Receives the scan code bytes from the keyboard
    logic       rx_valid;
    logic [7:0] rx_data;

    ps2_rx #(.CLK_HZ(CLK_HZ)) u_rx (
        .clk      (clk),
        .rst      (rst),
        .ps2_clk  (ps2_clk),
        .ps2_data (ps2_data),
        .rx_valid (rx_valid),
        .rx_data  (rx_data)
    );

    // Turns the scan codes into button presses and releases
    // Scan code prefixes (E0 means the next code is an extended key, and F0 means the next code is a key release)
    localparam logic [7:0] EXTENDED = 8'hE0;
    localparam logic [7:0] RELEASE  = 8'hF0;

    // Bit positions in 'buttons'
    localparam int RIGHT = 0, LEFT = 1, UP = 2, DOWN = 3;   // D-pad buttons
    localparam int A = 4, B = 5, SELECT = 6, START = 7;     // Action buttons

    logic extended;          // E0 came before this code
    logic released;          // F0 came before this code

    // Which button this code is as a one-hot mask
    logic [7:0] key_mask;

    // Looks up which button the received code is (arrow keys are extended codes)
    always_comb begin
        key_mask = 8'h00;
        if (extended) begin
            case (rx_data)
                8'h75:   key_mask[UP]     = 1'b1;
                8'h72:   key_mask[DOWN]   = 1'b1;
                8'h6B:   key_mask[LEFT]   = 1'b1;
                8'h74:   key_mask[RIGHT]  = 1'b1;
                default: ;
            endcase
        end else begin
            case (rx_data)
                8'h22:   key_mask[A]      = 1'b1;    // X
                8'h1A:   key_mask[B]      = 1'b1;    // Z
                8'h29:   key_mask[SELECT] = 1'b1;    // Space
                8'h5A:   key_mask[START]  = 1'b1;    // Enter
                default: ;
            endcase
        end
    end

    // Remembers the E0 and F0 prefixes, then sets or clears the button when the key code arrives
    always_ff @(posedge clk) begin
        if (rst) begin
            buttons  <= 8'h00;
            extended <= 1'b0;
            released <= 1'b0;
        end else if (rx_valid) begin
            if (rx_data == EXTENDED) begin
                extended <= 1'b1;
            end else if (rx_data == RELEASE) begin
                released <= 1'b1;
            end else begin
                // A key code ends the sequence
                buttons  <= released ? (buttons & ~key_mask) : (buttons | key_mask);
                extended <= 1'b0;
                released <= 1'b0;
            end
        end
    end

endmodule
