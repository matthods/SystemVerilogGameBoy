// joypad.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#joypad-input
//  - https://gbdev.io/pandocs/single.html#interrupt-sources
//
// Description: This is the P1 register implementation (FF00). It handles the 2x4 button-grid selection and raises the joypad interrupt.
//
// AI Disclosure: GenAI was used to perform general troubleshooting.

module joypad (
    input  logic       clk,
    input  logic       rst,          // Active high
    input  logic       sel,          // P1 (FF00) is addressed
    input  logic       we,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,

    // Start, Select, B, A, Down, Up, Left, Right
    input  logic [7:0] buttons,

    output logic joypad_irq
);

    // Synchronizes the buttons to the clock using 2 flip-flops in a row
    logic [7:0] btn_meta, btn;

    always_ff @(posedge clk) begin
        btn_meta <= buttons;
        btn      <= btn_meta;
    end

    // Stores which button rows the game selected (bits 5:4), and the boot ROM leaves both selected (P1 = 0xCF)
    logic [1:0] select;              // [1] = action row, [0] = direction row

    always_ff @(posedge clk) begin
        if (rst)            select <= 2'b00;
        else if (sel && we) select <= wdata[5:4];
    end

    // Builds bits 3:0 from the buttons in the selected rows (0 = pressed)
    logic [3:0] keys;

    always_comb begin
        keys = 4'hF;
        if (!select[0]) keys = keys & ~btn[3:0];   // Down, Up, Left, Right
        if (!select[1]) keys = keys & ~btn[7:4];   // Start, Select, B, A
    end

    // Raises the joypad interrupt when any of bits 3:0 changes from 1 to 0
    logic [3:0] keys_q;

    // TODO: Let the joypad switches for B, SELECT, and START hold its signal temporarily
    // If one of those switches is held up, none of the other buttons will register.
    always_ff @(posedge clk) begin
        if (rst) begin
            keys_q     <= 4'hF;
            joypad_irq <= 1'b0;
        end else begin
            keys_q     <= keys;
            joypad_irq <= |(keys_q & ~keys);
        end
    end

    // Register readback
    always_ff @(posedge clk)
        rdata <= {2'b11, select, keys};

endmodule
