// tb_cpu.sv
// Self-checking testbench for rtl/cpu/cpu.sv (loads, arithmetic, jumps, stack, CB and interrupts).
//
// Each test loads a short program at 0x0100 into a fake 64 KB memory, runs the
// CPU until HALT, then checks registers and memory. The whole suite runs twice:
// with ce always on, and with ce pulsing every 4th clock.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/gb_pkg.sv ../rtl/cpu/alu.sv ../rtl/cpu/regfile.sv ../rtl/cpu/decoder.sv ../rtl/cpu/cpu.sv tb_cpu.sv
//   xelab tb_cpu -s tb_cpu_sim
//   xsim tb_cpu_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_cpu;
    import gb_pkg::*;

    logic        clk = 1'b0;
    logic        rst = 1'b1;
    logic        ce;
    logic [15:0] addr, dbg_pc;
    logic [7:0]  wdata, rdata;
    logic        rd, wr, halted;
    logic [4:0]  irq_pending = 5'b0;
    logic [4:0]  irq_ack;

    cpu dut (.*);

    always #5 clk = ~clk;

    // ---------------- Clock enable ----------------
    int ce_period = 1;
    int ce_count  = 0;
    always @(negedge clk) ce_count <= (ce_count + 1 >= ce_period) ? 0 : ce_count + 1;
    assign ce = (ce_count == 0);

    // ---------------- Fake memory ----------------
    // One-cycle read latency. Like bus_decoder, it returns 0xFF when not reading,
    // so the CPU fails if it samples read data too late.
    logic [7:0] mem [0:65535];

    always @(posedge clk) begin
        rdata <= rd ? mem[addr] : 8'hFF;
        if (wr) mem[addr] <= wdata;
    end

    // ---------------- Fake interrupt controller ----------------
    // Tests set bits in irq_pending; an acknowledge clears them.
    int acks     = 0;
    int bad_acks = 0;

    always @(posedge clk) begin
        if (irq_ack != 5'b0) begin
            // one bit, only for a pending request, and only while ce is high
            if (!ce || !$onehot(irq_ack) || (irq_ack & ~irq_pending) != 5'b0) begin
                bad_acks++;
                $display("FAIL [ce/%0d] bad irq_ack=%05b pending=%05b ce=%b",
                         ce_period, irq_ack, irq_pending, ce);
            end
            acks++;
            irq_pending <= irq_pending & ~irq_ack;
        end
    end

    // ---------------- Checking helpers ----------------
    int    tests  = 0;
    int    errors = 0;
    string test_name;

    logic [7:0] low_mem [0:127] = '{default: 8'h00};  // RST and interrupt handlers

    task automatic expect_val(input string what, input logic [15:0] got, input logic [15:0] exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL [ce/%0d] %-14s %-10s got=%04h exp=%04h", ce_period, test_name, what, got, exp);
        end
    endtask

    task automatic expect_mem(input logic [15:0] a, input logic [7:0] exp);
        expect_val($sformatf("mem[%04h]", a), {8'h00, mem[a]}, {8'h00, exp});
    endtask

    // Load a program, reset the CPU, and run until it halts
    task automatic run(input string name, input logic [7:0] prog[]);
        int cycles;
        test_name = name;
        rst = 1'b1;
        foreach (mem[i])  mem[i] = 8'h00;
        foreach (prog[i]) mem[16'h0100 + i] = prog[i];
        foreach (low_mem[i]) mem[i] = low_mem[i];
        repeat (3) @(negedge clk);
        rst = 1'b0;

        cycles = 0;
        while (!halted && cycles < 2000) begin
            @(negedge clk);
            cycles++;
        end
        expect_val("halted", {15'b0, halted}, 16'h0001);
        // HALT must be the last byte of the program
        expect_val("end PC", dbg_pc, 16'h0100 + prog.size());
    endtask

    // Run a program and check A and F (upper nibble: Z N H C)
    task automatic run_af(input string name, input logic [7:0] prog[],
                          input logic [7:0] exp_a, input logic [3:0] exp_f);
        run(name, prog);
        expect_val("A", {8'h00, dut.u_regfile.a},  {8'h00, exp_a});
        expect_val("F", {12'h000, dut.u_regfile.f}, {12'h000, exp_f});
    endtask

    // Register values as pairs
    task automatic expect_regs(input logic [15:0] bc, input logic [15:0] de, input logic [15:0] hl);
        expect_val("BC", {dut.u_regfile.b, dut.u_regfile.c}, bc);
        expect_val("DE", {dut.u_regfile.d, dut.u_regfile.e}, de);
        expect_val("HL", {dut.u_regfile.h, dut.u_regfile.l}, hl);
    endtask

    // ---------------- Tests ----------------
    task automatic test_loads();
        // LD r,n / LD r,r / LD (HL),r / LD (HL),n / LD r,(HL)
        run("ld r8", '{
            8'h06, 8'h11,  8'h0E, 8'h22,  8'h16, 8'h33,  8'h1E, 8'h44,   // B C D E = 11 22 33 44
            8'h26, 8'hC0,  8'h2E, 8'h10,  8'h3E, 8'h55,                  // HL = C010, A = 55
            8'h70,                      // LD (HL),B
            8'h5E,                      // LD E,(HL)
            8'h36, 8'h99,               // LD (HL),99
            8'h4E,                      // LD C,(HL)
            8'h57,                      // LD D,A
            8'h76});
        expect_regs(16'h1199, 16'h5511, 16'hC010);
        expect_mem(16'hC010, 8'h99);

        // LD rr,nn and A <-> (BC) (DE) (HL+) (HL-)
        run("ld indirect", '{
            8'h01, 8'h00, 8'hC1,        // LD BC,C100
            8'h11, 8'h01, 8'hC1,        // LD DE,C101
            8'h21, 8'h02, 8'hC1,        // LD HL,C102
            8'h31, 8'hF0, 8'hDF,        // LD SP,DFF0
            8'h3E, 8'hAA,  8'h02,       // LD (BC),A      C100 = AA
            8'h3C,         8'h12,       // INC A, LD (DE),A   C101 = AB
            8'h3C,         8'h22,       // INC A, LD (HL+),A  C102 = AC
            8'h3C,         8'h32,       // INC A, LD (HL-),A  C103 = AD, HL = C102
            8'h0A,  8'h47,              // LD A,(BC), LD B,A   B = AA
            8'h1A,  8'h4F,              // LD A,(DE), LD C,A   C = AB
            8'h2A,  8'h57,              // LD A,(HL+), LD D,A  D = AC
            8'h3A,  8'h5F,              // LD A,(HL-), LD E,A  E = AD
            8'h76});
        expect_mem(16'hC100, 8'hAA);
        expect_mem(16'hC101, 8'hAB);
        expect_mem(16'hC102, 8'hAC);
        expect_mem(16'hC103, 8'hAD);
        expect_regs(16'hAAAB, 16'hACAD, 16'hC102);
        expect_val("A",  {8'h00, dut.u_regfile.a}, 16'h00AD);
        expect_val("SP", dut.u_regfile.sp, 16'hDFF0);

        // LD (nn),A / LD A,(nn) / LDH / LD (nn),SP / LD SP,HL
        run("ld absolute", '{
            8'h3E, 8'h5A,  8'hEA, 8'h00, 8'hC2,     // LD (C200),A
            8'h3E, 8'h00,  8'hFA, 8'h00, 8'hC2,     // LD A,(C200)
            8'hE0, 8'h80,                           // LDH (80),A
            8'h3E, 8'h00,  8'hF0, 8'h80,            // LDH A,(80)
            8'h0E, 8'h81,  8'hE2,                   // LDH (C),A
            8'h3E, 8'h00,  8'hF2,                   // LDH A,(C)
            8'h31, 8'h34, 8'h12,                    // LD SP,1234
            8'h08, 8'h10, 8'hC2,                    // LD (C210),SP
            8'h21, 8'h78, 8'hC5,  8'hF9,            // LD HL,C578, LD SP,HL
            8'h76});
        expect_mem(16'hC200, 8'h5A);
        expect_mem(16'hFF80, 8'h5A);
        expect_mem(16'hFF81, 8'h5A);
        expect_mem(16'hC210, 8'h34);
        expect_mem(16'hC211, 8'h12);
        expect_val("A",  {8'h00, dut.u_regfile.a}, 16'h005A);
        expect_val("SP", dut.u_regfile.sp, 16'hC578);
    endtask

    task automatic test_alu8();
        // After reset: A = 01, F = 1011 (Z, H, C set)
        run_af("ADD r",    '{8'h3E, 8'h3A, 8'h06, 8'hC6, 8'h80, 8'h76},               8'h00, 4'b1011);
        run_af("ADC n",    '{8'h37, 8'h3E, 8'hE1, 8'hCE, 8'h0F, 8'h76},               8'hF1, 4'b0010);
        run_af("SUB n",    '{8'h3E, 8'h3E, 8'hD6, 8'h0F, 8'h76},                      8'h2F, 4'b0110);
        run_af("SBC (HL)", '{8'h21, 8'h00, 8'hC0, 8'h36, 8'h4F, 8'h37,
                             8'h3E, 8'h3B, 8'h9E, 8'h76},                             8'hEB, 4'b0111);
        run_af("AND n",    '{8'h3E, 8'hF0, 8'hE6, 8'h0F, 8'h76},                      8'h00, 4'b1010);
        run_af("XOR A",    '{8'h3E, 8'h12, 8'hAF, 8'h76},                             8'h00, 4'b1000);
        run_af("OR (HL)",  '{8'h21, 8'h00, 8'hC0, 8'h36, 8'h0F,
                             8'h3E, 8'hF0, 8'hB6, 8'h76},                             8'hFF, 4'b0000);
        run_af("CP n",     '{8'h3E, 8'h3C, 8'hFE, 8'h40, 8'h76},                      8'h3C, 4'b0101);
        run_af("INC B",    '{8'hAF, 8'h06, 8'h0F, 8'h04, 8'h78, 8'h76},               8'h10, 4'b0010);

        run_af("DEC (HL)", '{8'h21, 8'h00, 8'hC0, 8'h36, 8'h01,
                             8'hAF, 8'h35, 8'h7E, 8'h76},                             8'h00, 4'b1100);
        expect_mem(16'hC000, 8'h00);

        run_af("DAA",      '{8'h3E, 8'h45, 8'hC6, 8'h38, 8'h27, 8'h76},               8'h83, 4'b0000);
        run_af("CPL",      '{8'hAF, 8'h3E, 8'h35, 8'h2F, 8'h76},                      8'hCA, 4'b1110);
        run_af("CCF",      '{8'hAF, 8'h37, 8'h3F, 8'h76},                             8'h00, 4'b1000);
        run_af("RLCA Z=0", '{8'hAF, 8'h07, 8'h76},                                    8'h00, 4'b0000);
        run_af("RRA",      '{8'h37, 8'h3E, 8'h02, 8'h1F, 8'h76},                      8'h81, 4'b0000);
    endtask

    task automatic test_alu16();
        // LD HL,0FFF / LD BC,0001 / XOR A / ADD HL,BC  -> Z kept, H set
        run_af("ADD HL,BC", '{8'h21, 8'hFF, 8'h0F, 8'h01, 8'h01, 8'h00,
                              8'hAF, 8'h09, 8'h76},                                   8'h00, 4'b1010);
        expect_val("HL", {dut.u_regfile.h, dut.u_regfile.l}, 16'h1000);

        run_af("ADD SP,e",  '{8'h31, 8'hFF, 8'h00, 8'hE8, 8'h01, 8'h76},              8'h01, 4'b0011);
        expect_val("SP", dut.u_regfile.sp, 16'h0100);

        run_af("LD HL,SP+e", '{8'h31, 8'h00, 8'hD0, 8'hF8, 8'hFF, 8'h76},             8'h01, 4'b0000);
        expect_val("HL", {dut.u_regfile.h, dut.u_regfile.l}, 16'hCFFF);
        expect_val("SP", dut.u_regfile.sp, 16'hD000);

        // INC BC wraps, DEC DE wraps, flags untouched
        run_af("INC/DEC rr", '{8'h01, 8'hFF, 8'hFF, 8'h03,
                               8'h11, 8'h00, 8'h00, 8'h1B, 8'h76},                    8'h01, 4'b1011);
        expect_val("BC", {dut.u_regfile.b, dut.u_regfile.c}, 16'h0000);
        expect_val("DE", {dut.u_regfile.d, dut.u_regfile.e}, 16'hFFFF);
    endtask

    // A wrong branch lands on an early HALT or skips an INC, so "end PC" or A fails
    task automatic test_jumps();
        run("JP/JR/JP HL", '{
            8'h3E, 8'h00,                   // 100  LD A,0
            8'hC3, 8'h07, 8'h01,            // 102  JP 0107
            8'h3C, 8'h76,                   // 105  (skipped)
            8'h3C,                          // 107  INC A
            8'h18, 8'h01,                   // 108  JR +1 -> 010B
            8'h76,                          // 10A  (skipped)
            8'h3C,                          // 10B  INC A
            8'h21, 8'h11, 8'h01,            // 10C  LD HL,0111
            8'hE9,                          // 10F  JP HL
            8'h76,                          // 110  (skipped)
            8'h3C,                          // 111  INC A
            8'h76});
        expect_val("A", {8'h00, dut.u_regfile.a}, 16'h0003);

        // Backward JR in a loop: add 1 to A five times
        run("JR NZ loop", '{8'h06, 8'h05, 8'hAF, 8'h3C, 8'h05, 8'h20, 8'hFC, 8'h76});
        expect_val("A", {8'h00, dut.u_regfile.a}, 16'h0005);
        expect_val("B", {8'h00, dut.u_regfile.b}, 16'h0000);
    endtask

    // Every condition, with Z and C in every combination, for JP / JR / CALL / RET
    task automatic test_conditions();
        for (int zc = 0; zc < 4; zc++) begin
            for (int cc = 0; cc < 4; cc++) begin
                logic       z, c, taken;
                logic [7:0] f, op_cc;
                z     = zc[1];
                c     = zc[0];
                f     = {z, 2'b00, c, 4'h0};
                op_cc = {3'b000, cc[1:0], 3'b000};
                case (cc)
                    0:       taken = !z;    // NZ
                    1:       taken =  z;    // Z
                    2:       taken = !c;    // NC
                    default: taken =  c;    // C
                endcase

                // Setup used below: LD BC,00ff ; PUSH BC ; POP AF  sets F = f
                // JP cc skips an INC D when taken
                run($sformatf("JP cc%0d f=%02h", cc, f), '{
                    8'h01, f, 8'h00, 8'hC5, 8'hF1, 8'h16, 8'h00,    // 100..106
                    8'hC2 | op_cc, 8'h0B, 8'h01,                    // 107  JP cc,010B
                    8'h14,                                          // 10A  INC D
                    8'h76});
                expect_val("D", {8'h00, dut.u_regfile.d}, taken ? 16'h0000 : 16'h0001);

                run($sformatf("JR cc%0d f=%02h", cc, f), '{
                    8'h01, f, 8'h00, 8'hC5, 8'hF1, 8'h16, 8'h00,
                    8'h20 | op_cc, 8'h01,                           // JR cc,+1
                    8'h14,
                    8'h76});
                expect_val("D", {8'h00, dut.u_regfile.d}, taken ? 16'h0000 : 16'h0001);

                // Subroutine at 0102: INC D ; RET
                run($sformatf("CALL cc%0d f=%02h", cc, f), '{
                    8'h18, 8'h02, 8'h14, 8'hC9,                     // JR over subroutine
                    8'h01, f, 8'h00, 8'hC5, 8'hF1, 8'h16, 8'h00,
                    8'hC4 | op_cc, 8'h02, 8'h01,                    // CALL cc,0102
                    8'h76});
                expect_val("D",  {8'h00, dut.u_regfile.d}, taken ? 16'h0001 : 16'h0000);
                expect_val("SP", dut.u_regfile.sp, 16'hFFFE);

                // Subroutine at 0102: RET cc ; INC D ; RET
                run($sformatf("RET cc%0d f=%02h", cc, f), '{
                    8'h18, 8'h03, 8'hC0 | op_cc, 8'h14, 8'hC9,
                    8'h01, f, 8'h00, 8'hC5, 8'hF1, 8'h16, 8'h00,
                    8'hCD, 8'h02, 8'h01,                            // CALL 0102
                    8'h76});
                expect_val("D",  {8'h00, dut.u_regfile.d}, taken ? 16'h0000 : 16'h0001);
                expect_val("SP", dut.u_regfile.sp, 16'hFFFE);
            end
        end
    endtask

    task automatic test_stack();
        // PUSH three pairs, check memory layout, POP them back in a different order
        run("PUSH/POP", '{
            8'h31, 8'hF0, 8'hDF,                    // LD SP,DFF0
            8'h01, 8'h34, 8'h12,                    // LD BC,1234
            8'h11, 8'h78, 8'h56,                    // LD DE,5678
            8'h21, 8'hBC, 8'h9A,                    // LD HL,9ABC
            8'hC5, 8'hD5, 8'hE5,                    // PUSH BC, DE, HL
            8'hC1, 8'hD1, 8'hE1,                    // POP  BC, DE, HL
            8'h76});
        expect_regs(16'h9ABC, 16'h5678, 16'h1234);
        expect_mem(16'hDFEF, 8'h12);                // high byte at the higher address
        expect_mem(16'hDFEE, 8'h34);
        expect_mem(16'hDFEB, 8'h9A);
        expect_mem(16'hDFEA, 8'hBC);
        expect_val("SP", dut.u_regfile.sp, 16'hDFF0);

        // POP AF drops the low nibble of F; PUSH AF writes it back as 0
        run("PUSH/POP AF", '{8'h01, 8'hFF, 8'h5A, 8'hC5, 8'hF1, 8'hF5, 8'hD1, 8'h76});
        expect_val("A",  {8'h00, dut.u_regfile.a}, 16'h005A);
        expect_val("DE", {dut.u_regfile.d, dut.u_regfile.e}, 16'h5AF0);

        // Nested calls: main at 010B calls 0105, which calls 0109
        run("nested CALL", '{
            8'h31, 8'hF0, 8'hDF,                    // 100  LD SP,DFF0
            8'h18, 8'h06,                           // 103  JR 010B
            8'hCD, 8'h09, 8'h01,                    // 105  CALL 0109
            8'hC9,                                  // 108  RET
            8'h3C, 8'hC9,                           // 109  INC A ; RET
            8'hAF,                                  // 10B  XOR A
            8'hCD, 8'h05, 8'h01,                    // 10C  CALL 0105
            8'h76});
        expect_val("A",  {8'h00, dut.u_regfile.a}, 16'h0001);
        expect_val("SP", dut.u_regfile.sp, 16'hDFF0);
        expect_mem(16'hDFEF, 8'h01);                // outer return address 010F
        expect_mem(16'hDFEE, 8'h0F);

        // RETI returns like RET and turns interrupts back on
        run("RETI", '{8'h18, 8'h01, 8'hD9, 8'hCD, 8'h02, 8'h01, 8'h76});
        expect_val("ime", {15'b0, dut.ime}, 16'h0001);
        expect_val("SP",  dut.u_regfile.sp, 16'hFFFE);

        // All eight RST vectors; each handler is INC A ; RET
        for (int v = 0; v < 8; v++) begin
            low_mem[v*8]     = 8'h3C;
            low_mem[v*8 + 1] = 8'hC9;
        end
        run("RST", '{8'h31, 8'hF0, 8'hDF, 8'hAF,
                     8'hC7, 8'hCF, 8'hD7, 8'hDF, 8'hE7, 8'hEF, 8'hF7, 8'hFF,
                     8'h76});
        expect_val("A",  {8'h00, dut.u_regfile.a}, 16'h0008);
        expect_val("SP", dut.u_regfile.sp, 16'hDFF0);
        expect_mem(16'hDFEF, 8'h01);                // last return address 010C
        expect_mem(16'hDFEE, 8'h0C);
        low_mem = '{default: 8'h00};
    endtask

    // Reference model for one CB instruction, written independently of the ALU
    task automatic ref_cb(input logic [7:0] op, input logic [7:0] v, input logic [3:0] fin,
                          output logic [7:0] res, output logic [3:0] f);
        logic cy;
        res = v;
        f   = fin;
        case (op[7:6])
            2'b00: begin                                    // rotates and shifts
                case (op[5:3])
                    3'd0: begin res = {v[6:0], v[7]};     cy = v[7]; end    // RLC
                    3'd1: begin res = {v[0], v[7:1]};     cy = v[0]; end    // RRC
                    3'd2: begin res = {v[6:0], fin[0]};   cy = v[7]; end    // RL
                    3'd3: begin res = {fin[0], v[7:1]};   cy = v[0]; end    // RR
                    3'd4: begin res = v << 1;             cy = v[7]; end    // SLA
                    3'd5: begin res = $signed(v) >>> 1;   cy = v[0]; end    // SRA
                    3'd6: begin res = {v[3:0], v[7:4]};   cy = 1'b0; end    // SWAP
                    default: begin res = v >> 1;          cy = v[0]; end    // SRL
                endcase
                f = {(res == 8'h00), 2'b00, cy};
            end
            2'b01: f = {~v[op[5:3]], 2'b01, fin[0]};        // BIT
            2'b10: res[op[5:3]] = 1'b0;                     // RES
            default: res[op[5:3]] = 1'b1;                   // SET
        endcase
    endtask

    // All 256 CB opcodes, each with several values and flag states
    task automatic test_cb();
        static logic [7:0] values [6] = '{8'h00, 8'h01, 8'h80, 8'hA5, 8'h5A, 8'hFF};
        static logic [3:0] fvals  [2] = '{4'b0000, 4'b1111};

        logic [7:0] prog [0:15];
        logic [7:0] exp_res, got;
        logic [3:0] exp_f;
        logic [2:0] r;
        int         cycles, n;

        for (int op = 0; op < 256; op++) begin
            for (int i = 0; i < 6; i++) for (int j = 0; j < 2; j++) begin

                r = op[2:0];
                // LD BC,00ff ; PUSH BC ; POP AF  sets the flags
                prog[0] = 8'h01;  prog[1] = {fvals[j], 4'h0};  prog[2] = 8'h00;
                prog[3] = 8'hC5;  prog[4] = 8'hF1;
                n = 5;
                if (r == R8_HL_MEM) begin
                    prog[n] = 8'h21;  prog[n+1] = 8'h00;  prog[n+2] = 8'hC0;
                    n += 3;
                end
                prog[n] = {2'b00, r, 3'b110};  n++;          // LD r,value
                prog[n] = values[i];  n++;
                prog[n] = 8'hCB;  n++;
                prog[n] = op[7:0];  n++;
                prog[n] = 8'h76;  n++;

                // Only overwrite the program bytes: clearing all memory 3072 times is slow
                test_name = $sformatf("CB %02h v=%02h", op, values[i]);
                rst = 1'b1;
                for (int k = 0; k < n; k++) mem[16'h0100 + k] = prog[k];
                repeat (3) @(negedge clk);
                rst = 1'b0;
                cycles = 0;
                while (!halted && cycles < 500) begin
                    @(negedge clk);
                    cycles++;
                end

                ref_cb(op[7:0], values[i], fvals[j], exp_res, exp_f);
                case (r)
                    R8_B:    got = dut.u_regfile.b;
                    R8_C:    got = dut.u_regfile.c;
                    R8_D:    got = dut.u_regfile.d;
                    R8_E:    got = dut.u_regfile.e;
                    R8_H:    got = dut.u_regfile.h;
                    R8_L:    got = dut.u_regfile.l;
                    R8_A:    got = dut.u_regfile.a;
                    default: got = mem[16'hC000];
                endcase

                expect_val("result", {8'h00, got}, {8'h00, exp_res});
                expect_val("F", {12'h000, dut.u_regfile.f}, {12'h000, exp_f});
                // Also proves cb_prefix was cleared, so the final 0x76 decoded as HALT
                expect_val("end PC", dbg_pc, 16'h0100 + n);
            end
        end
    endtask

    task automatic test_halt_wake();
        run("halt wake", '{8'h76});
        mem[16'h0101] = 8'h3E;      // LD A,77
        mem[16'h0102] = 8'h77;
        mem[16'h0103] = 8'h76;
        repeat (20) @(negedge clk);
        expect_val("stays halted", {15'b0, halted}, 16'h0001);

        irq_pending = 5'b00001;
        while (halted) @(negedge clk);
        irq_pending = 5'b00000;
        while (!halted) @(negedge clk);
        expect_val("A", {8'h00, dut.u_regfile.a}, 16'h0077);
    endtask

    // Checks the return address that a dispatch pushed below the given SP
    task automatic expect_ret(input logic [15:0] sp_before, input logic [15:0] ret);
        expect_mem(sp_before - 16'd1, ret[15:8]);
        expect_mem(sp_before - 16'd2, ret[7:0]);
    endtask

    task automatic test_interrupts();
        // Handler n appends n (1-5) to a log at HL: LD A,n ; LD (HL+),A ; RETI
        for (int n = 0; n < 5; n++) begin
            low_mem[64 + n*8]     = 8'h3E;
            low_mem[64 + n*8 + 1] = n + 1;
            low_mem[64 + n*8 + 2] = 8'h22;
            low_mem[64 + n*8 + 3] = 8'hD9;
        end

        // All five at once: served in priority order, each through its own vector
        irq_pending = 5'b11111;
        acks = 0;
        run("irq priority", '{8'h31, 8'hF0, 8'hDF,  8'h21, 8'h00, 8'hC0,
                              8'hFB, 8'h00,                         // EI ; NOP
                              8'h76});
        for (int n = 0; n < 5; n++) expect_mem(16'hC000 + n, n + 1);
        expect_val("acks",    acks, 5);
        expect_val("pending", {11'b0, irq_pending}, 16'h0000);
        expect_val("SP",      dut.u_regfile.sp, 16'hDFF0);
        expect_val("ime",     {15'b0, dut.ime}, 16'h0001);
        expect_ret(16'hDFF0, 16'h0108);

        // EI is delayed: exactly one more instruction runs before the handler
        irq_pending = 5'b00001;
        run("EI delay", '{8'h31, 8'hF0, 8'hDF,  8'h21, 8'h00, 8'hC0,  8'h06, 8'h00,
                          8'hFB, 8'h04, 8'h04,                      // EI ; INC B ; INC B
                          8'h76});
        expect_ret(16'hDFF0, 16'h010A);                             // after the first INC B
        expect_val("B", {8'h00, dut.u_regfile.b}, 16'h0002);

        // DI right after EI: no interrupt at all
        irq_pending = 5'b00001;
        acks = 0;
        run("EI then DI", '{8'h31, 8'hF0, 8'hDF,  8'hFB, 8'hF3, 8'h00, 8'h76});
        expect_val("acks", acks, 0);
        expect_val("ime",  {15'b0, dut.ime}, 16'h0000);
        expect_val("SP",   dut.u_regfile.sp, 16'hDFF0);
        irq_pending = 5'b0;

        // Right after a PUSH: the dispatch must push PC, not the register pair again
        irq_pending = 5'b00001;
        run("irq after PUSH", '{8'h31, 8'hF0, 8'hDF,  8'h21, 8'h00, 8'hC0,
                                8'h01, 8'h34, 8'h12,                // LD BC,1234
                                8'hFB, 8'hC5,                       // EI ; PUSH BC
                                8'h76});
        expect_mem(16'hDFEF, 8'h12);
        expect_mem(16'hDFEE, 8'h34);
        expect_ret(16'hDFEE, 16'h010B);
        expect_val("SP", dut.u_regfile.sp, 16'hDFEE);
        expect_mem(16'hC000, 8'h01);

        // Never between 0xCB and its second byte
        irq_pending = 5'b00001;
        run("irq after CB", '{8'h31, 8'hF0, 8'hDF,  8'h21, 8'h00, 8'hC0,  8'h06, 8'h81,
                              8'hFB, 8'hCB, 8'h00,                  // EI ; RLC B
                              8'h76});
        expect_ret(16'hDFF0, 16'h010B);
        expect_val("B", {8'h00, dut.u_regfile.b}, 16'h0003);

        // HALT with IME set: sleep, run the handler, continue after the HALT
        run("irq from HALT", '{8'h31, 8'hF0, 8'hDF,  8'h21, 8'h00, 8'hC0,  8'hFB, 8'h76});
        mem[16'h0108] = 8'h06;      // LD B,77
        mem[16'h0109] = 8'h77;
        mem[16'h010A] = 8'h76;
        repeat (20) @(negedge clk);
        expect_val("stays halted", {15'b0, halted}, 16'h0001);
        irq_pending = 5'b00100;
        while (halted)  @(negedge clk);
        while (!halted) @(negedge clk);
        expect_mem(16'hC000, 8'h03);
        expect_ret(16'hDFF0, 16'h0108);
        expect_val("B",  {8'h00, dut.u_regfile.b}, 16'h0077);
        expect_val("SP", dut.u_regfile.sp, 16'hDFF0);

        // A request arriving at any moment must not disturb the program. The timer
        // handler counts at C100 and restores everything it uses:
        // PUSH AF ; PUSH HL ; LD HL,C100 ; INC (HL) ; POP HL ; POP AF ; RETI
        low_mem = '{default: 8'h00};
        low_mem[80] = 8'hF5;  low_mem[81] = 8'hE5;  low_mem[82] = 8'h21;
        low_mem[83] = 8'h00;  low_mem[84] = 8'hC1;  low_mem[85] = 8'h34;
        low_mem[86] = 8'hE1;  low_mem[87] = 8'hF1;  low_mem[88] = 8'hD9;

        for (int delay = 0; delay < 100; delay++) begin
            acks = 0;
            fork
                run($sformatf("irq at %0d", delay), '{
                    8'h31, 8'hF0, 8'hDF,        // 100  LD SP,DFF0
                    8'hFB,                      // 103  EI
                    8'h18, 8'h02,               // 104  JR 0108
                    8'h14, 8'hC9,               // 106  INC D ; RET
                    8'h01, 8'h34, 8'h12,        // 108  LD BC,1234
                    8'h11, 8'h00, 8'h00,        //      LD DE,0000
                    8'h21, 8'h00, 8'hC0,        //      LD HL,C000
                    8'h36, 8'h81,               //      LD (HL),81
                    8'hCB, 8'h06,               //      RLC (HL)        -> 03
                    8'h34,                      //      INC (HL)        -> 04
                    8'hC5, 8'hD1,               //      PUSH BC ; POP DE
                    8'hCD, 8'h06, 8'h01,        //      CALL 0106       D -> 13
                    8'hCB, 8'h31,               //      SWAP C          -> 43
                    8'h3E, 8'h0F, 8'hC6, 8'h01, //      LD A,0F ; ADD A,01
                    8'h76});
                begin
                    @(negedge rst);
                    repeat (delay * ce_period) @(negedge clk);
                    irq_pending = 5'b00100;
                end
            join
            // A late request arrives at the final HALT; give the handler time
            repeat (80 * ce_period) @(negedge clk);

            expect_regs(16'h1243, 16'h1334, 16'hC000);
            expect_val("A",    {8'h00, dut.u_regfile.a},   16'h0010);
            expect_val("F",    {12'h000, dut.u_regfile.f}, 16'h0002);
            expect_val("SP",   dut.u_regfile.sp, 16'hDFF0);
            expect_mem(16'hC000, 8'h04);
            expect_mem(16'hC100, 8'h01);
            expect_val("acks", acks, 1);
        end

        low_mem = '{default: 8'h00};
        irq_pending = 5'b0;
    endtask

    initial begin
        static int periods [2] = '{1, 4};

        $display("tb_cpu: starting");
        foreach (periods[p]) begin
            ce_period = periods[p];
            test_loads();
            test_alu8();
            test_alu16();
            test_halt_wake();
            test_jumps();
            test_conditions();
            test_stack();
            test_cb();
            test_interrupts();
        end

        errors += bad_acks;
        $display("tb_cpu: %0d tests, %0d errors", tests, errors);
        if (errors == 0) $display("tb_cpu: PASSED");
        else             $display("tb_cpu: FAILED");
        $finish;
    end

    // Safety net in case the CPU gets stuck
    initial begin
        #20_000_000;
        $display("tb_cpu: TIMEOUT");
        $finish;
    end

endmodule
