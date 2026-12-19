// decoder.sv
// Written by: Ryan Paradine and Matthew Hodorowski
// References:
//  - https://gbdev.io/gb-opcodes/optables/
//  - https://rgbds.gbdev.io/docs/master/gbz80.7
//
// Description: This is a combinational instruction decoder implementation for the SM83. It turns an opcode byte (and whether it followed a 0xCB prefix) into control signals such as instruction group, ALU operation, source and destination registers, register pair, and branch condition.
//
// AI Disclosure: GenAI was used to assist in writing the module definition and a lot of troubleshooting.

// Imports the gb_pkg enum types for instructions, ALU operations, register codes, register pairs, and branch conditions.
import gb_pkg::*;

// Decoder module
module decoder (
    input  logic [7:0] opcode,       // The opcode byte to decode
    input  logic       cb_prefix,    // Determines if the opcode was followed by 0xCB

    output instr_t     instr,        // Instruction group
    output alu_op_t    alu_op,       // ALU operation, if the instruction uses the ALU
    output logic [2:0] dst_r8,       // Destination register code (R8_*)
    output logic [2:0] src_r8,       // Source register code (R8_*)
    output rp_t        rp,           // register pair
    output logic       hl_inc,       // (HL+): increment HL after the access
    output logic       hl_dec,       // (HL-): decrement HL after the access
    output logic       conditional,  // JP / JR / CALL / RET only happens if cond is true
    output cond_t      cond,         // which condition to test
    output logic [2:0] bit_sel,      // bit number for BIT / RES / SET
    output logic       clear_z,      // force Z = 0 (RLCA, RRCA, RLA, RRA)
    output logic [7:0] rst_vec       // target address for RST (high byte is 0x00)
);

    logic [1:0] x;
    logic [2:0] y, z;

    assign x = opcode[7:6];     // Stores the instruction group (0-3)
    assign y = opcode[5:3];     // Stores the destination register code (R8_*) or ALU operation code (ALU_*)
    assign z = opcode[2:0];     // Stores the source register code (R8_*)

    always_comb begin
        // Initialize outputs to default values (**VERIFY THIS**)
        instr       = I_ILLEGAL;
        alu_op      = ALU_PASS;
        dst_r8      = y;
        src_r8      = z;
        rp          = rp_t'({1'b0, opcode[5:4]});
        hl_inc      = 1'b0;
        hl_dec      = 1'b0;
        conditional = 1'b0;
        cond        = cond_t'(opcode[4:3]);
        bit_sel     = y;
        clear_z     = 1'b0;
        rst_vec     = {2'b00, y, 3'b000};

        if (cb_prefix) begin
            // CB-prefixed operations allow the CPU to contain more than 256 8-bit opcodes
            // It's used for the bit manipulation and rotate/shift instructions.
            instr  = I_CB;
            dst_r8 = z;                                     // Operand and destination match
            case (x)
                2'b00:   alu_op = alu_op_t'(ALU_RLC + y);   // RLC, RRC, RL, RR, SLA, SRA, SWAP, and SRL
                2'b01:   alu_op = ALU_BIT;
                2'b10:   alu_op = ALU_RES;
                default: alu_op = ALU_SET;
            endcase
        end else begin
            case (x)
                // 0x00 - 0x3F (Mixed group operations that include loads, jumps, 16-bit math,
                // INC/DEC, and a few A-register operations). z (opcode bits 2-0) picks the 
                // family of instructions and y (bits 5-3) picks which one inside it.
                2'b00: begin
                    case (z)
                        // z = 0 --> NOP, LD (nn),SP, STOP, JR and JR cc
                        3'd0: begin
                            case (y)
                                3'd0: instr = I_NOP;            // 00
                                3'd1: begin                     // 08  LD (nn),SP
                                    instr = I_LD_NN_SP;
                                    rp    = RP_SP;
                                end
                                3'd2: instr = I_STOP;           // 10
                                3'd3: instr = I_JR;             // 18  JR e
                                default: begin                  // 20 28 30 38  JR cc,e
                                    instr       = I_JR;
                                    conditional = 1'b1;
                                end
                            endcase
                        end

                        // z = 1 --> ADD HL,rr (bit 3 = 1) or LD rr,nn (bit 3 = 0)
                        3'd1: instr = opcode[3] ? I_ADD_HL_RR : I_LD_RR_NN;

                        // z = 2 --> load A from or store A to (BC), (DE), (HL+), (HL-)
                        3'd2: begin
                            if (opcode[3]) begin
                                instr  = I_LD_A_IND;
                                dst_r8 = R8_A;
                            end else begin
                                instr  = I_LD_IND_A;
                                src_r8 = R8_A;
                            end
                            if (opcode[5]) begin                // Pair codes 2 and 3 use HL
                                rp     = RP_HL;
                                hl_inc = ~opcode[4];
                                hl_dec = opcode[4];
                            end
                        end

                        // z = 3 --> DEC rr (bit 3 = 1) or INC rr (bit 3 = 0)
                        3'd3: instr = opcode[3] ? I_DEC_RR : I_INC_RR;

                        // z = 4 --> INC r  /  z = 5 --> DEC r
                        3'd4, 3'd5: begin
                            instr  = I_INCDEC_R;
                            alu_op = z[0] ? ALU_DEC : ALU_INC;
                            src_r8 = y;
                        end

                        // z = 6 --> LD r,n
                        3'd6: instr = I_LD_R_N;

                        // z = 7 --> A / flag operations
                        default: begin
                            src_r8 = R8_A;
                            dst_r8 = R8_A;
                            if (!y[2]) begin    // RLCA, RRCA, RLA, RRA
                                instr   = I_ROT_A;
                                alu_op  = alu_op_t'(ALU_RLC + y);
                                clear_z = 1'b1;
                            end else begin      // DAA, CPL, SCF, CCF
                                instr  = I_ACC;
                                alu_op = alu_op_t'(ALU_DAA + y[1:0]);
                            end
                        end
                    endcase
                end

                // 0x40 - 0x7F
                2'b01: begin
                    // 0x76 runs the HALT instruction, not the LD (HL),(HL) instruction
                    instr = (opcode == 8'h76) ? I_HALT : I_LD_R_R;
                end

                // 0x80 - 0xBF
                2'b10: begin
                    instr  = I_ALU_R;
                    alu_op = alu_op_t'({2'b00, y});     // ADD, ADC, SUB, SBC, AND, XOR, OR, CP
                    dst_r8 = R8_A;
                end

                // 0xC0 - 0xFF (control group instructions that include jumps, calls, returns, the 
                // stack, the high-memory loads and ALU operations with an immediate value. As in 
                // the group above, z (bits 2-0) picks the family and y (bits 5-3) picks the instruction
                // inside it. Where y is a condition, "cc" means NZ, Z, NC or C.
                default: begin
                    case (z)
                        // z = 0 --> RET cc, LDH (n),A, ADD SP,e, LDH A,(n), LD HL,SP+e
                        3'd0: begin
                            case (y)
                                3'd4: begin                     // E0  LDH (n),A
                                    instr  = I_LDH_N_A;
                                    src_r8 = R8_A;
                                end
                                3'd5: begin                     // E8  ADD SP,e
                                    instr = I_ADD_SP_E;
                                    rp    = RP_SP;
                                end
                                3'd6: begin                     // F0  LDH A,(n)
                                    instr  = I_LDH_A_N;
                                    dst_r8 = R8_A;
                                end
                                3'd7: begin                     // F8  LD HL,SP+e
                                    instr = I_LD_HL_SP_E;
                                    rp    = RP_SP;
                                end
                                default: begin                  // C0 C8 D0 D8  RET cc
                                    instr       = I_RET;
                                    conditional = 1'b1;
                                end
                            endcase
                        end

                        // z = 1 --> POP rr (bit 3 = 0) or RET, RETI, JP HL, LD SP,HL (bit 3 = 1)
                        3'd1: begin
                            if (!opcode[3]) begin               // C1 D1 E1 F1  POP rr
                                instr = I_POP;
                                if (opcode[5:4] == 2'b11) rp = RP_AF;
                            end else begin
                                case (opcode[5:4])
                                    2'd0: instr = I_RET;        // C9
                                    2'd1: instr = I_RETI;       // D9
                                    2'd2: begin                 // E9  JP HL
                                        instr = I_JP_HL;
                                        rp    = RP_HL;
                                    end
                                    default: begin              // F9  LD SP,HL
                                        instr = I_LD_SP_HL;
                                        rp    = RP_HL;
                                    end
                                endcase
                            end
                        end

                        // z = 2 --> JP cc,nn, LDH (C),A, LD (nn),A, LDH A,(C), LD A,(nn)
                        3'd2: begin
                            case (y)
                                3'd4: begin                     // E2  LDH (C),A
                                    instr  = I_LDH_C_A;
                                    src_r8 = R8_A;
                                end
                                3'd5: begin                     // EA  LD (nn),A
                                    instr  = I_LD_NN_A;
                                    src_r8 = R8_A;
                                end
                                3'd6: begin                     // F2  LDH A,(C)
                                    instr  = I_LDH_A_C;
                                    dst_r8 = R8_A;
                                end
                                3'd7: begin                     // FA  LD A,(nn)
                                    instr  = I_LD_A_NN;
                                    dst_r8 = R8_A;
                                end
                                default: begin                  // C2 CA D2 DA  JP cc,nn
                                    instr       = I_JP_NN;
                                    conditional = 1'b1;
                                end
                            endcase
                        end

                        // z = 3 --> JP nn, CB prefix, DI, EI
                        3'd3: begin
                            case (y)
                                3'd0:    instr = I_JP_NN;       // C3
                                3'd1:    instr = I_PREFIX_CB;   // CB
                                3'd6:    instr = I_DI;          // F3
                                3'd7:    instr = I_EI;          // FB
                                default: instr = I_ILLEGAL;     // D3 DB E3 EB
                            endcase
                        end

                        // z = 4 --> CALL cc,nn
                        3'd4: begin
                            if (!y[2]) begin                    // C4 CC D4 DC  CALL cc,nn
                                instr       = I_CALL;
                                conditional = 1'b1;
                            end                                 // E4 EC F4 FC are illegal
                        end

                        // z = 5 --> PUSH rr (bit 3 = 0) or CALL nn (CD)
                        3'd5: begin
                            if (!opcode[3]) begin               // C5 D5 E5 F5  PUSH rr
                                instr = I_PUSH;
                                if (opcode[5:4] == 2'b11) rp = RP_AF;
                            end else if (opcode[5:4] == 2'b00) begin
                                instr = I_CALL;
                            end
                        end

                        // z = 6 --> ALU operation on A and an immediate byte
                        3'd6: begin                             // ALU A,n
                            instr  = I_ALU_N;
                            alu_op = alu_op_t'({2'b00, y});
                            dst_r8 = R8_A;
                        end

                        // z = 7 --> RST (jump to address y * 8)
                        default: instr = I_RST;
                    endcase
                end
            endcase
        end
    end

endmodule


// TODO: Confirm illegal opcodes