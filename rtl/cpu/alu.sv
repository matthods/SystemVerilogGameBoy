// alu.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/gb-opcodes/optables/
//  - https://rgbds.gbdev.io/docs/master/gbz80.7
//  - https://gbdev.io/pandocs/single.html#cpu-registers-and-flags
//
// Description: This is the combinational 8-bit ALU implementation for the SM83. It can perform add, subtract, AND, OR, XOR, compare, shifts/rotates, and the bit, set and reset operations. It also updates the Z, N, H and C flags.

// Imports the ALU operation enums and flags from gb_pkg.sv
import gb_pkg::*;

module alu (
    input  alu_op_t op,             // Specifies operation to perform
    input  logic [7:0] a,           // The first operand (usually register A)
    input  logic [7:0] b,           // The second operand (register, immediate, or (HL))
    input  logic [2:0] bit_sel,     // Bit number for BIT / RES / SET (from opcode bits 5:3)
    input  logic [3:0] flags_in,    // Current flags {Z, N, H, C}
    output logic [7:0] result,      // Operation result
    output logic [3:0] flags_out    // New flags {Z, N, H, C}
);

    logic [8:0] sum;    // 9-bit result where the top bit is the carry out
    logic [7:0] adjust; // DAA correction value (used to adjust A after an add/subtract to make it valid BCD)
    logic       daa_c;  // DAA carry out

    always_comb begin
        // Initialize outputs to default values
        result    = a;
        flags_out = flags_in;
        sum       = 9'b0;
        adjust    = 8'b0;
        daa_c     = 1'b0;

        unique case (op)
            // Condensed ALU_ADD and ALU_ADC cases since they are very similar
            ALU_ADD, ALU_ADC: begin
                // Adds the carry flag if the operation is ALU_ADC
                sum     = {1'b0, a} + {1'b0, b} + ((op == ALU_ADC) ? flags_in[FLAG_C] : 1'b0);
                result  = sum[7:0];

                flags_out[FLAG_Z] = (result == 8'b0) ? 1 : 0;
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = ((a[3:0] + b[3:0] + ((op == ALU_ADC) ? flags_in[FLAG_C] : 1'b0)) > 5'd15);
                flags_out[FLAG_C] = sum[8];
            end

            // Condensed ALU_SUB and ALU_SBC cases since they are very similar
            ALU_SUB, ALU_SBC: begin
                // Subtracts the carry flag if the operation is ALU_SBC
                sum     = {1'b0, a} - {1'b0, b} - ((op == ALU_SBC) ? flags_in[FLAG_C] : 1'b0);
                result  = sum[7:0];

                flags_out[FLAG_Z] = (result == 8'b0) ? 1 : 0;
                flags_out[FLAG_N] = 1'b1;
                flags_out[FLAG_H] = ({1'b0, a[3:0]} < ({1'b0, b[3:0]} + ((op == ALU_SBC) ? flags_in[FLAG_C] : 1'b0)));
                flags_out[FLAG_C] = sum[8];
            end

            ALU_AND: begin
                result      = a & b;
                flags_out   = {(result == 8'b0), 1'b0, 1'b1, 1'b0};
            end

            ALU_XOR: begin
                result      = a ^ b;
                flags_out   = {(result == 8'b0), 1'b0, 1'b0, 1'b0};
            end

            ALU_OR: begin
                result      = a | b;
                flags_out   = {(result == 8'b0), 1'b0, 1'b0, 1'b0};
            end

            ALU_CP: begin
                flags_out[FLAG_Z] = (a == b);
                flags_out[FLAG_N] = 1'b1;
                flags_out[FLAG_H] = (a[3:0] < b[3:0]);
                flags_out[FLAG_C] = (a < b);
            end

            ALU_INC: begin
                result = a + 1'b1;

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = (a[3:0] == 4'hF);   // Carry out of bit 3
            end

            ALU_DEC: begin
                result = a - 1'b1;

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b1;
                flags_out[FLAG_H] = (a[3:0] == 4'h0);   // Borrow from bit 4
            end

            // Note to self: Test the hell out of this because this was an absolute headache on my 6502 project
            ALU_DAA: begin
                // This should adjust A back to valid BCD after an add or subtract, using N, H and C from the last op
                adjust = 8'h00;
                daa_c  = flags_in[FLAG_C];

                if (!flags_in[FLAG_N]) begin
                    // After addition
                    if (flags_in[FLAG_H] || (a[3:0] > 4'd9)) adjust = adjust | 8'h06;
                    if (flags_in[FLAG_C] || (a > 8'h99)) begin
                        adjust = adjust | 8'h60;
                        daa_c  = 1'b1;
                    end
                    result = a + adjust;
                end else begin
                    // After subtraction
                    if (flags_in[FLAG_H]) adjust = adjust | 8'h06;
                    if (flags_in[FLAG_C]) adjust = adjust | 8'h60;
                    result = a - adjust;
                end

                flags_out[FLAG_Z] = (result == 8'b0) ? 1 : 0;
                flags_out[FLAG_N] = flags_in[FLAG_N];
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = daa_c;
            end
            
            ALU_CPL: begin
                // Performs a bitwise NOT
                result = ~a;

                flags_out[FLAG_N] = 1'b1;
                flags_out[FLAG_H] = 1'b1;
            end

            ALU_SCF: begin
                // Set the carry flag
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = 1'b1;
            end

            ALU_CCF: begin
                // Reset the carry flag
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = ~flags_in[FLAG_C];
            end

            ALU_RLC: begin
                // Rotate left (bit 7 goes to both bit 0 and the carry flag)
                result = {a[6:0], a[7]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[7];
            end

            ALU_RRC: begin
                // Rotate right (bit 0 goes to both bit 7 and the carry flag)
                result = {a[0], a[7:1]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[0];
            end

            ALU_RL: begin
                // Rotate left through carry (carry goes into bit 0 and old bit 7 into carry)
                result = {a[6:0], flags_in[FLAG_C]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[7];
            end

            ALU_RR: begin
                // Rotate right through carry (carry goes into bit 7 and bit 0 into the carry flag)
                result = {flags_in[FLAG_C], a[7:1]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[0];
            end

            ALU_SLA: begin
                // Shift left (bit 0 becomes 0 and bit 7 goes to the carry flag)
                result = {a[6:0], 1'b0};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[7];
            end

            ALU_SRA: begin
                // Arithmetic shift right (bit 7 is kept while bit 0 goes to the carry flag)
                result = {a[7], a[7:1]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[0];
            end

            ALU_SWAP: begin
                // Swap the upper and lower 4-bit values of A
                result = {a[3:0], a[7:4]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = 1'b0;
            end

            ALU_SRL: begin
                // Logical shift right (bit 7 becomes 0 and bit 0 goes to the carry flag)
                result = {1'b0, a[7:1]};

                flags_out[FLAG_Z] = (result == 8'b0);
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b0;
                flags_out[FLAG_C] = a[0];
            end

            ALU_BIT: begin
                // Test selected bit for A (do not modify the value of A or the carry flag)
                flags_out[FLAG_Z] = ~a[bit_sel];
                flags_out[FLAG_N] = 1'b0;
                flags_out[FLAG_H] = 1'b1;
            end

            ALU_RES: begin
                // Clear selected bit for A (don't change flags)
                result = a & ~(8'b1 << bit_sel);
            end

            ALU_SET: begin
                // Set selected bit for A (don't change flags)
                result = a | (8'b1 << bit_sel);
            end

            ALU_PASS: begin
                // Pass through operation (used for instructions like LD A, B)
                result = b;
            end

            default: ;
        endcase
    end

endmodule

