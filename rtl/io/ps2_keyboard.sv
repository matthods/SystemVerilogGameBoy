// ps2_keyboard.sv
// Turns a PS/2 keyboard (or a USB keyboard on the Nexys A7's USB host port)
// into the Game Boy's 8 buttons.
//
//   Arrow keys  -> D-pad
//   X           -> A
//   Z           -> B
//   Space       -> Select
//   Enter       -> Start   (the Enter on the number pad works too)
//
// SCAN CODES (set 2, what a PS/2 keyboard sends):
//   - Pressing a key sends its code, e.g. 1A for Z. Holding it down repeats
//     the code.
//   - Releasing it sends F0 and then the code: F0 1A.
//   - "Extended" keys put E0 first: Up is E0 75, releasing it is E0 F0 75.
//     Without the E0, 75 is the 8 on the number pad, which is NOT mapped.
//
//   key     code      key     code
//   Up      E0 75     Z       1A
//   Down    E0 72     X       22
//   Left    E0 6B     Space   29
//   Right   E0 74     Enter   5A  (number pad Enter: E0 5A)
//
// Every other key, and the keyboard's status bytes (AA after power-up, etc.),
// is ignored.
//
// OUTPUT: buttons, 1 = held: {Start, Select, B, A, Down, Up, Left, Right}
// (the order joypad.sv uses). It is synchronous to clk.

module ps2_keyboard #(
    parameter int CLK_HZ = 100_000_000
)(
    input  logic       clk,
    input  logic       rst,          // active high
    input  logic       ps2_clk,      // straight from the pin
    input  logic       ps2_data,     // straight from the pin
    output logic [7:0] buttons
);

    // ---------------------------------------------------------------
    // Bytes from the keyboard
    // ---------------------------------------------------------------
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

    // ---------------------------------------------------------------
    // Scan codes -> buttons
    // ---------------------------------------------------------------
    localparam logic [7:0] EXTENDED = 8'hE0;
    localparam logic [7:0] RELEASE  = 8'hF0;

    // Bit positions in `buttons`
    localparam int RIGHT = 0, LEFT = 1, UP = 2, DOWN = 3;
    localparam int A     = 4, B    = 5, SELECT = 6, START = 7;

    logic extended;          // E0 came before this code
    logic released;          // F0 came before this code

    // Which button this code is, as a one-hot mask (0 = not one of ours)
    logic [7:0] key_mask;

    always_comb begin
        key_mask = 8'h00;
        if (extended) begin
            case (rx_data)
                8'h75:   key_mask[UP]     = 1'b1;
                8'h72:   key_mask[DOWN]   = 1'b1;
                8'h6B:   key_mask[LEFT]   = 1'b1;
                8'h74:   key_mask[RIGHT]  = 1'b1;
                8'h5A:   key_mask[START]  = 1'b1;    // number pad Enter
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
