// joypad.sv
// The joypad register P1 (FF00) and the joypad interrupt.
//
// The Game Boy's 8 buttons are wired as a 2 x 4 grid. The game picks a row by
// writing 0 to bit 4 or bit 5, then reads the 4 buttons of that row in bits 3:0.
// A 0 means "selected" or "pressed" everywhere in this register.
//
//   bit 7-6  always 1
//   bit 5    write 0 to select the ACTION buttons     (Start, Select, B, A)
//   bit 4    write 0 to select the DIRECTION buttons  (Down, Up, Left, Right)
//   bit 3    Down  / Start      (0 = pressed)
//   bit 2    Up    / Select
//   bit 1    Left  / B
//   bit 0    Right / A
//
// If both rows are selected, a bit reads 0 if either row's button is pressed.
// If neither row is selected, bits 3:0 read 1111.
//
// INTERRUPT: joypad_irq pulses for one clock when any of bits 3:0 goes from
// 1 to 0 (a selected button is pressed). Releasing a button does not fire it.
//
// BUTTON INPUTS are active high (1 = pressed) and can come straight from the
// board: they pass through a 2-flip-flop synchronizer here. There is no
// debouncing. Games read the joypad about once per frame, and real Game Boy
// buttons bounce too.
//
// TIMING: rdata is registered (valid the clock after the address), like the
// other I/O blocks.

module joypad (
    input  logic       clk,
    input  logic       rst,          // active high
    input  logic       sel,          // P1 (FF00) is addressed
    input  logic       we,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,

    // 1 = pressed: {Start, Select, B, A, Down, Up, Left, Right}
    input  logic [7:0] buttons,

    output logic       joypad_irq
);

    // ---------------------------------------------------------------
    // Synchronizer for the buttons (2 flip-flops in a row)
    // ---------------------------------------------------------------
    logic [7:0] btn_meta, btn;

    always_ff @(posedge clk) begin
        btn_meta <= buttons;
        btn      <= btn_meta;
    end

    // ---------------------------------------------------------------
    // Row select (bits 5:4). The boot ROM leaves P1 = 0xCF: both selected.
    // ---------------------------------------------------------------
    logic [1:0] select;              // [1] = action row, [0] = direction row; 0 = selected

    always_ff @(posedge clk) begin
        if (rst)            select <= 2'b00;
        else if (sel && we) select <= wdata[5:4];
    end

    // ---------------------------------------------------------------
    // Bits 3:0 (0 = pressed)
    // ---------------------------------------------------------------
    logic [3:0] keys;

    always_comb begin
        keys = 4'hF;
        if (!select[0]) keys = keys & ~btn[3:0];   // Down, Up, Left, Right
        if (!select[1]) keys = keys & ~btn[7:4];   // Start, Select, B, A
    end

    // ---------------------------------------------------------------
    // Interrupt on a 1 -> 0 change of any of bits 3:0
    // ---------------------------------------------------------------
    logic [3:0] keys_q;

    always_ff @(posedge clk) begin
        if (rst) begin
            keys_q     <= 4'hF;
            joypad_irq <= 1'b0;
        end else begin
            keys_q     <= keys;
            joypad_irq <= |(keys_q & ~keys);
        end
    end

    // ---------------------------------------------------------------
    // Read data (registered)
    // ---------------------------------------------------------------
    always_ff @(posedge clk)
        rdata <= {2'b11, select, keys};

endmodule
