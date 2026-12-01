// cpu.sv
//
// Game Boy (SM83) CPU: connects the register file, decoder and ALU, and runs
// the fetch / execute state machine.
//
// BUS TIMING (see gb_pkg.sv): a read takes one cycle. Drive `addr` and `rd` in
// one state, and use the read data in the NEXT state. A write completes in the
// cycle where `addr`, `wdata` and `wr` are driven.
//
// CLOCK ENABLE: all CPU state only advances when `ce` is 1, and `rd` / `wr`
// pulse only on those cycles. Read data is captured the cycle after `rd`, so it
// stays available however long it is until the next `ce`.
//
// INTERRUPTS: checked between instructions. If IME is set and a request is
// pending, the CPU clears IME, acknowledges the highest-priority request, pushes
// PC and jumps to that interrupt's handler. EI takes effect one instruction late.
//
// Connecting to bus_decoder:
//   master_addr = addr,  master_valid = rd | wr,  master_wr = wr,
//   master_rdata = rdata.  `wdata` goes straight to the devices.

import gb_pkg::*;

module cpu (
    input  logic        clk,
    input  logic        rst,          // synchronous, active high
    input  logic        ce,           // clock enable

    // ---- Bus ----
    output logic [15:0] addr,
    output logic [7:0]  wdata,
    input  logic [7:0]  rdata,
    output logic        rd,
    output logic        wr,

    // ---- Interrupts (IE and IF live in interrupt_ctrl) ----
    // Bit 0 VBlank, 1 LCD STAT, 2 Timer, 3 Serial, 4 Joypad
    input  logic [4:0]  irq_pending,  // IE & IF
    output logic [4:0]  irq_ack,      // one-cycle pulse: clear this bit of IF

    // ---- Status / debug ----
    output logic        halted,
    output logic [15:0] dbg_pc
);

    // ================================================================
    // State
    // ================================================================
    // Each memory access is a pair: one state drives the bus, the next uses the data.
    typedef enum logic [4:0] {
        S_FETCH,        // put PC on the bus
        S_DECODE,       // decode, finish register-only instructions
        S_IMM_READ,     // read first operand byte
        S_IMM_DONE,
        S_IMM2_READ,    // read second operand byte
        S_IMM2_DONE,
        S_READ,         // read data from mem_addr
        S_READ_DONE,
        S_WRITE,        // write data to mem_addr
        S_WRITE_HI,     // second byte of LD (nn),SP
        S_PUSH_HI,      // PUSH / CALL / RST: write high byte to SP-1
        S_PUSH_LO,      //                    write low byte to SP-2
        S_POP_LO,       // POP / RET: read low byte from SP
        S_POP_LO_DONE,
        S_POP_HI,       //            read high byte from SP+1
        S_POP_HI_DONE,
        S_HALT         // wait for an interrupt request
    } state_t;

    state_t     state, next_state;
    logic [7:0] ir;             // instruction register (current opcode)
    logic       ir_we;
    logic       cb_prefix;      // the current opcode followed 0xCB
    logic       ime;            // interrupt master enable (DI / EI / RETI)
    logic       ime_set;        // RETI
    logic       ei_pending;     // EI was executed, IME not set yet
    logic       in_irq;         // the push in progress is an interrupt dispatch

    // Temporary storage between bus cycles
    logic [7:0]  tmp, tmp_next;     // operand byte or read-modify-write result
    logic        tmp_we;
    logic [15:0] ea, ea_next;       // address built from operand bytes
    logic        ea_we;

    // ================================================================
    // Bus strobes and read data
    // ================================================================
    logic       rd_req, wr_req;     // what the current state wants
    logic       rd_q;               // a read was issued on the previous clock
    logic [7:0] rdata_hold, din;    // din = most recently read byte

    assign rd  = rd_req & ce;
    assign wr  = wr_req & ce;
    assign din = rd_q ? rdata : rdata_hold;

    always_ff @(posedge clk) begin
        rd_q <= rd & ~rst;
        if (rd_q) rdata_hold <= rdata;
    end

    // ================================================================
    // Decoder
    // ================================================================
    logic [7:0] opcode;
    instr_t     instr;
    alu_op_t    alu_op;
    logic [2:0] dst_r8, src_r8, bit_sel;
    rp_t        rp;
    logic       hl_inc, hl_dec, conditional, clear_z;
    cond_t      cond;
    logic [7:0] rst_vec;

    // In S_DECODE the opcode has only just arrived; later states use the saved copy
    assign opcode = (state == S_DECODE) ? din : ir;

    decoder u_decoder (
        .opcode      (opcode),
        .cb_prefix   (cb_prefix),
        .instr       (instr),
        .alu_op      (alu_op),
        .dst_r8      (dst_r8),
        .src_r8      (src_r8),
        .rp          (rp),
        .hl_inc      (hl_inc),
        .hl_dec      (hl_dec),
        .conditional (conditional),
        .cond        (cond),
        .bit_sel     (bit_sel),
        .clear_z     (clear_z),
        .rst_vec     (rst_vec)
    );

    // ================================================================
    // Register file
    // ================================================================
    logic        we8, we16, flags_we, pc_we;
    logic [2:0]  rsel8, wsel8;
    logic [7:0]  rdata8, wdata8, a_out;
    rp_t         rsel16, wsel16;
    logic [15:0] rdata16, wdata16, pc, pc_next, hl, sp;
    logic [3:0]  flags, flags_wdata;     // {Z, N, H, C}

    regfile u_regfile (
        .clk       (clk),
        .rst       (rst),
        .rsel8     (rsel8),
        .rdata8    (rdata8),
        .we8       (we8 & ce),
        .wsel8     (wsel8),
        .wdata8    (wdata8),
        .rsel16    (rsel16),
        .rdata16   (rdata16),
        .we16      (we16 & ce),
        .wsel16    (wsel16),
        .wdata16   (wdata16),
        .flags_we  (flags_we & ce),
        .flags_in  (flags_wdata),
        .flags_out (flags),
        .pc_we     (pc_we & ce),
        .pc_in     (pc_next),
        .pc_out    (pc),
        .a_out     (a_out),
        .hl_out    (hl),
        .sp_out    (sp)
    );

    // ================================================================
    // ALU
    // ================================================================
    logic [7:0] alu_a, alu_b, alu_result;
    logic [3:0] alu_flags;

    alu u_alu (
        .op        (alu_op),
        .a         (alu_a),
        .b         (alu_b),
        .bit_sel   (bit_sel),
        .flags_in  (flags),
        .result    (alu_result),
        .flags_out (alu_flags)
    );

    // ================================================================
    // Branch condition
    // ================================================================
    logic cond_true;

    always_comb begin
        case (cond)
            COND_NZ: cond_true = ~flags[FLAG_Z];
            COND_Z:  cond_true =  flags[FLAG_Z];
            COND_NC: cond_true = ~flags[FLAG_C];
            default: cond_true =  flags[FLAG_C];    // COND_C
        endcase
    end

    // Unconditional jumps are always taken
    logic        take_branch;
    assign take_branch = !conditional || cond_true;

    // JR target: relative to the address after the offset byte (e is signed)
    logic [15:0] jr_target;
    assign jr_target = pc + 16'd1 + {{8{din[7]}}, din};

    // ================================================================
    // Interrupts
    // ================================================================
    logic        take_irq;      // start a handler instead of fetching
    logic [4:0]  irq_sel;       // one-hot: highest-priority pending request
    logic [15:0] irq_vector;    // its handler address

    // Never between 0xCB and the byte that follows it
    assign take_irq = (state == S_FETCH) && ime && !cb_prefix
                      && (irq_pending != 5'b00000);

    always_comb begin           // lowest bit has the highest priority
        if      (irq_pending[0]) begin irq_sel = 5'b00001; irq_vector = 16'h0040; end  // VBlank
        else if (irq_pending[1]) begin irq_sel = 5'b00010; irq_vector = 16'h0048; end  // LCD STAT
        else if (irq_pending[2]) begin irq_sel = 5'b00100; irq_vector = 16'h0050; end  // Timer
        else if (irq_pending[3]) begin irq_sel = 5'b01000; irq_vector = 16'h0058; end  // Serial
        else                     begin irq_sel = 5'b10000; irq_vector = 16'h0060; end  // Joypad
    end

    // ================================================================
    // Register read selects
    // ================================================================
    assign rsel8  = src_r8;
    assign rsel16 = (instr == I_LDH_A_C || instr == I_LDH_C_A) ? RP_BC : rp;

    // ================================================================
    // Data address used by S_READ / S_WRITE
    // ================================================================
    logic [15:0] mem_addr;

    always_comb begin
        case (instr)
            I_LD_A_IND, I_LD_IND_A: mem_addr = rdata16;                  // (BC) (DE) (HL)
            I_LDH_A_C,  I_LDH_C_A:  mem_addr = {8'hFF, rdata16[7:0]};    // 0xFF00 + C
            I_LD_A_NN,  I_LD_NN_A,
            I_LDH_A_N,  I_LDH_N_A,
            I_LD_NN_SP:             mem_addr = ea;
            default:                mem_addr = hl;                       // (HL) operand
        endcase
    end

    // ================================================================
    // 16-bit arithmetic (the ALU is 8-bit only)
    // ================================================================
    logic [16:0] hl_sum;        // ADD HL,rr
    logic [12:0] hl_half;       // bit 12 = carry out of bit 11
    logic [15:0] sp_sum;        // ADD SP,e  and  LD HL,SP+e
    logic [4:0]  sp_half;       // bit 4 = carry out of bit 3
    logic [8:0]  sp_carry;      // bit 8 = carry out of bit 7

    assign hl_sum   = {1'b0, hl} + {1'b0, rdata16};
    assign hl_half  = {1'b0, hl[11:0]} + {1'b0, rdata16[11:0]};
    assign sp_sum   = sp + {{8{din[7]}}, din};              // e is signed
    assign sp_half  = {1'b0, sp[3:0]} + {1'b0, din[3:0]};
    assign sp_carry = {1'b0, sp[7:0]} + {1'b0, din};

    // ================================================================
    // Control: what happens in each state
    // ================================================================
    always_comb begin
        // Defaults: do nothing. Each state only turns on what it needs.
        next_state  = state;
        ir_we       = 1'b0;
        tmp_we      = 1'b0;
        tmp_next    = din;
        ea_we       = 1'b0;
        ea_next     = ea;
        ime_set     = 1'b0;

        addr        = pc;
        wdata       = 8'h00;
        rd_req      = 1'b0;
        wr_req      = 1'b0;

        wsel8       = dst_r8;
        wdata8      = alu_result;
        we8         = 1'b0;

        wsel16      = rp;
        wdata16     = 16'h0000;
        we16        = 1'b0;

        pc_next     = pc + 16'd1;
        pc_we       = 1'b0;

        alu_a       = a_out;
        alu_b       = rdata8;
        flags_wdata = alu_flags;
        if (clear_z) flags_wdata[FLAG_Z] = 1'b0;
        flags_we    = 1'b0;

        irq_ack     = 5'b00000;

        case (state)
            // ------------------------------------------------------------
            S_FETCH: begin
                if (take_irq) begin         // PC is the return address
                    irq_ack    = irq_sel & {5{ce}};
                    ea_next    = irq_vector;
                    ea_we      = 1'b1;
                    next_state = S_PUSH_HI;
                end else begin
                    rd_req     = 1'b1;      // addr is already PC
                    next_state = S_DECODE;
                end
            end

            // ------------------------------------------------------------
            S_DECODE: begin
                ir_we      = 1'b1;
                pc_we      = 1'b1;          // PC now points past the opcode
                next_state = S_FETCH;       // default: instruction is finished

                case (instr)
                    I_LD_R_R: begin
                        if      (src_r8 == R8_HL_MEM) next_state = S_READ;
                        else if (dst_r8 == R8_HL_MEM) next_state = S_WRITE;
                        else begin
                            wdata8 = rdata8;
                            we8    = 1'b1;
                        end
                    end

                    I_ALU_R: begin
                        if (src_r8 == R8_HL_MEM) next_state = S_READ;
                        else begin
                            we8      = (alu_op != ALU_CP);
                            flags_we = 1'b1;
                        end
                    end

                    I_INCDEC_R: begin
                        if (src_r8 == R8_HL_MEM) next_state = S_READ;
                        else begin
                            alu_a    = rdata8;
                            we8      = 1'b1;
                            flags_we = 1'b1;
                        end
                    end

                    I_ACC, I_ROT_A: begin   // SCF / CCF leave A unchanged in the ALU
                        we8      = 1'b1;
                        flags_we = 1'b1;
                    end

                    I_INC_RR: begin
                        wdata16 = rdata16 + 16'd1;
                        we16    = 1'b1;
                    end

                    I_DEC_RR: begin
                        wdata16 = rdata16 - 16'd1;
                        we16    = 1'b1;
                    end

                    I_ADD_HL_RR: begin      // Z is unchanged
                        wsel16      = RP_HL;
                        wdata16     = hl_sum[15:0];
                        we16        = 1'b1;
                        flags_wdata = {flags[FLAG_Z], 1'b0, hl_half[12], hl_sum[16]};
                        flags_we    = 1'b1;
                    end

                    I_LD_SP_HL: begin
                        wsel16  = RP_SP;
                        wdata16 = hl;
                        we16    = 1'b1;
                    end

                    I_LD_A_IND, I_LDH_A_C: next_state = S_READ;
                    I_LD_IND_A, I_LDH_C_A: next_state = S_WRITE;

                    I_LD_R_N, I_ALU_N, I_LDH_A_N, I_LDH_N_A,
                    I_LD_RR_NN, I_LD_A_NN, I_LD_NN_A, I_LD_NN_SP,
                    I_ADD_SP_E, I_LD_HL_SP_E,
                    I_JP_NN, I_JR, I_CALL: next_state = S_IMM_READ;

                    I_JP_HL: pc_next = hl;

                    I_PUSH: next_state = S_PUSH_HI;

                    I_RST: begin
                        ea_next    = {8'h00, rst_vec};
                        ea_we      = 1'b1;
                        next_state = S_PUSH_HI;
                    end

                    I_POP, I_RETI: next_state = S_POP_LO;

                    I_RET: if (take_branch) next_state = S_POP_LO;

                    I_HALT: next_state = S_HALT;

                    // The byte after 0xCB is fetched like an opcode, with cb_prefix set
                    I_PREFIX_CB: ;

                    I_CB: begin
                        if (src_r8 == R8_HL_MEM) next_state = S_READ;
                        else begin
                            alu_a    = rdata8;
                            we8      = (alu_op != ALU_BIT);
                            flags_we = 1'b1;
                        end
                    end

                    // DI and EI only change IME, in the sequential block below
                    default: ;
                endcase
            end

            // ------------------------------------------------------------
            S_IMM_READ: begin
                rd_req     = 1'b1;
                next_state = S_IMM_DONE;
            end

            S_IMM_DONE: begin
                pc_we      = 1'b1;
                next_state = S_FETCH;

                case (instr)
                    I_LD_R_N: begin
                        if (dst_r8 == R8_HL_MEM) begin
                            tmp_we     = 1'b1;
                            next_state = S_WRITE;
                        end else begin
                            wdata8 = din;
                            we8    = 1'b1;
                        end
                    end

                    I_ALU_N: begin
                        alu_b    = din;
                        we8      = (alu_op != ALU_CP);
                        flags_we = 1'b1;
                    end

                    I_LDH_A_N: begin
                        ea_next    = {8'hFF, din};
                        ea_we      = 1'b1;
                        next_state = S_READ;
                    end

                    I_LDH_N_A: begin
                        ea_next    = {8'hFF, din};
                        ea_we      = 1'b1;
                        next_state = S_WRITE;
                    end

                    I_ADD_SP_E, I_LD_HL_SP_E: begin
                        wsel16      = (instr == I_ADD_SP_E) ? RP_SP : RP_HL;
                        wdata16     = sp_sum;
                        we16        = 1'b1;
                        flags_wdata = {1'b0, 1'b0, sp_half[4], sp_carry[8]};
                        flags_we    = 1'b1;
                    end

                    I_JR: if (take_branch) pc_next = jr_target;

                    default: begin          // two operand bytes: save the low one
                        tmp_we     = 1'b1;
                        next_state = S_IMM2_READ;
                    end
                endcase
            end

            // ------------------------------------------------------------
            S_IMM2_READ: begin
                rd_req     = 1'b1;
                next_state = S_IMM2_DONE;
            end

            S_IMM2_DONE: begin
                pc_we   = 1'b1;
                ea_next = {din, tmp};       // little-endian: low byte came first
                ea_we   = 1'b1;

                case (instr)
                    I_LD_RR_NN: begin
                        wdata16    = {din, tmp};
                        we16       = 1'b1;
                        next_state = S_FETCH;
                    end
                    I_LD_A_NN: next_state = S_READ;

                    I_JP_NN: begin
                        if (take_branch) pc_next = {din, tmp};
                        next_state = S_FETCH;
                    end

                    // PC becomes the return address now; the jump happens after the push
                    I_CALL: next_state = take_branch ? S_PUSH_HI : S_FETCH;

                    default:   next_state = S_WRITE;    // LD (nn),A and LD (nn),SP
                endcase
            end

            // ------------------------------------------------------------
            S_READ: begin
                addr       = mem_addr;
                rd_req     = 1'b1;
                next_state = S_READ_DONE;
            end

            S_READ_DONE: begin
                next_state = S_FETCH;

                case (instr)
                    I_ALU_R: begin
                        alu_b    = din;
                        we8      = (alu_op != ALU_CP);
                        flags_we = 1'b1;
                    end

                    I_INCDEC_R: begin
                        alu_a      = din;
                        tmp_next   = alu_result;
                        tmp_we     = 1'b1;
                        flags_we   = 1'b1;
                        next_state = S_WRITE;
                    end

                    I_CB: begin             // (HL) operand; BIT does not write it back
                        alu_a    = din;
                        flags_we = 1'b1;
                        if (alu_op != ALU_BIT) begin
                            tmp_next   = alu_result;
                            tmp_we     = 1'b1;
                            next_state = S_WRITE;
                        end
                    end

                    default: begin          // every kind of load
                        wdata8 = din;
                        we8    = 1'b1;
                        if (hl_inc || hl_dec) begin
                            wdata16 = hl_inc ? hl + 16'd1 : hl - 16'd1;
                            we16    = 1'b1;
                        end
                    end
                endcase
            end

            // ------------------------------------------------------------
            S_WRITE: begin
                addr       = mem_addr;
                wr_req     = 1'b1;
                next_state = S_FETCH;

                case (instr)
                    I_LD_R_R:             wdata = rdata8;
                    I_LD_R_N, I_INCDEC_R,
                    I_CB:                 wdata = tmp;
                    I_LD_NN_SP: begin
                        wdata      = sp[7:0];
                        next_state = S_WRITE_HI;
                    end
                    default:              wdata = a_out;
                endcase

                if (hl_inc || hl_dec) begin
                    wdata16 = hl_inc ? hl + 16'd1 : hl - 16'd1;
                    we16    = 1'b1;
                end
            end

            S_WRITE_HI: begin
                addr       = ea + 16'd1;
                wdata      = sp[15:8];
                wr_req     = 1'b1;
                next_state = S_FETCH;
            end

            // ------------------------------------------------------------
            // Stack push (grows downward): PUSH writes a register pair.
            // CALL, RST and interrupts write the return address (PC), then jump
            // to ea. During an interrupt, instr still holds the previous
            // instruction, so in_irq has to be checked first.
            S_PUSH_HI: begin
                addr       = sp - 16'd1;
                wdata      = (!in_irq && instr == I_PUSH) ? rdata16[15:8] : pc[15:8];
                wr_req     = 1'b1;
                wsel16     = RP_SP;
                wdata16    = sp - 16'd1;
                we16       = 1'b1;
                next_state = S_PUSH_LO;
            end

            S_PUSH_LO: begin
                addr       = sp - 16'd1;
                wdata      = (!in_irq && instr == I_PUSH) ? rdata16[7:0] : pc[7:0];
                wr_req     = 1'b1;
                wsel16     = RP_SP;
                wdata16    = sp - 16'd1;
                we16       = 1'b1;
                if (in_irq || instr != I_PUSH) begin
                    pc_next = ea;
                    pc_we   = 1'b1;
                end
                next_state = S_FETCH;
            end

            // ------------------------------------------------------------
            // Stack pop. SP is incremented while reading, which leaves the
            // 16-bit write port free for POP's destination at the end.
            S_POP_LO: begin
                addr       = sp;
                rd_req     = 1'b1;
                wsel16     = RP_SP;
                wdata16    = sp + 16'd1;
                we16       = 1'b1;
                next_state = S_POP_LO_DONE;
            end

            S_POP_LO_DONE: begin
                tmp_we     = 1'b1;          // low byte
                next_state = S_POP_HI;
            end

            S_POP_HI: begin
                addr       = sp;
                rd_req     = 1'b1;
                wsel16     = RP_SP;
                wdata16    = sp + 16'd1;
                we16       = 1'b1;
                next_state = S_POP_HI_DONE;
            end

            S_POP_HI_DONE: begin
                if (instr == I_POP) begin
                    wdata16 = {din, tmp};   // wsel16 = rp
                    we16    = 1'b1;
                end else begin              // RET, RET cc, RETI
                    pc_next = {din, tmp};
                    pc_we   = 1'b1;
                    ime_set = (instr == I_RETI);
                end
                next_state = S_FETCH;
            end

            // ------------------------------------------------------------
            // Any pending request wakes the CPU. If IME is set, S_FETCH then
            // runs the handler; otherwise execution just continues.
            S_HALT: begin
                if (irq_pending != 5'b00000) next_state = S_FETCH;
            end

            default: next_state = S_FETCH;
        endcase
    end

    // ================================================================
    // Sequential state
    // ================================================================
    always_ff @(posedge clk) begin
        if (rst) begin
            state     <= S_FETCH;
            ir        <= 8'h00;
            cb_prefix <= 1'b0;
            ime       <= 1'b0;
            ei_pending <= 1'b0;
            in_irq    <= 1'b0;
            tmp       <= 8'h00;
            ea        <= 16'h0000;
        end else if (ce) begin
            state <= next_state;
            if (ir_we)  ir  <= din;
            if (tmp_we) tmp <= tmp_next;
            if (ea_we)  ea  <= ea_next;
            if (ime_set) ime <= 1'b1;

            // cb_prefix stays set until the CB instruction has finished
            if (state == S_DECODE && instr == I_PREFIX_CB) cb_prefix <= 1'b1;
            else if (next_state == S_FETCH)                cb_prefix <= 1'b0;

            // EI sets IME as the NEXT instruction is decoded, so that instruction
            // still runs first. These are ordered so that DI wins over a waiting EI.
            if (state == S_DECODE) begin
                if (ei_pending) begin
                    ime        <= 1'b1;
                    ei_pending <= 1'b0;
                end
                if (instr == I_EI) ei_pending <= 1'b1;
                if (instr == I_DI) begin
                    ime        <= 1'b0;
                    ei_pending <= 1'b0;
                end
            end

            if (take_irq) begin
                ime        <= 1'b0;
                ei_pending <= 1'b0;
                in_irq     <= 1'b1;
            end else if (state == S_PUSH_LO) begin
                in_irq     <= 1'b0;
            end
        end
    end

    assign halted = (state == S_HALT);
    assign dbg_pc = pc;

endmodule
